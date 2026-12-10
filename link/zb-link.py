#!/usr/bin/env python3
"""zb-link — единственный демон связи планшета ZB10S с ZB10S-Mac-Core (09.12.2026).

Что делает (всё по событиям, в простое спит на select(), 0 % CPU):

1. Виртуальные устройства ввода (uinput) для «треугольника управления»:
     "ZB10S Mac Pointer"  — абсолютный указатель (как планшет QEMU): ABS_X/ABS_Y
                            0..32767 на весь экран, кнопки, колесо (hi-res);
     "ZB10S Mac Keyboard" — клавиатура (коды evdev, раскладку EN/RU делает GNOME).
   Команды приходят от Mac по UDP 24806 ТОЛЬКО через интерфейс usb0
   (проверка IP_PKTINFO) — по Wi-Fi ввод подделать нельзя.

2. Рабочие столы: расширение GNOME zb-ws-watch@local при смене стола пишет
   /run/user/1001/zb-ws-event ("<idx> <x> <y> <w> <h>").  Демон ловит это
   через inotify и отправляет на Mac (192.168.7.1:24805) "WS <idx> <x> <y> <w> <h>".

3. Метрики: Mac раз в 3 с шлёт "S {json}" (память, диски, сеть, вентилятор,
   температуры).  Демон кладёт их в /run/zb10s/mac-stats.json
   и отвечает "T {json}" (батарея, зарядка, стол).

Протокол Mac -> планшет (ASCII, одна команда на датаграмму):
    A <x> <y>          абсолютная позиция, 0..32767 по ширине/высоте экрана
    B <code> <0|1>     кнопка мыши (BTN_LEFT=272, RIGHT=273, MIDDLE=274, SIDE=275, EXTRA=276)
    K <code> <0|1>     клавиша (код evdev)
    W <dv> <dh>        колесо в единицах hi-res (120 = один щелчок)
    R                  отпустить всё (выход управления с планшета)
    G <0|1>            перейти на стол AirPlay (0) / Linux (1) сочетанием Ctrl+Alt+Left / Ctrl+Alt+2
    Q                  запрос текущего стола (ответ "WS ...")
    S <json>           метрики Mac
"""

import ctypes
import base64
import json
import os
import select
import socket
import struct
import sys
import time

from evdev import AbsInfo, UInput, ecodes as e

MAC = ("192.168.7.1", 24805)
LISTEN_PORT = 24806
USB_IF = "usb0"
RUN_USER = "/run/user/1001"
WS_EVENT = "zb-ws-event"
WS_STATE_FILE = "/tmp/zb-current-ws"
POINTER_FILE = RUN_USER + "/zb-pointer-pos"
STATS_DIR = "/run/zb10s"
MAC_STATS = STATS_DIR + "/mac-stats.json"
ABS_MAX = 32767


def log(msg):
    sys.stdout.write(time.strftime("%H:%M:%S ") + msg + "\n")
    sys.stdout.flush()


# ---------------------------------------------------------------- uinput

KEYS = [k for k in range(1, 249) if k not in (e.KEY_RESERVED,)]
BUTTONS = [e.BTN_LEFT, e.BTN_RIGHT, e.BTN_MIDDLE, e.BTN_SIDE, e.BTN_EXTRA]

pointer = UInput(
    {
        e.EV_KEY: BUTTONS,
        e.EV_ABS: [
            (e.ABS_X, AbsInfo(0, 0, ABS_MAX, 0, 0, 0)),
            (e.ABS_Y, AbsInfo(0, 0, ABS_MAX, 0, 0, 0)),
        ],
        e.EV_REL: [e.REL_WHEEL, e.REL_HWHEEL, e.REL_WHEEL_HI_RES, e.REL_HWHEEL_HI_RES],
    },
    name="ZB10S Mac Pointer",
    vendor=0x1d6b, product=0x0201, version=1,
)
keyboard = UInput({e.EV_KEY: KEYS}, name="ZB10S Mac Keyboard",
                  vendor=0x1d6b, product=0x0202, version=1)

pressed_keys = set()
pressed_btns = set()
wheel_acc = [0, 0]


def release_all():
    for k in list(pressed_keys):
        keyboard.write(e.EV_KEY, k, 0)
    if pressed_keys:
        keyboard.syn()
    for b in list(pressed_btns):
        pointer.write(e.EV_KEY, b, 0)
    if pressed_btns:
        pointer.syn()
    pressed_keys.clear()
    pressed_btns.clear()


