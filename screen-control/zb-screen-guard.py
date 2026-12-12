#!/usr/bin/env python3
"""Screen + UxPlay session policy for the ZB10S tablet (AirPlay second screen).

Screen rules (08.12.2026):
  * blank after 5 minutes without input - on battery and on AC alike, but
    ONLY when the tablet works on its own: during an AirPlay stream the panel
    shows the Mac's mirror, so blanking it by the idle timer makes the second
    screen blind.  The systemd-inhibit lock (--what=idle:sleep) is held for
    the whole mirroring session so the system cannot suspend;
  * the UDP signal "off" (Mac displays asleep, port 9777) blanks the panel at
    once, including during a stream, so the tablet sleeps together with the
    Mac;
  * a single touch never wakes the panel: a double tap does (see
    zb-doubletap.py), as do the power button and the "on" signal; a lost
    "on" is repaired by the Mac heartbeat "hb on";
  * the panel is never dimmed by gsd-power (idle-dim=false).

Blanking is owned by this guard only: GNOME's own idle-delay is pinned to 0,
so gsd-power never blanks the panel behind our back.  Two mechanisms fighting
each other is exactly what made the screen go dark a couple of seconds after
unlocking - GNOME's idle counter was not reset while our timer already was.

Idle counter handling:
  * any user input (idle time went down, or is below 1.5 s) -> timer reset;
  * the backlight being switched on from the outside (power key, resume from
    sleep) -> timer reset;
  * our own timer is the only blanking source, so no Mutter counter has to be
    reset (ResetIdletime is refused unless MUTTER_DEBUG_RESET_IDLETIME is set,
    and with idle-delay=0 GNOME never blanks on its own).

UxPlay clean-up:
  * uxplay leaves its fullscreen waylandsink window open with the last frame
    after the client disconnects, and a session opened afterwards can end up
    with no video at all.  Both are cured by restarting the uxplay user
    service.  The restart is done with the backlight off, so the window
    closing (which makes the desktop redraw) is never visible - the screen
    comes back already showing the desktop.

Blanking only switches the panel backlight off (bl_power).  Writing to
fb0/blank powers the DSI panel down and can leave the touch controller
without interrupts, so it is deliberately not used.
"""
import os
import re
import socket
import subprocess
import time

SIGNAL_PORT = 9777
# Лимиты можно переопределить переменными окружения (для проверок):
# ZB_IDLE_BATTERY / ZB_IDLE_AC в секундах.  В юните они не заданы.
IDLE_BATTERY = int(os.environ.get("ZB_IDLE_BATTERY", "300"))
IDLE_AC = int(os.environ.get("ZB_IDLE_AC", "300"))
POLL = 0.5               # шаг цикла (UDP-сигналы Mac)
IDLE_POLL = 1.0          # как часто читать счётчик простоя (su + gdbus)
TOUCH_RESET_MS = 1500
WAKE_GRACE_SEC = 3.0     # do not re-blank right after an external wake-up
IDLE_DROP_MS = 200       # idle got smaller by this much -> user input happened

# Ингибитор удерживается дочерним процессом на всё время трансляции.
INHIBIT_CMD = [
    "systemd-inhibit",
    "--what=idle:sleep",
    "--who=zb-screen-guard",
    "--why=AirPlay second screen",
    "sleep", "infinity",
]
inhibit_proc = None
dock_hidden = False

