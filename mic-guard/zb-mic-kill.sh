#!/bin/bash
# ZB10S: мгновенно гасит микрофонный мост при отключении USB-гаджета.
# Вызывается udev-правилом /etc/udev/rules.d/55-zb-mic-kill.rules.
#
# Зачем: pw-loopback из zb-mic-uac2.service пишет микрофон в UAC2-приёмник.
# Когда USB-линк рвётся (перезагрузка Mac), узел-приёмник исчезает из
# PipeWire, а pw-loopback остаётся жив и уходит на динамик rk817:
# микрофон -> динамик -> микрофон = писк.  Сторож zb-mic-guard.timer
# ловит это только через 15 с - здесь реакция мгновенная.
#
# Порядок важен: сначала убиваем pw-loopback (именно он даёт писк),
# затем останавливаем юнит, затем ещё раз убиваем - на случай, если
# юнит успел перезапуститься (Restart=always) и поднять новый loopback.
# Тяжёлая часть уходит в отдельную сессию, чтобы не держать udev-событие.

pkill -x pw-loopback 2>/dev/null || true

setsid nohup /bin/bash -c '
    pkill -x pw-loopback 2>/dev/null || true
    setpriv --reuid=1001 --regid=1001 --clear-groups \
        env HOME=/home/zbuser \
            XDG_RUNTIME_DIR=/run/user/1001 \
            DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user stop zb-mic-uac2.service >/dev/null 2>&1 || true
    pkill -x pw-loopback 2>/dev/null || true
' >/dev/null 2>&1 </dev/null &

exit 0
