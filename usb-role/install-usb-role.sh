#!/bin/bash
# Установка приложения "Роль USB-порта" на планшет ZB10S.
#
# Запускается на планшете от root. Исходные файлы должны лежать в каталоге
# SRC (по умолчанию /tmp/zb-usb-role).
#
# Что ставится:
#   /usr/local/sbin/zb-usb-role.sh            - смена роли порта (от root)
#   /etc/systemd/system/zb-usb-role@.service  - юнит-шаблон
#   /etc/polkit-1/rules.d/50-zb-usb-role.rules- разрешение для zbuser
#   /home/zbuser/.local/bin/zb-usb-role-dialog.sh - окно выбора роли
#   /home/zbuser/.local/bin/zb-usb-role-watch.sh  - автопоказ при кабеле
#   /home/zbuser/.config/systemd/user/zb-usb-role-watch.service
#   /home/zbuser/.local/share/applications/zb10s-usb-role.desktop
#
# Переменная ZB_USER позволяет поставить на другого пользователя.

set -eu

SRC="${1:-/tmp/zb-usb-role}"
ZB_USER="${ZB_USER:-zbuser}"
ZB_HOME="$(getent passwd "$ZB_USER" | cut -d: -f6)"
ZB_UID="$(id -u "$ZB_USER")"

[ -d "$SRC" ] || { echo "нет каталога $SRC" >&2; exit 1; }
[ -n "$ZB_HOME" ] || { echo "не найден пользователь $ZB_USER" >&2; exit 1; }

echo "== ставлю из $SRC для пользователя $ZB_USER ($ZB_HOME) =="

# --- системная часть -------------------------------------------------------
install -m 0755 "$SRC/zb-usb-role.sh" /usr/local/sbin/zb-usb-role.sh
install -m 0644 "$SRC/zb-usb-role@.service" /etc/systemd/system/zb-usb-role@.service
install -m 0644 "$SRC/50-zb-usb-role.rules" /etc/polkit-1/rules.d/50-zb-usb-role.rules

# --- пользовательская часть ------------------------------------------------
install -d -m 0755 "$ZB_HOME/.local/bin"
install -d -m 0755 "$ZB_HOME/.local/share/applications"
install -d -m 0755 "$ZB_HOME/.config/systemd/user"

install -m 0755 "$SRC/zb-usb-role-dialog.sh" "$ZB_HOME/.local/bin/zb-usb-role-dialog.sh"
install -m 0755 "$SRC/zb-usb-role-watch.sh" "$ZB_HOME/.local/bin/zb-usb-role-watch.sh"
install -m 0644 "$SRC/zb10s-usb-role.desktop" "$ZB_HOME/.local/share/applications/zb10s-usb-role.desktop"
install -m 0644 "$SRC/zb-usb-role-watch.service" "$ZB_HOME/.config/systemd/user/zb-usb-role-watch.service"

chown -R "$ZB_UID:$ZB_UID" "$ZB_HOME/.local/bin" "$ZB_HOME/.local/share/applications" \
    "$ZB_HOME/.config/systemd/user"

# --- systemd ---------------------------------------------------------------
systemctl daemon-reload

RUN="setpriv --reuid=$ZB_UID --regid=$ZB_UID --clear-groups env HOME=$ZB_HOME \
XDG_RUNTIME_DIR=/run/user/$ZB_UID DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$ZB_UID/bus"

$RUN systemctl --user daemon-reload
$RUN systemctl --user enable --now zb-usb-role-watch.service

echo
echo "== проверка =="
/usr/local/sbin/zb-usb-role.sh status
$RUN systemctl --user is-active zb-usb-role-watch.service

echo
echo "Готово. Окно выбора роли:"
echo "  - выскакивает само при подключении кабеля Type-C;"
echo "  - доступно из меню приложений: «Роль USB-порта»."
