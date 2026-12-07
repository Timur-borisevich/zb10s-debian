#!/usr/bin/env python3
"""Регулятор яркости подсветки по току батареи.

Порт Mac отдаёт планшету 500 мА (USB 2.0).  Подсветка на максимуме съедает
около 0,7 А, поэтому при зеркале батарея разряжается, хотя зарядник включён
(CHG_STS = CC/CV, вход зажат по току).  Служба держит яркость на уровне, при
котором разряд минимален, и поднимает её обратно, когда появляется запас.

Пороги: разряд сильнее 50 мА три замера подряд -> яркость на ступень ниже;
заряд сильнее 50 мА двенадцать замеров подряд -> на ступень выше.
"""
import time

BL = "/sys/class/backlight/backlight/brightness"
CUR = "/sys/class/power_supply/battery/current_now"
ONLINE = "/sys/class/power_supply/usb/online"

STEPS = [255, 200, 160, 128, 96, 64]     # 255 = максимум, 64 = нижний предел
POLL = 5
DOWN_COUNT = 3        # 15 с разряда -> вниз
UP_COUNT = 12         # 60 с заряда -> вверх
THRESHOLD = 50000     # мкА


def rd(path):
    try:
        with open(path) as fh:
            return int(fh.read().strip())
    except (OSError, ValueError):
        return None


def log(msg):
    print(time.strftime("%F %T ") + msg, flush=True)


def write_brightness(value):
    with open(BL, "w") as fh:
        fh.write(str(value))


def main():
    current = rd(BL) or STEPS[0]
    idx = min(range(len(STEPS)), key=lambda i: abs(STEPS[i] - current))
    neg = 0
    pos = 0
    log("старт: яркость %d, ступень %d" % (current, idx))
    while True:
        cur = rd(CUR)
        usb = rd(ONLINE)
        if cur is None or usb != 1:
            neg = 0
            pos = 0
            time.sleep(POLL)
            continue
        if cur < -THRESHOLD:
            neg += 1
            pos = 0
        elif cur > THRESHOLD:
            pos += 1
            neg = 0
        else:
            neg = 0
            pos = 0
        if neg >= DOWN_COUNT and idx < len(STEPS) - 1:
            idx += 1
            neg = 0
            write_brightness(STEPS[idx])
            log("разряд %d мА -> яркость %d" % (cur // 1000, STEPS[idx]))
        elif pos >= UP_COUNT and idx > 0:
            idx -= 1
            pos = 0
            write_brightness(STEPS[idx])
            log("заряд %d мА -> яркость %d" % (cur // 1000, STEPS[idx]))
        time.sleep(POLL)


if __name__ == "__main__":
    main()
