#!/bin/sh
# ZB10S: скачать официальные файлы Rockchip для NPU RK3562 (запускать на планшете от root).
# Источник: github.com/airockchip/rknn-toolkit2 (рантайм 2.5.0, драйвер ядра rknpu 0.9.8).
set -e
B=https://raw.githubusercontent.com/airockchip/rknn-toolkit2/master/rknpu2
D=$(mktemp -d)
curl -sfL -o "$D/librknnrt.so" "$B/runtime/Linux/librknn_api/aarch64/librknnrt.so"
curl -sfL -o "$D/rknn_api.h" "$B/runtime/Linux/librknn_api/include/rknn_api.h"
curl -sfL -o "$D/yolov5s-640-640.rknn" "$B/examples/rknn_yolov5_demo/model/RK3562/yolov5s-640-640.rknn"
install -m644 "$D/librknnrt.so" /usr/lib/librknnrt.so && ldconfig
mkdir -p /usr/local/share/zbnpu && install -m644 "$D/yolov5s-640-640.rknn" /usr/local/share/zbnpu/
cp "$D/rknn_api.h" "$(dirname "$0")/" 2>/dev/null || true
echo "готово: /usr/lib/librknnrt.so, /usr/local/share/zbnpu/yolov5s-640-640.rknn"
echo "сборка: gcc -O2 -shared -fPIC -o /usr/local/lib/libzbnpu.so zbnpu.c -I. -lrknnrt -lm"