# KVM-мост (мышь+клавиатура+буфер между Mac и планшетом).
# Управляется флаг-файлом: мост на планшете читает его и молчит,
# пока флаг установлен.
KVM_PAUSE_FLAG = "/run/zb-kvm.paused"
KVM_BRIDGE_UNIT = "zb-kvm-uinput.service"
# Наличие окна AirPlay-зеркала (uxplay) на ТЕКУЩЕМ рабочем столе GNOME.
# Пишет расширение GNOME Shell zb-ws-watch@local: оно проверяет, что
# актор окна uxplay расположен на активном рабочем столе
# (located_on_workspace(activeWs)), и кладёт 1/0 в
# /run/user/1001/zb-uxplay-visible.
#
# Раньше здесь был файл /run/user/1001/zb-active-ws с ИНДЕКСОМ рабочего
# стола и сравнение "mirror_ws == cur_ws".  Это давало рассинхрон: индекс
# рабочего стола в GNOME 48 сдвигается при свайпах, расширение перестало
# его писать (файл остался с 20:54), и пауза KVM зависала в случайном
# состоянии.  Теперь источник истины один - реальное окно зеркала.
UXPLAY_VISIBLE_FILE = "/run/user/1001/zb-uxplay-visible"
WS_CHECK = 1.0        # как часто читать состояние окна зеркала

NO_VIDEO = 40          # seconds of session without video frames -> clean up
NO_VIDEO_CHECK = 10    # seconds between the (slow) journal lookups
ANIM_OFF_HOLD = 0.4    # keep animations off after the old window is gone

BACKLIGHT = "/sys/class/backlight/backlight/bl_power"

# Команды пользовательской сессии запускаются через setpriv, а не su: su
# проходит через PAM и пишет по две строки в журнал на каждый вызов (десятки
# тысяч строк за сутки) и в шесть раз медленнее.
SESSION_ENV = (
    "HOME=/home/zbuser "
    "XDG_RUNTIME_DIR=/run/user/1001 "
    "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus "
    "WAYLAND_DISPLAY=wayland-0"
)

RUN_AS_TIM = (
    "setpriv --reuid=1001 --regid=1001 --clear-groups env "
    + SESSION_ENV
    + " "
)

IDLE_CMD = (
    "gdbus call --session --dest org.gnome.Mutter.IdleMonitor "
    "--object-path /org/gnome/Mutter/IdleMonitor/Core "
    "--method org.gnome.Mutter.IdleMonitor.GetIdletime 2>/dev/null"
)


def sh(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True).stdout


def as_tim(cmd):
    return sh(RUN_AS_TIM + cmd)


def _write(path, value):
    try:
        with open(path, "w") as fh:
            fh.write(value)
        return True
    except OSError:
        return False


def blank():
    _write(BACKLIGHT, "1")


def unblank():
    _write(BACKLIGHT, "0")


def is_blank():
    try:
        with open(BACKLIGHT) as fh:
            return fh.read().strip() != "0"
    except OSError:
        return False


def idle_ms():
    """Счётчик простоя Mutter в мс; None, если ответ не разобрать."""
    out = sh(RUN_AS_TIM + IDLE_CMD).strip()
    m = re.search(r"uint64\s+(\d+)", out)
    if not m:
        return None
    return int(m.group(1))


# Кэш: счётчик читается не чаще раза в IDLE_POLL, между чтениями он
# экстраполируется (Mutter считает монотонно, пока нет ввода).
cached_idle = None
cached_idle_at = 0.0


def read_idle(force=False):
    global cached_idle, cached_idle_at
    now = time.time()
    if (not force and cached_idle is not None
            and now - cached_idle_at < IDLE_POLL):
        return cached_idle + int((now - cached_idle_at) * 1000)
    value = idle_ms()
    cached_idle_at = time.time()
    cached_idle = value
    return value


def drop_idle_cache():
    global cached_idle
    cached_idle = None


# Mutter отклоняет ResetIdletime без MUTTER_DEBUG_RESET_IDLETIME, поэтому
# счётчик простоя никто не сбрасывает принудительно: его сбрасывает сам
# ввод пользователя, а гашением владеет только этот сторож (idle-delay=0).
def reset_gnome_idle():
    drop_idle_cache()


D2D = "org.gnome.shell.extensions.dash-to-dock"


