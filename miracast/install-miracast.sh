#!/bin/sh
# ZB10S: приём Miracast/Cast/DLNA через AirShow.  Запускать от root на
# планшете из каталога miracast/ golden-копии.  Собирает AirShow с правками
# ZB10S (если ещё не собран), ставит службу Wi-Fi Direct и настройки.
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
ZB_USER="${ZB_USER:-$(getent passwd 1001 | cut -d: -f1)}"
ZB_HOME="$(getent passwd "$ZB_USER" | cut -d: -f6)"
ZB_UID="$(id -u "$ZB_USER")"
if [ ! -x /usr/local/lib/zb10s/airshow ]; then
    sh "$SRC/airshow-build.sh"
    for p in noairplay zbsink p2p lipsync hidden zbsink2 audio latency castsetup dlnalog dlnaresp scpd urinv12 airplayinit dlnaimage; do
        python3 "$SRC/airshow-$p.py" /opt/src/AirShow
    done
    (cd /opt/src/AirShow && cmake --build build --target airshow -j3)
    install -D -m 755 /opt/src/AirShow/build/airshow /usr/local/lib/zb10s/airshow
    # данные рядом с программой: описание DLNA-рендерера и др. (resources/)
    rm -rf /usr/local/lib/zb10s/resources
    cp -r /opt/src/AirShow/build/resources /usr/local/lib/zb10s/resources
fi
install -m 755 "$SRC/zb-miracast-p2p.py" /usr/local/sbin/zb-miracast-p2p.py
install -m 644 "$SRC/zb-miracast-p2p.service" /etc/systemd/system/
install -m 644 "$SRC/99-zz-zb-miracast.conf" /etc/NetworkManager/conf.d/
install -D -m 644 -o "$ZB_USER" "$SRC/airshow.service" "$ZB_HOME/.config/systemd/user/airshow.service"
sed -i "s|/run/user/1001|/run/user/$ZB_UID|g" "$ZB_HOME/.config/systemd/user/airshow.service"
CONF="$ZB_HOME/.config/AirShow/AirShow.conf"
mkdir -p "$(dirname "$CONF")"
runuser -u "$ZB_USER" -- python3 - "$CONF" <<'PY'
import configparser, sys
p = sys.argv[1]; c = configparser.ConfigParser(); c.optionxform = str; c.read(p)
for sec, k, v in (("receiver", "name", "ZB10S"), ("security", "requireApproval", "false"),
                  ("miracast", "wifiDirectBeacon", "false")):
    c.setdefault(sec, {}); c[sec][k] = v
with open(p, "w") as f: c.write(f, space_around_delimiters=False)
PY
chown -R "$ZB_USER:" "$ZB_HOME/.config/AirShow"
systemctl daemon-reload
systemctl reload NetworkManager || true
echo "готово: AirShow и Miracast включаются кнопкой «Приёмник Wi-Fi» в шторке"
