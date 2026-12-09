#!/bin/bash
# UxPlay: AirPlay-приёмник "ZB10S WiFi" (отдельный экземпляр для Wi-Fi).
#
# Отличия от основного /home/zbuser/uxplay-run.sh:
#   -n "ZB10S WiFi"  другое имя в списке AirPlay на Mac;
#   -m ...:54        другой device ID (macOS иначе видит дубликат);
#   порты те же legacy (-p): основной экземпляр на время работы этого
#   приложения ОСТАНОВЛЕН (см. uxplay-wifi.service), поэтому конфликта
#   по портам и двум полноэкранным окнам нет.
# Видео (09.12.2026): в отличие от кабельного приёмника - 30 к/с и показ по
# меткам времени (без -vsync no и sync=false).  RTT по Wi-Fi до 60-114 мс в
# пиках: без буфера каждый пик был виден как рывок.  Задержка чуть больше,
# зато плавно.  Бэкап прежнего: /root/zb10s-golden/uxplay-wifi-run.sh.bak-20261209
export XDG_RUNTIME_DIR=/run/user/1001
export WAYLAND_DISPLAY=wayland-0
export GDK_BACKEND=wayland
# 09.12.2026: родное 1280x800 H.264.  HiDPI 2560x1600 HEVC по Wi-Fi глючил
# (Wi-Fi Mac: задержка до 159 мс, поток вчетверо больше); HiDPI остаётся
# только у кабельного приёмника.
# 09.12.2026, вечер: показ без буфера (-vsync no, sync=false), как у кабеля:
# с буфером по меткам мышь «желировала».  Пики Wi-Fi дают короткие рывки.
exec /usr/bin/stdbuf -oL -eL /usr/bin/uxplay -d -n "ZB10S WiFi" -nh -p \
    -m 02:5A:42:31:30:54 \
    -s 1280x800@30 -fps 30 -FPSdata \
    -nofreeze -fs -as 0 -vsync no -vd mppvideodec -vc videoconvert -vs "waylandsink sync=false" >> /tmp/uxplay-wifi.log 2>&1
