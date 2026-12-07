#!/usr/bin/env python3
"""Держит входной лимит тока PMIC RK817 на 1,5 А.

Регистр PMIC_CHRG_IN (0xE5), биты 2:0 = USB_ILIM_SEL:
  000 = 0,45 А   001 = 0,08 А   010 = 0,85 А   011 = 1,5 А
  100 = 1,75 А   101 = 2 А      110 = 2,5 А    111 = 3 А

Драйвер ядра выставляет 0,45 А (лимит USB 2.0), и при зеркале подсветка
съедает больше, чем приходит - батарея разряжается при подключённом кабеле.
Служба поднимает лимит до 1,5 А и возвращает его, если драйвер перезапишет
регистр (переподключение кабеля, смена типа зарядки).
"""
import subprocess
import time

BUS = "0"
ADDR = "0x20"
REG = "0xE5"
TARGET = 0x03          # 1,5 А
POLL = 20
ONLINE = "/sys/class/power_supply/usb/online"


def log(msg):
    print(time.strftime("%F %T ") + msg, flush=True)


def read_reg():
    out = subprocess.run(["i2cget", "-f", "-y", BUS, ADDR, REG],
                         capture_output=True, text=True).stdout.strip()
    try:
        return int(out, 16)
    except ValueError:
        return None


def usb_online():
    try:
        with open(ONLINE) as fh:
            return fh.read().strip() == "1"
    except OSError:
        return False


def main():
    while True:
        if usb_online():
            value = read_reg()
            if value is not None and (value & 0x07) != TARGET:
                new = (value & ~0x07) | TARGET
                subprocess.run(["i2cset", "-f", "-y", BUS, ADDR, REG, hex(new)],
                               check=False)
                log("лимит входа 0x%02x -> 0x%02x (1,5 А)" % (value, new))
        time.sleep(POLL)


if __name__ == "__main__":
    main()
