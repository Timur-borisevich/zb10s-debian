#!/bin/bash
# ZB10S: замеры времени открытия приложений в разных режимах.
# Все изменения обратимы: расширения и частота GPU возвращаются в конце.
set -u

M="python3 /home/zbuser/.local/bin/measure-app-start.py"
T="setpriv --reuid=1001 --regid=1001 --clear-groups env HOME=/home/zbuser XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus XDG_CURRENT_DESKTOP=GNOME XDG_SESSION_TYPE=wayland DESKTOP_SESSION=gnome WAYLAND_DISPLAY=wayland-0"
GPU=/sys/class/devfreq/ff320000.gpu/min_freq

echo "=== 1. Файлы (Наутилус) - база ==="
$T $M /usr/bin/nautilus 2 2>&1 | grep -E "запуск|среднее"

echo "=== 2. Настройки - база ещё раз ==="
$T $M /usr/bin/gnome-control-center 2 2>&1 | grep -E "запуск|среднее"

echo "=== 3. Настройки без расширений оболочки ==="
EXTS=$($T gnome-extensions list --enabled 2>/dev/null)
echo "отключаем: $EXTS"
for e in $EXTS; do $T gnome-extensions disable "$e" >/dev/null 2>&1; done
sleep 3
$T $M /usr/bin/gnome-control-center 2 2>&1 | grep -E "запуск|среднее"
for e in $EXTS; do $T gnome-extensions enable "$e" >/dev/null 2>&1; done
sleep 3
echo "расширения возвращены"

echo "=== 4. Настройки при GPU 500 МГц ==="
echo 500000000 > $GPU 2>/dev/null && echo "min_freq=$(cat $GPU)"
sleep 2
$T $M /usr/bin/gnome-control-center 2 2>&1 | grep -E "запуск|среднее"
echo 300000000 > $GPU 2>/dev/null
echo "min_freq возвращён: $(cat $GPU)"

echo "=== 5. контроль: расширения включены ==="
$T gnome-extensions list --enabled 2>/dev/null
echo "=== готово ==="
