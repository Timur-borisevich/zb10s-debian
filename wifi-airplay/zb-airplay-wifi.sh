#!/bin/bash
# Приложение "ZB10S WiFi (AirPlay)".
#
# При открытии поднимает отдельный AirPlay-приёмник "ZB10S WiFi" (uxplay-wifi)
# и останавливает основной USB-приёмник, чтобы не было двух полноэкранных
# окон и двух претендентов на одни и те же порты.  Одновременно включается
# фильтр zb-airplay-wifi-only.service, который запрещает AirPlay и mDNS на
# usb0 - иначе Mac нашёл бы приёмник по USB-линку и подключился по нему.
# При закрытии приложения Wi-Fi-приёмник останавливается, фильтр снимается,
# а основной USB-приёмник поднимается обратно (ExecStopPost в
# uxplay-wifi.service страхует от аварийного закрытия).
#
# Запуск из меню приложений GNOME либо вручную:
#   zb-airplay-wifi.sh            - окно с кнопкой "Остановить"
#   zb-airplay-wifi.sh --start    - только запустить (без окна)
#   zb-airplay-wifi.sh --stop     - остановить и вернуть USB-приёмник
#   zb-airplay-wifi.sh --status   - что сейчас запущено

set -u

WIFI_UNIT=uxplay-wifi.service
USB_UNIT=uxplay.service
FILTER_UNIT=zb-airplay-wifi-only.service

sys() { systemctl --user "$@"; }
# Уведомление GNOME через D-Bus (notify-send в системе нет).  Фокус не забирает.
# 10.12.2026: временное (transient - не остаётся в списке уведомлений) и
# само закрывается через 2 с: GNOME срок expire_timeout не соблюдает.
notify() {
    local id
    id=$(gdbus call --session --dest org.freedesktop.Notifications \
        --object-path /org/freedesktop/Notifications \
        --method org.freedesktop.Notifications.Notify \
        "ZB10S WiFi" 0 "$1" "$2" "$3" "[]" "{'transient': <true>, 'urgency': <byte 1>}" 2000 2>/dev/null \
        | sed -n 's/.*uint32 \([0-9]*\).*/\1/p')
    [ -n "$id" ] || return 0
    ( sleep 2
      gdbus call --session --dest org.freedesktop.Notifications \
        --object-path /org/freedesktop/Notifications \
        --method org.freedesktop.Notifications.CloseNotification "$id" >/dev/null 2>&1 ) &
}
# системный юнит, разрешён пользователю через polkit
# (/etc/polkit-1/rules.d/50-zb-airplay-wifi.rules)
sysroot() { systemctl "$@"; }

state() {
    sys is-active --quiet "$WIFI_UNIT" && echo active || echo inactive
}

usb_state() {
    sys is-active --quiet "$USB_UNIT" && echo active || echo inactive
}

filter_state() {
    sysroot is-active --quiet "$FILTER_UNIT" && echo active || echo inactive
}

start() {
    if [ "$(state)" = "active" ]; then
        echo "Wi-Fi-приёмник уже запущен."
        return 0
    fi
    echo "Останавливаю USB-приёмник ($USB_UNIT) ..."
    sys stop "$USB_UNIT"
    echo "Включаю фильтр «только Wi-Fi» ($FILTER_UNIT) ..."
    sysroot start "$FILTER_UNIT" || echo "ВНИМАНИЕ: фильтр не включился, приёмник будет виден и по USB"
    # фильтр перезапускает avahi-daemon (переключает его на wlan0); uxplay
    # должен зарегистрировать сервис уже в готовом демоне, иначе реклама
    # теряется - поэтому ждём.
    sleep 3
    echo "Запускаю Wi-Fi-приёмник ($WIFI_UNIT) ..."
    sys start "$WIFI_UNIT"
    sleep 2
    if [ "$(state)" = "active" ]; then
        # 10.12.2026: вместе с AirPlay - приём с Android и компьютеров:
        # AirShow (Miracast, Google Cast, DLNA) и служба Wi-Fi Direct.
        if [ -x /usr/local/lib/zb10s/airshow ]; then
            sys start airshow.service || echo "ВНИМАНИЕ: AirShow не запустился"
            sysroot start zb-miracast-p2p.service || echo "ВНИМАНИЕ: Miracast (Wi-Fi Direct) не запустился"
        fi
        echo "Готово: в списке AirPlay на Mac должно появиться устройство \"ZB10S WiFi\"."
    else
        echo "ОШИБКА: $WIFI_UNIT не запустился, смотри journalctl --user -u $WIFI_UNIT"
        sysroot stop "$FILTER_UNIT"
        sys start "$USB_UNIT"
        return 1
    fi
}

stop() {
    sysroot stop zb-miracast-p2p.service 2>/dev/null || true
    sys stop airshow.service 2>/dev/null || true
    if [ "$(state)" = "active" ]; then
        echo "Останавливаю Wi-Fi-приёмник ..."
        sys stop "$WIFI_UNIT"
    fi
    echo "Снимаю фильтр «только Wi-Fi» ..."
    sysroot stop "$FILTER_UNIT"
    # ExecStopPost уже поднял USB-приёмник, но подстрахуемся.
    if [ "$(usb_state)" != "active" ]; then
        sys start "$USB_UNIT"
    fi
    echo "Основной USB-приёмник: $(usb_state)"
}

status() {
    echo "Wi-Fi-приёмник ($WIFI_UNIT): $(state)"
    echo "USB-приёмник  ($USB_UNIT):  $(usb_state)"
    echo "Фильтр usb0  ($FILTER_UNIT): $(filter_state)"
    if pgrep -f "uxplay -d -n ZB10S WiFi" >/dev/null 2>&1; then
        echo "процесс: запущен"
    else
        echo "процесс: не найден"
    fi
}

case "${1:-}" in
    --start)  start ;;
    --stop)   stop ;;
    --status) status ;;
    --toggle|*)
        # 09.12.2026: без окна.  Окно zenity жило на столе Linux, забирало
        # фокус, и GNOME уводил с экрана трансляции.  Значок - переключатель,
        # о каждом переключении - уведомление (фокус не забирает).
        if [ "$(state)" = "active" ]; then
            stop
            notify network-wired "AirPlay по USB" "Wi-Fi-приёмник остановлен, работает «ZB10S» по кабелю."
        else
            if start; then
                notify network-wireless "Приёмник Wi-Fi включён" "Mac: AirPlay «ZB10S WiFi». Android: «Беспроводная проекция» → ZB10S. Chrome: Трансляция."
            else
                notify dialog-error "AirPlay по Wi-Fi" "Wi-Fi-приёмник не запустился, вернул USB."
                exit 1
            fi
        fi
        ;;
esac
