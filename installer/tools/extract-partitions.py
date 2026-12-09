#!/usr/bin/env python3
"""Извлечение разделов из полного образа mmcblk2 (склеенные gzip-чанки).

Читает поток один раз, разбирает GPT из первых секторов и пишет:
  idbloader.img  — p1 (сырой)
  uboot.img      — p2 (сырой)
  boot.img       — p3 (сырой)
  rootfs.img.gz  — p4 (сжатый gzip; сырой размер = размер раздела)
Плюс manifest.json с точными LBA и sha256 сырых данных.

Использование: extract-partitions.py <каталог-с-чанками> <каталог-вывода>
"""
import gzip
import hashlib
import json
import os
import struct
import subprocess
import sys

SECTOR = 512
BLOCK = 1 << 22  # 4 МБ


def gpt_ranges(head):
    """Разбор GPT из первых байт образа. Возвращает список (имя, first_lba, last_lba)."""
    if head[512:520] != b"EFI PART":
        raise SystemExit("GPT не найден (нет сигнатуры EFI PART в LBA1)")
    part_lba, = struct.unpack_from("<Q", head, 512 + 72)
    num, = struct.unpack_from("<I", head, 512 + 80)
    size, = struct.unpack_from("<I", head, 512 + 84)
    out = []
    base = part_lba * SECTOR
    for i in range(num):
        off = base + i * size
        if off + size > len(head):
            break
        entry = head[off:off + size]
        first, last = struct.unpack_from("<QQ", entry, 32)
        if first == 0 and last == 0:
            continue
        name = entry[56:56 + 72].decode("utf-16-le", "replace").rstrip("\x00")
        out.append((name, first, last))
    return out


def main():
    src = sys.argv[1]
    dst = sys.argv[2]
    os.makedirs(dst, exist_ok=True)

    chunks = sorted(
        (f for f in os.listdir(src) if f.startswith("chunk-") and f.endswith(".gz")),
        key=lambda f: int(f[6:-3]),
    )
    zst = sorted(f for f in os.listdir(src) if f.endswith(".img.zst"))
    if not chunks and not zst:
        raise SystemExit("ни чанков chunk-*.gz, ни образа *.img.zst в %s" % src)

    def raw_stream():
        if zst:
            # образ одним файлом zstd (снимается zstd -T4 на планшете, 09.12.2026)
            proc = subprocess.Popen(["zstd", "-dc", os.path.join(src, zst[0])], stdout=subprocess.PIPE)
            while True:
                data = proc.stdout.read(BLOCK)
                if not data:
                    break
                yield data
            if proc.wait() != 0:
                raise SystemExit("zstd: ошибка распаковки")
            return
        for name in chunks:
            with gzip.open(os.path.join(src, name), "rb") as gz:
                while True:
                    data = gz.read(BLOCK)
                    if not data:
                        break
                    yield data

    # первый проход по голове: GPT в первых 128 КБ
    stream = raw_stream()
    head = b""
    for data in stream:
        head += data
        if len(head) >= 128 * 1024:
            break

    parts = gpt_ranges(head)
    print("GPT: %d разделов" % len(parts))
    for name, first, last in parts:
        print("  %-12s LBA %d..%d  (%d байт, старт %d)" % (
            name, first, last, (last - first + 1) * SECTOR, first * SECTOR))

    wanted = {}
    for name, first, last in parts:
        low = name.lower()
        if "idbloader" in low:
            key = "idbloader"
        elif "uboot" in low:
            key = "uboot"
        elif low == "boot":
            key = "boot"
        elif "rootfs" in low or "root" in low:
            key = "rootfs"
        else:
            continue
        wanted[key] = (first, last)
    missing = {"idbloader", "uboot", "boot", "rootfs"} - set(wanted)
    if missing:
        raise SystemExit("в GPT нет разделов: %s" % ", ".join(sorted(missing)))

    targets = []
    for key, (first, last) in wanted.items():
        start = first * SECTOR
        end = (last + 1) * SECTOR
        targets.append({"key": key, "start": start, "end": end, "hash": hashlib.sha256()})

    handles = {}
    for t in targets:
        if t["key"] == "rootfs":
            path = os.path.join(dst, "rootfs.img.gz")
            fh = open(path, "wb")
            gz = subprocess.Popen(["gzip", "-6", "-c"], stdin=subprocess.PIPE, stdout=fh)
            t["sink"] = gz.stdin
            t["gz"] = gz
            t["file"] = fh
            t["path"] = path
        else:
            path = os.path.join(dst, t["key"] + ".img")
            t["sink"] = open(path, "wb")
            t["path"] = path

    # второй проход: пишем нужные диапазоны
    pos = len(head)
    head_used = head
    for t in targets:
        # данные из head, если диапазон попадает в уже прочитанную голову
        lo = max(t["start"], 0)
        hi = min(t["end"], len(head_used))
        if lo < hi:
            piece = head_used[lo:hi]
            t["sink"].write(piece)
            t["hash"].update(piece)

    for data in stream:
        block_start = pos
        block_end = pos + len(data)
        for t in targets:
            lo = max(t["start"], block_start)
            hi = min(t["end"], block_end)
            if lo < hi:
                piece = data[lo - block_start:hi - block_start]
                t["sink"].write(piece)
                t["hash"].update(piece)
        pos = block_end
        if pos % (1 << 30) < BLOCK:
            print("  ... %d ГБ обработано" % (pos >> 30), flush=True)

    manifest = {"source": os.path.abspath(src), "chunks": chunks or zst,
                "disk_bytes": pos, "sector": SECTOR, "partitions": []}
    for t in targets:
        if t["key"] == "rootfs":
            t["sink"].close()
            t["gz"].wait()
            t["file"].close()
            size_raw = t["end"] - t["start"]
        else:
            t["sink"].close()
            size_raw = os.path.getsize(t["path"])
        first = t["start"] // SECTOR
        last = t["end"] // SECTOR - 1
        manifest["partitions"].append({
            "name": t["key"],
            "file": os.path.basename(t["path"]),
            "first_lba": first,
            "last_lba": last,
            "start_bytes": t["start"],
            "size_bytes": size_raw,
            "sha256_raw": t["hash"].hexdigest(),
        })
        print("%-10s %s  LBA %d..%d  %d байт  sha256 %s" % (
            t["key"], os.path.basename(t["path"]), first, last, size_raw,
            t["hash"].hexdigest()[:16]))

    with open(os.path.join(dst, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print("готово, всего сырых байт: %d" % pos)


if __name__ == "__main__":
    main()
