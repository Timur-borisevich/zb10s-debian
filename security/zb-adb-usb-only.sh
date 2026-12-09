#!/bin/sh
# ZB10S: ADB (tcp/5555) - только по USB-сети (usb0) и localhost; Wi-Fi ADB закрыт.
# Ядро планшета без nf_tables, поэтому iptables-legacy. Своя цепочка ZB_ADB.
for T in iptables-legacy ip6tables-legacy; do
    $T -D INPUT -p tcp --dport 5555 -j ZB_ADB 2>/dev/null
    $T -F ZB_ADB 2>/dev/null; $T -X ZB_ADB 2>/dev/null
    [ "$1" = stop ] && continue
    $T -N ZB_ADB
    $T -A ZB_ADB -i lo -j RETURN
    $T -A ZB_ADB -i usb0 -j RETURN
    $T -A ZB_ADB -j DROP
    $T -I INPUT -p tcp --dport 5555 -j ZB_ADB
done
exit 0
