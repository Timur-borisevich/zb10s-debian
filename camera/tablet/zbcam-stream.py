#!/usr/bin/env python3
"""Камеры ZB10S строго по запросу: v4l2loopback + MJPEG по USB-сети.

Две камеры, у каждой свой конвейер, своё виртуальное устройство v4l2loopback
(для Cheese на планшете) и свой MJPEG-поток по TCP (для Mac):

  front  /dev/video18 (rkcif-mipi-lvds2, GC02M1, RAW10 RGGB 1600x1200)
         -> rkbayerfix (чёрный уровень + баланс) -> bayer2rgb
  rear   /dev/video0  (rkcif-mipi-lvds, OV5695, RAW10 BGGR 1920x1080,
         для USB-UVC режим сенсора 1296x972 -> кроп 1280x960)
         -> rkbayerfix pattern=bggr -> bayer2rgb
         (ISP rkisp без 3A-сервера отдавал тёмный линейный кадр с зелёным
         оттенком, поэтому тыловая идёт тем же сырым путём, что и фронтальная)

Обе камеры: rkbayerfix (чёрный уровень + баланс + гамма BT.709 2.2 +
S-кривая контраста в одной LUT, DPC горячих пикселей; OpenMP) ->
zbbayer2yuy2 (билинейная демозаика -> YUY2 BT.601 16..235 +
насыщенность, один проход, OpenMP) -> tee.  YUY2 идёт в v4l2loopback
без копий/конвертаций, а в mppjpegenc (сеть, UVC) - через zbyuvrange
(16..235 -> 0..255: JPEG/JFIF полнодиапазонный).  Элементы - /usr/lib/aarch64-linux-gnu/gstreamer-1.0/rkbayerfix.so,
исходник /root/gst-rkbayerfix/rkbayerfix.c.

USB-UVC (камера Mac) отдаёт ОДНУ из камер: front или rear.  Выбор хранится
в /var/lib/zbcam/uvc-source и переключается командой на порт 8556
(только localhost и USB-сеть 192.168.7.0/24): zbcam-uvc front|rear|toggle
на планшете или `curl http://192.168.7.2:8556/rear` с Mac.

Захват с сенсора поднимается ТОЛЬКО при наличии запроса:

  * клиент открыл соответствующее устройство v4l2loopback (Cheese, браузер);
  * к порту TCP подключился клиент (Mac забирает MJPEG).

Пока запросов нет, конвейер остановлен (состояние NULL): сенсор не стримит,
jpegenc не работает, демон потребляет ~0% CPU.  Writer-fd виртуальной камеры
открыт постоянно и держит поток output (один пустой кадр при старте): модуль
загружен с exclusive_caps=1, и пока writer держит поток, устройство объявляет
только capture - GStreamer (а значит Cheese) видит его в списке камер.
Формат зафиксирован keep_format=1.

Виртуальная камера отдаётся не через v4l2sink, а записью в writer-fd:
v4l2loopback отвечает EBUSY на S_FMT, пока открыт читатель, и конвейер
с v4l2sink падает целиком.

Автоэкспозиция управляет регистрами сенсора (exposure/analogue_gain на
subdev), автобаланс - коэффициентами rkbayerfix (front) или zbcolor (rear).
Статистика берётся с ветки RGB 160x120 после цветокоррекции (обратная связь).
"""
import ctypes
import errno
import fcntl
import glob
import mmap
import os
import select
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

import gi
gi.require_version("Gst", "1.0")
from gi.repository import Gst, GLib

Gst.init(None)


def _quiet_native_stderr():
    """Шум C-библиотек (RGA внутри mpp печатает 'RGA_BLIT fail' на каждый
    кадр - 30 строк/с в журнал) уводим в /dev/null. Свой stdout для логов
    сохраняем (RGA пишет именно в stdout), трейсбеки Python уходят туда же.
    Отключается переменной окружения ZBCAM_DEBUG_STDERR=1."""
    if os.environ.get("ZBCAM_DEBUG_STDERR"):
        return
    try:
        real_out = os.fdopen(os.dup(1), "w", buffering=1)
        sys.stdout = real_out
        sys.stderr = real_out
        null = os.open(os.devnull, os.O_WRONLY)
        os.dup2(null, 1)
        os.dup2(null, 2)
    except OSError:
        pass


_quiet_native_stderr()

# Дамп стеков всех потоков по SIGUSR1 - помогает найти зависание
# (например, застрявший в GIL поток писателя UVC).
try:
    import faulthandler
    faulthandler.enable(file=sys.stdout)
    faulthandler.register(signal.SIGUSR1, file=sys.stdout, all_threads=True)
except Exception:          # noqa: BLE001
    pass


def log(msg):
    print("[zbcam] %s" % msg, flush=True)


HIDDEN_DIR = "/dev/.v4l-hidden"      # сюда zb-hide-raw-video.sh прячет сырые узлы


def node_path(sysdir):
    """Путь к узлу: /dev/<имя>, а если он скрыт - из HIDDEN_DIR."""
    name = os.path.basename(sysdir)
    for base in ("/dev", HIDDEN_DIR):
        path = "%s/%s" % (base, name)
        if os.path.exists(path):
            return path
    return "/dev/" + name


def find_v4l(name_part, fallback, devpath_part=None):
    """Устройство по имени из /sys/class/video4linux (нумерация нестабильна).

    devpath_part отличает два узла с одинаковым именем (у rkcif их два набора:
    rkcif-mipi-lvds - тыловая камера, rkcif-mipi-lvds2 - фронтальная).
    """
    for path in sorted(glob.glob("/sys/class/video4linux/*/name")):
        sysdir = os.path.dirname(path)
        try:
            with open(path) as f:
                if name_part not in f.read():
                    continue
        except OSError:
            continue
        if devpath_part:
            try:
                real = os.path.realpath(os.path.join(sysdir, "device"))
            except OSError:
                continue
            # точное имя устройства: "rkcif-mipi-lvds" - подстрока
            # "rkcif-mipi-lvds2", поэтому сравнение по вхождению путало камеры
            if os.path.basename(real) != devpath_part:
                continue
        return node_path(sysdir)
    return fallback


def find_media(model, fallback=None):
    """/dev/mediaN по модели (rkcif-mipi-lvds / rkcif-mipi-lvds2 / rkisp0)."""
    for path in sorted(glob.glob("/sys/bus/media/devices/media*/model")):
        try:
            with open(path) as f:
                if f.read().strip() != model:
                    continue
        except OSError:
            continue
        return "/dev/" + os.path.basename(os.path.dirname(path))
    return fallback


def wait_for_devices(timeout=60):
    """Ждём готовности узлов: UVC-гаджет, исходный узел фронтальной камеры
    и обе виртуальные камеры v4l2loopback.  На холодной загрузке они
    появляются не одновременно (гаджет собирается usb-gadget.service,
    loopback - на ExecStartPre), и без узла UVC демон не сможет
    подписаться на UVC_EVENT_SETUP - тогда Mac вообще не видит планшет.
    """
    deadline = time.time() + timeout
    state = None
    while time.time() < deadline:
        uvc = find_uvc_node() is not None
        front = find_v4l("stream_cif_mipi_id0", None,
                         devpath_part="rkcif-mipi-lvds2") is not None
        loops = all(find_v4l(n, None) for n in ("ZB10S Front Camera",
                                                "ZB10S Rear Camera"))
        cur = (uvc, front, loops)
        if cur != state:
            log("готовность узлов: UVC=%s сенсор=%s loopback=%s" % cur)
            state = cur
        if all(cur):
            log("все видеоустройства готовы")
            return True
        time.sleep(1.0)
    log("таймаут %d с - часть узлов не появилась, продолжаю как есть" % timeout)
    return False


# ---------------- описание камер ----------------

VIDIOC_S_CTRL = 0xC008561C                 # _IOWR('V', 28, struct v4l2_control)
CID_EXPOSURE = 0x00980911                  # User Controls
CID_VBLANK = 0x009E0901                    # Image Source Controls
CID_ANALOGUE_GAIN_OLD = 0x0098091B         # User Controls (GC02M1)
CID_ANALOGUE_GAIN_SRC = 0x009E0903         # Image Source Controls (OV5695)
CID_DIGITAL_GAIN = 0x009F0905              # Image Processing Controls (OV5695)
RKCIF_SET_CSI_MEMORY_MODE = 0x400456C1     # _IOW('V', BASE_VIDIOC_PRIVATE+1, int)
CSI_LVDS_MEM_WORD_LOW_ALIGN = 1
VIDIOC_S_CROP = 0x4014563C                 # _IOW('V', 60, struct v4l2_crop)
V4L2_BUF_TYPE_VIDEO_CAPTURE = 1            # struct v4l2_crop.type в этой UAPI
# В UAPI этой прошивки struct v4l2_crop = { __u32 type; struct v4l2_rect c; }
# (20 байт), а не 16 - с 16-байтным размером ioctl драйвер rkcif отвечает EINVAL.

STAT_W, STAT_H = 160, 120
# Сторож UVC: хост держит камеру открытой, а кадры не идут (завис MPP-
# энкодер после нагрузки на VPU) - через столько секунд перезапускаем
# конвейер, иначе у Mac висит чёрный кадр.
UVC_STALL_TIMEOUT = 6.0
CLOSE_TIMEOUT = 4.0            # сколько ждём ioctl остановки UVC при выходе

CAMS = {
    "front": {
        "title": "фронтальная GC02M1",
        "find_src": ("stream_cif_mipi_id0", "rkcif-mipi-lvds2"),
        "src": find_v4l("stream_cif_mipi_id0", "/dev/video20",
                        devpath_part="rkcif-mipi-lvds2"),
        "find_subdev": "gc02m1",
        "subdev": find_v4l("gc02m1", "/dev/v4l-subdev8"),
        "kind": "bayer",
        # Полный кадр сенсора 1600x1200 (Cheese/сеть); для UVC - кроп
        # rkcif 1280x960 (VIDIOC_S_CROP, центр, чётные смещения - фаза
        # мозаики RGGB сохраняется).
        "src_caps_base": "video/x-bayer,format=rggb10le",
        "src_w": 1600, "src_h": 1200,
        "black": 64,
        "gamma": 2.2,
        # сенсор без CCM блёклый: насыщенность (zbrgb2yuy2) и S-кривая
        # контраста (LUT rkbayerfix)
        "saturation": 1.45, "contrast": 0.3,
        "need_memory_mode": True,
        "loopback_name": "ZB10S Front Camera",
        "loopback": find_v4l("ZB10S Front Camera", "/dev/video18"),
        "loop_w": 1600, "loop_h": 1200,
        "net_w": 1600, "net_h": 1200,
        "jpeg_quality": 80,
        "port": 8554,
        # USB-UVC: единственный кадр (bFrameIndex=1) 1280x960 (4:3) -
        # стандартный формат для Photo Booth/FaceTime/Meet без обрезки.
        "uvc": True,
        "uvc_w": 1280, "uvc_h": 960,
        "uvc_frames": {1: (1280, 960)},
        "uvc_crop": True,
        # порог горячих пикселей (10-битный домен после LUT)
        "hot": 400,
        # сенсор: экспозиция в строках, усиление в 1/1024
        "cid_gain": CID_ANALOGUE_GAIN_OLD,
        "exp_min": 4, "exp_max": 1260, "exp_init": 600,
        "gain_min": 1024, "gain_max": 12288, "gain_unit": 1024.0,
        "gain_init": 2048,
        "wb_init": (0.93, 1.0, 1.85),
        "wb_hi": 3.0,
        # лишнее усиление: программное (общий множитель gains rkbayerfix)
        "gain_kind": "wb_gains",
        "extra_min": 1.0, "extra_max": 3.0, "extra_init": 1.0,
    },
    "rear": {
        "title": "тыловая OV5695",
        # сырой поток с rkcif (мимо ISP): rkcif-mipi-lvds, id0
        "find_src": ("stream_cif_mipi_id0", "rkcif-mipi-lvds"),
        "src": find_v4l("stream_cif_mipi_id0", "/dev/video0",
                        devpath_part="rkcif-mipi-lvds"),
        "find_subdev": "ov5695",
        "subdev": find_v4l("ov5695", "/dev/v4l-subdev2"),
        "kind": "bayer",
        "src_caps_base": "video/x-bayer,format=bggr10le",
        # режим сенсора задаётся media-ctl при каждом старте конвейера:
        # 1920x1080 для Cheese/сети, 1296x972 (полное поле 4:3, бининг)
        # для UVC с кропом rkcif до 1280x960 (1296 не кратно 8 - без
        # кропа v4l2src не договаривается о формате)
        "media_model": "rkcif-mipi-lvds",
        "sensor_entity": '"m00_b_ov5695 4-0036":0',
        "sensor_fmt": "SBGGR10_1X10",
        "src_w": 1920, "src_h": 1080,
        "uvc_sensor": (1296, 972),
        # vertical_blanking на режим: драйвер его не сбрасывает при смене
        # режима, и в 1296x972 оставался 1152 от 1080p -> 28.6 fps.
        # pixel_rate 180 МГц: 1080p HTS 2688 x VTS (1080+1152) = 30 fps,
        # 972 HTS 2960 x VTS (972+1055) = 30 fps.  Экспозиция - до VTS-4.
        "sensor_vblank": {(1920, 1080): 1152, (1296, 972): 1055},
        "sensor_exp_max": {(1920, 1080): 2228, (1296, 972): 2023},
        # чёрный уровень OV5695 в этом режиме - 16 (замер по закрытой
        # экспозиции: все фазы 16.1), а не 64 как у GC02M1
        "black": 16,
        "gamma": 2.2,
        "saturation": 1.35, "contrast": 0.25,
        "need_memory_mode": True,
        "loopback_name": "ZB10S Rear Camera",
        "loopback": find_v4l("ZB10S Rear Camera", "/dev/video19"),
        "loop_w": 1920, "loop_h": 1080,
        "net_w": 1920, "net_h": 1080,
        "jpeg_quality": 85,
        "port": 8555,
        "uvc": True,
        "uvc_w": 1280, "uvc_h": 960,
        "uvc_frames": {1: (1280, 960)},
        "uvc_crop": True,
        "hot": 400,
        # сенсор: экспозиция в строках (макс. VTS-4), усиление в 1/16
        "cid_gain": CID_ANALOGUE_GAIN_SRC,
        "exp_min": 4, "exp_max": 2228, "exp_init": 1100,
        "gain_min": 16, "gain_max": 248, "gain_unit": 16.0,
        "gain_init": 64,
        # под лампой накаливания синий канал сенсора ~3.4x слабее зелёного
        "wb_init": (1.0, 1.0, 2.2),
        "wb_hi": 4.0,
        "gain_kind": "wb_gains",
        "extra_min": 1.0, "extra_max": 8.0, "extra_init": 1.0,
    },
}

# --- выбор камеры для USB-UVC ---
UVC_SOURCE_FILE = "/var/lib/zbcam/uvc-source"
CTRL_PORT = 8556
UVC_SOURCE = "front"
CAM_BY_KEY = {}


def load_uvc_source():
    try:
        with open(UVC_SOURCE_FILE) as f:
            v = f.read().strip()
        if v in CAMS:
            return v
    except OSError:
        pass
    return "front"


def set_uvc_source(src):
    """Сменить камеру USB-UVC. Конвейеры перестроятся в ближайший poll()."""
    global UVC_SOURCE
    if src not in CAMS:
        return False
    if src != UVC_SOURCE:
        log("UVC: источник %s -> %s" % (UVC_SOURCE, src))
        UVC_SOURCE = src
    try:
        os.makedirs(os.path.dirname(UVC_SOURCE_FILE), exist_ok=True)
        tmp = UVC_SOURCE_FILE + ".tmp"
        with open(tmp, "w") as f:
            f.write(src + "\n")
        os.replace(tmp, UVC_SOURCE_FILE)
    except OSError as e:
        log("UVC: не удалось сохранить выбор: %s" % e)
    return True


