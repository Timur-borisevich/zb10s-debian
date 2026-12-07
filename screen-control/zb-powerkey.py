#!/usr/bin/env python3
"""Кнопка питания ZB10S.

  короткое нажатие  -> блокировка / разблокировка экрана
  долгое (>= 1.5 с) -> меню питания (выключить / перезагрузить / выйти)

Меню рисует zenity в сессии пользователя zbuser (Wayland). Через расширение
GNOME открыть штатный диалог не вышло: org.gnome.Shell.Eval отключён,
systemActions.activatePowerOff() в этой сборке не экспортируется, а оболочка
не перечитывает модуль расширения после правки файла.

Сон (suspend) в меню намеренно НЕ добавлен: усыпление планшета обрывает
USB-гаджет и adb, а автоматически разбудить его с Mac нечем.

Блокировка = флаг /run/zb-screen-locked + погашенная подсветка (bl_power=1).
Пока флаг есть, сторож экрана (zb-screen-guard.py) экран не будит: ни по
одиночному касанию, ни по активной трансляции AirPlay. Снимают флаг:
двойной тап, короткое нажатие кнопки питания, сигнал "on" с Mac.

Учёт нажатий идёт ПО УСТРОЙСТВАМ: у планшета несколько источников KEY_POWER
(rk809 pwrkey, bt-powerkey, плюс uinput при проверках).
"""
import os
import select
import subprocess
import threading
import time

import evdev
from evdev import ecodes

BACKLIGHT = "/sys/class/backlight/backlight/bl_power"
LOCK_FLAG = "/run/zb-screen-locked"

LONG_SEC = 1.5          # удержание, после которого показываем меню питания
RESCAN_SEC = 10.0       # пересканировать устройства (uinput, горячее подключение)
MENU_TIMEOUT_SEC = 90   # диалог сам закроется, если его не трогают

RUN_AS_TIM = [
    "setpriv", "--reuid=1001", "--regid=1001", "--clear-groups",
    "env", "HOME=/home/zbuser", "XDG_RUNTIME_DIR=/run/user/1001",
    "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus",
    "WAYLAND_DISPLAY=wayland-0", "GDK_BACKEND=wayland",
]

BTN_POWEROFF = "Выключить"
BTN_REBOOT = "Перезагрузить"
BTN_LOGOUT = "Выйти из системы"

_menu_lock = threading.Lock()
_menu_open = False


def log(msg):
    print("powerkey: %s" % msg, flush=True)


def backlight_off():
    try:
        with open(BACKLIGHT) as fh:
            return fh.read().strip() == "1"
    except OSError:
        return False


def write_backlight(value):
    try:
        with open(BACKLIGHT, "w") as fh:
            fh.write(value)
    except OSError as e:
        log("не могу записать %s: %s" % (BACKLIGHT, e))


def locked():
    return os.path.exists(LOCK_FLAG)


def lock():
    try:
        with open(LOCK_FLAG, "w") as fh:
            fh.write("1\n")
    except OSError as e:
        log("не могу создать %s: %s" % (LOCK_FLAG, e))
        return
    write_backlight("1")
    log("блокировка: экран погашен")


def unlock():
    try:
        if os.path.exists(LOCK_FLAG):
            os.unlink(LOCK_FLAG)
    except OSError as e:
        log("не могу удалить %s: %s" % (LOCK_FLAG, e))
    write_backlight("0")
    log("разблокировка: экран включён")


def toggle():
    if locked() or backlight_off():
        unlock()
    else:
        lock()


def _run_action(action):
    if action == "poweroff":
        log("выполняю: systemctl poweroff")
        subprocess.run(["systemctl", "poweroff"])
    elif action == "reboot":
        log("выполняю: systemctl reboot")
        subprocess.run(["systemctl", "reboot"])
    elif action == "logout":
        log("выполняю: gnome-session-quit --logout --no-prompt")
        subprocess.run(RUN_AS_TIM + ["gnome-session-quit", "--logout",
                                     "--no-prompt"])


