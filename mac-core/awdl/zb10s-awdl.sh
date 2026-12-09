#!/bin/sh
# ZB10S: держит AWDL (awdl0) выключенным, ТОЛЬКО пока Mac транслирует экран на
# планшет по Wi-Fi («ZB10S WiFi»).  AWDL - служебный канал Apple (AirDrop,
# Universal Control, Handoff, Sidecar): каждые несколько секунд он уводит
# Wi-Fi-модуль Mac с канала роутера, и видео подвисает на 100-200 мс.
#
# Флаг ставит ядро ZB10S (ZB10S-Mac-Core) при подключении экрана «ZB10S WiFi»
# и убирает при отключении.  Пока флаг есть - awdl0 гасится, если macOS его
# подняла.  Флаг пропал (или устарел: ядро обновляет его раз в 5 с) -
# awdl0 поднимается обратно, если гасили мы.  Остальное время служба только
# проверяет наличие файла раз в 2 с.
FLAG="/Users/Shared/ZB10S/awdl-off"
MAX_AGE=20
downed=0
log() { echo "$(date '+%F %T') $*"; }
while :; do
    active=0
    if [ -f "$FLAG" ]; then
        age=$(( $(date +%s) - $(stat -f %m "$FLAG" 2>/dev/null || echo 0) ))
        [ "$age" -le "$MAX_AGE" ] && active=1
    fi
    if [ "$active" = 1 ]; then
        if ifconfig awdl0 2>/dev/null | head -1 | grep -q "<UP"; then
            ifconfig awdl0 down && log "awdl0 выключен (идёт Wi-Fi-трансляция на ZB10S)"
        fi
        downed=1
        sleep 1
    else
        if [ "$downed" = 1 ]; then
            ifconfig awdl0 up && log "awdl0 включён обратно"
            downed=0
        fi
        sleep 2
    fi
done
