#!/usr/bin/env python3
"""Тач планшета -> macOS, пока на экране AirPlay-стол (10.12.2026).

Касания сенсора gsl3673 читаются БЕЗ захвата (GNOME их тоже получает:
жесты тремя пальцами для смены стола работают как раньше) и, только когда
окно uxplay развёрнуто на текущем столе планшета и экран включён,
переводятся в команды указателя для ядра Mac (UDP 24805, «PT ...»):

  * тап              -> щелчок (двойной тап = двойной щелчок, счёт на Mac);
  * долгое нажатие   -> правый щелчок (0,55 с без сдвига);
  * ведение пальцем  -> перетаскивание (нажатие в точке касания);
  * два пальца       -> прокрутка (в пикселях, «естественная»);
  * три и больше     -> ничего (это жесты GNOME).

Координаты нормированы 0..1 по экрану планшета, Mac пересчитывает их в
точки AirPlay-дисплея.  Адрес Mac - собеседник установленного соединения
uxplay (USB 192.168.7.1 или Wi-Fi), поэтому работает и по кабелю, и по
Wi-Fi.  На столах Linux, при погашенном/заблокированном экране и без
трансляции демон молчит.
"""
import os
import select
import socket
import subprocess
import time

import evdev
from evdev import ecodes

MAC_PORT = 24805
UXPLAY_VISIBLE = "/run/user/1001/zb-uxplay-visible"
BACKLIGHT = "/sys/class/backlight/backlight/bl_power"
LOCK_FLAG = "/run/zb-screen-locked"
SCREEN_W, SCREEN_H = 1280.0, 800.0   # для порогов в пикселях

LONG_PRESS_S = 0.55
DRAG_PX = 12.0
SCROLL_GAIN = 1.6

log_t = 0.0


def log(msg):
    print("zb-touch-mac: %s" % msg, flush=True)


def read(path, default=""):
    try:
        with open(path) as fh:
            return fh.read().strip()
    except OSError:
        return default


class Env:
    """Кэш условий: виден ли AirPlay, адрес Mac, поворот экрана."""

    def __init__(self):
        self.t_state = 0.0
        self.t_peer = 0.0
        self.t_rot = 0.0
        self.active = False
        self.peer = None
        self.rot = 0

    def _peer(self):
        try:
            out = subprocess.run(["ss", "-tnpH", "state", "established"],
                                 capture_output=True, text=True, timeout=2).stdout
        except (OSError, subprocess.SubprocessError):
            return None
        for line in out.splitlines():
            if "uxplay" not in line:
                continue
            f = line.split()
            if len(f) >= 4:
                ip = f[3].rsplit(":", 1)[0].strip("[]")
                if ip.startswith("::ffff:"):
                    ip = ip[7:]
                if ip.count(".") == 3:
                    return ip
        return None

    def _rot(self):
        try:
            out = subprocess.run(
                ["runuser", "-u", "zbuser", "--", "env", "XDG_RUNTIME_DIR=/run/user/1001",
                 "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus", "/usr/local/bin/zb-transform"],
                capture_output=True, text=True, timeout=3).stdout.strip()
            return int(out) if out.isdigit() else self.rot
        except (OSError, subprocess.SubprocessError):
            return self.rot

    def update(self, now):
        if now - self.t_state >= 0.4:
            self.t_state = now
            was = self.active
            self.active = (read(UXPLAY_VISIBLE) == "1" and read(BACKLIGHT, "0") == "0"
                           and not os.path.exists(LOCK_FLAG))
            if self.active and (not was or now - self.t_peer >= 5):
                self.t_peer = now
                self.peer = self._peer()
            if self.active and (not was or now - self.t_rot >= 5):
                self.t_rot = now
                self.rot = self._rot()
            if self.active and not self.peer:
                self.active = False
            if was != self.active:
                log("AirPlay-стол %s (Mac %s, поворот %d)" % (
                    "активен - тач идёт на Mac" if self.active else "не активен", self.peer, self.rot))
        return self.active


def find_touch():
    for path in evdev.list_devices():
        d = evdev.InputDevice(path)
        if d.name.startswith("gsl3673"):
            return d
    return None


