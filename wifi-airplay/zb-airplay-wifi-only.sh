#!/bin/bash
# Делает AirPlay-приёмник "ZB10S WiFi" доступным ТОЛЬКО по Wi-Fi.
#
# uxplay рекламирует себя и слушает на всех интерфейсах, поэтому Mac находит
# его и по USB-линку (usb0, 192.168.7.2) и подключается по нему.
#
# Что делает скрипт на время работы приложения:
#   1) переключает avahi на wlan0 (в этой сборке в
#      /etc/avahi/avahi-daemon.conf зашито allow-interfaces=usb0, то есть
#      по Wi-Fi приёмник не рекламируется вообще) и перезапускает avahi;
#   2) запрещает на usb0 mDNS (UDP 5353) и порты AirPlay
#      (TCP 7000-7002, 7100 и UDP 6000-6002, 7011) - как страховку, если у
#      Mac остался в кэше USB-адрес.
# Остальной USB-гаджет (NCM, звук UAC2, камера UVC, adb) не трогается.
#
# В ядре этой сборки нет CONFIG_NF_TABLES (nftables не работает: "Unable to
# initialize Netlink socket: Protocol not supported"), зато есть legacy
# iptables (CONFIG_IP_NF_IPTABLES=y, CONFIG_IP_NF_FILTER=y), поэтому
# используется /usr/sbin/iptables-legacy.
#
# Правила живут в отдельных цепочках ZB_AIRPLAY_IN / ZB_AIRPLAY_OUT и
# снимаются одной командой.  Через reboot ничего не сохраняется, но
# конфиг avahi на всякий случай восстанавливается из бэкапа.
set -u

IPT=/usr/sbin/iptables-legacy
CH_IN=ZB_AIRPLAY_IN
CH_OUT=ZB_AIRPLAY_OUT

TCP_PORTS="7000 7001 7002 7100"
UDP_PORTS="6000 6001 6002 7011 5353"

AVAHI_CONF=/etc/avahi/avahi-daemon.conf
AVAHI_BAK=/etc/avahi/avahi-daemon.conf.zb-wifi-bak

wait_avahi() {
    # uxplay регистрирует сервис в avahi-daemon сразу после старта; если
    # демон ещё поднимается, регистрация молча теряется и приёмник не
    # рекламируется.  Поэтому ждём готовности демона.
    for _ in $(seq 1 20); do
        if avahi-daemon --check >/dev/null 2>&1; then
            sleep 3
            return 0
        fi
        sleep 0.5
    done
    sleep 3
}

avahi_set() {
    # $1 - имя интерфейса, на котором должен работать avahi
    if [ ! -f "$AVAHI_BAK" ]; then
        cp -p "$AVAHI_CONF" "$AVAHI_BAK"
    fi
    if grep -q '^allow-interfaces=' "$AVAHI_CONF"; then
        sed -i "s|^allow-interfaces=.*|allow-interfaces=$1|" "$AVAHI_CONF"
    else
        printf '\nallow-interfaces=%s\n' "$1" >> "$AVAHI_CONF"
    fi
    systemctl restart avahi-daemon
    wait_avahi
}

avahi_restore() {
    if [ -f "$AVAHI_BAK" ]; then
        cp -p "$AVAHI_BAK" "$AVAHI_CONF"
    else
        sed -i 's|^allow-interfaces=.*|allow-interfaces=usb0|' "$AVAHI_CONF"
    fi
    systemctl restart avahi-daemon
    wait_avahi
}

add_rules() {
    $IPT -N "$CH_IN" 2>/dev/null
    $IPT -N "$CH_OUT" 2>/dev/null
    $IPT -F "$CH_IN"
    $IPT -F "$CH_OUT"

    for p in $TCP_PORTS; do
        $IPT -A "$CH_IN" -i usb0 -p tcp --dport "$p" -j DROP
    done
    for p in $UDP_PORTS; do
        $IPT -A "$CH_IN" -i usb0 -p udp --dport "$p" -j DROP
    done
    # ответы avahi (реклама mDNS) в сторону USB-линка
    $IPT -A "$CH_OUT" -o usb0 -p udp --dport 5353 -j DROP

    $IPT -C INPUT -i usb0 -j "$CH_IN" 2>/dev/null || $IPT -I INPUT 1 -i usb0 -j "$CH_IN"
    $IPT -C OUTPUT -o usb0 -j "$CH_OUT" 2>/dev/null || $IPT -I OUTPUT 1 -o usb0 -j "$CH_OUT"
}

del_rules() {
    while $IPT -D INPUT -i usb0 -j "$CH_IN" 2>/dev/null; do :; done
    while $IPT -D OUTPUT -o usb0 -j "$CH_OUT" 2>/dev/null; do :; done
    $IPT -F "$CH_IN" 2>/dev/null
    $IPT -F "$CH_OUT" 2>/dev/null
    $IPT -X "$CH_IN" 2>/dev/null
    $IPT -X "$CH_OUT" 2>/dev/null
    return 0
}

count() {
    $IPT -S "$CH_IN" 2>/dev/null | grep -c -- "-j DROP" || true
}

avahi_iface() {
    grep '^allow-interfaces=' "$AVAHI_CONF" 2>/dev/null || echo "allow-interfaces=(нет)"
}

case "${1:-}" in
    start)
        del_rules
        add_rules
        avahi_set wlan0
        echo "AirPlay на usb0 запрещён (правил drop: $(count)); $(avahi_iface)"
        ;;
    stop)
        del_rules
        avahi_restore
        echo "правила сняты (осталось цепочек: $($IPT -S 2>/dev/null | grep -c ZB_AIRPLAY)); $(avahi_iface)"
        ;;
    status)
        echo "правил drop: $(count); $(avahi_iface)"
        ;;
    *)
        echo "использование: $0 {start|stop|status}" >&2
        exit 1
        ;;
esac
