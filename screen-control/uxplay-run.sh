#!/bin/bash
# UxPlay wrapper: AirPlay-приёмник "ZB10S".
#
# Запуск (05.12.2026, проверенная рабочая конфигурация):
#   -p            LEGACY-набор портов (UDP 6000:6001:7011, TCP 7000:7001:7100) —
#                 единственный вариант, где RTSP садится на 7000 (его ищет macOS);
#   -m            постоянный MAC/Device ID, иначе macOS видит каждую рекламу
#                 как новое устройство и в списке появляются дубли "ZB10S";
#   -nh           без "@hostname" в имени;
#   -as 0         без локального вывода звука;
#   -vd mppvideodec -vc videoconvert -vs waylandsink
#                 аппаратный декодер Rockchip + конвертер + Wayland-вывод окна;
#   -fs          полноэкранный вывод.  Именно КЛИЕНТСКИЙ fullscreen-запрос
#     (gst-waylandsink fullscreen=true) заставляет Mutter считать окно
#     фуллскриновым и САМОМУ спрятать верхнюю панель GNOME.
#     Сообщение в логе "gst_wl_window_ensure_fullscreen: assertion 'self'
#     failed" безвредно: property ставится до создания окна, а fullscreen
#     применяется, когда окно уже создано.  Проверено 06.12.2026
#     (контрольный gst-launch waylandsink fullscreen=true - панели нет).
#   sync=false на waylandsink: видеокадры НЕ придерживаются в буфере sink'а,
#     поэтому указатель на 2-м экране (AirPlay) реагирует без "желе".
#     Звук у нас идёт отдельным путём (USB UAC2), uxplay запущен с
#     LD_PRELOAD=uxplay-noaudio.so (аудио выключено), поэтому рассинхронизация
#     звука/видео здесь невозможна и качество картинки не страдает.
#
#   -h265 -s 2560x1600@60 (09.12.2026): HiDPI.  Mac рисует экран планшета как
#     «выглядит как 1280x800» в 2560x1600 пикселей и шлёт HEVC; планшет
#     уменьшает до панели 1280x800 - мелкий текст заметно чище, чем при
#     1280x800 H.264.  Аппаратный декодер RK3562 тянет HEVC 2560x1600 при
#     ~60 к/с (около 4K30 по пикселям).  Режим на Mac: Мониторы -> ZB10S ->
#     «1280 x 800» (HiDPI); macOS запоминает его для этого дисплея.
#
# XWayland/DISPLAY/XAUTHORITY НЕ нужны.
export XDG_RUNTIME_DIR=/run/user/1001
export WAYLAND_DISPLAY=wayland-0
export GDK_BACKEND=wayland
exec /usr/bin/stdbuf -oL -eL /usr/bin/uxplay -d -n ZB10S -nh -p -m 02:5A:42:31:30:53 \
    -h265 -s 2560x1600@60 -fps 60 -FPSdata \
    -nofreeze -fs -as 0 -vsync no -vd mppvideodec -vc videoconvert -vs "waylandsink sync=false" >> /tmp/uxplay.log 2>&1
