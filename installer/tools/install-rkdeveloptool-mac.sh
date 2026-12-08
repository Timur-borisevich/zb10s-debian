#!/bin/bash
# install-rkdeveloptool-mac.sh — собрать rkdeveloptool на macOS и положить
# в tools/bin/rkdeveloptool (оттуда его берёт flash-maskrom.sh).
#
# Нужны: Homebrew (libusb, pkg-config), Xcode Command Line Tools (clang, make).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$HERE/tools/bin"
SRC="${TMPDIR:-/tmp}/rkdeveloptool-src"

log()  { printf '%s\n' "$*"; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

command -v brew >/dev/null 2>&1 || die "нужен Homebrew (https://brew.sh)"
command -v clang++ >/dev/null 2>&1 || die "нужен clang++ (xcode-select --install)"

log "== Зависимости =="
HOMEBREW_NO_AUTO_UPDATE=1 brew install libusb pkg-config

BREW_PREFIX="$(brew --prefix)"
USB_INC="$BREW_PREFIX/include/libusb-1.0"
USB_LIB="$BREW_PREFIX/lib"
[ -d "$USB_INC" ] || die "не найден $USB_INC"
[ -d "$USB_LIB" ] || die "не найден $USB_LIB"

log "== Исходники =="
rm -rf "$SRC"
git clone --depth 1 https://github.com/rockchip-linux/rkdeveloptool.git "$SRC"

log "== Сборка =="
cd "$SRC"
printf '#define PACKAGE_VERSION "1.3"\n' > config.h
clang++ -std=c++11 -O2 -I. -I"$USB_INC" ./*.cpp -L"$USB_LIB" -lusb-1.0 -o rkdeveloptool

mkdir -p "$DEST"
cp rkdeveloptool "$DEST/rkdeveloptool"
chmod +x "$DEST/rkdeveloptool"

log "== Проверка =="
"$DEST/rkdeveloptool" -v || die "собранный бинарник не запускается"
log "Готово: $DEST/rkdeveloptool"
log "Проверка устройства: $DEST/rkdeveloptool ld"
