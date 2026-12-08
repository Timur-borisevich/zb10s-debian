#!/bin/bash
# Установка приложения "ZB10S WiFi (AirPlay)" на ZB10S (Debian 13, GNOME).
#
# Запускать от root на планшете:
#     sudo ./install-wifi-airplay.sh [пользователь]
# Пользователь по умолчанию берётся из /etc/zb10s/user.env (его пишет
# create-user.sh), иначе - владелец uid 1001.
#
# Что ставится:
#   /usr/local/sbin/zb-airplay-wifi-only.sh          фильтр "только Wi-Fi"
#   /etc/systemd/system/zb-airplay-wifi-only.service системный юнит фильтра
#   /etc/polkit-1/rules.d/50-zb-airplay-wifi.rules   разрешение пользователю
#                                                    управлять этим юнитом
#   $HOME/uxplay-wifi-run.sh                         запуск uxplay "ZB10S WiFi"
#   $HOME/.config/systemd/user/uxplay-wifi.service   юнит Wi-Fi-приёмника
#   $HOME/.config/systemd/user/zb-airplay-wifi-app.service  юнит-обёртка
#   $HOME/.local/bin/zb-airplay-wifi.sh              само приложение
#   $HOME/.local/share/applications/zb10s-wifi-airplay.desktop  ярлык
#   /usr/local/bin/uxplay-watchdog.py                сторож uxplay с правкой:
#                                                    не поднимает основной
#                                                    приёмник в Wi-Fi-режиме
#
# Конфиг avahi НЕ меняется: фильтр переключает allow-interfaces на wlan0
# только на время работы приложения и возвращает usb0 при остановке.
set -e

SRC="$(cd "$(dirname "$0")" && pwd)"

ZB_USER="${1:-${ZB_USER:-}}"
if [ -z "$ZB_USER" ] && [ -f /etc/zb10s/user.env ]; then
    # shellcheck disable=SC1091
    . /etc/zb10s/user.env
fi
if [ -z "$ZB_USER" ]; then
    ZB_USER="$(getent passwd 1001 | cut -d: -f1)"
fi
[ -n "$ZB_USER" ] || { echo "не найден пользователь (uid 1001)" >&2; exit 1; }

ZB_HOME="$(getent passwd "$ZB_USER" | cut -d: -f6)"
ZB_UID="$(id -u "$ZB_USER")"
ZB_GID="$(id -g "$ZB_USER")"
echo "пользователь: $ZB_USER (uid $ZB_UID, home $ZB_HOME)"

# 1) iptables (legacy).  В ядре этой сборки нет CONFIG_NF_TABLES, поэтому
#    nftables не работает, а legacy iptables (CONFIG_IP_NF_IPTABLES=y) - да.
if [ ! -x /usr/sbin/iptables-legacy ]; then
    echo "ставлю iptables ..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y iptables
fi

# 2) системные файлы
install -m 755 "$SRC/zb-airplay-wifi-only.sh" /usr/local/sbin/zb-airplay-wifi-only.sh
install -m 644 "$SRC/zb-airplay-wifi-only.service" /etc/systemd/system/zb-airplay-wifi-only.service
# в правиле polkit имя пользователя - либо реальное (zbuser), либо плейсхолдер
sed -e "s/\"zbuser\"/\"$ZB_USER\"/" -e "s/\"zbuser\"/\"$ZB_USER\"/" \
    "$SRC/50-zb-airplay-wifi.rules" > /etc/polkit-1/rules.d/50-zb-airplay-wifi.rules
chmod 644 /etc/polkit-1/rules.d/50-zb-airplay-wifi.rules

# 2b) сторож uxplay.  Без правки он по завершении сессии делает
#     `systemctl --user restart uxplay.service` и поднимает основной
#     USB-приёмник прямо поверх работающего Wi-Fi-приёмника (два uxplay,
#     конфликт портов, порт 7000 на usb0 закрыт фильтром).
if [ -f /usr/local/bin/uxplay-watchdog.py ] && \
   [ ! -f /usr/local/bin/uxplay-watchdog.py.bak-wifi-airplay ]; then
    cp -p /usr/local/bin/uxplay-watchdog.py /usr/local/bin/uxplay-watchdog.py.bak-wifi-airplay
fi
install -m 755 "$SRC/uxplay-watchdog.py" /usr/local/bin/uxplay-watchdog.py

# 3) пользовательские файлы (пути и uid приводятся к реальному пользователю)
mkdir -p "$ZB_HOME/.local/bin" \
         "$ZB_HOME/.local/share/applications" \
         "$ZB_HOME/.config/systemd/user"

user_file() {
    # $1 - исходник, $2 - назначение, $3 - права
    sed -e "s|/home/zbuser|$ZB_HOME|g" \
        -e "s|/home/zbuser|$ZB_HOME|g" \
        -e "s|/run/user/1001|/run/user/$ZB_UID|g" \
        "$1" > "$2"
    chown "$ZB_USER:$ZB_GID" "$2"
    chmod "$3" "$2"
}

user_file "$SRC/uxplay-wifi-run.sh" "$ZB_HOME/uxplay-wifi-run.sh" 755
user_file "$SRC/zb-airplay-wifi.sh" "$ZB_HOME/.local/bin/zb-airplay-wifi.sh" 755
user_file "$SRC/uxplay-wifi.service" "$ZB_HOME/.config/systemd/user/uxplay-wifi.service" 644
user_file "$SRC/zb-airplay-wifi-app.service" "$ZB_HOME/.config/systemd/user/zb-airplay-wifi-app.service" 644
user_file "$SRC/zb10s-wifi-airplay.desktop" "$ZB_HOME/.local/share/applications/zb10s-wifi-airplay.desktop" 644

# 4) systemd
systemctl daemon-reload
systemctl try-restart polkit.service 2>/dev/null || systemctl restart polkit.service 2>/dev/null || true
systemctl try-restart uxplay-watchdog.service 2>/dev/null || true

runuser -u "$ZB_USER" -- env \
    HOME="$ZB_HOME" \
    XDG_RUNTIME_DIR="/run/user/$ZB_UID" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$ZB_UID/bus" \
    systemctl --user daemon-reload

echo
echo "Готово.  Приложение появится в меню как \"ZB10S WiFi (AirPlay)\"."
echo "Проверка:  sudo /usr/local/sbin/zb-airplay-wifi-only.sh status"
echo "           systemctl --user start zb-airplay-wifi-app.service"