def tap_combo(*codes):
    for c in codes:
        keyboard.write(e.EV_KEY, c, 1)
        keyboard.syn()
    for c in reversed(codes):
        keyboard.write(e.EV_KEY, c, 0)
        keyboard.syn()


def handle_input(cmd, parts):
    if cmd == "A":
        x = max(0, min(ABS_MAX, int(parts[1])))
        y = max(0, min(ABS_MAX, int(parts[2])))
        pointer.write(e.EV_ABS, e.ABS_X, x)
        pointer.write(e.EV_ABS, e.ABS_Y, y)
        pointer.syn()
    elif cmd == "B":
        code, val = int(parts[1]), int(parts[2])
        if code in BUTTONS:
            pointer.write(e.EV_KEY, code, val)
            pointer.syn()
            (pressed_btns.add if val else pressed_btns.discard)(code)
    elif cmd == "K":
        code, val = int(parts[1]), int(parts[2])
        if 0 < code < 249:
            keyboard.write(e.EV_KEY, code, val)
            keyboard.syn()
            (pressed_keys.add if val else pressed_keys.discard)(code)
    elif cmd == "W":
        dv, dh = int(parts[1]), int(parts[2])
        if dv:
            pointer.write(e.EV_REL, e.REL_WHEEL_HI_RES, dv)
            wheel_acc[0] += dv
            notches = int(wheel_acc[0] / 120)
            if notches:
                pointer.write(e.EV_REL, e.REL_WHEEL, notches)
                wheel_acc[0] -= notches * 120
        if dh:
            pointer.write(e.EV_REL, e.REL_HWHEEL_HI_RES, dh)
            wheel_acc[1] += dh
            notches = int(wheel_acc[1] / 120)
            if notches:
                pointer.write(e.EV_REL, e.REL_HWHEEL, notches)
                wheel_acc[1] -= notches * 120
        pointer.syn()
    elif cmd == "R":
        release_all()
    elif cmd == "G":
        target = int(parts[1])
        cur = current_ws()[0]
        # Super+Home / Super+PageDown полноэкранное зеркало перехватывает,
        # Ctrl+Alt+... работают всегда (проверено 09.12.2026).
        if target == 0 and cur != 0:
            for _ in range(cur):
                tap_combo(e.KEY_LEFTCTRL, e.KEY_LEFTALT, e.KEY_LEFT)
        elif target == 1 and cur == 0:
            tap_combo(e.KEY_LEFTCTRL, e.KEY_LEFTALT, e.KEY_2)


# ---------------------------------------------------------------- состояние стола

def read(path, default=""):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def current_ws():
    """(idx, x, y, w, h) — последний известный стол и позиция указателя Linux."""
    ev = read(os.path.join(RUN_USER, WS_EVENT)).split()
    if len(ev) == 5:
        try:
            vals = [int(float(v)) for v in ev]
            # индекс свежее берём из файла поллинга расширения
            idx = read(WS_STATE_FILE)
            if idx.isdigit():
                vals[0] = int(idx)
            pos = read(POINTER_FILE).split(",")
            if len(pos) == 2:
                vals[1], vals[2] = int(pos[0]), int(pos[1])
            return tuple(vals)
        except ValueError:
            pass
    idx = read(WS_STATE_FILE)
    return (int(idx) if idx.isdigit() else 0, 640, 400, 1280, 800)


# ---------------------------------------------------------------- метрики планшета

def tablet_status():
    bat = "/sys/class/power_supply/battery/"
    return {
        "bat": int(read(bat + "capacity", "0") or 0),
        "status": read(bat + "status", "?"),
        "ws": current_ws()[0],
        "t": int(time.time()),
    }


def write_mac_stats(payload):
    os.makedirs(STATS_DIR, exist_ok=True)
    tmp = MAC_STATS + ".tmp"
    with open(tmp, "w") as f:
        f.write(payload)
    os.chmod(tmp, 0o644)
    os.replace(tmp, MAC_STATS)


# ---------------------------------------------------------------- inotify

libc = ctypes.CDLL("libc.so.6", use_errno=True)
IN_CLOSE_WRITE, IN_MOVED_TO, IN_CREATE = 0x8, 0x80, 0x100
IN_NONBLOCK, IN_CLOEXEC = 0o4000, 0o2000000

ino_fd = libc.inotify_init1(IN_NONBLOCK | IN_CLOEXEC)
watch_user = -1
watch_run = libc.inotify_add_watch(ino_fd, b"/run/user", IN_CREATE)


