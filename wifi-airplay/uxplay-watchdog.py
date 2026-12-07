#!/usr/bin/env python3
"""Keep UxPlay sessions clean on the ZB10S tablet.

Problems this fixes:
  * after the Mac disconnects, uxplay leaves its fullscreen waylandsink window
    open with the last mirrored frame;
  * a session opened after such a disconnect can end up with no video frames
    at all (the re-created pipeline never receives data).

Both are cured by restarting the uxplay user service:
  * once a session has ended and no AirPlay connection is left;
  * when a session has been running for a while without ever reaching the
    GStreamer video pipeline.

The service is never restarted while it is simply idle with no session.
"""
import os
import re
import subprocess
import time

IDLE_RESTART = 6      # seconds without ESTAB connections after a session
NO_VIDEO = 25         # seconds of session without "Begin streaming"
POLL = 2
SETTLE = 12           # seconds to wait after a restart

TIM_ENV = ("export XDG_RUNTIME_DIR=/run/user/1001 "
           "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus; ")


def sh(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True).stdout


def as_tim(cmd):
    return sh('su -s /bin/bash zbuser -c "%s%s"' % (TIM_ENV, cmd))


def stale_wayland():
    """True, если uxplay запущен ДО текущего сокета wayland-0.

    После перезапуска GNOME Shell сокет /run/user/1001/wayland-0
    пересоздаётся, а уже работающий uxplay держит старый (мёртвый) сокет -
    waylandsink не может создать поверхность, окно зеркала не появляется
    (и клиент не переподключается, потому что порт занят "живым" процессом).
    Тогда нужен перезапуск uxplay.
    """
    sock = "/run/user/1001/wayland-0"
    try:
        sock_mtime = os.path.getmtime(sock)
    except OSError:
        return False
    # pid uxplay и время его старта
    # ps -o etimes= -C uxplay -> возраст процесса в секундах.
    # Локаль планшета русская, lstart вида "Вс дек  6 02:09:00 2026"
    # strptime с "%a %b ..." не разбирает - используем etimes.
    out = sh("ps -o pid=,etimes= -C uxplay 2>/dev/null").strip()
    if not out:
        return False
    now = time.time()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        try:
            etimes = int(parts[1])
        except ValueError:
            continue
        started = now - etimes
        if started < sock_mtime - 2:
            print("%s stale wayland client: uxplay age=%ds socket=%ds" % (
                time.strftime("%F %T"), etimes, int(now - sock_mtime)), flush=True)
            return True
    return False


def estab():
    out = sh("ss -tnp 2>/dev/null | grep uxplay | grep -c ESTAB").strip()
    try:
        return int(out)
    except ValueError:
        return 0


def uxplay_active():
    return "active" in as_tim("systemctl --user is-active uxplay.service").strip()


def wifi_mode():
    """True, пока работает приложение «ZB10S WiFi» (Wi-Fi-приёмник).

    В этом режиме основной USB-приёмник остановлен намеренно, а его порты
    на usb0 закрыты фильтром.  Сторож не должен поднимать его обратно:
    получатся два одновременно работающих uxplay и конфликт портов.
    """
    return "active" in as_tim("systemctl --user is-active uxplay-wifi.service").strip()


def restart(reason):
    if wifi_mode():
        print(time.strftime("%F %T ") + "uxplay restart skipped (Wi-Fi mode): " + reason,
              flush=True)
        return
    as_tim("systemctl --user restart uxplay.service")
    print(time.strftime("%F %T ") + "uxplay restarted: " + reason, flush=True)


def session_without_video():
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


def main():
    had_session = False
    idle_since = None
    while True:
        if wifi_mode():
            # Wi-Fi-приёмник работает вместо основного: сессии считать
            # нельзя, иначе после возврата USB-режима сторож перезапустит
            # uxplay из-за сессии, которая была у Wi-Fi-приёмника.
            had_session = False
            idle_since = None
            time.sleep(POLL)
            continue
        if stale_wayland():
            if uxplay_active():
                restart("wayland socket changed, stale wayland client")
                time.sleep(SETTLE)
                continue
        n = estab()
        if n > 0:
            had_session = True
            idle_since = None
            if session_without_video():
                restart("session without video frames")
                had_session = False
                time.sleep(SETTLE)
                continue
        else:
            if had_session:
                if idle_since is None:
                    idle_since = time.time()
                elif time.time() - idle_since > IDLE_RESTART:
                    if uxplay_active():
                        restart("session ended, clearing frozen window")
                    had_session = False
                    idle_since = None
                    time.sleep(SETTLE)
                    continue
        time.sleep(POLL)


if __name__ == "__main__":
    main()
