#!/bin/bash
# Установка модулей USB-NCM (usbnet, u_ether, usb_f_ncm) из golden build.
#
# Модули собраны из дерева ядра kernel-8c290990fe7b45fc7ee8ee0896fddf822ac02b54
# (того же, из которого собрано работающее ядро 6.1.162 #38) с конфигом из
# /proc/config.gz. Собирать из kernel-src НЕЛЬЗЯ: там struct usb_function_instance
# без поля `f`, смещение внутри f_ncm_opts битое, и модуль падает в
# ncm_opts_host_addr_store (Oops при записи host_addr).
#
# Использование: bash install-ncm-modules.sh [каталог-с-модулями]
set -e

SRC="${1:-$(cd "$(dirname "$0")" && pwd)/modules-ncm}"
DEST="/lib/modules/$(uname -r)/extra"

[ -d "$SRC" ] || { echo "НЕТ каталога с модулями: $SRC"; exit 1; }
mkdir -p "$DEST"

cp -a "$SRC"/usbnet.ko "$SRC"/u_ether.ko "$SRC"/usb_f_ncm.ko "$DEST"/
depmod -a

echo "NCM-модули установлены в $DEST:"
ls -la "$DEST"/usbnet.ko "$DEST"/u_ether.ko "$DEST"/usb_f_ncm.ko