def main():
    dev = find_touch()
    if dev is None:
        log("сенсор gsl3673 не найден")
        time.sleep(30)
        return
    ax = dev.absinfo(ecodes.ABS_MT_POSITION_X)
    ay = dev.absinfo(ecodes.ABS_MT_POSITION_Y)
    log("сенсор %s (%dx%d), UDP %d" % (dev.path, ax.max, ay.max, MAC_PORT))
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    env = Env()

    slots = {}          # slot -> [x, y] (сырые), только активные
    cur = 0
    state = "idle"
    t0 = 0.0
    p0 = (0.0, 0.0)
    last_c = None
    acc = [0.0, 0.0]

    def norm(raw):
        # поворот 0 (замер по углам 10.12.2026): длинная ось сенсора Y
        # (0..1280) - это X экрана слева направо, короткая X (0..800) - Y
        # экрана сверху вниз; начало в левом верхнем углу.
        u = raw[1] / float(ay.max or 1)
        v = raw[0] / float(ax.max or 1)
        r = env.rot
        if r == 2:
            u, v = 1 - u, 1 - v
        elif r == 1:
            u, v = 1 - v, u
        elif r == 3:
            u, v = v, 1 - u
        return (min(max(u, 0.0), 1.0), min(max(v, 0.0), 1.0))

    def send(msg):
        if env.peer:
            try:
                sock.sendto(msg.encode(), (env.peer, MAC_PORT))
            except OSError:
                pass

    def pt(cmd, p):
        send("PT %s %.5f %.5f" % (cmd, p[0], p[1]))

    def centroid():
        pts = [norm(v) for v in slots.values()]
        return (sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts))

    def frame(now):
        nonlocal state, t0, p0, last_c, acc
        n = len(slots)
        if state == "idle":
            if n == 0:
                return
            if not env.update(now):
                state = "ignore"
                return
            if n == 1:
                state, t0 = "pending", now
                raw = next(iter(slots.values()))
                p0 = norm(raw)
                if os.path.exists("/run/zb-touch-debug"):
                    log("касание: сырое %d,%d -> %.2f,%.2f" % (raw[0], raw[1], p0[0], p0[1]))
                pt("m", p0)
            elif n == 2:
                state, last_c, acc = "scroll", centroid(), [0.0, 0.0]
            else:
                state = "ignore"
            return
        if state == "pending":
            if n == 0:
                pt("c", p0)
                state = "idle"
            elif n == 2:
                state, last_c, acc = "scroll", centroid(), [0.0, 0.0]
            elif n >= 3:
                state = "ignore"
            else:
                p = norm(next(iter(slots.values())))
                if abs(p[0] - p0[0]) * SCREEN_W > DRAG_PX or abs(p[1] - p0[1]) * SCREEN_H > DRAG_PX:
                    pt("d", p0)
                    pt("m", p)
                    state = "drag"
            return
        if state == "drag":
            if n == 0:
                pt("u", p0)
                state = "idle"
            elif n == 1:
                p0 = norm(next(iter(slots.values())))
                pt("m", p0)
            else:
                pt("u", p0)
                state = "ignore"
            return
        if state == "scroll":
            if n == 0:
                state = "idle"
            elif n == 2:
                c = centroid()
                acc[0] += (c[0] - last_c[0]) * SCREEN_W * SCROLL_GAIN
                acc[1] += (c[1] - last_c[1]) * SCREEN_H * SCROLL_GAIN
                last_c = c
                dx, dy = int(acc[0]), int(acc[1])
                if dx or dy:
                    acc[0] -= dx
                    acc[1] -= dy
                    send("PT s %d %d" % (dx, dy))
            elif n >= 3:
                state = "ignore"
            return
        # ignore / held: ждём, пока отпустят все пальцы
        if n == 0:
            state = "idle"

    fd = dev.fd
    while True:
        timeout = 0.05 if state == "pending" else None
        r, _, _ = select.select([fd], [], [], timeout)
        now = time.monotonic()
        if state == "pending" and now - t0 >= LONG_PRESS_S:
            pt("r", p0)
            state = "held"
        if not r:
            continue
        try:
            events = dev.read()
        except OSError:
            log("сенсор пропал - перезапуск")
            return
        for ev in events:
            if ev.type == ecodes.EV_ABS:
                if ev.code == ecodes.ABS_MT_SLOT:
                    cur = ev.value
                elif ev.code == ecodes.ABS_MT_TRACKING_ID:
                    if ev.value < 0:
                        slots.pop(cur, None)
                    else:
                        slots[cur] = [0, 0]
                elif ev.code == ecodes.ABS_MT_POSITION_X and cur in slots:
                    slots[cur][0] = ev.value
                elif ev.code == ecodes.ABS_MT_POSITION_Y and cur in slots:
                    slots[cur][1] = ev.value
            elif ev.type == ecodes.EV_SYN and ev.code == ecodes.SYN_REPORT:
                frame(now)


if __name__ == "__main__":
    main()
