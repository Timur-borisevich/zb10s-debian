#!/usr/bin/env python3
"""Печатает разделы из manifest.json в виде строк "имя<TAB>файл<TAB>первый LBA<TAB>размер".

Порядок фиксирован: idbloader, uboot, boot, rootfs — так их и надо заливать.
Использование: manifest-parts.py <manifest.json>
"""
import json
import sys

ORDER = [("idbloader", 0), ("uboot", 1), ("boot", 2), ("rootfs", 3)]


def main():
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
    rank = dict(ORDER)
    parts = sorted(data["partitions"], key=lambda p: rank.get(p["name"], 99))
    for p in parts:
        print("%s\t%s\t%d\t%d" % (p["name"], p["file"], p["first_lba"], p["size_bytes"]))


if __name__ == "__main__":
    main()