def ensure_user_watch():
    global watch_user
    if watch_user < 0 and os.path.isdir(RUN_USER):
        watch_user = libc.inotify_add_watch(ino_fd, RUN_USER.encode(),
                                            IN_CLOSE_WRITE | IN_MOVED_TO)
        log("слежу за %s/%s" % (RUN_USER, WS_EVENT))


CLIP_OUT = RUN_USER + "/zb-clip-out"   # Linux -> Mac (пишет расширение GNOME)
CLIP_IN = RUN_USER + "/zb-clip-in"     # Mac -> Linux (читает расширение GNOME)
clip_pending = False


def read_inotify():
    """True, если среди событий есть zb-ws-event (zb-clip-out - флаг clip_pending)."""
    global watch_user, clip_pending
    hit = False
    try:
        buf = os.read(ino_fd, 8192)
    except BlockingIOError:
        return False
    i = 0
    while i + 16 <= len(buf):
        wd, mask, _cookie, ln = struct.unpack_from("iIII", buf, i)
        name = buf[i + 16:i + 16 + ln].split(b"\0", 1)[0].decode(errors="ignore")
        i += 16 + ln
        if wd == watch_run and name == "1001":
            watch_user = -1
            ensure_user_watch()
        elif wd == watch_user and name == WS_EVENT:
            hit = True
        elif wd == watch_user and name == "zb-clip-out":
            clip_pending = True
        if mask & 0x8000:  # IN_IGNORED: каталог пропал (выход из сессии)
            if wd == watch_user:
                watch_user = -1
    return hit


# ---------------------------------------------------------------- сеть

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
sock.setsockopt(socket.IPPROTO_IP, socket.IP_PKTINFO, 1)
sock.bind(("0.0.0.0", LISTEN_PORT))


def send_mac(msg):
    try:
        sock.sendto(msg.encode(), MAC)
    except OSError:
        pass  # USB-сеть лежит - Mac всё равно не слушает


def clip_to_mac():
    """Буфер обмена Linux -> Mac: «C <base64 utf-8>»."""
    try:
        with open(CLIP_OUT, "rb") as f:
            data = f.read(40001)
    except OSError:
        return
    if data and len(data) <= 40000:
        send_mac("C " + base64.b64encode(data).decode())


def clip_from_mac(b64):
    """Буфер обмена Mac -> Linux: файл для расширения GNOME (атомарно)."""
    data = base64.b64decode(b64)
    tmp = CLIP_IN + ".tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.chown(tmp, 1001, 1001)
    os.chmod(tmp, 0o600)
    os.replace(tmp, CLIP_IN)


def send_ws():
    idx, x, y, w, h = current_ws()
    send_mac("WS %d %d %d %d %d" % (idx, x, y, w, h))
    return idx


def recv_from_usb():
    data, anc, _flags, addr = sock.recvmsg(65535, socket.CMSG_SPACE(12))
    ifname = "?"
    for level, ctype, cdata in anc:
        if level == socket.IPPROTO_IP and ctype == socket.IP_PKTINFO:
            ifindex = struct.unpack_from("i", cdata)[0]
            try:
                ifname = socket.if_indextoname(ifindex)
            except OSError:
                pass
    return data, ifname, addr


def main():
    global clip_pending
    ensure_user_watch()
    log("zb-link запущен: uinput готов, UDP %d (только %s)" % (LISTEN_PORT, USB_IF))
    send_mac("HELLO")
    last_ws = None
    while True:
        r, _, _ = select.select([sock, ino_fd], [], [])
        if ino_fd in r and read_inotify():
            idx = send_ws()
            if idx != last_ws:
                log("стол %s -> %s" % (last_ws, idx))
                last_ws = idx
        if clip_pending:
            clip_pending = False
            clip_to_mac()
        if sock in r:
            try:
                data, ifname, addr = recv_from_usb()
            except OSError:
                continue
            if ifname != USB_IF:
                continue  # чужой интерфейс (Wi-Fi) - игнор
            text = data.decode(errors="ignore")
            cmd = text[:1]
            try:
                if cmd == "S":
                    write_mac_stats(text[2:])
                    send_mac("T " + json.dumps(tablet_status()))
                elif cmd == "C":
                    clip_from_mac(text[2:])
                elif cmd == "Q":
                    send_ws()
                    send_mac("T " + json.dumps(tablet_status()))
                else:
                    handle_input(cmd, text.split())
            except (ValueError, IndexError, OSError) as exc:
                log("плохая команда %r: %s" % (text[:40], exc))


if __name__ == "__main__":
    try:
        main()
    finally:
        release_all()