def dock_set(key, value):
    """Меняет настройку Dash to Dock (док внизу экрана)."""
    as_tim("gsettings set %s %s %s" % (D2D, key, value))


def dock_hide():
    """Прячет док на время трансляции второго экрана: во время видео
    док перекрывает картинку, а после трансляции возвращается."""
    global dock_hidden
    if dock_hidden:
        return
    dock_set("dock-fixed", "false")
    dock_set("autohide", "true")
    dock_set("intellihide", "true")
    dock_set("intellihide-mode", "'MAXIMIZED_WINDOWS'")
    dock_hidden = True
    log("док скрыт (идёт трансляция второго экрана)")


def dock_show():
    """Возвращает док после окончания трансляции.

    Штатный режим планшета: док НЕ закреплён (dock-fixed=false), но
    самостоятельно прячется только при развёрнутом окне
    (intellihide=true, intellihide-mode=MAXIMIZED_WINDOWS).  Раньше здесь
    ставилось dock-fixed=true - док перекрывал полноэкранное видео
    и браузер, поэтому возвращаем именно интеллектуальное скрытие.
    """
    global dock_hidden
    if not dock_hidden:
        return
    dock_set("dock-fixed", "false")
    dock_set("autohide", "false")
    dock_set("intellihide", "true")
    dock_set("intellihide-mode", "'MAXIMIZED_WINDOWS'")
    dock_hidden = False
    log("док возвращён в режим интеллектуального скрытия (MAXIMIZED_WINDOWS)")


AIRSHOW_WINDOWS_FILE = "/run/user/1001/zb-windows"


def airshow_streaming():
    """10.12.2026: приём через AirShow (Miracast с Android, Google Cast,
    DLNA).  Окно Qt у AirShow скрыто (--hidden), поэтому любое окно
    процесса airshow - это окно видео (waylandsink) идущей трансляции.
    Список окон пишет расширение zb-ws-watch@local."""
    try:
        with open(AIRSHOW_WINDOWS_FILE) as fh:
            return any(line.split("|")[2:3] == ["airshow"] for line in fh)
    except OSError:
        return False


stream_kind = None    # "uxplay" / "airshow" - кто вёл последнюю трансляцию


def streaming():
    global stream_kind
    if airshow_streaming():
        stream_kind = "airshow"
        return True
    if uxplay_estab() > 0:
        stream_kind = "uxplay"
        return True
    return False


_uxplay_pids = []
_uxplay_scan_at = 0.0
UXPLAY_RESCAN = 5.0


def _is_uxplay(pid):
    try:
        with open("/proc/%s/comm" % pid) as fh:
            return fh.read().strip() == "uxplay"
    except OSError:
        return False


def uxplay_pids():
    """pid процессов uxplay: полный обход /proc раз в UXPLAY_RESCAN с или
    когда известный процесс пропал; между обходами - только проверка."""
    global _uxplay_pids, _uxplay_scan_at
    now = time.time()
    alive = [pid for pid in _uxplay_pids if _is_uxplay(pid)]
    if len(alive) != len(_uxplay_pids) or now - _uxplay_scan_at > UXPLAY_RESCAN:
        alive = [pid for pid in os.listdir("/proc") if pid.isdigit() and _is_uxplay(pid)]
        _uxplay_scan_at = now
    _uxplay_pids = alive
    return alive


def uxplay_estab():
    """Установленные TCP-соединения процессов uxplay - то же, что
    `ss -tnp | grep uxplay | grep -c ESTAB`, но из /proc: ss -p обходил все
    процессы системы, ~56 мс процессора дважды в секунду (12.12.2026)."""
    inodes = set()
    for pid in uxplay_pids():
        try:
            fds = os.listdir("/proc/%s/fd" % pid)
        except OSError:
            continue
        for fd in fds:
            try:
                target = os.readlink("/proc/%s/fd/%s" % (pid, fd))
            except OSError:
                continue
            if target.startswith("socket:["):
                inodes.add(target[8:-1])
    if not inodes:
        return 0
    count = 0
    for table in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(table) as fh:
                next(fh)
                for line in fh:
                    parts = line.split()
                    if len(parts) > 9 and parts[3] == "01" and parts[9] in inodes:
                        count += 1
        except OSError:
            pass
    return count


