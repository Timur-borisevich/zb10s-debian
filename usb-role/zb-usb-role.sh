#!/bin/bash
# ZB10S: задать роль USB-порта Type-C.
#
# Порт планшета стоит в режиме "otg" - он сам решает, быть ему хостом или
# устройством. Если Mac перезагружается, планшет успевает захватить роль
# хоста раньше, и тогда гаджет (сеть NCM, звук UAC2, камера UVC) привязать
# нельзя: контроллер вечно висит в "not attached", usb0 не поднимается.
# Этот скрипт позволяет задать роль явно.
#
# Роли:
#   host       - порт ведущий: подключённые к планшету устройства читает планшет
#   peripheral - порт ведомый: планшет - USB-устройство для Mac (нужно для гаджета)
#   otg        - порт сам выбирает роль по кабелю (поведение по умолчанию)
#
# Запускается от root через юнит zb-usb-role@<роль>.service.

set -u

PHY=/sys/devices/platform/ff740000.usb2-phy
OTG_MODE="$PHY/otg_mode"
CONFIGFS=/sys/kernel/config/usb_gadget/g1
UDC_DIR=/sys/class/udc
LOG=/var/log/zb-usb-role.log

log() {
    printf '%s zb-usb-role: %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG" >&2
}

udc_name() {
    ls "$UDC_DIR" 2>/dev/null | head -1
}

udc_state() {
    local n
    n=$(udc_name)
    if [ -n "$n" ] && [ -r "$UDC_DIR/$n/state" ]; then
        cat "$UDC_DIR/$n/state"
    else
        echo "нет"
    fi
}

current_role() {
    cat "$OTG_MODE" 2>/dev/null || echo "неизвестно"
}

wait_udc_configured() {
    local i
    for i in $(seq 1 30); do
        [ "$(udc_state)" = "configured" ] && return 0
        sleep 1
    done
    return 1
}

# Камера держит открытым узел видеовыхода UVC-гаджета. Если отвязать гаджет,
# не остановив её, ядро падает на разыменовании NULL в vb2_reqbufs.
stop_camera() {
    systemctl stop zbcam-stream.service 2>/dev/null
    local i
    for i in $(seq 1 15); do
        [ "$(systemctl is-active zbcam-stream.service)" != "active" ] && return 0
        sleep 1
    done
    return 1
}

usage() {
    echo "использование: $0 {host|peripheral|otg|status}" >&2
    exit 2
}

[ $# -ge 1 ] || usage

case "$1" in
    status)
        echo "роль порта: $(current_role)"
        echo "состояние гаджета: $(udc_state)"
        exit 0
        ;;
    host|peripheral|otg)
        role=$1
        ;;
    *)
        usage
        ;;
esac

if [ ! -e "$OTG_MODE" ]; then
    log "атрибут $OTG_MODE не найден - роль задать нельзя"
    exit 1
fi

# --- 1. Роль порта ---------------------------------------------------------
if ! echo "$role" > "$OTG_MODE" 2>/dev/null; then
    log "не удалось записать '$role' в $OTG_MODE"
    exit 1
fi
log "роль порта: $role (было: $(current_role))"

# --- 2. Гаджет -------------------------------------------------------------
case "$role" in
    host)
        # Порт стал ведущим - гаджет на нём существовать не может, отвязываем.
        stop_camera
        # Пустое значение - это перевод строки: configfs разбирает атрибут
        # через sysfs_streq(), запись нуля байт даёт EINVAL.
        if printf '\n' > "$CONFIGFS/UDC" 2>/dev/null; then
            log "гаджет отвязан"
        else
            log "отвязать гаджет не удалось"
        fi
        ;;
    peripheral|otg)
        if [ "$(udc_state)" != "configured" ]; then
            log "гаджет не сконфигурирован ($(udc_state)) - перезапускаю usb-gadget.service"
            systemctl restart usb-gadget.service
            if wait_udc_configured; then
                log "гаджет сконфигурирован"
            else
                log "ВНИМАНИЕ: гаджет так и не сконфигурирован ($(udc_state))"
            fi
        fi
        ;;
esac

log "итог: роль=$(current_role) гаджет=$(udc_state)"
exit 0
