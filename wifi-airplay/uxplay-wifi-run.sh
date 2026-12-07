#!/bin/bash
# UxPlay: AirPlay-приёмник "ZB10S WiFi" (отдельный экземпляр для Wi-Fi).
#
# Отличия от основного /home/zbuser/uxplay-run.sh:
#   -n "ZB10S WiFi"  другое имя в списке AirPlay на Mac;
#   -m ...:54        другой device ID (macOS иначе видит дубликат);
#   порты те же legacy (-p): основной экземпляр на время работы этого
#   приложения ОСТАНОВЛЕН (см. uxplay-wifi.service), поэтому конфликта
#   по портам и двум полноэкранным окнам нет.
# Видео-настройки (mppvideodec, waylandsink sync=false, -fs) те же, что у
# основного приёмника.
export XDG_RUNTIME_DIR=/run/user/1001
export WAYLAND_DISPLAY=wayland-0
export GDK_BACKEND=wayland
exec /usr/bin/stdbuf -oL -eL /usr/bin/uxplay -d -n "ZB10S WiFi" -nh -p \
    -m 02:5A:42:31:30:54 \
    -s 1280x800@60 -fps 60 -FPSdata \
    -nofreeze -fs -as 0 -vsync no -vd mppvideodec -vc videoconvert -vs "waylandsink sync=false" >> /tmp/uxplay-wifi.log 2>&1