# 10.12.2026: планшет - продолжение Mac.  Пока Mac на связи (USB-ядро шлёт
# "hb on"/"hb off" каждые 5 с, плюс "on"/"off"), экран живёт по Mac: гаснет
# только когда гаснут дисплеи Mac, а не по своему таймеру простоя - в режиме
# мыши/клавиатуры Mac (KVM) пользователь работает за Mac, и планшет не
# получает ввода.  Нет сигналов дольше MAC_PRESENT_SEC - планшет сам по себе.
MAC_PRESENT_SEC = 20
last_mac_msg = 0.0


def mac_present():
    return time.time() - last_mac_msg < MAC_PRESENT_SEC


def ac_online():
    """Зарядка подключена: mains (ac) или USB-порт (Mac/БП)."""
    for path in ("/sys/class/power_supply/ac/online",
                 "/sys/class/power_supply/usb/online"):
        try:
            with open(path) as fh:
                if fh.read().strip() == "1":
                    return True
        except OSError:
            continue
    return False


def set_idle(seconds):
    as_tim("gsettings set org.gnome.desktop.session idle-delay %d" % seconds)


def set_no_dim():
    """gsd-power приглушает панель через минуту простоя (idle-dim).
    Во время трансляции второго экрана картинка тускнеть не должна."""
    as_tim("gsettings set org.gnome.settings-daemon.plugins.power idle-dim false")


def session_without_video():
    """True when the current session never reached the video pipeline."""
    out = as_tim("journalctl --user -u uxplay -n 40 --no-pager -o short-iso")
    start_ts = None
    video_ts = None
    for line in out.splitlines():
        m = re.match(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)", line)
        if not m:
            continue
        ts = m.group(1)
        if "starting mirroring" in line:
            start_ts = ts
        elif "Begin streaming to GStreamer video pipeline" in line and start_ts:
            video_ts = ts
    if not start_ts:
        return False
    if video_ts and video_ts >= start_ts:
        return False
    try:
        started = time.mktime(time.strptime(start_ts, "%Y-%m-%dT%H:%M:%S"))
    except ValueError:
        return False
    return time.time() - started > NO_VIDEO


def kvm_paused():
    """True, если KVM-мост сейчас на паузе."""
    try:
        with open(KVM_PAUSE_FLAG) as fh:
            return fh.read().strip() not in ("", "0")
    except OSError:
        return False


def set_kvm_pause(paused):
    """Ставит KVM-мост на паузу или снимает её.

    Мост нужен, когда планшет работает как обычный рабочий стол: либо
    пользователь свайпнул на другой рабочий стол, либо AirPlay-зеркало
    закрыто.  Пока окно uxplay (зеркало Mac) развёрнуто на АКТИВНОМ
    рабочем столе, мост молчит - иначе клавиатура и мышь Mac уезжают
    в зеркало, а не в планшет.

    Пауза делается флаг-файлом, а не остановкой сервиса: соединение
    Mac-планшет остаётся живым, поэтому мост возобновляется мгновенно
    после свайпа на другой рабочий стол.
    """
    if paused:
        if not kvm_paused():
            _write(KVM_PAUSE_FLAG, "1")
            log("KVM: мост на паузе (активно зеркало uxplay)")
    else:
        if kvm_paused():
            try:
                os.remove(KVM_PAUSE_FLAG)
            except OSError:
                pass
            log("KVM: мост активен (планшет - свой рабочий стол)")


