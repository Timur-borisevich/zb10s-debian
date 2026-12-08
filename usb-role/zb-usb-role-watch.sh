#!/bin/bash
# ZB10S: показывает окно выбора роли USB-порта при подключении кабеля Type-C.
#
# Как в Android: воткнул кабель - появилось окно выбора режима. Срабатывает
# только на переход "кабеля не было -> кабель появился"; если кабель уже
# был при старте сторожа, окно не показывается.
#
# Само окно живёт в zb-usb-role-dialog.sh и защищено от двойного открытия.

set -u

PARTNER=/sys/class/typec/port0/port0-partner
DIALOG=/home/zbuser/.local/bin/zb-usb-role-dialog.sh

plugged() {
    [ -e "$PARTNER" ] && echo 1 || echo 0
}

last=$(plugged)

while true; do
    cur=$(plugged)
    if [ "$cur" != "$last" ]; then
        last=$cur
        if [ "$cur" = 1 ]; then
            # даём порту определить тип подключения, чтобы в окне было
            # актуальное состояние гаджета
            sleep 2
            "$DIALOG" --popup &
        fi
    fi
    sleep 1
done
