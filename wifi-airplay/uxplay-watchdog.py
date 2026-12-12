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

TIM_UID = 1001
TIM_ENV = ["XDG_RUNTIME_DIR=/run/user/%d" % TIM_UID,
           "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/%d/bus" % TIM_UID]
# Службы пользователя - каталоги cgroup его systemd: состояние читается из
# файлов, без запуска процессов.
USER_CGROUP = "/sys/fs/cgroup/user.slice/user-%d.slice/user@%d.service" % (TIM_UID, TIM_UID)
CLK_TCK = os.sysconf("SC_CLK_TCK")


def sh(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True).stdout


def as_tim(args):
    """Команда от имени zbuser БЕЗ su: su открывал PAM-сессию в logind на каждый
    вызов (~330 мс процессора в systemd/logind/dbus, раз в 2 с), setpriv
    только меняет uid/gid (~55 мс)."""
    return subprocess.run(["setpriv", "--reuid=%d" % TIM_UID, "--regid=%d" % TIM_UID,
                           "--init-groups", "env"] + TIM_ENV + args,
                          capture_output=True, text=True).stdout


def unit_cgroup(unit):
    """Каталог cgroup службы пользователя (app.slice или любой срез)."""
    for path in (os.path.join(USER_CGROUP, "app.slice", unit),
                 os.path.join(USER_CGROUP, "session.slice", unit),
                 os.path.join(USER_CGROUP, unit)):
        if os.path.isdir(path):
            return path
    return None


def unit_active(unit):
    """Служба работает = в её cgroup есть процессы (как systemctl is-active
    для Type=simple; остановленная/упавшая служба cgroup не имеет)."""
    path = unit_cgroup(unit)
    if not path:
        return False
    try:
        with open(os.path.join(path, "cgroup.events")) as f:
            return "populated 1" in f.read()
    except OSError:
        return False


def uxplay_pids():
    """pid процессов uxplay (обеих служб), как `ps -C uxplay`."""
    pids = []
    for unit in ("uxplay.service", "uxplay-wifi.service"):
        path = unit_cgroup(unit)
        if not path:
            continue
        try:
            with open(os.path.join(path, "cgroup.procs")) as f:
                candidates = [int(x) for x in f.read().split()]
        except (OSError, ValueError):
            continue
        for pid in candidates:
            try:
                with open("/proc/%d/comm" % pid) as f:
                    if f.read().strip() == "uxplay":
                        pids.append(pid)
            except OSError:
                pass
    return pids


def process_age(pid):
    """Возраст процесса в секундах (как ps -o etimes=)."""
    with open("/proc/%d/stat" % pid) as f:
        start_ticks = int(f.read().rsplit(")", 1)[1].split()[19])
    with open("/proc/uptime") as f:
        uptime = float(f.read().split()[0])
    return int(uptime - start_ticks / CLK_TCK)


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
    pids = uxplay_pids()
    if not pids:
        return False
    now = time.time()
    for pid in pids:
        try:
            etimes = process_age(pid)
        except (OSError, ValueError, IndexError):
            continue
        started = now - etimes
        if started < sock_mtime - 2:
            print("%s stale wayland client: uxplay age=%ds socket=%ds" % (
                time.strftime("%F %T"), etimes, int(now - sock_mtime)), flush=True)
            return True
    return False


def estab():
    """Число установленных TCP-соединений uxplay (как `ss -tnp | grep uxplay |
    grep -c ESTAB`), но из /proc: ss -p обходил все процессы системы."""
    inodes = set()
    for pid in uxplay_pids():
        fd_dir = "/proc/%d/fd" % pid
        try:
            fds = os.listdir(fd_dir)
        except OSError:
            continue
        for fd in fds:
            try:
                target = os.readlink(os.path.join(fd_dir, fd))
            except OSError:
                continue
            if target.startswith("socket:["):
                inodes.add(target[8:-1])
    if not inodes:
        return 0
    count = 0
    for table in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(table) as f:
                next(f)
                for line in f:
                    parts = line.split()
                    # st == 01 (ESTABLISHED), inode - 10-е поле
                    if len(parts) > 9 and parts[3] == "01" and parts[9] in inodes:
                        count += 1
        except OSError:
            pass
    return count


def uxplay_active():
    # 08.12.2026: сравниваем ТОЧНО.  Раньше было `"active" in ...`, а
    # systemctl is-active для остановленной службы печатает "inactive" -
    # подстрока "active" в нём есть, поэтому проверка всегда давала True.
    return unit_active("uxplay.service")


def wifi_mode():
    """True, пока работает приложение «ZB10S WiFi» (Wi-Fi-приёмник).

    В этом режиме основной USB-приёмник остановлен намеренно, а его порты
    на usb0 закрыты фильтром.  Сторож не должен поднимать его обратно:
    получатся два одновременно работающих uxplay и конфликт портов.
    """
    return unit_active("uxplay-wifi.service")


def restart(reason):
    if wifi_mode():
        print(time.strftime("%F %T ") + "uxplay restart skipped (Wi-Fi mode): " + reason,
              flush=True)
        return
    as_tim(["systemctl", "--user", "restart", "uxplay.service"])
    print(time.strftime("%F %T ") + "uxplay restarted: " + reason, flush=True)


def session_without_video():
    out = as_tim(["journalctl", "--user", "-u", "uxplay", "-n", "40", "--no-pager",
                  "-o", "short-iso"])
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
