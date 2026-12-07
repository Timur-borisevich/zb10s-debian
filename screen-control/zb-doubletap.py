#!/usr/bin/env python3
"""Двойной тап по экрану ZB10S = разблокировка.

Одиночное касание экран не будит. Двойной тап снимает блокировку так же,
как короткое нажатие кнопки питания: удаляет /run/zb-screen-locked и
включает подсветку.

Правило (07.12.2026, после разбора реальных касаний):
  * сенсор gsl3673 отдаёт касания в РАЗНЫХ слотах (1, 2, 3) и с
    длительностью 0,35-0,45 с, поэтому прежние проверки "тап не длиннее
    0,35 с" и "нет сдвига" отбрасывали настоящие касания;
  * теперь условие одно: при погашенном (или заблокированном) экране два
    КАСАНИЯ ПОДРЯД с паузой между ними от 0,08 до 0,7 с. Нижняя граница
    отсекает одновременное касание двумя пальцами, верхняя - обычный
    двойной тап;
  * длительность и сдвиг пальца не учитываются: на погашенном экране
    случайно разблокировать нечем, а надёжность важнее строгости;
  * каждое касание при погашенном экране пишется в журнал.

Переменная окружения ZB_TOUCH_ONLY (через запятую) ограничивает список
устройств - нужна только для проверок.
"""
import os
import select
import time

import evdev
from evdev import ecodes

BACKLIGHT = "/sys/class/backlight/backlight/bl_power"
LOCK_FLAG = "/run/zb-screen-locked"

MIN_GAP_SEC = 0.08       # меньше - это два пальца одновременно, не двойной тап
MAX_GAP_SEC = 0.7        # пауза между касаниями двойного тапа
RESCAN_SEC = 30.0        # искать НОВЫЕ устройства (открытые не трогаем)

ABS_MT_SLOT = ecodes.ABS_MT_SLOT
ABS_MT_TRACKING_ID = ecodes.ABS_MT_TRACKING_ID
ABS_MT_POSITION_X = ecodes.ABS_MT_POSITION_X


def log(msg):
    print("doubletap: %s" % msg, flush=True)


def backlight_off():
    try:
        with open(BACKLIGHT) as fh:
            return fh.read().strip() == "1"
    except OSError:
        return False


def locked():
    return os.path.exists(LOCK_FLAG)


def needs_unlock():
    return locked() or backlight_off()


def unlock():
    try:
        if os.path.exists(LOCK_FLAG):
            os.unlink(LOCK_FLAG)
    except OSError as e:
        log("не могу удалить %s: %s" % (LOCK_FLAG, e))
    try:
        with open(BACKLIGHT, "w") as fh:
            fh.write("0")
    except OSError as e:
        log("не могу включить подсветку: %s" % e)
    log("двойной тап -> разблокировка")


def only_paths():
    raw = os.environ.get("ZB_TOUCH_ONLY", "").strip()
    if not raw:
        return None
    return {p.strip() for p in raw.split(",") if p.strip()}


def open_touch_devices(known):
    """Открыть сенсорные устройства, которых ещё нет в known (path -> dev)."""
    allowed = only_paths()
    for name in sorted(os.listdir("/dev/input")):
        if not name.startswith("event"):
            continue
        path = "/dev/input/" + name
        if path in known:
            continue
        if allowed is not None and path not in allowed:
            continue
        try:
            dev = evdev.InputDevice(path)
        except (OSError, PermissionError):
            continue
        try:
            abs_caps = dev.capabilities().get(ecodes.EV_ABS, [])
        except Exception:
            dev.close()
            continue
        codes = [c[0] if isinstance(c, tuple) else c for c in abs_caps]
        if ABS_MT_POSITION_X not in codes:
            dev.close()
            continue
        known[path] = dev
        log("сенсорное устройство: %s (%s)" % (dev.name, path))
    return known


def main():
    log("старт: двойной тап = разблокировка (пауза %.2f-%.2f с), "
        "одиночное касание экран не будит" % (MIN_GAP_SEC, MAX_GAP_SEC))
    devices = {}
    open_touch_devices(devices)
    last_scan = time.time()

    slots = {}          # слот -> время касания (для журнала)
    cur_slot = 0
    last_down_at = None
    events_seen = 0
    was_blank = False

    while True:
        now = time.time()
        if now - last_scan > RESCAN_SEC or not devices:
            open_touch_devices(devices)
            last_scan = now

        blank = needs_unlock()
        if blank and not was_blank:
            log("экран погашен - жду двойной тап (событий от сенсора: %d)"
                % events_seen)
        was_blank = blank

        try:
            ready, _, _ = select.select(list(devices.values()), [], [], 0.5)
        except (OSError, ValueError):
            for path, dev in list(devices.items()):
                try:
                    dev.close()
                except Exception:
                    pass
                devices.pop(path, None)
            last_scan = 0.0
            time.sleep(1.0)
            continue

        for dev in ready:
            try:
                events = list(dev.read())
            except (OSError, BlockingIOError):
                try:
                    dev.close()
                except Exception:
                    pass
                devices.pop(dev.path, None)
                last_scan = 0.0
                break

            for ev in events:
                events_seen += 1
                if ev.type != ecodes.EV_ABS:
                    continue
                if ev.code == ABS_MT_SLOT:
                    cur_slot = ev.value
                    continue
                if ev.code != ABS_MT_TRACKING_ID:
                    continue

                t = time.time()
                if ev.value >= 0:                     # палец коснулся
                    slots[cur_slot] = t
                    gap = None if last_down_at is None else t - last_down_at
                    if needs_unlock():
                        log("касание: слот=%d, пауза от предыдущего=%s"
                            % (cur_slot,
                               "нет" if gap is None else "%.2f с" % gap))
                    if (gap is not None and MIN_GAP_SEC <= gap <= MAX_GAP_SEC
                            and needs_unlock()):
                        log("двойной тап (пауза %.2f с) -> разблокировка"
                            % gap)
                        unlock()
                        last_down_at = None
                    else:
                        last_down_at = t
                else:                                 # палец отпущен
                    start = slots.pop(cur_slot, None)
                    if start is not None and needs_unlock():
                        log("отпущено: слот=%d, длительность %.2f с"
                            % (cur_slot, t - start))


if __name__ == "__main__":
    main()
