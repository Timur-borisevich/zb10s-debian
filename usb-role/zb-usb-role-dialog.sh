#!/bin/bash
# ZB10S: запуск приложения «Роль USB-порта» (GTK4 + Adwaita).
#
#   без аргументов - полное окно приложения (пункт меню приложений)
#   --popup        - диалог, всплывающий при подключении кабеля
#
# Сам интерфейс - в zb-usb-role-app.py; здесь только окружение сессии.

set -u

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/1001}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export GDK_BACKEND="${GDK_BACKEND:-wayland}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/1001/bus}"

exec /usr/bin/python3 /home/zbuser/.local/bin/zb-usb-role-app.py "$@"