def uvc_geometry_hook():
    """Перед STREAMON: вернуть кроп rkcif у камеры, которая сейчас отдаёт UVC."""
    cam = CAM_BY_KEY.get(UVC_SOURCE)
    if cam is None or not cam.running or not cam.built_uvc:
        return              # конвейер ещё не собран под UVC - start() всё сделает
    cam.ensure_uvc_geometry()


# --- Center Stage: автокадрирование по людям на NPU (RK3562) ---
# Детектор - /usr/local/lib/libzbnpu.so (официальная yolov5s Rockchip для
# RK3562, класс person; "голова" = верх рамки).  Кадр для него - отдельная
# ветка tee: ~6 кадров/с RGB 640xN, пропускается только по запросу.
# Кадрирование - АППАРАТНОЕ: окно rkcif 1280x960 двигается по кадру сенсора
# 1600x1200 (VIDIOC_S_CROP во время потока = "dynamic crop" драйвера rkcif).
# Ни масштаба, ни копий на CPU - FPS UVC не меняется.  Работает для фронтальной
# камеры (у тыльной в режиме UVC запас всего 16x12 пикселей).
# Включение: GET /cs/on | /cs/off | /cs/toggle на порту 8556.
CS_LIB = "/usr/local/lib/libzbnpu.so"
CS_MODEL = "/usr/local/share/zbnpu/yolov5s-640-640.rknn"
CS_STATE_FILE = "/var/lib/zbcam/center-stage"
CS_DET_W = 640           # ширина кадра детектора
CS_DET_PERIOD = 0.15     # сек между детекциями (~6.6 Гц, NPU ~30%)
# 10.12.2026: плавное ведение «как Center Stage».  Цель детектора
# сглаживается EMA, окно двигается со скоростью, ограниченной по величине и
# ускорению (разгон/торможение без рывков), и стоит на месте, пока цель
# внутри мёртвой зоны (мелкие движения головы кадр не дёргают).  S_CROP
# только при сдвиге на квант rkcif (16 по X, 8 по Y) - не чаще CS_PAN_HZ.
CS_PAN_HZ = 15.0         # тактов ведения в секунду (S_CROP только при движении)
CS_EMA = 0.35            # вес новой детекции в сглаженной цели
CS_DEAD_X = 56.0         # мёртвая зона, пикселей кадра сенсора: начать движение
CS_DEAD_Y = 40.0
CS_SETTLE = 10.0         # ближе этого к цели - движение закончено
CS_GAIN = 1.8            # желаемая скорость = ошибка * GAIN (1/с)
CS_VMAX = 220.0          # предел скорости окна, пикс/с (≈17% кадра в секунду)
CS_AMAX = 520.0          # предел ускорения, пикс/с²
CS_HOLD = 2.5            # сек держать кадр после пропажи людей
CS_MIN_RANGE = 64        # минимальный запас кадра для автокадрирования


# запас на неровную обработку перед выдачей в v4l2loopback (см. lpbk)
LOOP_LATENCY_MS = 90