def uxplay_visible():
    """True, если окно AirPlay-зеркала (uxplay) развёрнуто на ТЕКУЩЕМ
    рабочем столе планшета.

    Источник - расширение GNOME Shell zb-ws-watch@local, которое
    проверяет реальное окно uxplay через located_on_workspace(activeWs)
    и пишет 1/0 в /run/user/1001/zb-uxplay-visible.  Если файла нет
    (расширение ещё не загрузилось) - None: состояние паузы тогда
    не трогаем.
    """
    try:
        with open(UXPLAY_VISIBLE_FILE) as fh:
            value = fh.read().strip()
    except OSError:
        return None
    if value in ("1", "true", "True"):
        return True
    if value in ("0", "false", "False"):
        return False
    return None


def log(msg):
    print(time.strftime("%F %T ") + msg, flush=True)


def hold_inhibit():
    """Удерживает systemd-inhibit --what=idle:sleep, пока идёт трансляция."""
    global inhibit_proc
    if inhibit_proc is not None and inhibit_proc.poll() is None:
        return
    try:
        inhibit_proc = subprocess.Popen(
            INHIBIT_CMD,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        log("inhibit: держу systemd-inhibit --what=idle:sleep")
    except OSError as e:
        inhibit_proc = None
        log("inhibit: не удалось запустить systemd-inhibit: %s" % e)


def release_inhibit():
    global inhibit_proc
    if inhibit_proc is None:
        return
    if inhibit_proc.poll() is None:
        inhibit_proc.terminate()
        try:
            inhibit_proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            inhibit_proc.kill()
    inhibit_proc = None
    log("inhibit: отпущен")


def animations_enabled():
    return as_tim("gsettings get org.gnome.desktop.interface enable-animations").strip() == "true"


# Анимации GNOME сторож больше НЕ переключает.
# Раньше он выключал их на всё время AirPlay-трансляции (и возвращал
# сохранённое значение при cleanup_uxplay), из-за чего свайпы между
# рабочими столами во время трансляции шли без анимации.  Пользователь
# просит полную плавность, поэтому за анимации теперь отвечает только
# расширение zb-ws-watch@local (оно на время полноэкранного uxplay
# отключает прямой unredirect композитора, чтобы свайпы не обрезались).
# Откат к старому поведению: ANIM_TOGGLE = True.
ANIM_TOGGLE = False


def set_animations(enabled):
    if not ANIM_TOGGLE:
        return
    as_tim("gsettings set org.gnome.desktop.interface enable-animations %s"
           % ("true" if enabled else "false"))


ANIM_STATE = "/run/zb-screen-guard.anim"
anim_original = True
anim_disabled = False


def load_anim_state():
    """Remember the user's animation setting across guard restarts."""
    global anim_original, anim_disabled
    try:
        with open(ANIM_STATE) as fh:
            anim_original = fh.read().strip() == "true"
            anim_disabled = True
            return
    except OSError:
        pass
    anim_original = animations_enabled()
    anim_disabled = False


def disable_animations():
    """Turn shell animations off while a stream is running, so that the
    fullscreen window can be closed later without any animated redraw."""
    global anim_disabled
    if anim_disabled:
        return
    try:
        with open(ANIM_STATE, "w") as fh:
            fh.write("true" if anim_original else "false")
    except OSError:
        pass
    set_animations(False)
    anim_disabled = True


def restore_animations():
    global anim_disabled
    if not anim_disabled:
        return
    set_animations(anim_original)
    try:
        os.remove(ANIM_STATE)
    except OSError:
        pass
    anim_disabled = False


def cleanup_uxplay(reason):
    """Kill uxplay at once so the fullscreen window disappears immediately
    (systemd restarts the unit after RestartSec).  Shell animations are
    already off, so the desktop is revealed in one clean cut."""
    log("clean-up: " + reason)
    started = time.time()
    as_tim("systemctl --user kill -s SIGKILL uxplay.service")
    time.sleep(ANIM_OFF_HOLD)
    restore_animations()
    log("clean-up done in %.2fs, desktop restored" % (time.time() - started))


# --- блокировка экрана кнопкой питания (07.12.2026) ---
LOCK_FLAG = "/run/zb-screen-locked"


def locked():
    """Экран заблокирован кнопкой питания (флаг в /run, сбрасывается при загрузке)."""
    try:
        return os.path.exists(LOCK_FLAG)
    except OSError:
        return False


def clear_lock():
    """Снять блокировку: вызывается по сигналу "on" с Mac."""
    try:
        if os.path.exists(LOCK_FLAG):
            os.unlink(LOCK_FLAG)
            log("блокировка снята (сигнал on с Mac)")
    except OSError as e:
        log("не могу снять блокировку: %s" % e)



def main():
    global last_mac_msg
    load_anim_state()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("0.0.0.0", SIGNAL_PORT))
    sock.settimeout(POLL)

    # Сторож стартует (перезапуск, загрузка) - экран должен быть включён:
    # иначе погашенный до перезапуска экран остался бы тёмным до касания.
    if is_blank():
        unblank()
        log("unblank (старт сторожа)")

    current_idle = None
    off_ignored = False
    mac_off = False        # дисплей MacBook погас -> держим экран планшета погашенным
    was_stream = False
    last_reset = time.time()
    last_video_check = 0.0
    prev_idle = None
    prev_blank = is_blank()
    cur_visible = None       # окно зеркала на текущем рабочем столе
    last_ws = 0.0

    while True:
        stream = streaming()

        # GNOME сам экран не гасит: единственный механизм гашения - этот
        # сторож. Иначе после разблокировки экран гаснет снова, потому что
        # счётчик простоя GNOME не сброшен, а наш таймер уже сброшен.
        if current_idle != 0:
            set_idle(0)
            set_no_dim()
            current_idle = 0

        if stream:
            hold_inhibit()
        else:
            release_inhibit()

        # Состояние окна AirPlay-зеркала: расширение zb-ws-watch@local
        # определяет, развёрнуто ли РЕАЛЬНОЕ окно uxplay на текущем
        # рабочем столе.  Опрос не чаще раза в 1 с.
        now = time.time()
        if now - last_ws > WS_CHECK:
            last_ws = now
            vis = uxplay_visible()
            if vis is not None:
                cur_visible = vis

        # Зеркало видно на текущем рабочем столе -> Mac управляет им,
        # KVM-мост на паузе, док GNOME спрятан.  Пользователь свайпнул на
        # рабочий стол Linux -> мост активен, док возвращается.
        # Если состояние неизвестно - не меняем ничего.
        visible = cur_visible if stream else False
        if cur_visible is not None:
            if visible:
                dock_hide()
            else:
                dock_show()
            set_kvm_pause(visible)

        try:
            data, _ = sock.recvfrom(64)
        except socket.timeout:
            data = None
        if data:
            msg = data.decode(errors="ignore").strip()
            if msg in ("on", "off", "hb on", "hb off"):
                if not mac_present():
                    log("Mac на связи: экран следует за сном дисплеев Mac")
                last_mac_msg = time.time()
            if msg == "off":
                # Дисплеи Mac погасли - гасим экран планшета синхронно,
                # в том числе во время трансляции.
                mac_off = True
                off_ignored = False
                if not is_blank():
                    blank()
                    log("blank (mac display off)")
            elif msg == "on":
                off_ignored = False
                mac_off = False
                clear_lock()
                if is_blank():
                    unblank()
                    last_reset = time.time()
                    reset_gnome_idle()
                    log("unblank (mac display on)")
            elif msg == "hb off" and not mac_off:
                # Heartbeat Mac: потерялся сигнал "off" - гасим вслед за Mac.
                mac_off = True
                if not is_blank():
                    blank()
                    log("blank (hb: дисплеи Mac спят, потерянный сигнал off)")
            elif msg == "hb on" and mac_off:
                # Heartbeat Mac: сигнал "on" мог потеряться, и экран остался
                # бы тёмным до конца сессии.  Восстанавливаем синхронизацию.
                mac_off = False
                if is_blank() and not locked():
                    unblank()
                    last_reset = time.time()
                    reset_gnome_idle()
                    log("unblank (hb: восстановлен потерянный сигнал on)")

        if stream:
            disable_animations()
            if locked() and not is_blank():
                blank()
                log("blank (экран заблокирован кнопкой питания)")
            if time.time() - last_video_check > NO_VIDEO_CHECK:
                last_video_check = time.time()
                if session_without_video():
                    cleanup_uxplay("session without video frames")
                    was_stream = False
                    last_reset = time.time()
                    prev_idle = None
                    prev_blank = is_blank()
                    continue
            was_stream = True
            # Во время трансляции экран живёт по тем же правилам, что и без
            # неё: гаснет по сигналу Mac и по простою, будится касанием и
            # сигналом "on".  Поэтому падаем в общий блок ниже.
        elif was_stream:
            was_stream = False
            off_ignored = False
            # Перезапуск uxplay нужен только после трансляции uxplay; окно
            # AirShow закрывается само.
            if stream_kind == "uxplay":
                cleanup_uxplay("stream ended, closing frozen window")
            last_reset = time.time()
            prev_idle = None
            prev_blank = is_blank()
            continue

        if locked():
            # Экран заблокирован кнопкой питания: не будим ни по касанию,
            # ни по таймеру. Снимают блокировку двойной тап, короткое
            # нажатие кнопки питания или сигнал "on" с Mac.
            if not is_blank():
                blank()
                log("blank (экран заблокирован кнопкой питания)")
            prev_idle = cached_idle
            prev_blank = is_blank()
            continue

        bl = is_blank()
        # При погашенном экране счётчик читаем каждый проход - реакция на
        # касание должна быть мгновенной; при включённом хватает кэша.
        idle = read_idle(force=bl)
        limit_ms = (IDLE_AC if ac_online() else IDLE_BATTERY) * 1000

        woke = False
        external_wake = prev_blank and not bl
        if external_wake:
            woke = True
        if idle is not None:
            if prev_idle is not None and idle + IDLE_DROP_MS < prev_idle:
                woke = True
            if idle < TOUCH_RESET_MS:
                woke = True

        if woke:
            last_reset = time.time()
            if external_wake:
                mac_off = False
                reset_gnome_idle()
                log("внешнее пробуждение (подсветка включена извне), счётчик сброшен")

        # prev_idle хранит сырое чтение: экстраполяция кэша не должна давать
        # ложных "вводов".
        prev_idle = cached_idle
        prev_blank = bl

        if bl:
            # Одиночное касание экран не будит: двойной тап обрабатывает
            # zb-doubletap.service, он сам включает подсветку.
            pass
        elif not stream and not mac_present():
            # Гасим по простою только когда планшет работает сам по себе.
            # Во время трансляции на экране зеркало Mac, и гасить его
            # бессмысленно: тогда экран гаснет только по сигналу "off"
            # (дисплей Mac уснул) и просыпается по касанию или "on".
            since_reset = int((time.time() - last_reset) * 1000)
            effective = since_reset if idle is None else min(idle, since_reset)
            if effective >= limit_ms:
                # Перед гашением перечитываем счётчик: кэш мог устареть, а
                # пользователь - коснуться экрана в последнюю секунду.
                fresh = read_idle(force=True)
                if fresh is not None:
                    since_reset = int((time.time() - last_reset) * 1000)
                    effective = min(fresh, since_reset)
                if effective >= limit_ms:
                    blank()
                    log("blank (idle %ds, limit %ds)"
                        % (effective // 1000, limit_ms // 1000))


if __name__ == "__main__":
    main()