def _menu_worker():
    """Показывает ШТАТНЫЙ диалог GNOME (gnome-session-quit).

    Раньше здесь было самописное меню на zenity: штатный диалог убрали мы
    сами (logind HandlePowerKey*=ignore + gsd-power power-button-action =
    'nothing'), потому что короткое нажатие в GNOME - это сон, а сон рвёт
    USB-гаджет и adb.  Теперь долгое нажатие снова открывает штатный диалог.
    """
    global _menu_open
    cmd = RUN_AS_TIM + ["gnome-session-quit", "--power-off"]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True,
                             timeout=MENU_TIMEOUT_SEC)
    except subprocess.TimeoutExpired:
        log("диалог закрыт по таймауту")
        return
    except OSError as e:
        log("не могу запустить gnome-session-quit: %s" % e)
        return
    finally:
        with _menu_lock:
            _menu_open = False

    log("штатный диалог GNOME: код возврата %d, stderr: %s"
        % (res.returncode, (res.stderr or "").strip()[:200]))


def request_power_menu():
    """Показать меню питания. Экран при этом включается: на погашенном
    дисплее диалог не виден."""
    global _menu_open
    with _menu_lock:
        if _menu_open:
            log("меню уже открыто")
            return
        _menu_open = True
    if locked() or backlight_off():
        unlock()
    log("показываю штатный диалог питания GNOME")
    threading.Thread(target=_menu_worker, daemon=True).start()


def power_devices():
    """Устройства ввода, у которых есть KEY_POWER."""
    found = []
    for name in sorted(os.listdir("/dev/input")):
        if not name.startswith("event"):
            continue
        path = "/dev/input/" + name
        try:
            dev = evdev.InputDevice(path)
        except (OSError, PermissionError):
            continue
        try:
            caps = dev.capabilities().get(ecodes.EV_KEY, [])
        except Exception:
            dev.close()
            continue
        if ecodes.KEY_POWER in caps:
            found.append(dev)
        else:
            dev.close()
    return found


def main():
    log("старт: короткое нажатие = блокировка/разблокировка, "
        "долгое >= %.1f с = меню питания" % LONG_SEC)
    devices = []
    last_scan = 0.0
    held = {}        # путь устройства -> время нажатия
    fired = set()    # устройства, по которым меню уже показано

    while True:
        now = time.time()
        if now - last_scan > RESCAN_SEC or not devices:
            for dev in devices:
                dev.close()
            devices = power_devices()
            last_scan = now
            paths = {d.path for d in devices}
            for gone in [p for p in held if p not in paths]:
                held.pop(gone, None)
                fired.discard(gone)
            if devices:
                log("устройства с KEY_POWER: %s"
                    % ", ".join(d.name for d in devices))

        timeout = 0.2
        if held:
            earliest = min(held.values())
            timeout = max(0.0, LONG_SEC - (time.time() - earliest))
        try:
            ready, _, _ = select.select(devices, [], [], timeout)
        except (OSError, ValueError):
            devices = []
            last_scan = 0.0
            time.sleep(1.0)
            continue

        for dev in ready:
            try:
                # list() обязателен: evdev.read() - генератор, исключение
                # при отключении устройства вылетает уже при обходе.
                events = list(dev.read())
            except (OSError, BlockingIOError):
                devices = []
                last_scan = 0.0
                break
            for ev in events:
                if ev.type != ecodes.EV_KEY or ev.code != ecodes.KEY_POWER:
                    continue
                if ev.value == 1:            # нажата
                    if dev.path not in held:
                        held[dev.path] = time.time()
                        log("нажата кнопка питания (%s)" % dev.name)
                elif ev.value == 0:          # отпущена
                    start = held.pop(dev.path, None)
                    if start is None:
                        continue
                    dur = time.time() - start
                    if dev.path in fired:
                        fired.discard(dev.path)
                        log("отпущена после долгого нажатия (%.2f с, %s)"
                            % (dur, dev.name))
                    elif dur < LONG_SEC:
                        log("короткое нажатие %.2f с (%s)" % (dur, dev.name))
                        toggle()
                    else:
                        log("нажатие %.2f с (%s) - меню уже показано"
                            % (dur, dev.name))
                # value == 2 (автоповтор) игнорируем

        for path, start in list(held.items()):
            if path in fired:
                continue
            if time.time() - start >= LONG_SEC:
                fired.add(path)
                log("долгое нажатие (%.1f с) - открываю меню питания"
                    % (time.time() - start))
                request_power_menu()


if __name__ == "__main__":
    main()