class CenterStage:
    def __init__(self):
        self.lib = None
        self.available = False
        self.enabled = False
        self.lock = threading.Lock()
        self.frame = None          # (bytes, w, h, окно в момент кадра)
        self.last_det = 0.0
        self.cam = None
        self.fd = None
        self.geom = None           # (full_w, full_h, win_w, win_h)
        self.cur = None            # текущее окно (left, top), float
        self.tgt = None            # сглаженная цель (left, top)
        self.vel = [0.0, 0.0]      # скорость окна, пикс/с
        self.moving = [False, False]
        self.applied = None
        self.seen = 0.0
        self.det_ms = 0.0
        self.event = threading.Event()
        try:
            with open(CS_STATE_FILE) as f:
                self.enabled = f.read().strip() == "on"
        except OSError:
            pass
        if os.path.exists(CS_LIB) and os.path.exists(CS_MODEL) and \
                os.path.exists("/dev/dri/renderD130"):
            try:
                lib = ctypes.CDLL(CS_LIB)
                r = lib.zbnpu_init(CS_MODEL.encode())
                if r == 0:
                    lib.zbnpu_detect.argtypes = [ctypes.c_char_p, ctypes.c_int, ctypes.c_int,
                                                 ctypes.POINTER(ctypes.c_float), ctypes.c_int]
                    self.lib = lib
                    self.available = True
                    log("CS: NPU готов (yolov5s RK3562), автокадрирование %s"
                        % ("ВКЛ" if self.enabled else "выкл"))
                else:
                    log("CS: zbnpu_init=%d - автокадрирование недоступно" % r)
            except OSError as e:
                log("CS: нет libzbnpu: %s" % e)
        else:
            log("CS: NPU/модель не найдены - автокадрирование недоступно")
        if self.available:
            threading.Thread(target=self.det_loop, daemon=True).start()
            threading.Thread(target=self.pan_loop, daemon=True).start()

    # --- управление ---
    def set_enabled(self, on):
        if not self.available:
            return False
        self.enabled = bool(on)
        try:
            os.makedirs(os.path.dirname(CS_STATE_FILE), exist_ok=True)
            with open(CS_STATE_FILE, "w") as f:
                f.write("on\n" if self.enabled else "off\n")
        except OSError:
            pass
        log("CS: автокадрирование %s" % ("ВКЛ" if self.enabled else "выкл"))
        with self.lock:
            self.tgt = None        # выкл: pan_loop плавно ведёт окно в центр
            self.seen = 0.0
        self.event.set()
        return True

    def status(self):
        return "cs=%s cs_avail=%d" % ("on" if self.enabled else "off", 1 if self.available else 0)

    def center(self):
        fw, fh, ww, wh = self.geom
        return [float(((fw - ww) // 2) & ~15), float(((fh - wh) // 2) & ~7)]

    def attach(self, cam, geom):
        """geom = (full_w, full_h, win_w, win_h): окно rkcif по кадру сенсора."""
        fw, fh, ww, wh = geom
        if fw - ww < CS_MIN_RANGE and fh - wh < CS_MIN_RANGE:
            return
        try:
            fd = os.open(cam.cfg["src"], os.O_RDWR)
        except OSError as e:
            log("CS: нет доступа к %s: %s" % (cam.cfg["src"], e))
            return
        with self.lock:
            self.close_fd()
            self.cam, self.fd, self.geom = cam, fd, geom
            self.cur = self.center()
            self.applied = (int(self.cur[0]), int(self.cur[1]))   # start() ставит центр
            self.tgt = None
            self.vel, self.moving = [0.0, 0.0], [False, False]
            self.frame = None
        log("CS: %s - окно %dx%d по кадру %dx%d" % (cam.key, ww, wh, fw, fh))

    def reset_center(self, cam):
        """Драйвер вернул окно в центр (переподключение USB) - синхронизируемся."""
        with self.lock:
            if self.cam is cam and self.geom:
                self.cur = self.center()
                self.applied = (int(self.cur[0]), int(self.cur[1]))
                self.vel, self.moving = [0.0, 0.0], [False, False]

    def close_fd(self):
        if self.fd is not None:
            try:
                os.close(self.fd)
            except OSError:
                pass
            self.fd = None

    def detach(self, cam):
        with self.lock:
            if self.cam is cam:
                self.cam = self.geom = None
                self.frame = None
                self.close_fd()

    # --- ветка детектора: кадр проходит, только когда он нужен ---
    def gate_probe(self, pad, info):
        if self.enabled and self.geom is not None and self.frame is None and \
                time.monotonic() - self.last_det >= CS_DET_PERIOD:
            return Gst.PadProbeReturn.OK
        return Gst.PadProbeReturn.DROP

    def on_det_sample(self, sink):
        sample = sink.emit("pull-sample")
        if sample is None:
            return Gst.FlowReturn.OK
        st = sample.get_caps().get_structure(0)
        w, h = st.get_value("width"), st.get_value("height")
        buf = sample.get_buffer()
        data = buf.extract_dup(0, buf.get_size())
        if len(data) >= w * h * 3:
            self.last_det = time.monotonic()
            self.frame = (data, w, h, self.applied)
            self.event.set()
        return Gst.FlowReturn.OK

    def det_loop(self):
        out = (ctypes.c_float * 50)()
        while True:
            self.event.wait(1.0)
            self.event.clear()
            fr = self.frame
            if fr is None:
                continue
            data, w, h, win = fr
            geom = self.geom
            t0 = time.monotonic()
            n = self.lib.zbnpu_detect(data, w, h, out, 10)
            self.det_ms = self.det_ms * 0.9 + (time.monotonic() - t0) * 100
            self.frame = None
            if geom is None or win is None or n < 0:
                continue
            fw, fh, ww, wh = geom
            k = ww / float(w)                  # кадр детектора = окно rkcif
            boxes = []
            for i in range(n):
                x0, y0, x1, y1, _sc = out[i * 5:i * 5 + 5]
                if (y1 - y0) * k < wh * 0.08:   # совсем мелкие/дальние - не в счёт
                    continue
                boxes.append((x0 * k + win[0], y0 * k + win[1],
                              x1 * k + win[0], y1 * k + win[1]))
            now = time.monotonic()
            with self.lock:
                if self.geom is not geom:
                    continue
                if boxes:
                    self.seen = now
                    fx = (min(b[0] for b in boxes) + max(b[2] for b in boxes)) / 2.0
                    hmax = max(b[3] - b[1] for b in boxes)
                    # "голова": верх рамки + 18% её высоты; в окне - на 38% сверху
                    fy = min(b[1] for b in boxes) + 0.18 * hmax
                    t = [fx - ww / 2.0, fy - wh * 0.38]
                    t[0] = min(max(0.0, t[0]), float(fw - ww))
                    t[1] = min(max(0.0, t[1]), float(fh - wh))
                    if self.tgt is None:
                        self.tgt = t
                    else:
                        self.tgt = [self.tgt[i] + CS_EMA * (t[i] - self.tgt[i]) for i in (0, 1)]
                elif now - self.seen > CS_HOLD:
                    self.tgt = self.center()

    def pan_loop(self):
        dt = 1.0 / CS_PAN_HZ
        dead = (CS_DEAD_X, CS_DEAD_Y)
        while True:
            time.sleep(dt)
            with self.lock:
                if self.geom is None or self.fd is None or self.cur is None:
                    continue
                tgt = self.tgt if (self.enabled and self.tgt is not None) else self.center()
                fw, fh, ww, wh = self.geom
                lim = (float(fw - ww), float(fh - wh))
                for i in (0, 1):
                    e = tgt[i] - self.cur[i]
                    if not self.moving[i] and abs(e) > dead[i]:
                        self.moving[i] = True
                    if self.moving[i] and abs(e) < CS_SETTLE and abs(self.vel[i]) < 40.0:
                        self.moving[i] = False
                    want_v = max(-CS_VMAX, min(CS_VMAX, e * CS_GAIN)) if self.moving[i] else 0.0
                    dv = max(-CS_AMAX * dt, min(CS_AMAX * dt, want_v - self.vel[i]))
                    self.vel[i] += dv
                    self.cur[i] = min(max(0.0, self.cur[i] + self.vel[i] * dt), lim[i])
                    if self.cur[i] in (0.0, lim[i]):
                        self.vel[i] = 0.0
                # dynamic crop rkcif принимает left кратный 16, top кратный 8
                # (RAW10 упакован, DMA выравнивание) - иначе EINVAL
                want = (int(round(self.cur[0] / 16.0)) * 16, int(round(self.cur[1] / 8.0)) * 8)
                want = (min(want[0], int(lim[0]) & ~15), min(want[1], int(lim[1]) & ~7))
                ap = self.applied
                if want == ap:
                    continue
                fd, (fw, fh, ww, wh) = self.fd, self.geom
                try:
                    fcntl.ioctl(fd, VIDIOC_S_CROP, struct.pack(
                        "Iiiii", V4L2_BUF_TYPE_VIDEO_CAPTURE, want[0], want[1], ww, wh))
                    self.applied = want
                except OSError as e:
                    log("CS: S_CROP %s: %s" % (want, e))
                    self.applied = want


CS = None


# --- опрос запросов ---
POLL = 1.0               # шаг цикла управления
SCAN_INTERVAL = 10.0     # страховочный скан /proc (inotify ловит события сразу)
MISS_LIMIT = 2           # запрос считается снятым после стольких пустых проверок

# --- авторегулировки ---
AE_TARGET = 95.0         # средняя яркость (0..255) после обработки
AE_DEADBAND = 8.0
CLIP_LIMIT = 0.015         # доля пересвеченных пикселей, выше которой
CLIP_STEP = 0.06           # снимаем яркость шагом (доля от экспозиции)
AE_STEP = 0.6            # демпфирование (0..1): 1 — сразу к цели
AWB_STEP = 0.25
AWB_INTERVAL = 2.0       # сек между шагами баланса белого
TICK = 0.5               # сек между замерами
# Пределы усилений баланса (G = 1).  Выше 2.0 синий канал поднимается из
# шума, и белый уходит в синий/фиолетовый - поэтому предел жёсткий.
WB_LO, WB_HI = 0.70, 3.0


def make(name, **props):
    el = Gst.ElementFactory.make(name)
    if el is None:
        raise RuntimeError("нет элемента GStreamer: %s" % name)
    for key, val in props.items():
        el.set_property(key, val)
    return el


def caps_filter(caps_str):
    el = Gst.ElementFactory.make("capsfilter")
    el.set_property("caps", Gst.Caps.from_string(caps_str))
    return el


def queue(max_buffers=2):
    # leaky=downstream: если приёмник не забирает кадры, ветка не блокирует остальные
    return make("queue", leaky=2, **{"max-size-buffers": max_buffers,
                                     "max-size-bytes": 0, "max-size-time": 0})


def link(*elements):
    for a, b in zip(elements, elements[1:]):
        if not a.link(b):
            raise RuntimeError("не удалось соединить %s -> %s"
                               % (a.get_name(), b.get_name()))


def branch(pipeline, tee, elements):
    for el in elements:
        pipeline.add(el)
    link(*elements)
    pad = tee.get_request_pad("src_%u")
    sink = elements[0].get_static_pad("sink")
    if pad is None or sink is None or pad.link(sink) != Gst.PadLinkReturn.OK:
        raise RuntimeError("не удалось подключить ветку к tee")


# ---------------- детектор клиентов loopback ----------------

class InotifyWatch:
    """События открытия/закрытия устройства (inotify, 0% CPU в простое)."""

    IN_CLOSE_NOWRITE = 0x00000010
    IN_OPEN = 0x00000020
    IN_NONBLOCK = 0o0004000

    def __init__(self, path):
        self.fd = None
        try:
            libc = ctypes.CDLL("libc.so.6", use_errno=True)
            fd = libc.inotify_init1(self.IN_NONBLOCK)
            if fd < 0:
                raise OSError(ctypes.get_errno(), "inotify_init1")
            wd = libc.inotify_add_watch(fd, path.encode(),
                                        self.IN_OPEN | self.IN_CLOSE_NOWRITE)
            if wd < 0:
                os.close(fd)
                raise OSError(ctypes.get_errno(), "inotify_add_watch")
            self.fd = fd
        except Exception as e:
            log("inotify на %s недоступен (%s) - только опрос /proc" % (path, e))
            self.fd = None

    def drain(self):
        if self.fd is None:
            return False
        got = False
        while True:
            try:
                data = os.read(self.fd, 4096)
            except (BlockingIOError, OSError):
                break
            if not data:
                break
            got = True
        return got


def loopback_clients(path):
    """PID'ы процессов (кроме нас), держащих открытым виртуальную камеру."""
    try:
        target = os.path.realpath(path)
    except OSError:
        return []
    me = str(os.getpid())
    found = []
    try:
        pids = os.listdir("/proc")
    except OSError:
        return []
    for pid in pids:
        if not pid.isdigit() or pid == me:
            continue
        fddir = "/proc/%s/fd" % pid
        try:
            fds = os.listdir(fddir)
        except OSError:
            continue
        for fd in fds:
            try:
                if os.readlink("%s/%s" % (fddir, fd)) == target:
                    found.append(int(pid))
                    break
            except OSError:
                continue
    return found


# ---------------- UVC: подача кадров в USB-гаджет ----------------

UVC_WRITER = None          # общий писатель UVC (одна нода на весь девайс)

# Номера ioctl и раскладка структур - из заголовков ядра 6.1 (sizeof
# struct v4l2_format = 208, struct v4l2_buffer = 88).
VIDIOC_REQBUFS = 0xC0145608
VIDIOC_QUERYBUF = 0xC0585609
VIDIOC_QBUF = 0xC058560F
VIDIOC_DQBUF = 0xC0585611
VIDIOC_S_FMT = 0xC0D05605
VIDIOC_STREAMON = 0x40045612
VIDIOC_STREAMOFF = 0x40045613
VIDIOC_SUBSCRIBE_EVENT = 0x4020565A
VIDIOC_UNSUBSCRIBE_EVENT = 0x4020565B
VIDIOC_DQEVENT = 0x80885659
V4L2_BUF_TYPE_VIDEO_OUTPUT = 2
V4L2_MEMORY_MMAP = 1
V4L2_PIX_FMT_MJPEG = 0x47504A4D
V4L2_BUF_OFF_INDEX = 0
V4L2_BUF_OFF_TYPE = 4
V4L2_BUF_OFF_BYTESUSED = 8
V4L2_BUF_OFF_MEMORY = 60
V4L2_BUF_OFF_OFFSET = 64
V4L2_BUF_OFF_LENGTH = 72
# UVC_EVENT_SETUP = V4L2_EVENT_PRIVATE_START (0x08000000) + 4
UVC_EVENT_SETUP = 0x08000004
V4L2_EVENT_SUB_SIZE = 86
V4L2_EVENT_SIZE = 136
POLLPRI = 2

# UVC: события и ответы хосту (include/uapi/linux/usb/g_uvc.h ядра 6.1.162)
UVC_EVENT_CONNECT = 0x08000000
UVC_EVENT_DISCONNECT = 0x08000001
UVC_EVENT_STREAMON = 0x08000002
UVC_EVENT_STREAMOFF = 0x08000003
UVC_EVENT_SETUP = 0x08000004
UVC_EVENT_DATA = 0x08000005
# UVCIOC_SEND_RESPONSE = _IOW('U', 1, struct uvc_request_data),
# sizeof(struct uvc_request_data) = 64 (s32 length + 60 байт data)
UVCIOC_SEND_RESPONSE = 0x40405501
# union uvc_event лежит в struct v4l2_event по смещению 4 (поле u.data)
V4L2_EV_PAYLOAD_OFF = 4
V4L2_EV_PAYLOAD_MAX = 64
# class-запросы Video Streaming интерфейса
VS_PROBE_CONTROL = 0x01
VS_COMMIT_CONTROL = 0x02


def jpeg_size(data):
    """Размеры кадра из заголовка JPEG (SOF-маркер)."""
    i = 2
    n = len(data)
    while i + 9 < n:
        if data[i] != 0xFF:
            i += 1
            continue
        marker = data[i + 1]
        if marker in (0xD8, 0x01) or 0xD0 <= marker <= 0xD7:
            i += 2
            continue
        seg = struct.unpack_from(">H", data, i + 2)[0]
        if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
                      0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
            h, w = struct.unpack_from(">HH", data, i + 5)
            return w, h
        i += 2 + seg
    return 0, 0


def find_uvc_node():
    """Видео-нода UVC-гаджета (карта dwc3-gadget)."""
    for path in sorted(glob.glob("/sys/class/video4linux/*/name")):
        try:
            with open(path) as f:
                if "dwc3-gadget" in f.read():
                    return "/dev/%s" % os.path.basename(os.path.dirname(path))
        except OSError:
            continue
    return None


class UvcWriter:
    """Отдача JPEG-кадров в USB-видео-выход гаджета (UVC).

    Хост (Mac) сам выбирает поток; мы выставляем тот же формат (MJPEG
    1280x720) и кладём кадры в очередь V4L2 (mmap буферов ядра).  Дальше
    ядро собирает из них изохронный поток USB.  Пока хост не включил
    интерфейс streaming, STREAMON даёт ENODEV - тогда ждём и пробуем
    снова.  Очередь неблокирующая: не успел хост - кадр пропускаем,
    задержка не растёт.
    """

    def __init__(self, width=1280, height=720, size=400000, nbuf=2, frames=None):
        self.width = width
        self.height = height
        self.size = size
        self.nbuf = nbuf
        # Карта профилей UVC: bFrameIndex -> (ширина, высота).
        #   1 - полный кадр 1600x1200 (широкий угол)
        #   2 - центральный кроп 1280x720 (стандартный пресет macOS)
        # Хост выбирает профиль в PROBE/COMMIT - мы перестраиваем конвейер.
        self.frame_map = dict(frames) if frames else {1: (width, height)}
        self.frame_index = 1
        self.requested_frame = 1
        self.frame_hooks = []
        self.fd = None
        self.node = None
        self.bufs = []
        self.frames = 0
        self.dropped = 0
        self.errors = 0
        self.last_error = None
        self.streaming = False
        self.last_log = 0.0
        self.sub_open = False
        self.subscribed = False
        self.ready = False
        self.setup_ok = False
        self.drain_thread = None
        self.drain_running = False
        self.events = 0
        self.want_stream = False      # хост включил поток, ждём кадра
        self.last_jpeg = None         # последний JPEG (для старта потока)
        self.host_connected = False
        self.setup_count = 0
        self.data_count = 0
        self.frame_interval = 333333  # 100-нс единицы, из PROBE/COMMIT
        # Хук на восстановление геометрии сенсора перед стартом потока
        # (Camera.ensure_uvc_geometry): при переподключении USB-гаджета
        # rkcif сбрасывает окно кадра на 1600x1200, а UVC ждёт 1280x960.
        self.geometry_hook = None
        self.subs_types = []
        self.req_off = None            # смещение payload в struct v4l2_event
        self.stream_iface = 5           # номер streaming-интерфейса UVC
        self.host_probe = None          # значения PROBE, присланные хостом
        self.host_commit = None         # значения COMMIT, присланные хостом
        self.last_out = None            # последний OUT-запрос (для DATA)
        self.dq_ok = 0                  # успешных DQBUF (хост забрал кадр)
        self.last_stat = 0.0
        self.dq_err = 0
        # Сериализация операций с очередью UVC.  Без неё гонка
        # try_start_stream (поток кадров) и stop_stream (хост закрыл
        # камеру) оставляла очередь ядра в состоянии streaming, и все
        # последующие REQBUFS падали с EBUSY (камера на Mac - чёрная).
        self.lock = threading.RLock()

    def _note(self, msg):
        now = time.time()
        if now - self.last_log > 5.0:
            self.last_log = now
            log("UVC: %s" % msg)

    # ---------- профили кадра (bFrameIndex) ----------
    def frame_size(self, idx=None):
        """Размер кадра для профиля (по умолчанию - выбранный хостом)."""
        if idx is None:
            idx = self.frame_index
        return self.frame_map.get(idx, (self.width, self.height))

    def select_frame(self, idx):
        """Хост выбрал bFrameIndex - запоминаем и освобождаем буферы.

        Возвращает True, если профиль реально изменился.
        """
        if not idx or idx not in self.frame_map:
            return False
        if idx == self.frame_index:
            return False
        with self.lock:
            return self._select_frame_locked(idx)

    def _select_frame_locked(self, idx):
        w, h = self.frame_map[idx]
        log("UVC: хост выбрал профиль bFrameIndex=%d (%dx%d), был %d (%dx%d)"
            % (idx, w, h, self.frame_index, self.width, self.height))
        self.frame_index = idx
        self.requested_frame = idx
        self.width, self.height = w, h
        self.last_jpeg = None
        # буферы ядра выделены под прежний размер - освобождаем, чтобы
        # setup_buffers() пересоздал их с новым S_FMT
        self._free_buffers()
        self.ready = False
        self.streaming = False
        try:
            self._safe_streamoff()
            self.release_queue()
        except Exception:
            pass
        for hook in self.frame_hooks:
            try:
                hook(idx)
            except Exception as e:
                log("UVC: обработчик смены профиля: %s" % e)
        return True

    def open(self):
        """Открыть ноду UVC-гаджета и ОДИН раз подписаться на UVC_EVENT_SETUP.

        Подписка - единственный способ поднять pull-up: uvc_function_bind()
        вызывает usb_function_deactivate(), поэтому весь составной девайс
        (NCM + UAC2 + UVC) молчит, пока приложение не подпишется на
        UVC_EVENT_SETUP (uvc_v4l2.c:577).

        ВАЖНО (05.12.2026): подписка делается РОВНО ОДИН раз за жизнь
        процесса, а fd не закрывается до выхода.  close() ->
        uvc_v4l2_release() -> uvc_v4l2_disable() -> uvc_function_disconnect()
        -> usb_function_deactivate() рассинхронизирует счётчик
        cdev->deactivations в composite.c: deactivate возвращает -110
        (usb_gadget_deactivate не успел), счётчик не растёт, и следующая
        подписка падает с WARN_ON(cdev->deactivations == 0) и -EINVAL (-22),
        после чего устройство больше не перечисляется до перезагрузки.
        """
        if self.fd is not None:
            return self.ready
        node = self.node or find_uvc_node()
        if node is None:
            self.last_error = "нет ноды UVC-гаджета"
            return False
        try:
            self.fd = os.open(node, os.O_RDWR | os.O_NONBLOCK)
        except OSError as e:
            self.last_error = "open %s: %s" % (node, e)
            self.fd = None
            return False
        self.node = node
        if not self.subscribed:
            # Подписка на SETUP поднимает pull-up (uvc_function_connect),
            # остальные события - просто чтобы их получать.
            for ev_type in (UVC_EVENT_SETUP, UVC_EVENT_DATA,
                            UVC_EVENT_STREAMON, UVC_EVENT_STREAMOFF):
                sub = bytearray(V4L2_EVENT_SUB_SIZE)
                struct.pack_into("<I", sub, 0, ev_type)
                try:
                    fcntl.ioctl(self.fd, VIDIOC_SUBSCRIBE_EVENT, sub)
                except OSError as e:
                    if ev_type == UVC_EVENT_SETUP:
                        # подписки не было - деактивация не случалась,
                        # fd можно закрыть безопасно
                        self.last_error = "SUBSCRIBE UVC_EVENT_SETUP: %s" % e
                        try:
                            os.close(self.fd)
                        except OSError:
                            pass
                        self.fd = None
                        return False
                    self._note("SUBSCRIBE 0x%08x: %s" % (ev_type, e))
                    continue
                self.subs_types.append(ev_type)
            self.subscribed = True
            self.sub_open = True
            log("UVC: подписка на UVC_EVENT_SETUP/DATA/STREAMON/STREAMOFF, "
                "%s активирован" % node)
            self._start_drain()
        return self.setup_buffers()

    def setup_buffers(self):
        """Выделить буферы очереди UVC (S_FMT + REQBUFS + mmap).

        Вызывается повторно при сбое, но НЕ трогает подписку и НЕ закрывает
        fd - иначе разорвётся баланс deactivations в composite.c.
        """
        if self.ready:
            return True
        with self.lock:
            return self._setup_buffers_locked()

    def _setup_buffers_locked(self):
        if self.ready:
            return True
        fmt = bytearray(208)
        struct.pack_into("<II", fmt, 0, V4L2_BUF_TYPE_VIDEO_OUTPUT, 0)
        struct.pack_into("<I", fmt, 8, self.width)
        struct.pack_into("<I", fmt, 12, self.height)
        struct.pack_into("<I", fmt, 16, V4L2_PIX_FMT_MJPEG)
        try:
            fcntl.ioctl(self.fd, VIDIOC_S_FMT, fmt)
        except OSError as e:
            self.last_error = "S_FMT: %s" % e
            return False
        # Перед выделением освобождаем очередь ядра (REQBUFS с count=0).
        # После STREAMOFF хост ядро держит очередь UVC-ноды, и следующий
        # REQBUFS падает с EBUSY - камера на Mac остаётся чёрной.
        self.release_queue()
        if not self._reqbufs():
            return False
        # буферы в памяти пользователя (mmap буфера ядра)
        self.bufs = []
        for i in range(self.nbuf):
            q = bytearray(88)
            struct.pack_into("<I", q, V4L2_BUF_OFF_INDEX, i)
            struct.pack_into("<I", q, V4L2_BUF_OFF_TYPE, V4L2_BUF_TYPE_VIDEO_OUTPUT)
            try:
                fcntl.ioctl(self.fd, VIDIOC_QUERYBUF, q)
            except OSError as e:
                self.last_error = "QUERYBUF: %s" % e
                self._free_buffers()
                return False
            off = struct.unpack_from("<I", q, V4L2_BUF_OFF_OFFSET)[0]
            ln = struct.unpack_from("<I", q, V4L2_BUF_OFF_LENGTH)[0]
            try:
                mm = mmap.mmap(self.fd, ln, mmap.MAP_SHARED, mmap.PROT_WRITE,
                               offset=off)
            except OSError as e:
                self.last_error = "mmap: %s" % e
                self._free_buffers()
                return False
            self.bufs.append({"mm": mm, "len": ln, "queued": False})
        self.ready = True
        log("UVC: %s, очередь %d x %d Б, MJPEG %dx%d"
            % (self.node, self.nbuf, self.size, self.width, self.height))
        return True

    def _safe_streamoff(self, timeout=2.0):
        """VIDIOC_STREAMOFF, но без риска зависнуть.

        В uvcg этот ioctl может блокироваться навсегда, если хост уже
        закрыл камеру (ядро ждёт изохронный поток).  Поэтому делаем его в
        отдельном потоке и ждём не больше timeout.
        """
        if self.fd is None:
            return False
        def _io():
            try:
                fcntl.ioctl(self.fd, VIDIOC_STREAMOFF,
                            struct.pack("<i", V4L2_BUF_TYPE_VIDEO_OUTPUT))
            except OSError:
                pass
        th = threading.Thread(target=_io, daemon=True)
        th.start()
        th.join(timeout)
        return not th.is_alive()

    def _safe_ioctl(self, cmd, payload, name, timeout=2.0):
        """ioctl в отдельном потоке с таймаутом.

        uvcg может блокировать STREAMON/STREAMOFF навсегда, если хост уже
        закрыл камеру.  Под блокировкой self.lock это недопустимо - демон
        перестал бы обрабатывать события.  Поэтому выполняем в потоке и
        ждём не больше timeout.
        """
        result = {}

        def _io():
            try:
                fcntl.ioctl(self.fd, cmd, payload)
                result["ok"] = True
            except OSError as e:
                result["err"] = e
        th = threading.Thread(target=_io, daemon=True)
        th.start()
        th.join(timeout)
        if th.is_alive():
            self.last_error = "%s: таймаут %.0f с" % (name, timeout)
            self._note("%s: таймаут %.0f с" % (name, timeout))
            return False
        if "err" in result:
            self.last_error = "%s: %s" % (name, result["err"])
            self._note("%s: %s" % (name, result["err"]))
            return False
        return True

    def _reqbufs(self):
        """Выделить буферы очереди ядра (REQBUFS) с восстановлением.

        EBUSY = ядро считает очередь занятой (буферы уже выделены или
        поток не остановлен).  Тогда сбрасываем состояние: STREAMOFF +
        REQBUFS(0) и повторяем попытку.
        """
        rb = bytearray(20)
        struct.pack_into("<IIII", rb, 0, self.nbuf, V4L2_BUF_TYPE_VIDEO_OUTPUT,
                         V4L2_MEMORY_MMAP, 0)
        for attempt in range(4):
            try:
                fcntl.ioctl(self.fd, VIDIOC_REQBUFS, rb)
                return True
            except OSError as e:
                self.last_error = "REQBUFS: %s" % e
                if e.errno != errno.EBUSY:
                    return False
                log("UVC: REQBUFS вернул EBUSY (попытка %d) - сбрасываем очередь"
                    % (attempt + 1))
                self._free_buffers()
                self.streaming = False
                self._safe_streamoff()
                self.release_queue()
                time.sleep(0.4)
        return False

    def _free_buffers(self):
        for b in self.bufs:
            try:
                b["mm"].close()
            except Exception:
                pass
        self.bufs = []

    def release_queue(self):
        """Отпустить очередь буферов в ядре (REQBUFS с count=0).

        fd при этом не закрываем: закрытие ломает счётчик cdev->deactivations
        в composite.c (устройство перестаёт перечисляться до перезагрузки).
        """
        if self.fd is None:
            return
        rb = bytearray(20)
        struct.pack_into("<IIII", rb, 0, 0, V4L2_BUF_TYPE_VIDEO_OUTPUT,
                         V4L2_MEMORY_MMAP, 0)
        try:
            fcntl.ioctl(self.fd, VIDIOC_REQBUFS, rb)
        except OSError:
            pass


    def _start_drain(self):
        """Разбор событий UVC: без этого очередь событий переполняется и
        хост перестаёт получать ответы на свои control-запросы."""
        if self.drain_thread is not None:
            return
        self.drain_running = True

        def loop():
            ev = bytearray(V4L2_EVENT_SIZE)
            while self.drain_running:
                fd = self.fd
                if fd is None:
                    break
                try:
                    # события v4l2 приходят как POLLPRI (exceptional condition)
                    r, _, x = select.select([fd], [], [fd], 0.5)
                    if not r and not x:
                        continue
                    fcntl.ioctl(fd, VIDIOC_DQEVENT, ev)
                    self.events += 1
                except OSError as e:
                    if e.errno in (errno.EAGAIN, errno.EINTR):
                        continue
                    break
                except (ValueError, OSError):
                    break
                try:
                    self.handle_event(ev)
                except Exception as e:          # noqa: BLE001
                    self._note("событие не обработано: %s" % e)

        self.drain_thread = threading.Thread(target=loop, daemon=True)
        self.drain_thread.start()

    # ---------------- обработка событий UVC ----------------

    def handle_event(self, ev):
        """Разобрать одно событие v4l2 (payload - по смещению 4)."""
        ev_type = struct.unpack_from("<I", ev, 0)[0]
        if ev_type == UVC_EVENT_SETUP:
            self.on_setup(ev)
        elif ev_type == UVC_EVENT_DATA:
            self.on_data(ev)
        elif ev_type == UVC_EVENT_STREAMON:
            # хост выбрал alt 1 на streaming-интерфейсе: только теперь
            # ep->desc прошит (config_ep_by_speed) и STREAMON безопасен.
            if not self.want_stream:
                self.want_since = time.monotonic()
                self.want_stream = True
            self._note("хост включил поток (UVC_EVENT_STREAMON)")
            self.try_start_stream()
        elif ev_type == UVC_EVENT_STREAMOFF:
            log("UVC: хост закрыл камеру (UVC_EVENT_STREAMOFF)")
            self.stop_stream()
        elif ev_type == UVC_EVENT_CONNECT:
            self.host_connected = True
            log("UVC: хост подключил камеру (UVC_EVENT_CONNECT)")
        elif ev_type == UVC_EVENT_DISCONNECT:
            self.host_connected = False
            # кабель вынут / хост сбросил устройство: поток закрыт, камера
            # на планшете должна встать
            log("UVC: хост отключил камеру (UVC_EVENT_DISCONNECT)")
            self.stop_stream()

    def probe_payload(self, wlen=26):
        """Ответ на PROBE/COMMIT (Video Streaming Control).

        Раскладка зависит от длины, которую просит хост:
          26 байт - UVC 1.0: dwMaxVideoFrameSize (32 бит, байты);
          30+ байт - UVC 1.1+: bmMaxVideoFrameSize[2] (ширина, высота),
                     dwMaxPayloadTransferSize, dwClockFrequency.
        Хост читает поля строго по своей длине, поэтому при 34 байтах
        на позиции 18 должен лежать 1280, а не 400000.

        Если хост уже прислал свои значения (SET_CUR по PROBE) - отражаем
        их, иначе меняем только то, что обязано совпадать с устройством.
        """
        if wlen >= 30:
            # UVC 1.1 (34 байта): bmMaxVideoFrameSize[2] = ширина/высота
            idx = self.requested_frame if self.requested_frame in self.frame_map \
                else self.frame_index
            fw, fh = self.frame_size(idx)
            body = bytearray(struct.pack("<HBBIHHHHHHHIIBBBB",
                                         1,            # bmHint
                                         1,            # bFormatIndex (MJPEG)
                                         idx,          # bFrameIndex (профиль хоста)
                                         self.frame_interval,  # dwFrameInterval
                                         0,            # wKeyFrameRate
                                         0,            # wPFrameRate
                                         0,            # wCompQuality
                                         0,            # wCompWindowSize
                                         0,            # wDelay
                                         fw,           # bmMaxVideoFrameSize[0]
                                         fh,           # bmMaxVideoFrameSize[1]
                                         1024,         # dwMaxPayloadTransferSize
                                         30000000,     # dwClockFrequency (30 МГц)
                                         0,            # bmFramingInfo
                                         1, 1, 1))     # prefered/min/max version
        else:
            # UVC 1.0 (26 байт): dwMaxVideoFrameSize = максимум кадра в байтах
            idx = self.requested_frame if self.requested_frame in self.frame_map \
                else self.frame_index
            body = bytearray(struct.pack("<HBBIHHHHHII",
                                         0,            # bmHint
                                         1,            # bFormatIndex
                                         idx,          # bFrameIndex
                                         self.frame_interval,
                                         0, 0, 0, 0, 0,
                                         800000,       # dwMaxVideoFrameSize
                                         1024))        # dwMaxPayloadTransferSize
        if self.host_probe and len(self.host_probe) >= 8:
            # хост прислал свой шаблон PROBE: берём из него bmHint и
            # интервал кадра, остальное - наши реальные значения
            host = self.host_probe
            struct.pack_into("<H", body, 0, struct.unpack_from("<H", host, 0)[0])
            struct.pack_into("<I", body, 4, self.frame_interval)
        n = min(wlen, len(body))
        return bytes(body[:n]) + b"\x00" * max(0, min(wlen, 60) - n)

    def ctrl_value(self, bRequest, wlen):
        """Значение для обычных VC-запросов (управление камерой)."""
        if bRequest == 0x83 and wlen == 1:      # GET_MAX
            return b"\x08"
        if bRequest == 0x83 and wlen == 2:
            return b"\xff\xff"
        if bRequest == 0x83 and wlen >= 4:
            return b"\xff\xff\xff\xff"
        return b"\x01" * min(wlen, 4) + b"\x00" * max(0, wlen - 4)

    def send_response(self, payload, length):
        """Ответить хосту на class-запрос (UVCIOC_SEND_RESPONSE).

        length < 0 -> ядро ставит STALL на ep0 (запрос не поддерживается),
        иначе ядро отдаёт хосту length байт из payload.  Для OUT-запроса
        (SET_CUR) length = wLength: ядро принимает от хоста столько байт
        и потом присылает UVC_EVENT_DATA.
        """
        if self.fd is None:
            return False
        data = bytearray(64)
        struct.pack_into("<i", data, 0, length)
        if payload:
            n = min(len(payload), 60)
            data[4:4 + n] = payload[:n]
        try:
            fcntl.ioctl(self.fd, UVCIOC_SEND_RESPONSE, data)
        except OSError as e:
            self._note("SEND_RESPONSE: %s" % e)
            return False
        return True

    def _find_req_off(self, ev):
        """Найти смещение ctrlrequest внутри события.

        Раскладка struct v4l2_event в ядрах разная (union u сразу за type
        или после timestamp), поэтому class-запрос (bRequestType с
        USB_TYPE_CLASS) ищем сами.  Найденное смещение запоминаем.
        """
        if self.req_off is not None:
            return self.req_off
        for off in (4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48, 52, 56):
            if off + 8 > len(ev):
                break
            if (ev[off] & 0x60) == 0x20:      # USB_TYPE_CLASS
                self.req_off = off
                log("UVC: payload setup-запроса найден по смещению %d" % off)
                return off
        return None

    def on_setup(self, ev):
        """Control-запрос хоста (PROBE/COMMIT и управление камерой)."""
        off = self._find_req_off(ev)
        self.setup_count += 1
        if off is None:
            if self.setup_count <= 3:
                log("UVC: setup без class-запроса: %s" % ev[:48].hex())
            # неизвестно, что спросили - отвечаем STALL, чтобы не вешать шину
            self.send_response(b"", -22)
            return
        bRequestType, bRequest, wValue, wIndex, wLength = struct.unpack_from(
            "<BBHHH", ev, off)
        if self.setup_count <= 60:
            log("UVC: setup type=%02x req=%02x val=%04x idx=%04x len=%d (off=%d)"
                % (bRequestType, bRequest, wValue, wIndex, wLength, off))
        is_in = bool(bRequestType & 0x80)
        iface = wIndex & 0xFF
        if bRequest >= 0x80 and iface and iface != self.stream_iface:
            # запрос к control-интерфейсу: streaming идёт следом за ним
            self.stream_iface = iface + 1
        # Запросы Video Streaming: PROBE (bRequest 1) и COMMIT (2).
        # Некоторые хосты шлют их как GET_CUR/SET_CUR (0x81/0x87) с
        # wIndex = номер streaming-интерфейса.
        vs_req = bRequest in (VS_PROBE_CONTROL, VS_COMMIT_CONTROL)
        if not vs_req and iface == self.stream_iface and \
                bRequest in (0x81, 0x82, 0x83, 0x84, 0x86, 0x87):
            vs_req = True
        if vs_req:
            if is_in:
                cid = (wValue >> 8) & 0xFF
                if cid == VS_COMMIT_CONTROL and self.host_commit:
                    body = self.host_commit[:wLength]
                    body = body + b"\x00" * max(0, min(wLength, 60) - len(body))
                else:
                    body = self.probe_payload(wLength)
                if self.setup_count <= 40:
                    log("UVC: ответ хосту (ctrl=%d, %d Б): %s"
                        % (cid, wLength, body.hex()))
                self.send_response(body, wLength)
            else:
                # OUT-фаза: принять от хоста wLength байт (придёт DATA)
                self.last_out = (bRequest, wValue)
                self.send_response(b"", min(wLength, 60))
            return
        if not is_in:
            # SET_CUR и прочие OUT-запросы управления камерой: принимаем
            # значение (иначе хост считает камеру неисправной)
            self.last_out = (bRequest, wValue)
            self.send_response(b"", min(wLength, 60))
            return
        # GET_*: отдаём осмысленное значение, чтобы хост не отвалился
        self.send_response(self.ctrl_value(bRequest, wLength), wLength)

    def on_data(self, ev):
        """Данные OUT-фазы (например, PROBE/COMMIT от хоста) - принимаем."""
        off = self.req_off if self.req_off is not None else V4L2_EV_PAYLOAD_OFF
        length = struct.unpack_from("<i", ev, off)[0]
        self.data_count += 1
        payload = bytes(ev[off + 4:off + 4 + min(max(length, 0), 60)])
        if length >= 12:
            # uvc_request_data: s32 length, затем payload: bmHint(2),
            # bFormatIndex(1), bFrameIndex(1), dwFrameInterval(4)
            interval = struct.unpack_from("<I", ev, off + 4 + 4 + 4)[0]
            if interval:
                self.frame_interval = interval
        if self.last_out:
            cid = (self.last_out[1] >> 8) & 0xFF
            # bFormatIndex(2), bFrameIndex(3) - какой кадр выбрал хост
            fmt_idx = payload[2] if len(payload) > 2 else 0
            frame_idx = payload[3] if len(payload) > 3 else 0
            if cid == VS_PROBE_CONTROL:
                # хост прислал значения PROBE - будем отражать их в ответе
                self.host_probe = payload
                if frame_idx in self.frame_map:
                    self.requested_frame = frame_idx
            elif cid == VS_COMMIT_CONTROL:
                self.host_commit = payload
                if frame_idx in self.frame_map:
                    self.requested_frame = frame_idx
                    # COMMIT - окончательный выбор хоста: перестраиваемся
                    self.select_frame(frame_idx)
        if self.data_count <= 8:
            log("UVC: data %d Б (%s), интервал=%d (off=%d)"
                % (length, payload.hex(), self.frame_interval, off))

    def try_start_stream(self):
        """Запустить поток UVC.

        ВАЖНО: вызывается ТОЛЬКО после UVC_EVENT_STREAMON.  Раньше хост не
        выбрал alt 1, поэтому video->ep->desc == NULL, и uvcg_video_enable()
        падает в oops (NULL-разыменование на ep->desc->bEndpointAddress).
        Порядок: REQBUFS (уже сделано) -> QBUF -> VIDIOC_STREAMON.
        """
        with self.lock:
            return self._try_start_stream_locked()

    def _try_start_stream_locked(self):
        if self.streaming or not self.want_stream:
            return False
        # Перед стартом потока заново задаём окно кадра сенсора: при
        # переподключении USB-гаджета rkcif сбрасывает S_CROP на полный
        # кадр 1600x1200, а ветка UVC ждёт 1280x960 - сторож видит "нет
        # кадров" и крутит конвейер по кругу.
        if self.geometry_hook is not None:
            try:
                self.geometry_hook()
            except Exception as e:
                log("UVC: восстановление геометрии не удалось: %s" % e)
        jpeg = self.last_jpeg
        if not jpeg:
            return False
        if not self.ready and not self.setup_buffers():
            return False
        idx = -1
        for i, b in enumerate(self.bufs):
            if not b["queued"]:
                idx = i
                break
        if idx < 0:
            return False
        n = min(len(jpeg), self.bufs[idx]["len"])
        self.bufs[idx]["mm"][0:n] = jpeg[0:n]
        try:
            self._qbuf(idx, n)
        except OSError as e:
            self.last_error = "QBUF: %s" % e
            return False
        self.bufs[idx]["queued"] = True
        if not self._safe_ioctl(VIDIOC_STREAMON,
                                struct.pack("<i", V4L2_BUF_TYPE_VIDEO_OUTPUT),
                                "STREAMON"):
            return False
        self.streaming = True
        self.stream_started_at = time.monotonic()   # для сторожа зависаний
        self.want_stream = False
        log("UVC: поток запущен (хост выбрал alt 1), первый кадр %d Б" % n)
        return True

    def stop_stream(self):
        """Хост выключил поток (UVC_EVENT_STREAMOFF / DISCONNECT)."""
        with self.lock:
            self._stop_stream_locked()

    def _stop_stream_locked(self):
        self.want_stream = False
        self.want_since = 0.0
        if not self.streaming:
            # Поток в ядре мог остаться включённым (гонка со
            # try_start_stream) - тогда очередь надо честно отпустить,
            # иначе следующий REQBUFS упадёт с EBUSY.
            self._free_buffers()
            self.ready = False
            self._safe_streamoff()
            self.release_queue()
            return
        if self.fd is not None:
            self._safe_streamoff()
        self.streaming = False
        for b in self.bufs:
            b["queued"] = False
        # uvcg_video_disable() освобождает буферы очереди - наши mmap
        # больше невалидны, при следующем запуске выделим их заново
        self._free_buffers()
        # и отпускаем очередь в ядре, иначе следующий REQBUFS даст EBUSY
        self.release_queue()
        self.ready = False
        self._note("поток остановлен хостом")

    def close(self):
        """Закрыть ноду. Вызывается ТОЛЬКО при выходе из процесса.

        Порядок: снять поток, отписаться от UVC_EVENT_SETUP (это
        uvc_v4l2_disable -> uvc_function_disconnect -> usb_function_deactivate),
        и только потом закрывать fd.
        """
        self.drain_running = False
        if self.fd is not None:
            # ВНИМАНИЕ: ioctl STREAMOFF/UNSUBSCRIBE в uvcg может ВИСЕТЬ
            # бесконечно (ядро ждёт, пока хост заберёт изохронный поток,
            # а хост камеру уже закрыл).  Поэтому все эти ioctl выполняем в
            # отдельном потоке и ждём не больше CLOSE_TIMEOUT с - иначе
            # демон на systemctl stop никогда не останавливался, и камера
            # не поднималась после перезагрузки/перепривязки.
            def _cleanup_ioctls():
                try:
                    fcntl.ioctl(self.fd, VIDIOC_STREAMOFF,
                                struct.pack("<i", V4L2_BUF_TYPE_VIDEO_OUTPUT))
                except OSError:
                    pass
                if self.subscribed:
                    # отписка: без неё ядро не снимет деактивацию функции.
                    # SETUP отписываем последним - он инициирует deactivate.
                    for ev_type in [t for t in self.subs_types
                                    if t != UVC_EVENT_SETUP] + [UVC_EVENT_SETUP]:
                        try:
                            sub = bytearray(V4L2_EVENT_SUB_SIZE)
                            struct.pack_into("<I", sub, 0, ev_type)
                            fcntl.ioctl(self.fd, VIDIOC_UNSUBSCRIBE_EVENT, sub)
                        except OSError:
                            pass

            th = threading.Thread(target=_cleanup_ioctls, daemon=True)
            th.start()
            th.join(CLOSE_TIMEOUT)
            if th.is_alive():
                log("UVC: ioctl остановки не ответил за %.0f с - закрываю как есть"
                    % CLOSE_TIMEOUT)
            self._free_buffers()
            self.subs_types = []
            self.subscribed = False
            self.sub_open = False
            try:
                os.close(self.fd)
            except OSError:
                pass
        self.fd = None
        self.bufs = []
        self.streaming = False
        self.ready = False
        self.stream_started_at = 0.0
        self.want_since = 0.0      # mono: с какого момента хост хочет поток

    def available(self):
        """Стоит ли держать камеру включённой ради UVC.

        Только пока хост держит камеру открытой: событие UVC_EVENT_STREAMON
        поднимает флаг (хост выбрал alt 1), UVC_EVENT_STREAMOFF опускает.
        Когда хост закрыл камеру на Mac - сенсор останавливается, нагрузка
        на CPU падает до нуля.
        """
        return bool(self.want_stream or self.streaming)

    def _qbuf(self, index, bytesused):
        b = bytearray(88)
        struct.pack_into("<I", b, V4L2_BUF_OFF_INDEX, index)
        struct.pack_into("<I", b, V4L2_BUF_OFF_TYPE, V4L2_BUF_TYPE_VIDEO_OUTPUT)
        struct.pack_into("<I", b, V4L2_BUF_OFF_BYTESUSED, bytesused)
        struct.pack_into("<I", b, V4L2_BUF_OFF_MEMORY, V4L2_MEMORY_MMAP)
        struct.pack_into("<I", b, V4L2_BUF_OFF_LENGTH, self.bufs[index]["len"])
        fcntl.ioctl(self.fd, VIDIOC_QBUF, b)

    def _reclaim(self):
        """Забрать буфер, который ядро уже отправило хосту."""
        try:
            dq = bytearray(88)
            # ВАЖНО: vb2_dqbuf проверяет b->type == q->type, иначе EINVAL.
            # Без type=VIDEO_OUTPUT буферы никогда не возвращались.
            struct.pack_into("<I", dq, V4L2_BUF_OFF_INDEX, 0)
            struct.pack_into("<I", dq, V4L2_BUF_OFF_TYPE,
                             V4L2_BUF_TYPE_VIDEO_OUTPUT)
            fcntl.ioctl(self.fd, VIDIOC_DQBUF, dq)
        except OSError as e:
            if e.errno != errno.EAGAIN:
                self._note("DQBUF: %s" % e)
            self.dq_err = e.errno
            return -1
        self.dq_ok += 1
        idx = struct.unpack_from("<I", dq, 0)[0]
        if 0 <= idx < len(self.bufs):
            self.bufs[idx]["queued"] = False
            return idx
        return -1

    def start_stream(self):
        """STREAMON - только по событию UVC_EVENT_STREAMON (см. try_start_stream)."""
        return self.try_start_stream()

    def feed(self, jpeg):
        """Положить очередной JPEG-кадр в очередь USB."""
        with self.lock:
            return self._feed_locked(jpeg)

    def _feed_locked(self, jpeg):
        if self.fd is None:
            if not self.open():
                return False
        elif not self.ready:
            # подписка есть, но буферы не выделены - донастраиваем
            if not self.setup_buffers():
                self._note("буферы не готовы (%s)" % self.last_error)
                return False
        # кадр должен совпадать с текущим профилем (размер буферов ядра
        # выделен под профиль, лишний кадр обрежется и будет битым)
        jw, jh = jpeg_size(jpeg)
        if jw and (jw, jh) != (self.width, self.height):
            self.dropped += 1
            return False
        self.last_jpeg = jpeg
        now = time.time()
        if now - self.last_stat > 3.0:
            self.last_stat = now
            q = sum(1 for b in self.bufs if b["queued"])
            log("UVC: отправлено=%d dqbuf=%d(err=%d) пропущено=%d ошибок=%d "
                "streaming=%s в очереди=%d/%d"
                % (self.frames, self.dq_ok, self.dq_err, self.dropped,
                   self.errors, self.streaming, q, len(self.bufs)))
        if not self.streaming:
            # STREAMON - только после UVC_EVENT_STREAMON от хоста, иначе
            # в ядре video->ep->desc == NULL и uvcg_video_enable() -> oops
            self.try_start_stream()
            if not self.streaming:
                return False
        # вернуть один уже отправленный буфер, если есть
        self._reclaim()
        idx = -1
        for i, b in enumerate(self.bufs):
            if not b["queued"]:
                idx = i
                break
        if idx < 0:
            self.dropped += 1
            return False
        n = min(len(jpeg), self.bufs[idx]["len"])
        self.bufs[idx]["mm"][0:n] = jpeg[0:n]
        try:
            self._qbuf(idx, n)
        except OSError as e:
            self.last_error = "QBUF: %s" % e
            self.errors += 1
            self._note("QBUF: %s" % e)
            return False
        self.bufs[idx]["queued"] = True
        self.frames += 1
        return True


# ---------------- камера ----------------

class Camera:
    def __init__(self, key, cfg):
        self.key = key
        self.cfg = cfg
        self.loopback = cfg["loopback"]
        self.loop_size = cfg["loop_w"] * cfg["loop_h"] * 2      # YUY2
        self.blank = bytes([16, 128] * (self.loop_size // 2))

        self.subdev_fd = None
        self.exposure = cfg["exp_init"]
        self.exp_max = cfg["exp_max"]      # предел в текущем режиме сенсора
        self.gain = cfg["gain_init"]
        # лишнее усиление яркости: цифровое (сенсор) или программное
        self.extra = cfg.get("extra_init", 1.0)
        self.rgain, self.ggain, self.bgain = cfg["wb_init"]
        self.wb_dir = 0.0            # направление последней коррекции AWB

        self.pipeline = None
        self.lpbk = None
        self.net = None
        self.stats = None
        self.wb = None
        self.loop_valve = None
        self.net_valve = None
        self.uvc_sink = None
        self.uvc_writer = None
        self.uvc_frames = 0
        self.uvc_lat_sum = 0.0
        self.uvc_lat_n = 0
        if cfg.get("uvc"):
            self.uvc_writer = UVC_WRITER
        self.built_uvc = False         # конвейер собран с веткой UVC
        self.running = False
        self.frames = 0
        self.net_frames = 0
        self.lat_sum = 0.0
        self.lat_n = 0
        self.stream_t0 = 0.0
        # BOOTTIME - MONOTONIC (разница = суммарное время suspend)
        try:
            up = float(open("/proc/uptime").read().split()[0])
            self.boot_offset = up - time.monotonic()
        except Exception:
            self.boot_offset = 0.0
        self.last_awb = 0.0
        self.awb_iter = 0
        self.last_log = 0.0
        self.last_stat_log = 0.0       # сводка AE/AWB (своя метка: last_log
                                       # каждые 5 с сбрасывает poll())
        self.error_at = 0.0
        self.ioctl_broken = set()
        self.last_uvc_frame = 0.0      # mono, последний кадр в ветку UVC
        self.stream_start_mono = 0.0   # mono, момент старта конвейера
        self.src_frames = 0            # кадров от сенсора (проба на паде)

        self.loop_fd = None
        self.inotify = None
        self.loop_clients = []
        self.net_client = False
        self.last_scan = 0.0
        self.miss = 0
        self.want_since = None
        # геометрия кадра под выбранный UVC-профиль (bFrameIndex)
        self.src_w = cfg.get("src_w")
        self.src_h = cfg.get("src_h")
        self.full_w = self.src_w       # кадр сенсора в текущем режиме
        self.full_h = self.src_h
        self.crop_rect = None
        self.crop_active = False
        self.crop_disabled = False
        self.built_frame = 0

        self.client = None            # сокет подключённого клиента MJPEG
        self.client_lock = threading.Lock()

    # ---------- виртуальная камера ----------
    def prepare_loopback(self):
        """Формат + keep_format + постоянный writer-fd.

        Модуль загружен с exclusive_caps=1: устройство объявляет CAPTURE
        только пока writer держит поток output.  Поэтому пишем один пустой
        кадр при старте (write() делает STREAMON output и забирает токен) и
        держим fd открытым: GStreamer/Cheese видит камеру и может захватывать,
        а кадры мы пишем только когда есть читатель."""
        fmt = ("--set-fmt-video-out=width=%d,height=%d,pixelformat=YUYV"
               % (self.cfg["loop_w"], self.cfg["loop_h"]))
        # Формат задаём со стороны OUTPUT: пока writer не стримит, драйвер
        # разрешает операции только для output (check_buffer_capability).
        # keep_format сначала снимаем - он запрещает смену формата.
        for arg in ("--set-ctrl=keep_format=0", fmt, "--set-ctrl=keep_format=1"):
            try:
                subprocess.run(["v4l2-ctl", "-d", self.loopback, arg],
                               check=False, timeout=5,
                               stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
            except Exception as e:
                log("%s: v4l2-ctl %s: %s" % (self.key, arg, e))
        # writer-fd может не открыться сразу: ноды v4l2loopback появляются
        # через udev с задержкой после modprobe.
        for attempt in range(5):
            if self.open_writer():
                break
            if attempt < 4:
                time.sleep(2)
        if self.loop_fd is not None:
            try:
                os.write(self.loop_fd, self.blank)
            except (BlockingIOError, OSError) as e:
                log("%s: стартовый кадр в %s: %s" % (self.key, self.loopback, e))
        log("%s: %s готов (%dx%d YUYV, keep_format=1, writer держит поток)"
            % (self.key, self.loopback, self.cfg["loop_w"], self.cfg["loop_h"]))

    def open_writer(self):
        """Writer-fd: держим постоянно, чтобы устройство оставалось capture."""
        if self.loop_fd is not None:
            return True
        try:
            self.loop_fd = os.open(self.loopback, os.O_RDWR | os.O_NONBLOCK)
            log("%s: writer-fd %s открыт" % (self.key, self.loopback))
            return True
        except OSError as e:
            self.loop_fd = None
            log("%s: не удалось открыть %s: %s" % (self.key, self.loopback, e))
            return False

    def close_writer(self):
        if self.loop_fd is not None:
            try:
                os.close(self.loop_fd)
            except OSError:
                pass
            self.loop_fd = None

    # ---------- сенсор ----------
    def set_memory_mode(self):
        if not self.cfg["need_memory_mode"]:
            return
        fd = os.open(self.cfg["src"], os.O_RDWR)
        try:
            fcntl.ioctl(fd, RKCIF_SET_CSI_MEMORY_MODE,
                        struct.pack("i", CSI_LVDS_MEM_WORD_LOW_ALIGN))
        finally:
            os.close(fd)

    def uvc_on(self):
        """Эта камера сейчас должна отдавать USB-UVC (выбрана и хост смотрит)."""
        return (self.uvc_writer is not None and UVC_SOURCE == self.key
                and self.uvc_writer.available())

    def resolve_nodes(self):
        """Пути узлов заново: на загрузке сырые узлы переезжают в
        /dev/.v4l-hidden уже после импорта модуля."""
        c = self.cfg
        if c.get("find_src"):
            name, dev = c["find_src"]
            c["src"] = find_v4l(name, c["src"], devpath_part=dev)
        if c.get("find_subdev"):
            path = find_v4l(c["find_subdev"], c["subdev"])
            if path != c["subdev"]:
                self.close_subdev()
                c["subdev"] = path

    def apply_sensor_mode(self, w, h):
        """Режим сенсора через media-ctl (только у камер с sensor_entity)."""
        c = self.cfg
        if not c.get("sensor_entity"):
            return
        media = find_media(c.get("media_model", ""), "/dev/media0")
        spec = "%s [fmt:%s/%dx%d field:none]" % (c["sensor_entity"],
                                                  c["sensor_fmt"], w, h)
        try:
            r = subprocess.run(["media-ctl", "-d", media, "-V", spec],
                               check=False, timeout=8,
                               stdout=subprocess.DEVNULL,
                               stderr=subprocess.PIPE)
            if r.returncode != 0:
                log("%s: media-ctl %s: %s" % (self.key, spec,
                                              r.stderr.decode(errors="replace").strip()))
            else:
                log("%s: режим сенсора %dx%d" % (self.key, w, h))
        except Exception as e:
            log("%s: media-ctl: %s" % (self.key, e))
        vb = c.get("sensor_vblank", {}).get((w, h))
        if vb is not None:
            self.set_ctrl(CID_VBLANK, vb, "vertical_blanking")
        em = c.get("sensor_exp_max", {}).get((w, h))
        if em is not None:
            self.exp_max = em
            self.exposure = min(self.exposure, em)

    def uvc_size(self):
        """Размер кадра для текущего UVC-профиля (по выбору хоста)."""
        w = self.uvc_writer
        if w is not None:
            return w.frame_size()
        return (self.cfg.get("uvc_w", 0), self.cfg.get("uvc_h", 0))

    def apply_crop(self, rect):
        """Задать окно кадра на rkcif (VIDIOC_S_CROP). True - принято."""
        left, top, w, h = rect
        try:
            fd = os.open(self.cfg["src"], os.O_RDWR)
        except OSError as e:
            log("%s: не удалось открыть %s для crop: %s"
                % (self.key, self.cfg["src"], e))
            return False
        try:
            fcntl.ioctl(fd, VIDIOC_S_CROP,
                        struct.pack("Iiiii", V4L2_BUF_TYPE_VIDEO_CAPTURE,
                                    left, top, w, h))
            log("%s: crop %dx%d @ (%d,%d) - 30 fps без программного масштаба"
                % (self.key, w, h, left, top))
            return True
        except OSError as e:
            log("%s: S_CROP не удался: %s" % (self.key, e))
            return False
        finally:
            os.close(fd)

    def prepare_geometry(self):
        """Геометрия источника.

        Без UVC - полный кадр режима сенсора (front 1600x1200, rear 1920x1080).
        С UVC - кадр 1280x960: кроп rkcif по центру (S_CROP) из 1600x1200
        (front) или из режима сенсора 1296x972 (rear).  Смещения чётные,
        чтобы не сдвигать фазу мозаики Байера.  Если S_CROP не принят,
        остаётся полный кадр и ветка UVC кропит сама (videocrop).
        """
        c = self.cfg
        mode = None
        if self.built_uvc and c.get("uvc_sensor"):
            mode = c["uvc_sensor"]
        full_w, full_h = mode or (c.get("src_w"), c.get("src_h"))
        self.full_w, self.full_h = full_w, full_h
        self.src_w, self.src_h = full_w, full_h
        self.crop_rect = None
        self.crop_active = False
        if not self.built_uvc or self.crop_disabled:
            return
        uw, uh = self.uvc_size()
        if not uw or not uh or (uw, uh) == (full_w, full_h):
            return
        if not c.get("uvc_crop"):
            return
        left = max(0, (full_w - uw) // 2) & ~1
        top = max(0, (full_h - uh) // 2) & ~1
        rect = (left, top, uw, uh)
        if self.apply_crop(rect):
            self.crop_rect = rect
            self.crop_active = True
            self.src_w, self.src_h = uw, uh

    def ensure_uvc_geometry(self):
        """Восстановить окно кадра сенсора под профиль UVC (1280x960).

        Вызывается UvcWriter перед каждым стартом потока.  Зачем: при
        переподключении USB-гаджета драйвер rkcif сбрасывает S_CROP на
        полный кадр 1600x1200, а ветка UVC ждёт 1280x960.  Без повторного
        S_CROP сторож видит "нет кадров при открытой камере на хосте" и
        перезапускает конвейер по кругу (вечный рестарт, чёрный кадр).

        Сбрасываем crop_disabled: прошлый откат на videocrop был следствием
        сбоя, а не свойства железа.
        """
        try:
            self.crop_disabled = False
            self.prepare_geometry()
            self.set_crop()
            if CS is not None:
                CS.reset_center(self)
        except Exception as e:
            log("%s: не удалось восстановить геометрию UVC: %s"
                % (self.key, e))

    def set_crop(self):
        """Окно кадра на rkcif: полный кадр или центральный кроп UVC-профиля 2."""
        if not self.cfg.get("uvc"):
            return
        rect = self.crop_rect or (0, 0, self.full_w, self.full_h)
        self.apply_crop(rect)

    def open_subdev(self):
        if self.subdev_fd is None:
            try:
                self.subdev_fd = os.open(self.cfg["subdev"], os.O_RDWR)
            except OSError as e:
                log("%s: не удалось открыть %s: %s"
                    % (self.key, self.cfg["subdev"], e))
                self.subdev_fd = None

    def close_subdev(self):
        if self.subdev_fd is not None:
            try:
                os.close(self.subdev_fd)
            except OSError:
                pass
            self.subdev_fd = None

    def set_ctrl(self, cid, value, name):
        self.open_subdev()
        if self.subdev_fd is not None and cid not in self.ioctl_broken:
            try:
                fcntl.ioctl(self.subdev_fd, VIDIOC_S_CTRL,
                            struct.pack("Ii", cid, int(value)))
                return True
            except OSError as e:
                log("%s: ioctl S_CTRL 0x%x=%d не удался: %s"
                    % (self.key, cid, value, e))
                self.close_subdev()
                self.ioctl_broken.add(cid)
        try:
            subprocess.run(["v4l2-ctl", "-d", self.cfg["subdev"],
                            "--set-ctrl=%s=%d" % (name, int(value))],
                           check=False, timeout=5,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return True
        except Exception as e:
            log("%s: v4l2-ctl %s=%d: %s" % (self.key, name, value, e))
            return False

    def apply_exposure(self):
        self.set_ctrl(CID_EXPOSURE, self.exposure, "exposure")
        self.set_ctrl(self.cfg["cid_gain"], self.gain, "analogue_gain")
        if self.cfg.get("cid_dgain"):
            # Цифровое усиление сенсора: работает ДО ISP, поэтому поднимает
            # сигнал над шумовым полом и ISP перестаёт срезать слабый синий.
            self.set_ctrl(self.cfg["cid_dgain"],
                          int(round(self.extra * 1024)), "digital_gain")
        self.apply_wb()

    def apply_wb(self):
        """Протолкнуть усиления баланса и общее усиление в плагин.

        Фронтальная камера (rkbayerfix): лишнее усиление extra входит
        общим множителем в усиления каналов - цвет не меняется, яркость
        растёт.  Тыловая (zbcolor): усиление идёт отдельным свойством mgain
        по яркости, потому что её ISP со своим DRC выравнивает уровень
        сенсорного усиления и до уровня картинки оно не доходит.
        """
        if self.wb is None:
            return
        if self.cfg.get("gain_kind") == "plugin_mgain":
            self.wb.set_property("rgain", self.rgain)
            self.wb.set_property("ggain", self.ggain)
            self.wb.set_property("bgain", self.bgain)
            # предел свойства mgain у zbcolor - 8.0: значение выше GObject
            # отбрасывает целиком, и усиление застревало на старом
            self.wb.set_property("mgain", max(0.1, min(8.0, self.extra)))
        else:
            m = self.extra
            # предел rkbayerfix - 64.0
            self.wb.set_property("rgain", min(64.0, self.rgain * m))
            self.wb.set_property("ggain", min(64.0, self.ggain * m))
            self.wb.set_property("bgain", min(64.0, self.bgain * m))

    # ---------- конвейер ----------
    def jfif_range(self):
        """Перед mppjpegenc: YUY2 16..235 -> 0..255 (JPEG полнодиапазонный,
        MPP кодирует YUY2 без пересчёта - иначе на Mac серый чёрный)."""
        if self.cfg["kind"] == "bayer" and \
                Gst.ElementFactory.find("zbyuvrange") is not None:
            return [make("zbyuvrange")]
        return []

    def build(self):
        c = self.cfg
        p = Gst.Pipeline.new("zbcam-%s" % self.key)
        p.set_latency(LOOP_LATENCY_MS * Gst.MSECOND)

        src = make("v4l2src", device=c["src"])
        try:
            _sp = src.get_static_pad("src")
            if _sp is not None:
                def _cnt(pad, info, self=self):
                    self.src_frames += 1
                    return Gst.PadProbeReturn.OK
                _sp.add_probe(Gst.PadProbeType.BUFFER, _cnt)
        except Exception:
            pass
        # Без do-timestamp: PTS приходит из v4l2 (CLOCK_MONOTONIC) - это
        # реальный момент захвата кадра сенсором, по нему считаем задержку.
        src.set_property("do-timestamp", False)
        if c["kind"] == "isp":
            src.set_property("io-mode", 0)
        if c["kind"] == "bayer":
            # размер источника зависит от UVC-профиля: полный кадр или кроп
            cap_in = caps_filter("%s,width=%d,height=%d"
                                 % (c.get("src_caps_base",
                                          "video/x-bayer,format=rggb10le"),
                                    self.src_w, self.src_h))
        else:
            cap_in = caps_filter(c["src_caps"])

        if c["kind"] == "bayer":
            m = self.extra
            wb = make("rkbayerfix", black=c["black"],
                      rgain=min(64.0, self.rgain * m),
                      ggain=min(64.0, self.ggain * m),
                      bgain=min(64.0, self.bgain * m),
                      hot=c.get("hot", 400))
            for prop, default in (("gamma", 1.0), ("contrast", 0.0)):
                if c.get(prop, default) != default:
                    try:
                        wb.set_property(prop, c[prop])
                    except TypeError:
                        log("%s: rkbayerfix без свойства %s" % (self.key, prop))
            wb.set_name("wb")
            # Мозаика -> YUY2 (BT.601, 16..235) + насыщенность за
            # один проход до tee: YUY2 берут и v4l2loopback, и mppjpegenc.
            # bayer2rgb + конвертер давали лишний RGBx-кадр (8 МБ на 1080p)
            # и упирались в память: 24 fps против 29.
            sat = c.get("saturation", 1.0)
            if Gst.ElementFactory.find("zbbayer2yuy2") is not None:
                post = make("zbbayer2yuy2", saturation=sat)
                color = None
            else:
                post = make("bayer2rgb")
                if Gst.ElementFactory.find("zbrgb2yuy2") is not None:
                    color = make("zbrgb2yuy2", saturation=sat)
                else:
                    color = make("videoconvert")
            yuy2 = caps_filter("video/x-raw,format=YUY2")
        else:
            wb = make("zbcolor", rgain=self.rgain, ggain=self.ggain,
                      bgain=self.bgain, mgain=self.extra)
            wb.set_property("stats-interval", 0)   # статистику берём своей веткой
            wb.set_name("wb")
            post = None
            color = yuy2 = None

        tee = make("tee")
        tee.set_name("t")

        # leaky-очередь сразу за сенсором: если общая часть конвейера
        # (цветопреобразование 1600x1200) не успевает, backlog растёт и
        # задержка захват->выдача тоже. Здесь выбрасываются СТАРЫЕ кадры.
        # Очередь и между rkbayerfix и bayer2rgb: каждый в своём потоке
        # (на одном ядре вместе они не успевали за 30 fps).
        # Каждая тяжёлая стадия - в своём потоке (за очередью): bayer2rgb
        # и так занимает ядро почти на весь кадр 33 мс.
        chain = [src, cap_in, queue(), wb] + \
            ([queue(), post] if post else []) + \
            ([queue(), color] if color else []) + \
            ([yuy2] if yuy2 else []) + [tee]
        for el in chain:
            p.add(el)
        link(*chain)

        # Все appsink - async=False: иначе конвейер ждёт preroll от КАЖДОГО
        # приёмника, а клапаны (identity drop-probability=1) закрытых веток
        # могли закрыться до первого кадра - такой приёмник не получал
        # preroll никогда, конвейер оставался в PAUSED, и остальные ветки
        # висели в gst_base_sink_wait_preroll (кадры с сенсора идут, а
        # в loopback/UVC - ни одного; чаще всего при старте под нагрузкой).
        # 1) виртуальная камера (запись в writer-fd)
        # sync=True (09.12.2026): кадры отдаются в loopback по времени
        # захвата + задержка конвейера (LOOP_LATENCY_MS).  Без этого после
        # демозаики они шли пачками (6 мс / 58 мс при среднем 29 к/с), и
        # Cheese дёргался, будто 20 к/с: пауз >50 мс было 85 за 30 с, стало
        # 32 (столько же, сколько у самого сенсора).  UVC/сеть - sync=False.
        lpbk = make("appsink", sync=True, **{"async": False, "max-buffers": 1, "drop": True})
        lpbk.set_name("lpbk")
        # В GStreamer 1.26 emit-signals по умолчанию выключен: без него
        # сигнал new-sample не приходит и кадры не доходят до приёмника.
        lpbk.set_property("emit-signals", True)
        # YUY2 для v4l2loopback. Если размер совпадает с источником -
        # videoscale не нужен (он тут стоил бы ~10 fps на всю ветку).
        # Клапан: пока на виртуальной камере никто не сидит - дропаем кадры
        # (identity с drop-probability: без Python-колбэков в потоке).
        self.loop_valve = make("identity", **{"drop-probability": 0.0})
        loop_chain = [queue(), self.loop_valve]
        # Масштаб с рамками (pixel-aspect-ratio=1/1): если кадр источника
        # другой формы (тыл в режиме UVC 4:3, а loopback 16:9) - без
        # растяжения.
        par = ""
        if (c["loop_w"], c["loop_h"]) != (self.src_w, self.src_h):
            loop_chain += [make("videoconvert"), make("videoscale")]
            par = ",pixel-aspect-ratio=1/1"
        elif c["kind"] != "bayer":
            loop_chain.append(make("videoconvert"))
        # у bayer-камер tee уже отдаёт YUY2 нужного размера - без копий
        loop_chain.append(caps_filter("video/x-raw,format=YUY2,width=%d,height=%d%s"
                                      % (c["loop_w"], c["loop_h"], par)))
        loop_chain.append(lpbk)
        branch(p, tee, loop_chain)

        # 2) MJPEG по сети
        net = make("appsink", sync=False, **{"async": False, "max-buffers": 2, "drop": True})
        net.set_name("net")
        net.set_property("emit-signals", True)
        # Клапан: нет клиента по сети - не кодируем (это ~47% ядра).
        self.net_valve = make("identity", **{"drop-probability": 0.0})
        net_chain = [queue(), self.net_valve]
        if (c["net_w"], c["net_h"]) != (self.src_w, self.src_h):
            net_chain += [make("videoconvert"), make("videoscale"),
                          caps_filter("video/x-raw,format=YUY2,width=%d,height=%d,"
                                      "pixel-aspect-ratio=1/1"
                                      % (c["net_w"], c["net_h"]))]
        # HW-энкодер mppjpegenc: 30 fps и в 2.5 раза меньше трафика,
        # чем программный jpegenc (который и упирался в CPU планшета).
        enc = make("mppjpegenc")
        if enc is None:
            enc = make("jpegenc", quality=c["jpeg_quality"])
        net_chain += self.jfif_range() + [enc, net]
        branch(p, tee, net_chain)

        # 3) статистика для AE/AWB
        stats = make("appsink", sync=False, **{"async": False, "max-buffers": 1, "drop": True, "emit-signals": True})
        stats.set_name("stats")
        # Статистику берём из центрального кропа 160x120, а не масштабируем
        # весь кадр: videoscale на полном кадре съедал ~2 fps во всей ветке.
        sw, sh = self.src_w or 0, self.src_h or 0
        cl = max(0, (sw - STAT_W) // 2)
        ct = max(0, (sh - STAT_H) // 2)
        branch(p, tee, [
            queue(),
            make("videocrop", top=ct, left=cl,
                 bottom=max(0, sh - ct - STAT_H), right=max(0, sw - cl - STAT_W)),
            make("videoconvert"),
            caps_filter("video/x-raw,format=RGB,width=%d,height=%d"
                        % (STAT_W, STAT_H)),
            stats,
        ])

        # 4) USB-UVC: кадры в видео-выход гаджета (для Mac - обычная камера).
        # Ветка есть, только если эта камера выбрана для UVC и хост смотрит.
        if self.built_uvc:
            uvc = make("appsink", sync=False, **{"async": False, "max-buffers": 1, "drop": True})
            uvc.set_name("uvc")
            uvc.set_property("emit-signals", True)
            # Неблокирующая очередь: если Mac тормозит (USB занят, звонок),
            # очередь не растёт - старые кадры выбрасываются (leaky=downstream),
            # и камера на самом планшете не подтормаживает.
            # Размер источника уже совпадает с дескриптором UVC (1280x960),
            # поэтому масштабировать нечего: videoconvert+videoscale стоили
            # 11 fps (19 вместо 30). Если размеры разойдутся - вернём
            # медленный, но рабочий путь с YUY2.
            # Очередь - 1 кадр: каждый лишний буфер в ветке добавляет
            # к задержке 33 мс (кадр 30 fps).
            uvc_chain = [queue(1)]
            uw, uh = self.uvc_size()
            sw, sh = self.src_w, self.src_h
            if (uw, uh) != (sw, sh):
                if uw <= sw and uh <= sh:
                    # КРОП БЕЗ МАСШТАБА: videoscale стоил 11 fps (19 вместо 30),
                    # videcrop - обычное копирование кадра. Используется, когда
                    # S_CROP на rkcif не сработал (иначе кроп уже сделан сенсором).
                    left = max(0, (sw - uw) // 2)
                    top = max(0, (sh - uh) // 2)
                    uvc_chain.append(make("videocrop", left=left, top=top,
                                          right=max(0, sw - left - uw),
                                          bottom=max(0, sh - top - uh)))
                else:
                    uvc_chain += [make("videoconvert"), make("videoscale"),
                                  caps_filter("video/x-raw,format=YUY2,width=%d,height=%d"
                                              % (uw, uh))]
            uvc_enc = make("mppjpegenc")
            if uvc_enc is None:
                uvc_enc = make("jpegenc", quality=c["jpeg_quality"])
            uvc_chain += self.jfif_range() + [uvc_enc, uvc]
            branch(p, tee, uvc_chain)
            if CS is not None and CS.available and self.crop_active and self.crop_rect:
                # кадр для детектора: по требованию, ~6 Гц, RGB 640xN
                dh = int(CS_DET_W * sh / float(sw)) & ~1
                gate = make("identity")
                gate.get_static_pad("sink").add_probe(Gst.PadProbeType.BUFFER, CS.gate_probe)
                det = make("appsink", sync=False, **{"async": False, "max-buffers": 1,
                                                     "drop": True, "emit-signals": True})
                det.set_name("cs_det")
                branch(p, tee, [queue(1), gate, make("videoscale"), make("videoconvert"),
                                caps_filter("video/x-raw,format=RGB,width=%d,height=%d"
                                            % (CS_DET_W, dh)), det])
                det.connect("new-sample", CS.on_det_sample)
                CS.attach(self, (self.full_w, self.full_h,
                                 self.crop_rect[2], self.crop_rect[3]))
            uvc.connect("new-sample", self._on_uvc_sample)
            self.uvc_sink = uvc

        lpbk.connect("new-sample", self._on_loop_sample)
        net.connect("new-sample", self._on_net_sample)

        self.pipeline = p
        self.lpbk = lpbk
        self.net = net
        self.stats = stats
        self.wb = wb
        bus = p.get_bus()
        bus.add_signal_watch()
        bus.connect("message", self._on_bus_message)

    def start(self):
        # Сброс прошлого отката на программный кроп: сенсор снова
        # отдаёт 1280x960 через S_CROP.
        self.crop_disabled = False
        self.built_uvc = self.uvc_on()
        self.resolve_nodes()
        if self.cfg.get("sensor_entity"):
            if self.built_uvc and self.cfg.get("uvc_sensor"):
                self.apply_sensor_mode(*self.cfg["uvc_sensor"])
            else:
                self.apply_sensor_mode(self.cfg["src_w"], self.cfg["src_h"])
        self.prepare_geometry()
        self.set_memory_mode()
        self.set_crop()
        self.apply_exposure()
        self.awb_iter = 0
        self.build()
        if self.uvc_writer is not None:
            self.built_frame = self.uvc_writer.frame_index
        self.stream_t0 = time.monotonic()
        self.stream_start_mono = self.stream_t0
        self.last_uvc_frame = 0.0
        self.pipeline.set_state(Gst.State.PLAYING)
        # S_FMT мог сбросить окно кадра - возвращаем кроп после старта
        self.set_crop()
        self.running = True
        self.last_log = time.time()
        log("%s: ЗАПУСК (%s) %dx%d%s | экспозиция=%d усиление=%d WB=%.3f/%.3f/%.3f"
            % (self.key, self.cfg["title"], self.src_w, self.src_h,
               " +UVC" if self.built_uvc else "", self.exposure, self.gain,
               self.rgain, self.ggain, self.bgain))

    def stop(self, reason=""):
        if CS is not None:
            CS.detach(self)
        if self.pipeline is not None:
            self.pipeline.set_state(Gst.State.NULL)
            self.pipeline = None
            self.lpbk = self.net = self.stats = self.wb = None
            self.loop_valve = self.net_valve = None
            self.uvc_sink = None
        self.built_uvc = False
        if self.uvc_writer is not None:
            # НЕ закрываем UVC-ноду здесь: подписка на UVC_EVENT_SETUP
            # держит весь составной USB-девайс активным, а close() ->
            # uvc_v4l2_release -> usb_function_deactivate() ломает
            # счётчик cdev->deactivations.  Нода закрывается только при
            # выходе из процесса (main -> UVC_WRITER.close()).
            pass
        self.close_subdev()
        if self.running:
            log("%s: ОСТАНОВКА: %s (кадров=%d, сетевых=%d)"
                % (self.key, reason or "запросов нет", self.frames,
                   self.net_frames))
        self.running = False

    # ---------- приёмники ----------
    def _on_loop_sample(self, sink):
        if self.loop_fd is None:
            return Gst.FlowReturn.OK
        sample = sink.emit("pull-sample")
        if sample is None:
            return Gst.FlowReturn.OK
        # Никого нет на виртуальной камере - не копируем 2.4 МБ YUY2 в
        # устройство: это ~30% CPU планшета и лишние 33 мс задержки в
        # общей ветке UVC (кадр 30 fps).
        if not self.loop_clients:
            return Gst.FlowReturn.OK
        buf = sample.get_buffer()
        # map().data втрое быстрее extract_dup (1 мс против 3.3 мс на
        # 4 МБ).  ВАЖНО: писать в устройство нужно ДО unmap().  Раньше
        # info.data читался уже после unmap: буфер возвращался в пул,
        # следующий кадр перезаписывал его во время os.write(), и в Cheese
        # приходила смесь двух кадров (артефакты фронталки; UVC шёл через
        # mppjpegenc и этим не страдал).  Откат на extract_dup оставлен для
        # буферов ISP, у которых PyGObject не принимал MapInfo в unmap().
        written = False
        try:
            ok, info = buf.map(Gst.MapFlags.READ)
        except Exception:
            ok, info = False, None
        if ok:
            try:
                if info.size >= self.loop_size:
                    written = self._loop_write(info.data[:self.loop_size])
                else:
                    return Gst.FlowReturn.OK
            finally:
                try:
                    buf.unmap(info)
                except Exception:
                    pass
        if not ok:
            data = buf.extract_dup(0, buf.get_size())
            if len(data) < self.loop_size:
                return Gst.FlowReturn.OK
            written = self._loop_write(data[:self.loop_size])
        if written:
            self.frames += 1
        return Gst.FlowReturn.OK

    def _loop_write(self, data):
        try:
            os.write(self.loop_fd, data)
            return True
        except BlockingIOError:
            return False             # читатель не успевает - кадр пропускаем
        except OSError as e:
            log("%s: запись в %s: %s" % (self.key, self.loopback, e))
            return False

    def _on_net_sample(self, sink):
        sample = sink.emit("pull-sample")
        if sample is None:
            return Gst.FlowReturn.OK
        buf = sample.get_buffer()
        data = buf.extract_dup(0, buf.get_size())
        # PTS буфера = момент захвата кадра сенсором (do-timestamp)
        # PTS буфера = момент захвата кадра (GstClock = CLOCK_MONOTONIC).
        # Внутренняя задержка = сейчас(монотонные) - захват(монотонные).
        # Метка для Mac = epoch времени захвата.
        lat = None
        pts = buf.pts
        if pts > 0 and pts < 2**62:
            # PTS буфера - CLOCK_BOOTTIME (с момента загрузки, включая
            # suspend).  time.monotonic() - это CLOCK_MONOTONIC (без
            # suspend), поэтому калибруем разницу по /proc/uptime.
            # PTS буфера отсчитывается от старта потока (v4l2 не ставит
            # абсолютную метку), поэтому привязываем к моменту запуска.
            cap_mono = self.stream_t0 + pts / 1e9
            lat = (time.monotonic() - cap_mono) * 1000.0
            if 0 <= lat < 5000:
                self.lat_sum += lat
                self.lat_n += 1
        self.send_frame(data, lat)
        return Gst.FlowReturn.OK

    def send_frame(self, jpeg, lat=None):
        with self.client_lock:
            conn = self.client
        if conn is None:
            return
        # X-Ts = epoch времени ЗАХВАТА кадра (Mac считает end-to-end задержку)
        cap_epoch = (time.time() - lat / 1000.0) if lat is not None else time.time()
        head = (b"--zbframe\r\nContent-Type: image/jpeg\r\n"
                b"X-Ts: %.6f\r\n" % cap_epoch +
                (b"X-Lat: %.1f\r\n" % lat if lat is not None else b"") +
                b"Content-Length: %d\r\n\r\n" % len(jpeg))
        try:
            conn.sendall(head)
            conn.sendall(jpeg)
            conn.sendall(b"\r\n")
            self.net_frames += 1
        except OSError:
            with self.client_lock:
                if self.client is conn:
                    self.client = None
            try:
                conn.close()
            except OSError:
                pass
            log("%s: клиент отключился" % self.key)

    def _on_uvc_sample(self, sink):
        """Кадр в USB-выход UVC-гаджета."""
        sample = sink.emit("pull-sample")
        if sample is None:
            return Gst.FlowReturn.OK
        self.last_uvc_frame = time.monotonic()
        buf = sample.get_buffer()
        data = buf.extract_dup(0, buf.get_size())
        # задержка "захват->USB": PTS буфера = момент захвата сенсором
        pts = buf.pts
        if pts > 0 and pts < 2**62:
            cap_mono = self.stream_t0 + pts / 1e9
            lat = (time.monotonic() - cap_mono) * 1000.0
            if 0 <= lat < 5000:
                self.uvc_lat_sum += lat
                self.uvc_lat_n += 1
        if self.uvc_writer is not None:
            if self.uvc_frames == 0:
                w, h = jpeg_size(data)
                log("UVC: первый кадр %d Б, %dx%d" % (len(data), w, h))
            self.uvc_frames += 1
            self.uvc_writer.feed(data)
        if self.uvc_lat_n >= 60:
            log("UVC: ЗАДЕРЖКА захват->USB: средняя %.1f мс (кадров=%d)"
                % (self.uvc_lat_sum / self.uvc_lat_n, self.uvc_lat_n))
            self.uvc_lat_sum = 0.0
            self.uvc_lat_n = 0
        return Gst.FlowReturn.OK

    def _on_bus_message(self, bus, msg):
        if msg.type == Gst.MessageType.ERROR:
            err, dbg = msg.parse_error()
            src = msg.src.get_name() if msg.src else "?"
            log("%s: ОШИБКА конвейера от %s: %s | %s"
                % (self.key, src, err.message, (dbg or "")[:200]))
            self.error_at = time.time()
        elif msg.type == Gst.MessageType.WARNING:
            err, dbg = msg.parse_warning()
            log("%s: предупреждение от %s: %s"
                % (self.key, msg.src.get_name() if msg.src else "?", err.message))

    # ---------- статистика и авторегулировки ----------
    def read_stats(self):
        """Статистика кадра: среднее по всем, по средним тонам и по светлым.

        Средние тона (20..85 перцентиля яркости) - основная оценка баланса:
        там нет ни пересвеченной лампы, ни теней.  Светлые (95 перцентиль и
        выше, но без пересвета) - дополнительная оценка, подмешивается
        небольшой долей, чтобы белый предмет не уходил в жёлтый.
        """
        if self.stats is None:
            return None
        sample = self.stats.emit("try-pull-sample", 0)
        if sample is None:
            return None
        buf = sample.get_buffer()
        data = buf.extract_dup(0, buf.get_size())
        n = STAT_W * STAT_H
        if len(data) < n * 3:
            return None
        hist = [0] * 256
        for i in range(0, n * 3, 3):
            hist[(data[i] * 299 + data[i + 1] * 587 + data[i + 2] * 114)
                 // 1000] += 1

        def pct(p):
            need = int(n * p)
            acc = 0
            for v in range(256):
                acc += hist[v]
                if acc >= need:
                    return v
            return 255

        p20, p85, p95 = pct(0.20), pct(0.85), pct(0.95)
        mid = [0, 0, 0]
        mid_n = 0
        high = [0, 0, 0]
        high_n = 0
        for i in range(0, n * 3, 3):
            r = data[i]
            g = data[i + 1]
            b = data[i + 2]
            y = (r * 299 + g * 587 + b * 114) // 1000
            if p20 <= y <= p85:
                mid[0] += r
                mid[1] += g
                mid[2] += b
                mid_n += 1
            elif p95 <= y < 240:
                high[0] += r
                high[1] += g
                high[2] += b
                high_n += 1
        mean = (sum(data[0::3]) / n, sum(data[1::3]) / n, sum(data[2::3]) / n)
        midrgb = tuple(v / mid_n for v in mid) if mid_n > n * 0.05 else None
        higrgb = tuple(v / high_n for v in high) if high_n > n * 0.01 else None
        # доля пересвеченных пикселей: нужна AE, чтобы не выбивать света
        clip_n = 0
        for i in range(0, n * 3, 3):
            y = (data[i] * 299 + data[i + 1] * 587 + data[i + 2] * 114) // 1000
            if y >= 245:
                clip_n += 1
        clip_ratio = clip_n / float(n)
        return mean, midrgb, higrgb, clip_ratio

    def tick(self):
        if not self.running:
            return True
        now = time.time()
        st = self.read_stats()
        if st is None:
            return True
        r, g, b = st[0]
        y = 0.299 * r + 0.587 * g + 0.114 * b
        clip = st[3]
        c = self.cfg

        # --- автоэкспозиция ---
        # Пересвет (clip) НЕ используется для регулировки: проверено, что
        # снижение экспозиции не меняет выходную яркость (ISP со своим DRC
        # выравнивает уровень), поэтому клип-защита лишь блокировала AE.
        # Реальный регулятор яркости - общее усиление extra (post-ISP).
        # Сырой путь (bayer): пересвет честный - если светлых выбито больше
        # CLIP_LIMIT, снижаем экспозицию шагом CLIP_STEP и не поднимаем её,
        # пока пересвет не уйдёт (гистерезис), но не темнее половины цели.
        if c["kind"] == "bayer" and clip > CLIP_LIMIT:
            if y > AE_TARGET * 0.5 and self.retune(y, factor=1.0 - CLIP_STEP):
                self.apply_exposure()
        elif abs(y - AE_TARGET) > AE_DEADBAND:
            if y < AE_TARGET and c["kind"] == "bayer" and \
                    clip > CLIP_LIMIT * 0.6:
                pass
            elif self.retune(y):
                self.apply_exposure()

        # --- автобаланс белого (серый мир по средним тонам) ---
        if now - self.last_awb >= AWB_INTERVAL and 12.0 < y < 235.0 \
                and min(r, g, b) > 3.0:
            self.last_awb = now
            mid, high = st[1], st[2]
            mr, mg, mb = mid if mid else (r, g, b)
            # серый мир по средним тонам: без выбросов (лампа, тени)
            gr = mg / max(mr, 1.0)
            gb = mg / max(mb, 1.0)
            if high:
                hr, hg, hb = high
                # небольшая добавка оценки по светлым (не пересвеченным)
                gr = gr ** 0.8 * (hg / max(hr, 1.0)) ** 0.2
                gb = gb ** 0.8 * (hg / max(hb, 1.0)) ** 0.2
            # первые два шага - полная коррекция (быстрая сходимость после
            # запуска), дальше обычное демпфирование
            step = 0.6 if self.awb_iter < 2 else AWB_STEP
            self.awb_iter += 1
            nr = self.rgain * gr ** step
            nb = self.bgain * gb ** step
            # защита от раскачки: если направление сменилось - шаг вполовину
            d = 1.0 if nr > self.rgain else (-1.0 if nr < self.rgain else 0.0)
            if self.wb_dir and d and d != self.wb_dir:
                step *= 0.5
                nr = self.rgain * gr ** step
                nb = self.bgain * gb ** step
            self.wb_dir = d
            # Нормировка по общему ограничению: если канал упирается в
            # предел (например синий при тьме), остальные снижаются
            # пропорционально - тогда белый остаётся нейтральным, а не
            # уходит в жёлтый.  Без этого получается пересвет + желтизна.
            wb_hi = c.get("wb_hi", WB_HI)
            if nr > wb_hi or nb > wb_hi:
                m = min(wb_hi / max(nr, 1e-6), wb_hi / max(nb, 1e-6))
                nr *= m
                nb *= m
            nr = max(WB_LO, min(wb_hi, nr))
            nb = max(WB_LO, min(wb_hi, nb))
            if abs(nr - self.rgain) > 0.005 or abs(nb - self.bgain) > 0.005:
                self.rgain, self.bgain = nr, nb
                self.apply_wb()

        if now - self.last_stat_log >= 10.0:
            self.last_stat_log = now
            if self.lat_n:
                avg_lat = self.lat_sum / self.lat_n
                log("%s: ЗАДЕРЖКА захват->отправка: средняя %.1f мс (кадров=%d)"
                    % (self.key, avg_lat, self.lat_n))
                self.lat_sum = 0.0
                self.lat_n = 0
            log("%s: яркость=%.1f R=%.1f G=%.1f B=%.1f пересвет=%.1f%% | "
                "экспозиция=%d усиление=%d (%.2fx) доп=%.2fx | "
                "WB=%.3f/%.3f/%.3f | кадров=%d"
                % (self.key, y, r, g, b, clip * 100.0, self.exposure,
                   self.gain, self.gain / c["gain_unit"], self.extra,
                   self.rgain, self.ggain, self.bgain, self.frames))
        return True

    def retune(self, y, factor=None):
        """Пересчитать экспозицию/усиление/цифровое усиление под яркость.

        Порядок: ярче - экспозиция, потом аналоговое усиление, потом
        цифровое; темнее - наоборот, цифровое гасится первым (оно же
        поднимает шум).  Цифровое/программное усиление стоит последним при
        выборе яркости, потому что работает до ISP и поднимает сигнал над
        шумовым полом.
        """
        c = self.cfg
        unit = c["gain_unit"]
        cur = self.exposure * (self.gain / unit) * self.extra
        if cur <= 0:
            return False
        # с гаммой яркость ~ усиление^(1/gamma): показатель шага домножаем
        # на gamma, иначе AE сходится в gamma раз медленнее
        if factor is not None:
            want = cur * factor
        else:
            want = cur * (AE_TARGET / max(y, 1.0)) ** (AE_STEP * c.get("gamma", 1.0))
        lo = c["exp_min"] * (c["gain_min"] / unit) * c["extra_min"]
        hi = self.exp_max * (c["gain_max"] / unit) * c["extra_max"]
        want = max(lo, min(hi, want))

        if want > cur:
            # ярче: сперва экспозиция
            if self.exposure < self.exp_max:
                new_exp = min(self.exp_max, int(round(
                    want / ((self.gain / unit) * self.extra))))
                if new_exp > self.exposure:
                    self.exposure = new_exp
                    return True
            # затем аналоговое усиление
            if self.gain < c["gain_max"]:
                new_gain = min(c["gain_max"], int(round(
                    want * unit / (self.exposure * self.extra))))
                if new_gain > self.gain:
                    self.gain = new_gain
                    return True
            # и наконец цифровое/программное усиление
            new_extra = want / (self.exposure * (self.gain / unit))
            new_extra = max(c["extra_min"], min(c["extra_max"], new_extra))
            if abs(new_extra - self.extra) > 0.01:
                self.extra = new_extra
                return True
        else:
            # темнее: сперва гасим цифровое/программное усиление
            if self.extra > c["extra_min"] + 0.01:
                new_extra = want / (self.exposure * (self.gain / unit))
                self.extra = max(c["extra_min"], min(self.extra, new_extra))
                return True
            # затем аналоговое усиление
            if self.gain > c["gain_min"]:
                new_gain = max(c["gain_min"], int(round(
                    want * unit / (self.exposure * self.extra))))
                if new_gain < self.gain:
                    self.gain = new_gain
                    return True
            # и экспозиция
            new_exp = max(c["exp_min"], int(round(
                want * unit / (self.gain * self.extra))))
            if new_exp < self.exposure:
                self.exposure = new_exp
                return True
        return False

    # ---------- управление по запросам ----------
    def demand(self):
        now = time.time()
        events = self.inotify.drain() if self.inotify else False
        if events or now - self.last_scan >= SCAN_INTERVAL:
            self.last_scan = now
            self.loop_clients = loopback_clients(self.loopback)
            if events:
                log("%s: клиенты %s: %s"
                    % (self.key, self.loopback, self.loop_clients or "нет"))
        with self.client_lock:
            net_client = self.client is not None
        self.net_client = net_client
        return bool(self.loop_clients) or net_client or self.uvc_on()

    def _update_valves(self):
        """Клапаны веток: пока нет клиентов - не тратим CPU на конвертацию
        в YUY2 и на кодирование JPEG (это ~47% ядра на ветку)."""
        for el, closed in ((self.loop_valve, not self.loop_clients),
                           (self.net_valve, not self.net_client)):
            if el is None:
                continue
            try:
                el.set_property("drop-probability", 1.0 if closed else 0.0)
            except Exception:
                pass

    def poll(self):
        want = self.demand()
        self._update_valves()
        now = time.time()
        if now - self.last_log >= 5.0:
            self.last_log = now
            log("%s: СЧЁТ src=%d uvc=%d net=%d loop=%d running=%s"
                % (self.key, self.src_frames, self.uvc_frames,
                   self.net_frames, self.frames, self.running))

        # Хост сменил UVC-профиль (bFrameIndex) - конвейер надо пересобрать
        # под новый размер кадра (иначе хост получит кадры не того размера).
        if self.uvc_writer is not None and \
                self.built_frame != self.uvc_writer.frame_index:
            log("%s: смена профиля UVC %d -> %d, пересборка конвейера"
                % (self.key, self.built_frame, self.uvc_writer.frame_index))
            self.built_frame = self.uvc_writer.frame_index
            if self.running:
                self.stop("смена профиля UVC")
                want = self.demand()

        # Сменился источник UVC или хост открыл/закрыл камеру, а конвейер
        # собран под другой режим (с веткой UVC / без неё, другой режим
        # сенсора) - пересобираем.
        if self.running and self.uvc_on() != self.built_uvc:
            log("%s: режим UVC %s -> %s, пересборка конвейера"
                % (self.key, self.built_uvc, not self.built_uvc))
            self.stop("смена режима UVC")
            want = self.demand()

        # Сторож: хост смотрит камеру, а кадры перестали идти (завис
        # MPP-энкодер) - перезапускаем конвейер, иначе у Mac чёрный экран.
        if self.running and self.built_uvc and self.uvc_writer is not None:
            w = self.uvc_writer
            # хост просит поток (want_stream) или поток уже идёт (streaming)
            if w.want_stream or w.streaming:
                # отсчёт - от последнего кадра; если кадров не было ни
                # одного - от момента запроса потока хостом (иначе зависший
                # MPP-энкодер не ловится: первого кадра не будет никогда)
                # Отсчёт ведём от последнего КАДРА или от старта текущего
                # конвейера.  Раньше сюда подставлялось want_since (момент
                # запроса потока хостом) - оно не сбрасывается при рестарте,
                # поэтому сторож срабатывал каждую секунду и конвейер не
                # успевал отдать ни одного кадра (чёрный экран на Mac).
                mark = max(self.last_uvc_frame, self.stream_start_mono)
                if mark > 0.0 and time.monotonic() - mark > UVC_STALL_TIMEOUT:
                    log("%s: нет кадров %.0f с при открытой камере на хосте - "
                        "перезапуск конвейера" % (self.key, time.monotonic() - mark))
                    if self.crop_active:
                        # S_CROP на rkcif не дал кадров - откатываемся на
                        # кроп в ветке UVC (videocrop), он работает всегда
                        self.crop_disabled = True
                        log("%s: кроп сенсора отключён, кропим в ветке UVC"
                            % self.key)
                    self.error_at = time.time()

        # конвейер упал сам (ошибка шины) - перезапускаем
        if self.running and self.error_at > 0.0:
            self.error_at = 0.0
            log("%s: перезапуск конвейера после ошибки" % self.key)
            self.stop("ошибка конвейера")

        if want:
            self.miss = 0
            if not self.running:
                try:
                    self.start()
                except Exception as e:
                    log("%s: не удалось запустить конвейер: %s" % (self.key, e))
                    self.stop("ошибка запуска")
        else:
            self.miss += 1
            if self.running and self.miss >= MISS_LIMIT:
                self.stop("запросов нет")
                self.miss = 0
        return True


# ---------------- сетевой сервер MJPEG ----------------

class NetServer(threading.Thread):
    """Принимает клиента MJPEG; сам факт подключения и есть запрос на захват."""

    def __init__(self, cam):
        super().__init__(daemon=True)
        self.cam = cam

    def run(self):
        cam = self.cam
        port = cam.cfg["port"]
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            srv.bind(("0.0.0.0", port))
        except OSError as e:
            log("%s: не удалось открыть порт %d: %s" % (cam.key, port, e))
            return
        srv.listen(2)
        log("%s: MJPEG на порту %d (0.0.0.0)" % (cam.key, port))
        while True:
            try:
                conn, addr = srv.accept()
            except OSError:
                time.sleep(1)
                continue
            with cam.client_lock:
                busy = cam.client is not None
            if busy:
                try:
                    conn.sendall(b"HTTP/1.0 503 Busy\r\n\r\n")
                    conn.close()
                except OSError:
                    pass
                continue
            log("%s: клиент %s подключился" % (cam.key, addr[0]))
            try:
                conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                conn.sendall(
                    b"HTTP/1.0 200 OK\r\n"
                    b"Content-Type: multipart/x-mixed-replace; boundary=zbframe\r\n"
                    b"Cache-Control: no-cache\r\n"
                    b"Connection: close\r\n\r\n")
            except OSError:
                try:
                    conn.close()
                except OSError:
                    pass
                continue
            with cam.client_lock:
                cam.client = conn
            # читаем до разрыва: recv вернёт пустую строку при закрытии
            try:
                conn.settimeout(1.0)
                while True:
                    try:
                        data = conn.recv(4096)
                    except socket.timeout:
                        with cam.client_lock:
                            if cam.client is not conn:
                                break
                        continue
                    except OSError:
                        break
                    if not data:
                        break
            finally:
                with cam.client_lock:
                    if cam.client is conn:
                        cam.client = None
                try:
                    conn.close()
                except OSError:
                    pass
                log("%s: клиент отключился" % cam.key)


class CtrlServer(threading.Thread):
    """Выбор камеры для USB-UVC: порт 8556, одна строка-команда.

    front | rear | toggle | status  (или HTTP: GET /rear)
    Ответ: "uvc=<front|rear>".  Принимает только localhost и USB-сеть
    192.168.7.0/24 (Mac), из Wi-Fi - нет.
    """

    def __init__(self):
        super().__init__(daemon=True)

    @staticmethod
    def allowed(ip):
        return ip.startswith("127.") or ip.startswith("192.168.7.")

    def handle(self, conn, ip):
        conn.settimeout(3.0)
        data = b""
        while b"\n" not in data and len(data) < 1024:
            chunk = conn.recv(256)
            if not chunk:
                break
            data += chunk
        line = data.split(b"\n", 1)[0].decode("ascii", "replace").strip()
        http = line.startswith("GET ")
        if http:
            parts = line.split()
            cmd = parts[1].strip("/").split("?")[0] if len(parts) > 1 else ""
        else:
            cmd = line
        cmd = cmd.lower() or "status"
        ok = True
        if cmd.startswith("cs"):
            sub = cmd[2:].strip("/")
            if CS is None or not CS.available:
                ok = sub in ("", "status")
            elif sub == "on":
                CS.set_enabled(True)
            elif sub == "off":
                CS.set_enabled(False)
            elif sub == "toggle":
                CS.set_enabled(not CS.enabled)
            elif sub not in ("", "status"):
                ok = False
        elif cmd == "toggle":
            set_uvc_source("rear" if UVC_SOURCE == "front" else "front")
        elif cmd in CAMS:
            set_uvc_source(cmd)
        elif cmd not in ("status", "get"):
            ok = False
        cs_st = CS.status() if CS is not None else "cs=off cs_avail=0"
        body = ("uvc=%s %s\n" % (UVC_SOURCE, cs_st)) if ok else \
            "error: команды front|rear|toggle|status|cs/on|cs/off|cs/toggle\n"
        if cmd != "status" and ok:
            log("UVC: команда '%s' от %s -> %s" % (cmd, ip, UVC_SOURCE))
        out = body.encode()
        if http:
            out = (("HTTP/1.0 %s\r\nContent-Type: text/plain; charset=utf-8\r\n"
                    "Content-Length: %d\r\nConnection: close\r\n\r\n")
                   % ("200 OK" if ok else "400 Bad Request", len(out))).encode() + out
        conn.sendall(out)

    def run(self):
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            srv.bind(("0.0.0.0", CTRL_PORT))
        except OSError as e:
            log("UVC: порт управления %d недоступен: %s" % (CTRL_PORT, e))
            return
        srv.listen(4)
        log("UVC: управление выбором камеры на порту %d (сейчас %s)"
            % (CTRL_PORT, UVC_SOURCE))
        while True:
            try:
                conn, addr = srv.accept()
            except OSError:
                time.sleep(1)
                continue
            try:
                if self.allowed(addr[0]):
                    self.handle(conn, addr[0])
            except OSError:
                pass
            finally:
                try:
                    conn.close()
                except OSError:
                    pass


def main():
    global UVC_SOURCE, CS
    UVC_SOURCE = load_uvc_source()
    CS = CenterStage()
    log("UVC: камера для Mac - %s" % UVC_SOURCE)

    # UVC-нода: открываем сразу и держим открытой - пока она открыта и на
    # ней подписка UVC_EVENT_SETUP, весь составной USB-девайс активен, и
    # Mac видит планшет (сеть + микрофон + камера).
    global UVC_WRITER
    UVC_WRITER = UvcWriter(CAMS["front"].get("uvc_w", 1600),
                           CAMS["front"].get("uvc_h", 1200),
                           size=800000,
                           frames=CAMS["front"].get("uvc_frames"))
    # перед STREAMON - вернуть кроп rkcif выбранной камеры
    UVC_WRITER.geometry_hook = uvc_geometry_hook

    wait_for_devices(60)

    def uvc_keepalive():
        while True:
            try:
                if UVC_WRITER.fd is None:
                    UVC_WRITER.open()
                elif not UVC_WRITER.ready:
                    # подписка уже есть - донастраиваем только буферы
                    UVC_WRITER.setup_buffers()
            except Exception as e:
                log("UVC: ошибка открытия: %s" % e)
            time.sleep(3)

    threading.Thread(target=uvc_keepalive, daemon=True).start()

    cams = []
    for key, cfg in CAMS.items():
        cam = Camera(key, cfg)
        CAM_BY_KEY[key] = cam
        cam.prepare_loopback()
        cam.inotify = InotifyWatch(cam.loopback)
        cams.append(cam)
        NetServer(cam).start()
        GLib.timeout_add(int(POLL * 1000), cam.poll)
        GLib.timeout_add(int(TICK * 1000), cam.tick)

    CtrlServer().start()

    log("ожидание запросов: клиент на %s / %s или MJPEG на портах %s"
        % (CAMS["front"]["loopback"], CAMS["rear"]["loopback"],
           "/".join(str(c["port"]) for c in CAMS.values())))

    loop = GLib.MainLoop()

    # SIGTERM/SIGINT: корректно закрываем UVC-ноду (отписка от
    # UVC_EVENT_SETUP -> uvc_function_disconnect -> usb_function_deactivate),
    # иначе счётчик cdev->deactivations в composite.c разъезжается и
    # устройство перестаёт перечисляться до перезагрузки.
    def _shutdown(signum, frame):
        log("получен сигнал %d - останавливаюсь" % signum)
        loop.quit()

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)

    try:
        loop.run()
    except KeyboardInterrupt:
        pass
    finally:
        for cam in cams:
            cam.stop("завершение демона")
        if UVC_WRITER is not None:
            UVC_WRITER.close()
        log("остановлен")
        # Выходим жёстко: зависшие в ioctl потоки не дают процессу умереть
        # самому, а закрытие fd ядро сделает при выходе в любом случае.
        sys.stdout.flush()
        os._exit(0)


if __name__ == "__main__":
    main()
