#!/bin/bash
# get-loader.sh — собрать загрузчик RK3562 (MiniLoaderAll) для режима Maskrom.
#
# В образе full-image-20261208 загрузчика нет: там только разделы idbloader и
# uboot. Чтобы rkdeveloptool db заработал из Maskrom, нужен отдельный файл
# загрузчика. Официального готового rk3562_spl_loader_*.bin в rkbin нет, но его
# можно собрать штатным инструментом rkbin — boot_merger — из компонентов:
#   ddr (FlashData) + spl (FlashBoot) + usbplug (CODE472).
#
# boot_merger — статический бинарник Linux x86-64, поэтому на macOS он
# запускается в контейнере (docker, --platform linux/amd64), либо скрипт
# можно выполнить на любой Linux-машине x86-64.
#
# Результат: images/loader/rk3562_loader_v1.10.108.bin
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$HERE/images/loader"
WORK="${TMPDIR:-/tmp}/rk3562-loader-build"
RAW="https://raw.githubusercontent.com/rockchip-linux/rkbin/master"

log()  { printf '%s\n' "$*"; }
warn() { printf 'ВНИМАНИЕ: %s\n' "$*" >&2; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

log "== Скачиваю компоненты rkbin =="
rm -rf "$WORK"
mkdir -p "$WORK/bin/rk35"

fetch() { curl -fsSL -o "$2" "$1" || die "не скачал $1"; }

fetch "$RAW/tools/boot_merger"                       "$WORK/boot_merger"
fetch "$RAW/tools/config.ini"                        "$WORK/config.ini"
fetch "$RAW/tools/setting.ini"                       "$WORK/setting.ini"
fetch "$RAW/RKBOOT/RK3562MINIALL.ini"                "$WORK/RK3562MINIALL.ini"
fetch "$RAW/bin/rk35/rk3562_ddr_1332MHz_v1.10.bin"   "$WORK/bin/rk35/rk3562_ddr_1332MHz_v1.10.bin"
fetch "$RAW/bin/rk35/rk3562_spl_v1.08.bin"           "$WORK/bin/rk35/rk3562_spl_v1.08.bin"
fetch "$RAW/bin/rk35/rk3562_usbplug_v1.04.bin"       "$WORK/bin/rk35/rk3562_usbplug_v1.04.bin"
chmod +x "$WORK/boot_merger"

log "== Собираю загрузчик =="
if [ "$(uname -s)" = "Linux" ] && [ "$(uname -m)" = "x86_64" ]; then
  (cd "$WORK" && ./boot_merger RK3562MINIALL.ini)
elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  log "  boot_merger — Linux x86-64, запускаю в контейнере"
  docker run --rm --platform linux/amd64 -v "$WORK:/work" -w /work \
    debian:bookworm-slim ./boot_merger RK3562MINIALL.ini
else
  warn "нет ни Linux x86-64, ни запущенного Docker."
  warn "Запустите этот скрипт на Linux-машине x86-64 или поднимите Docker Desktop."
  die "сборка не выполнена (компоненты уже скачаны в $WORK)"
fi

BUILT="$WORK/rk3562_loader_v1.10.108.bin"
[ -f "$BUILT" ] || die "boot_merger не создал $BUILT"

mkdir -p "$OUT_DIR"
cp "$BUILT" "$OUT_DIR/"
log ""
log "Готово: $OUT_DIR/$(basename "$BUILT")"
shasum -a 256 "$OUT_DIR/$(basename "$BUILT")" 2>/dev/null || sha256sum "$OUT_DIR/$(basename "$BUILT")"
log ""
warn "Версии компонентов новее тех, что стоят на планшете"
warn "(планшет: ddr-v1.07, spl-v1.06; здесь: ddr v1.10, spl v1.08)."
warn "Загрузчик нужен только чтобы инициализировать DDR в Maskrom; содержимое"
warn "eMMC он не меняет. Если db не сработает — используйте режим Loader."
log ""
log "Прошивка: $HERE/flash-maskrom.sh --loader $OUT_DIR/$(basename "$BUILT")"
