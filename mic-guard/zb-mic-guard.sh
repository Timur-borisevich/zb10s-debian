#!/bin/bash
# Сторож микрофона: следит, чтобы при живом гаджете работал наблюдатель
# "микрофон по требованию" (zb-mic-demand.service).
#
# Нужен потому, что при рестарте gnome-shell (kill -QUIT) сессия
# graphical-session.target останавливается, и пользовательские сервисы
# получают SIGTERM без последующего старта.
#
# ЗАЩИТА ОТ АКУСТИЧЕСКОЙ ПЕТЛИ (07.12.2026):
#   Мост pw-loopback пишет микрофон в UAC2-приёмник
#   alsa_output.platform-fe500000.usb.mono-fallback.  Если USB-гаджет не
#   поднят (нет usb0), этого приёмника в PipeWire нет, и pw-loopback
#   перенаправляет поток на динамик rk817 - микрофон -> динамик ->
#   микрофон, оглушительный писк.  Поэтому при мёртвом гаджете гасим всё.
#
# ПРОВЕРКА usb0 (08.12.2026): спрашиваем ядро через netlink
# (`ip link show usb0`), потому что symlink /sys/class/net/usb0 у zbuser
# висячий и проверка `[ -e ... ]` всегда давала "нет".
#
# С 08.12.2026 сторож больше не поднимает мост напрямую: этим занимается
# zb-mic-demand.sh - мост включается только когда Mac реально забирает звук.

set -u
export XDG_RUNTIME_DIR=/run/user/1001
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus

SINK=alsa_output.platform-fe500000.usb.mono-fallback

gadget_ok() {
    ip link show usb0 >/dev/null 2>&1 || return 1
    pactl list short sinks 2>/dev/null | awk -v s="$SINK" '$2==s {f=1} END {exit !f}'
}

if ! gadget_ok; then
    # Гаджет лежит: гасим и мост, и наблюдателя, и уже запущенный pw-loopback.
    systemctl --user stop zb-mic-uac2.service zb-mic-demand.service \
        >/dev/null 2>&1 || true
    pkill -x pw-loopback 2>/dev/null || true
    exit 0
fi

if ! systemctl --user is-active --quiet zb-mic-demand.service; then
    systemctl --user start zb-mic-demand.service >/dev/null 2>&1 || true
fi
