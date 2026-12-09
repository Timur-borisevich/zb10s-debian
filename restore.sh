#!/bin/bash
# Восстановление ZB10S golden build на планшет.
# Запускать на планшете от root, с подключённым adb по Wi-Fi или USB.
#
#   adb shell su -c 'sh /sdcard/zb10s-restore.sh'
#
set -u

BACKUP="${1:-/root/zb10s-golden}"
LOG=/var/log/zb10s-restore.log

log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

if [ ! -d "$BACKUP" ]; then
    log "ОШИБКА: нет каталога $BACKUP"
    exit 1
fi

log "=== Восстановление ZB10S golden build из $BACKUP ==="

# 0) Снимок системы (system-snapshot.tar.gz): справочный, но часть файлов
#    есть ТОЛЬКО в нём - asound.state, chromium.desktop, расширения
#    chromium-ext/zb-h264only и window-close-always.  Распаковываем один раз
#    в $BACKUP/system-snapshot.
SNAP="$BACKUP/system-snapshot"
if [ -f "$BACKUP/system-snapshot.tar.gz" ] && [ ! -d "$SNAP" ]; then
    tar xzf "$BACKUP/system-snapshot.tar.gz" -C "$BACKUP" && log "распакован system-snapshot.tar.gz"
fi

# 1) Скрипты в /root и /usr/local/{sbin,bin}
#    ВАЖНО: содержимое root-scripts лежит в подкаталоге root/ - копируем
#    его содержимое в /root/, а не сам подкаталог (иначе скрипты попали бы
#    в /root/root/ и юниты их не находили).
if [ -d "$BACKUP/root-scripts/root" ]; then
    cp -a "$BACKUP/root-scripts/root/." /root/ && log "скопированы /root-скрипты"
elif [ -d "$BACKUP/root-scripts" ]; then
    cp -a "$BACKUP/root-scripts/." /root/ && log "скопированы /root-скрипты"
fi
if [ -d "$BACKUP/etc-scripts/etc" ]; then
    cp -a "$BACKUP/etc-scripts/etc/." /etc/ && log "скопированы /etc-скрипты"
fi
if [ -d "$BACKUP/etc-scripts/usr" ]; then
    # Внимание: usr/local/bin/zb-screen-guard.py - политика экрана и дока
    cp -a "$BACKUP/etc-scripts/usr/." /usr/ && log "скопированы /usr/local-скрипты"
fi
# Владельцы: архивы собраны на Mac (uid 501), на планшете такого пользователя
# нет - cp -a сохранил бы чужие uid в /etc и /usr (systemd и скрипты читают
# файлы как root, но права "501" в логах и при правках путают).  Приводим
# скопированные верхнеуровневые пути к root:root.
for P in $(cd "$BACKUP/etc-scripts/etc" 2>/dev/null && ls -A); do
    chown -R root:root "/etc/$P" 2>/dev/null
done
for P in $(cd "$BACKUP/etc-scripts/usr" 2>/dev/null && ls -A); do
    chown -R root:root "/usr/$P" 2>/dev/null
done
for P in $(cd "$BACKUP/root-scripts/root" 2>/dev/null && ls -A); do
    chown -R root:root "/root/$P" 2>/dev/null
done
# Внимание: zb-kvm-uinput.py больше НЕ входит в golden build - самописный
# KVM-мост заменён на Deskflow (шаг 7b).
chmod 755 /usr/local/bin/zb-screen-guard.py \
          /usr/local/bin/zb-gnome-wayland-session.sh \
          /usr/local/bin/zb-autorotate \
          /usr/local/bin/zb-lisgd \
          /usr/local/bin/zb-transform /usr/local/bin/zb-hide-raw-video.sh \
          /usr/local/bin/uxplay-watchdog.py \
          /usr/local/sbin/*.sh /usr/local/sbin/*.py 2>/dev/null
# Скрипты пользователя (роль порта, микрофон по требованию, замеры)
chmod 755 /home/zbuser/.local/bin/*.sh /home/zbuser/.local/bin/*.py 2>/dev/null
chown -R zbuser:zbuser /home/zbuser/.local/bin 2>/dev/null
chmod 755 /root/*.sh /root/*.py 2>/dev/null
chmod 644 /root/.asoundrc 2>/dev/null

# 2) systemd-юниты
if [ -d "$BACKUP/etc-scripts/etc/systemd/system" ]; then
    cp -a "$BACKUP/etc-scripts/etc/systemd/system/." /etc/systemd/system/ && log "юниты системы"
fi
# юнит автоповорота лежит в /etc/systemd/user (системный, но запускается
# в пользовательской сессии zbuser)
if [ -f "$BACKUP/etc-scripts/etc/systemd/user/zb-autorotate.service" ]; then
    mkdir -p /etc/systemd/user
    cp -a "$BACKUP/etc-scripts/etc/systemd/user/zb-autorotate.service" /etc/systemd/user/
    chown root:root /etc/systemd/user/zb-autorotate.service
    log "юнит zb-autorotate (/etc/systemd/user)"
fi
if [ -d "$BACKUP/etc-scripts/home/zbuser/.config/systemd/user" ]; then
    cp -a "$BACKUP/etc-scripts/home/zbuser/.config/systemd/user/." \
          /home/zbuser/.config/systemd/user/ && log "юниты пользователя"
fi
chown -R zbuser:zbuser /home/zbuser/.config/systemd/user 2>/dev/null
# Симлинки включения пользовательских юнитов
mkdir -p /home/zbuser/.config/systemd/user/default.target.wants
for u in rk-audio-pro.service uxplay.service zb-ext-opts.service zb-lisgd.service \
         zb-mic-demand.service zb-usb-role-watch.service; do
    [ -f "/home/zbuser/.config/systemd/user/$u" ] || continue
    ln -sf "/home/zbuser/.config/systemd/user/$u" \
           "/home/zbuser/.config/systemd/user/default.target.wants/$u"
done
ln -sf /etc/systemd/user/zb-autorotate.service \
       /home/zbuser/.config/systemd/user/default.target.wants/zb-autorotate.service 2>/dev/null
mkdir -p /home/zbuser/.config/systemd/user/timers.target.wants
ln -sf /home/zbuser/.config/systemd/user/zb-mic-guard.timer \
       /home/zbuser/.config/systemd/user/timers.target.wants/zb-mic-guard.timer 2>/dev/null

# 3) ALSA-состояние кодека (включая SDIx2)
if [ -f "$SNAP/alsa/asound.state" ]; then
    cp -a "$SNAP/alsa/asound.state" /var/lib/alsa/asound.state && log "asound.state"
fi

# 4) /etc/environment без KWIN_*
if [ -f "$BACKUP/etc-scripts/etc/environment" ]; then
    cp -a "$BACKUP/etc-scripts/etc/environment" /etc/environment && log "/etc/environment"
fi

# 5) Chromium .desktop
if [ -f "$SNAP/config/chromium.desktop" ]; then
    cp -a "$SNAP/config/chromium.desktop" /home/zbuser/.local/share/applications/chromium.desktop
    chown zbuser:zbuser /home/zbuser/.local/share/applications/chromium.desktop && log "chromium.desktop"
fi

# 5b) Обёртка Chromium: отключён VA-API/ZeroCopy-декодер Rockchip,
#     подключается расширение "только H.264" (YouTube без VP9/AV1)
#     Путь в снимке: scripts/home/chromium-pwcam (в новой сборке) либо
#     scripts/chromium-pwcam (в старой) - проверяем оба.
for CP in "$SNAP/scripts/home/chromium-pwcam" "$SNAP/scripts/chromium-pwcam"; do
    [ -f "$CP" ] || continue
    mkdir -p /home/zbuser/.local/bin
    cp -a "$CP" /home/zbuser/.local/bin/chromium-pwcam
    chmod 755 /home/zbuser/.local/bin/chromium-pwcam
    chown zbuser:zbuser /home/zbuser/.local/bin/chromium-pwcam && log "chromium-pwcam"
    break
done
# 5b-1) Остальные живые скрипты пользователя из ~/.local/bin:
#      портал-приём, UDP-хелпер, микрофон, автоповорот, превью камер.
#      Они лежат в etc-scripts/home/zbuser/.local/bin - копируем оттуда.
if [ -d "$BACKUP/etc-scripts/home/zbuser/.local/bin" ]; then
    mkdir -p /home/zbuser/.local/bin
    for S in "$BACKUP/etc-scripts/home/zbuser/.local/bin/"*; do
        [ -f "$S" ] || continue
        b=$(basename "$S")
        cp -f "$S" "/home/zbuser/.local/bin/$b"
        chmod 755 "/home/zbuser/.local/bin/$b"
    done
    chown -R zbuser:zbuser /home/zbuser/.local/bin
    log "скрипты пользователя ~/.local/bin"
fi
if [ -d "$SNAP/config/chromium-ext/zb-h264only" ]; then
    mkdir -p /home/zbuser/.local/share/chromium-ext
    cp -a "$SNAP/config/chromium-ext/zb-h264only" /home/zbuser/.local/share/chromium-ext/
    chown -R zbuser:zbuser /home/zbuser/.local/share/chromium-ext && log "расширение H.264-only"
fi

# 5c) GNOME-расширение с постоянным крестиком закрытия
if [ -f "$SNAP/config/window-close-always/extension.js" ]; then
    ZBEXT=/home/zbuser/.local/share/gnome-shell/extensions/window-close-always@zb10s
    mkdir -p "$ZBEXT"
    cp -a "$SNAP/config/window-close-always/extension.js" "$ZBEXT/extension.js"
    [ -f "$SNAP/config/window-close-always/stylesheet.css" ] && \
        cp -a "$SNAP/config/window-close-always/stylesheet.css" "$ZBEXT/stylesheet.css"
    [ -f "$SNAP/config/window-close-always/metadata.json" ] && \
        cp -a "$SNAP/config/window-close-always/metadata.json" "$ZBEXT/metadata.json"
    chown -R zbuser:zbuser "$ZBEXT" && log "GNOME-расширение window-close-always"
fi

# 5c) Глобальный конфиг Chromium (/etc/chromium.d/00-zb-h264):
#     отключён битый VA-API декодер Rockchip, включён Wayland,
#     мобильный User-Agent и расширение zb-h264only
if [ -f "$BACKUP/etc-scripts/etc/chromium.d/00-zb-h264" ]; then
    mkdir -p /etc/chromium.d
    cp -a "$BACKUP/etc-scripts/etc/chromium.d/00-zb-h264" /etc/chromium.d/00-zb-h264
    chmod 644 /etc/chromium.d/00-zb-h264 && log "конфиг Chromium 00-zb-h264"
fi

# 5d) Микрофон виден в GNOME "Настройки -> Звук".
#     PipeWire 1.4 (ACP) берёт для rk817 legacy-путь analog-input-headset-mic,
#     у которого jack-состояние = "не воткнут" => порт "not available",
#     и gnome-control-center прячет устройство ввода.
#     Переопределяем path-конфиг: state.plugged/unplugged = unknown
#     => порт "availability unknown" => микрофон в списке.
if [ -f "$BACKUP/etc-scripts/etc/alsa-card-profile/mixer/paths/analog-input-headset-mic.conf" ]; then
    mkdir -p /etc/alsa-card-profile/mixer/paths
    cp -a "$BACKUP/etc-scripts/etc/alsa-card-profile/mixer/paths/analog-input-headset-mic.conf" \
        /etc/alsa-card-profile/mixer/paths/analog-input-headset-mic.conf
    cp -a "$BACKUP/etc-scripts/etc/alsa-card-profile/mixer/paths/analog-input-mic.conf.common" \
        /etc/alsa-card-profile/mixer/paths/analog-input-mic.conf.common 2>/dev/null
    chmod 644 /etc/alsa-card-profile/mixer/paths/*.conf
    log "override ALSA-пути (микрофон в GNOME)"
fi

# 5e) Скрипт микрофонного loopback (pw-loopback rk817 -> UAC2).
#     В нём default-source ставится через pw-metadata, а ожидание
#     устройств сделано через awk по второму полю pactl list short.
if [ -f "$BACKUP/etc-scripts/home/zbuser/.local/bin/zb-mic-uac2.sh" ]; then
    mkdir -p /home/zbuser/.local/bin
    cp -a "$BACKUP/etc-scripts/home/zbuser/.local/bin/zb-mic-uac2.sh" /home/zbuser/.local/bin/zb-mic-uac2.sh
    chmod 755 /home/zbuser/.local/bin/zb-mic-uac2.sh
    chown zbuser:zbuser /home/zbuser/.local/bin/zb-mic-uac2.sh && log "zb-mic-uac2.sh"
fi

# 5e-1) Скрипт фиксации уровней микрофона (ExecStartPost юнита zb-mic-uac2):
#       аналоговый MIC Boost 2 (67% шкалы), цифровое усиление 0.7/1.0,
#       аппаратный контроль UAC2-гаджета "PCM" на 100% (0 dB) и
#       soft-mixer=true (Mac не прыгает громкостью на максимум).
if [ -f "$BACKUP/etc-scripts/home/zbuser/.local/bin/zb-mic-level.sh" ]; then
    mkdir -p /home/zbuser/.local/bin
    cp -a "$BACKUP/etc-scripts/home/zbuser/.local/bin/zb-mic-level.sh" /home/zbuser/.local/bin/zb-mic-level.sh
    chmod 755 /home/zbuser/.local/bin/zb-mic-level.sh
    chown zbuser:zbuser /home/zbuser/.local/bin/zb-mic-level.sh && log "zb-mic-level.sh"
fi

# 5e-2) Сторож микрофона: при рестарте gnome-shell сессия
#       graphical-session.target останавливается, микрофонный сервис
#       получает SIGTERM и больше не поднимается (Restart=always после
#       явного stop не срабатывает) - Mac остаётся без микрофона.
#       Таймер каждые 15 с поднимает zb-mic-uac2.service, если он не активен.
if [ -f "$BACKUP/etc-scripts/home/zbuser/.local/bin/zb-mic-guard.sh" ]; then
    mkdir -p /home/zbuser/.local/bin
    cp -a "$BACKUP/etc-scripts/home/zbuser/.local/bin/zb-mic-guard.sh" /home/zbuser/.local/bin/zb-mic-guard.sh
    chmod 755 /home/zbuser/.local/bin/zb-mic-guard.sh
    chown zbuser:zbuser /home/zbuser/.local/bin/zb-mic-guard.sh && log "zb-mic-guard.sh"
fi
if [ -f "$BACKUP/etc-scripts/home/zbuser/.config/systemd/user/zb-mic-guard.service" ] && \
   [ -f "$BACKUP/etc-scripts/home/zbuser/.config/systemd/user/zb-mic-guard.timer" ]; then
    cp -a "$BACKUP/etc-scripts/home/zbuser/.config/systemd/user/zb-mic-guard.service" /home/zbuser/.config/systemd/user/
    cp -a "$BACKUP/etc-scripts/home/zbuser/.config/systemd/user/zb-mic-guard.timer" /home/zbuser/.config/systemd/user/
    chown zbuser:zbuser /home/zbuser/.config/systemd/user/zb-mic-guard.service \
                  /home/zbuser/.config/systemd/user/zb-mic-guard.timer
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user daemon-reload
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user enable --now zb-mic-guard.timer
    log "сторож микрофона (zb-mic-guard.timer) включён"
fi

# 5e-3) Обёртка uxplay: в ней -fs (клиентский fullscreen-запрос
#       gst-waylandsink, Mutter сам прячет верхнюю панель GNOME).
#       Без -fs окно зеркала перекрывается панелью, а Meta.Window.make_fullscreen()
#       в расширении роняет Mutter (чёрный экран, рестарт gnome-shell).
if [ -f "$BACKUP/etc-scripts/home/zbuser/uxplay-run.sh" ]; then
    cp -a "$BACKUP/etc-scripts/home/zbuser/uxplay-run.sh" /home/zbuser/uxplay-run.sh
    chmod 755 /home/zbuser/uxplay-run.sh
    chown zbuser:zbuser /home/zbuser/uxplay-run.sh && log "uxplay-run.sh (с -fs)"
fi

# 5e-4) Переключатели операций расширения zb-ws-watch@local.
#       /run/user/1001 - tmpfs, поэтому файл пишется заново (расширение при
#       отсутствии файла и так берёт рабочую комбинацию "ws panel").
#       Пустой файл = все операции выключены (аварийный режим).
if [ -d /run/user/1001 ]; then
    printf "ws panel" > /run/user/1001/zb-ext-opts
    chown zbuser:zbuser /run/user/1001/zb-ext-opts 2>/dev/null
    log "переключатели расширения: ws panel"
fi

# 5f) Лимит журнала: journald по умолчанию раздувался до 2 ГБ и 166 МБ RAM.
#     SystemMaxUse=200M + SystemKeepFree=500M.
if [ -f "$BACKUP/etc-scripts/etc/systemd/journald.conf.d/zb-limit.conf" ]; then
    mkdir -p /etc/systemd/journald.conf.d
    cp -a "$BACKUP/etc-scripts/etc/systemd/journald.conf.d/zb-limit.conf" \
        /etc/systemd/journald.conf.d/zb-limit.conf
    chmod 644 /etc/systemd/journald.conf.d/zb-limit.conf
    systemctl restart systemd-journald && log "лимит журнала (journald 200M)"
fi

# 5g) Wi-Fi без энергосбережения: на RK3562 микросон радиомодуля рвёт
#     соединение и душит скорость в 5 ГГц (Wi-Fi 6).
if [ -f "$BACKUP/etc-scripts/etc/NetworkManager/conf.d/default-wifi-powersave-on.conf" ]; then
    mkdir -p /etc/NetworkManager/conf.d
    cp -a "$BACKUP/etc-scripts/etc/NetworkManager/conf.d/default-wifi-powersave-on.conf" \
        /etc/NetworkManager/conf.d/default-wifi-powersave-on.conf
    chmod 644 /etc/NetworkManager/conf.d/default-wifi-powersave-on.conf
    log "NetworkManager: wifi.powersave = 2"
fi

# 5h) Хелпер рабочего стола для сторожа экрана (десктоп-скрин в m.youtube)
if [ -f "$BACKUP/system-snapshot/scripts/usr-local-bin/zb-current-ws.py" ] || \
   [ -f "$BACKUP/etc-scripts/usr/local/bin/zb-current-ws.py" ]; then
    for SRC in "$BACKUP/etc-scripts/usr/local/bin/zb-current-ws.py" \
               "$BACKUP/system-snapshot/scripts/usr-local-bin/zb-current-ws.py"; do
        [ -f "$SRC" ] && cp -a "$SRC" /usr/local/bin/zb-current-ws.py && break
    done
    chmod 755 /usr/local/bin/zb-current-ws.py && log "zb-current-ws.py"
fi

# 5i) Расширение GNOME Shell "zb-ws-watch@local": детектор окна AirPlay-зеркала.
#     Расширение определяет, развёрнуто ли РЕАЛЬНОЕ окно uxplay на ТЕКУЩЕМ
#     рабочем столе GNOME (global.display.get_tab_list + located_on_workspace)
#     и пишет 1/0 в /run/user/1001/zb-uxplay-visible; индекс рабочего стола -
#     в /run/user/1001/zb-active-ws.
#     Флаг zb-uxplay-visible читает сторож экрана (zb-screen-guard):
#     1 = идёт AirPlay-трансляция; 0 = нативный Linux.
#     Расширение НЕ трогает указатель: ни парковки, ни скрытия курсора,
#     ни определения активной стороны Deskflow (06.12.2026 - откат
#     прокси-обвязки).  Оно только следит за рабочим столом (панель задач,
#     анимации свайпов) и находит окно uxplay.
#
#     Пока идёт полноэкранная трансляция, расширение ОТКЛЮЧАЕТ прямой
#     unredirect композитора (иначе Mutter рисует полноэкранное окно uxplay
#     напрямую и анимации свайпов между столами обрезаются).
#     В GNOME 48 API другой, чем в старых заметках:
#       Meta.disable_unredirect_for_display() НЕ СУЩЕСТВУЕТ;
#       рабочий вызов - global.display.get_compositor().disable_unredirect()
#       (и enable_unredirect() при выключении), с фолбэком на старый API.
#     Диагностика - /run/user/1001/zb-unredirect-state (disabled=… via=…).
#     Поллинг раз в 5 с, файлы пишутся только при изменении - Mutter не
#     нагружается.
#     ВАЖНО: GNOME 48 не умеет горячо перезагружать расширения - новая
#     версия вступит в силу только со следующего входа в сессию.
#     НЕ перезагружать оболочку через kill -QUIT: SIGQUIT ставит маркер
#     аварийного запуска и включает "безопасный режим" (disable-user-extensions).
#
#     Грабли: global.get_window_actors() в GNOME 48 УДАЛЁН - старая версия
#     расширения падала в try/catch и писала 0 навсегда (зеркало никогда
#     не считалось видимым).  Рабочий API -
#     global.display.get_tab_list(Meta.TabList.NORMAL, null).
EXT_DIR=/home/zbuser/.local/share/gnome-shell/extensions
if [ -f "$BACKUP/gnome-extension.tar.gz" ]; then
    mkdir -p "$EXT_DIR"
    tar xzf "$BACKUP/gnome-extension.tar.gz" -C "$EXT_DIR"
    chown -R zbuser:zbuser "$EXT_DIR/zb-ws-watch@local"
    chmod 755 "$EXT_DIR/zb-ws-watch@local"
    chmod 644 "$EXT_DIR/zb-ws-watch@local/extension.js" \
              "$EXT_DIR/zb-ws-watch@local/metadata.json"
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        dconf write /org/gnome/shell/enabled-extensions \
        "['touchpad-gesture-customization@coooolapps.com', 'just-perfection-desktop@just-perfection', 'compiz-alike-magic-lamp-effect@hermes83.github.com', 'dash-to-dock@micxgx.gmail.com', 'window-close-always@zb10s', 'osk-fullwidth@zb10s', 'zb-ws-watch@local']" \
        && log "расширение zb-ws-watch@local установлено (работает со следующего входа в сессию)"
fi

# 5j) Вход в систему: нативный GNOME Wayland без X11 и без LightDM.
#
#     LightDM- greeter был X11: экран входа висел 20-30 с и добавлял
#     ещё 20 с чёрного экрана.  Заменяем его на greetd с мгновенным
#     безэкранным автологином прямо в нативную сессию GNOME Wayland:
#
#       /etc/greetd/config.toml      - vt=1, command=обёртка, user="zbuser"
#       /etc/pam.d/greetd            - свой PAM-стек: XDG_SESSION_CLASS=user
#                                     (штатный greetd даёт "greeter", и
#                                     systemd-logind не привязывает к сессии
#                                     systemd --user - GNOME не поднимается)
#       /etc/security/zb-greetd-env.conf - переменные для pam_env
#       /usr/local/bin/zb-gnome-wayland-session.sh - выставляет
#                                     XDG_SESSION_TYPE=wayland (без него
#                                     юнит org.gnome.Shell@wayland.service
#                                     не стартует) и source'ит /etc/profile.d
#
#     Ориентация: панель DSI-1 в native Wayland уже 1280x800 (поворот
#     задан kernel cmdline video=DSI-1:800x1280@60,rotate=270). X11-костыли
#     с Rotate и CalibrationMatrix больше не нужны - нативная сессия их
#     не читает, а калибровка тачскрина делается udev-правилом
#     /etc/udev/rules.d/99-zb-touch-calib.rules (LIBINPUT_CALIBRATION_MATRIX).
if [ -d "$BACKUP/etc-scripts/etc/greetd" ]; then
    mkdir -p /etc/greetd
    cp -a "$BACKUP/etc-scripts/etc/greetd/." /etc/greetd/ && log "greetd config.toml"
fi
if [ -f "$BACKUP/etc-scripts/etc/pam.d/greetd" ]; then
    cp -a "$BACKUP/etc-scripts/etc/pam.d/greetd" /etc/pam.d/greetd && \
        chmod 644 /etc/pam.d/greetd && log "PAM-стек greetd (XDG_SESSION_CLASS=user)"
fi
if [ -f "$BACKUP/etc-scripts/etc/security/zb-greetd-env.conf" ]; then
    mkdir -p /etc/security
    cp -a "$BACKUP/etc-scripts/etc/security/zb-greetd-env.conf" \
        /etc/security/zb-greetd-env.conf && \
        chmod 644 /etc/security/zb-greetd-env.conf && log "pam_env для greetd"
fi
if [ -f "$BACKUP/etc-scripts/usr/local/bin/zb-gnome-wayland-session.sh" ]; then
    mkdir -p /usr/local/bin
    cp -a "$BACKUP/etc-scripts/usr/local/bin/zb-gnome-wayland-session.sh" \
        /usr/local/bin/zb-gnome-wayland-session.sh
    chmod 755 /usr/local/bin/zb-gnome-wayland-session.sh && \
        log "обёртка входа в GNOME Wayland"
fi

# 5k) Убираем X11-прослойку и LightDM.  Бэкапы - в /root/backup-x11-coasts/.
if [ -d /etc/X11/xorg.conf.d ]; then
    for f in 30-panel-landscape.conf 40-gsl3673-touchscreen.conf; do
        if [ -f "/etc/X11/xorg.conf.d/$f" ]; then
            mkdir -p /root/backup-x11-coasts
            [ -f "/root/backup-x11-coasts/$f.bak" ] || \
                cp -a "/etc/X11/xorg.conf.d/$f" "/root/backup-x11-coasts/$f.bak"
            rm -f "/etc/X11/xorg.conf.d/$f"
        fi
    done
    log "убраны X11-костыли ориентации/тачскрина (бэкап в /root/backup-x11-coasts)"
fi
systemctl disable --now lightdm.service 2>/dev/null && log "LightDM отключён"
systemctl disable --now NetworkManager-wait-online.service 2>/dev/null && \
    log "NetworkManager-wait-online отключён"

# 5l) Возвращаем сервисы, которые НЕЛЬЗЯ маскировать.
#
#     Регрессия 05.12.2026: после перехода на greetd в доке остались только
#     корзина и кнопка меню приложений, а само меню было пустым.  Причина
#     оказалась НЕ в XDG_DATA_DIRS, а в масках:
#
#       * accounts-daemon.service (system) - без него GNOME Shell не может
#         инициализировать parental controls (ParentalControlsManager).
#         В shouldShowApp() при !initialized возвращается false ДЛЯ ВСЕХ
#         приложений, из-за чего AppFavorites и app grid оказываются пустыми.
#         Лог шелла: "Failed to get parental controls settings: Unit
#         accounts-daemon.service is masked".
#       * upower.service (system) - без него в верхней панели нет индикатора
#         АКБ, процента и статуса зарядки.
#       * power-profiles-daemon.service (system) - профили питания.
#       * gvfs-* и xdg-document-portal.service (user) - без них не работает
#         gnome-screenshot и портал (скриншоты/диалоги).
for u in accounts-daemon.service upower.service power-profiles-daemon.service; do
    systemctl unmask "$u" 2>/dev/null
    systemctl enable --now "$u" 2>/dev/null && log "размаскирован и запущен $u"
done
for u in gvfs-daemon.service gvfs-metadata.service gvfs-mtp-volume-monitor.service \
         gvfs-afc-volume-monitor.service gvfs-gphoto2-volume-monitor.service \
         gvfs-goa-volume-monitor.service gvfs-udisks2-volume-monitor.service \
         xdg-document-portal.service mpris-proxy.service; do
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user unmask "$u" 2>/dev/null
done
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    systemctl --user daemon-reload 2>/dev/null && log "размаскированы gvfs/portal (user)"

# 5m) zram-сжатый swap в ОЗУ (50% RAM, zstd) и Plymouth-спиннер.
#
#     zram: сжатый swap в ОЗУ вместо дискового - быстрее и не изнашивает
#     eMMC.  PERCENT=50 от общего объёма памяти (~1.4 ГБ при 2.9 ГБ RAM).
#     Дисковый /swapfile (pri=10) остаётся как нижний уровень, zram (pri=100)
#     приоритетнее.
if [ -f "$BACKUP/etc-scripts/etc/default/zramswap" ]; then
    cp -a "$BACKUP/etc-scripts/etc/default/zramswap" /etc/default/zramswap && \
        chmod 644 /etc/default/zramswap
    swapoff /dev/zram0 2>/dev/null
    echo 1 > /sys/block/zram0/reset 2>/dev/null
    systemctl restart zramswap.service 2>/dev/null && \
        log "zram пересоздан: 50% RAM, zstd"
fi
if [ -f "$BACKUP/etc-scripts/etc/plymouth/plymouthd.conf" ]; then
    cp -a "$BACKUP/etc-scripts/etc/plymouth/plymouthd.conf" \
        /etc/plymouth/plymouthd.conf && chmod 644 /etc/plymouth/plymouthd.conf
    log "конфиг Plymouth (тема и альтернатива ставятся в шаге 7b)"
fi

# 5n) SD-карта 32 ГБ: монтирование через fstab (nofail,noatime) и
#     перенос тяжёлых каталогов на неё.
#
#     ФС карты - ext4 (симлинки и права нужны дереву ядра в kbuild;
#     на vfat 14 симлинков не переносились).  UUID записан в fstab,
#     опция nofail не даёт загрузке падать без карты.
if grep -q "/mnt/sdcard" /etc/fstab 2>/dev/null; then
    mount /mnt/sdcard 2>/dev/null || true
    if mountpoint -q /mnt/sdcard; then
        mkdir -p /mnt/sdcard/kbuild /mnt/sdcard/cache/chromium
        chown zbuser:zbuser /mnt/sdcard/kbuild /mnt/sdcard/cache/chromium 2>/dev/null
        # kbuild (3.4 ГБ) - симлинком, чтобы путь не изменился
        if [ -d /home/zbuser/kbuild ] && [ ! -L /home/zbuser/kbuild ]; then
            cp -a /home/zbuser/kbuild/. /mnt/sdcard/kbuild/ 2>/dev/null
            mv /home/zbuser/kbuild /home/zbuser/kbuild.old 2>/dev/null
            ln -s /mnt/sdcard/kbuild /home/zbuser/kbuild && \
                log "kbuild перенесён на SD-карту (симлинк)"
            rm -rf /home/zbuser/kbuild.old 2>/dev/null
        fi
        # ~/.cache/chromium - симлинком
        if [ -d /home/zbuser/.cache/chromium ] && [ ! -L /home/zbuser/.cache/chromium ]; then
            cp -a /home/zbuser/.cache/chromium/. /mnt/sdcard/cache/chromium/ 2>/dev/null
            mv /home/zbuser/.cache/chromium /home/zbuser/.cache/chromium.old 2>/dev/null
            ln -s /mnt/sdcard/cache/chromium /home/zbuser/.cache/chromium && \
                log "~/.cache/chromium перенесён на SD-карту (симлинк)"
            rm -rf /home/zbuser/.cache/chromium.old 2>/dev/null
        fi
        chown -h zbuser:zbuser /home/zbuser/.cache/chromium 2>/dev/null
    else
        log "SD-карта не смонтирована - kbuild остаётся на внутреннем SSD"
    fi
fi

if [ -f "$BACKUP/etc-scripts/etc/fstab" ]; then
    cp -a "$BACKUP/etc-scripts/etc/fstab" /etc/fstab && \
        chmod 644 /etc/fstab && log "fstab с записью SD-карты"
fi

# 6) GNOME-настройки
if [ -f "$SNAP/gnome/dconf-dump.txt" ]; then
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        dconf load / < "$SNAP/gnome/dconf-dump.txt" && log "dconf GNOME"
fi

# 6a) Явно: полная плавность анимаций GNOME и снятый "безопасный режим".
#     Дамп dconf мог быть снят раньше этих правок, поэтому выставляем ключи
#     руками (иначе свайпы между столами идут без анимации, а расширения
#     молча выключены маркером аварийного запуска).
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gsettings set org.gnome.desktop.interface enable-animations true 2>/dev/null \
    && log "enable-animations = true"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gsettings set org.gnome.shell disable-user-extensions false 2>/dev/null \
    && log "disable-user-extensions = false"
# 6b) Ускоренная остановка сервисов: дефолтный SIGTERM-таймаут 90 с давал
#     долгую перезагрузку/выключение.
if [ -f /etc/systemd/system.conf.d/timeout.conf ]; then
    systemctl daemon-reload 2>/dev/null
    log "DefaultTimeoutStopSec=$(systemctl show -p DefaultTimeoutStopUSec --value 2>/dev/null)"
fi

# 7) Включение сервисов
#    zb-kvm-uinput убран: самописный KVM-мост заменён на Deskflow (шаг 7b).
#    08.12.2026: добавлен zb-usb-role-peripheral.service - роль порта Type-C
#    peripheral при загрузке.  Шаблонный zb-usb-role@.service включать нельзя
#    (он static, без [Install]).
systemctl daemon-reload && log "systemctl daemon-reload"
udevadm control --reload-rules 2>/dev/null && log "правила udev перечитаны"
systemctl enable usb-gadget zbcam-stream zb-usb-guard zb-screen-guard zb-cpufreq \
    zb-backlight-early zb-hide-raw-video rk-alsa-init zb-usb-role-peripheral \
    2>/dev/null && log "включены системные юниты"

# 7a-1) Вход без LightDM: greetd с мгновенным безэкранным автологином
#       в нативную GNOME Wayland.  display-manager.service - алиас greetd;
#       если светодим ещё владеет этим алиасом, greetd не включится.
systemctl disable lightdm.service 2>/dev/null
rm -f /etc/systemd/system/display-manager.service
systemctl daemon-reload
if [ -f /etc/systemd/system/greetd.service ]; then
    systemctl enable greetd.service 2>/dev/null && log "включён greetd.service (автологин в GNOME Wayland)"
fi

# 08.12.2026: микрофонный мост включается только по требованию.
#   zb-mic-demand.service  - наблюдатель: поднимает мост, когда Mac реально
#                            забирает звук с UAC2-гаджета.
#   zb-mic-uac2.service    - сам мост, постоянно НЕ включается.
if [ -f /home/zbuser/.config/systemd/user/zb-mic-demand.service ]; then
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user daemon-reload
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user enable zb-mic-demand.service && log "включён zb-mic-demand.service"
fi
if [ -f /home/zbuser/.config/systemd/user/zb-mic-uac2.service ]; then
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user disable zb-mic-uac2.service 2>/dev/null \
        && log "zb-mic-uac2.service выключен (мост только по требованию)"
fi

# 7a) Маски юнитов (свой список из packages/masked-by-zb.txt).
if [ -f "$SNAP/packages/masked-by-zb.txt" ]; then
    while read -r scope unit; do
        case "$scope" in
        system) systemctl mask "$unit" 2>/dev/null ;;
        user)   sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
                     DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
                     systemctl --user mask "$unit" 2>/dev/null ;;
        esac
    done < <(grep -vE '^\s*#|^\s*$' "$SNAP/packages/masked-by-zb.txt")
    log "замаскированы ненужные юниты"
fi

# 7b) Deskflow: официальный open-source KVM (github.com/deskflow/deskflow)
#     вместо самописного моста zb-kvm-uinput.  Клиент на планшете ходит на
#     сервер Mac (192.168.7.1:24800, TLS выключен), раскладка - планшет
#     строго снизу под основным дисплеем Mac.
#
#     Схема (06.12.2026, после отката прокси-обвязки):
#       deskflow-client.service    - клиент работает ПОСТОЯННО и включён сам.
#                                    Запускается в scope
#                                    app-org.deskflow.deskflow-1.scope (непустой
#                                    app_id для портала) и перед стартом ждёт
#                                    RemoteDesktop в портале (ExecStartPre
#                                    zb-portal-wait.sh) - иначе гонка
#                                    xdg-desktop-portal и бэкенда роняла клиент
#                                    ("Интерфейс ... RemoteDesktop не существует").
#                                    Подключается НАПРЯМУЮ к серверу Mac
#                                    192.168.7.1:24800 - без прокси.
#       zb-portal-accept.service   - СИСТЕМНЫЙ юнит (root, /dev/uinput):
#                                    автоподтверждение диалога "Удалённый
#                                    рабочий стол" РЕАЛЬНЫМ кликом указателя.
#                                    PermissionStore бэкенд GNOME 48 не
#                                    использует, поэтому диалог нельзя
#                                    "запомнить" - только подтверждать.
#                                    Диалог находит расширение zb-ws-watch@local
#                                    (оно пишет /run/user/1001/zb-portal-dialog).
#       xdg-desktop-portal.service.d/zb-backend.conf - бэкенд портала
#                                    (xdg-desktop-portal-gnome) поднимается ДО
#                                    фронтенда.
#
#     Убрано 06.12.2026 (откат к простой схеме):
#       zb-deskflow-proxy.service - TCP-прокси 127.0.0.1:24800 ->
#                                    192.168.7.1:24800 с правкой DINF
#                                    (1x1 -> 1280x800) и детектором активной
#                                    стороны по CINN/COUT;
#       zb-pointer-warp.service   - парковка указателя Linux в центре (640,400)
#                                    каждые 100 мс + команды роутера Mac;
#       zb-deskflow-guard.service - пуш флага трансляции на роутер Mac.
#     Прямая связь работает: клиент на Wayland присылает корректный DINF
#     (1280x800) ВТОРЫМ сообщением, когда поднимается EI-сессия, и сервер
#     Deskflow применяет его (ClientProxy1_0::recvInfo).  Первые 2-5 секунд
#     после подключения клиента сервер ещё считает экран клиента 1x1, и мышь
#     в Linux не едет - это нормально, мышь оживает сама.
#
#     ВАЖНО для Mac-части (06.12.2026, авария с зеркалом AirPlay):
#       * сервер Deskflow на Mac поднимается кнопкой «Запуск» в окне
#         приложения Deskflow - из фонового агента он падает с
#         "assistive devices does not trust this process";
#       * сервер можно поднимать ТОЛЬКО при выключенном AirPlay-зеркале:
#         при активном зеркале виртуальный дисплей 1280x800 накрывает экран
#         клиента и тот становится недостижим ("active sides: 0x00").
#         Порядок: выключить зеркало -> «Запуск» -> включить зеркало обратно;
DCLIENT=/home/zbuser/.config/systemd/user/deskflow-client.service
DWAIT_SH=/home/zbuser/.local/bin/zb-portal-wait.sh
DACCEPT_PY=/home/zbuser/.local/bin/zb-portal-accept.py
DSRC="$BACKUP/etc-scripts/home/zbuser"
if [ -f "$DSRC/.config/systemd/user/deskflow-client.service" ]; then
    mkdir -p /home/zbuser/.config/systemd/user /home/zbuser/.local/bin \
             /home/zbuser/.config/systemd/user/xdg-desktop-portal.service.d \
             /home/zbuser/.config/systemd/user/xdg-desktop-portal-gnome.service.d
    cp -a "$DSRC/.config/systemd/user/deskflow-client.service" "$DCLIENT"
    cp -a "$DSRC/.local/bin/zb-portal-wait.sh" "$DWAIT_SH"
    cp -a "$DSRC/.local/bin/zb-portal-accept.py" "$DACCEPT_PY"
    # Wrapper автоподтверждения портала: узнаёт АКТУАЛЬНЫЙ адрес шины
    # доступности (сокет пересоздаётся при каждом рестарте at-spi).
    if [ -f "$DSRC/.local/bin/zb-portal-accept-run.sh" ]; then
        cp -a "$DSRC/.local/bin/zb-portal-accept-run.sh" \
              /home/zbuser/.local/bin/zb-portal-accept-run.sh
        chmod 755 /home/zbuser/.local/bin/zb-portal-accept-run.sh
    fi
    # Помощник отправки UDP-события мосту «логика треугольника» на Mac.
    if [ -f "$DSRC/.local/bin/zb-ws-bridge-send.py" ]; then
        cp -a "$DSRC/.local/bin/zb-ws-bridge-send.py" \
              /home/zbuser/.local/bin/zb-ws-bridge-send.py
        chmod 755 /home/zbuser/.local/bin/zb-ws-bridge-send.py
        chown zbuser:zbuser /home/zbuser/.local/bin/zb-ws-bridge-send.py
    fi
    cp -a "$DSRC/.config/systemd/user/xdg-desktop-portal.service.d/zb-backend.conf" \
          /home/zbuser/.config/systemd/user/xdg-desktop-portal.service.d/zb-backend.conf
    cp -a "$DSRC/.config/systemd/user/xdg-desktop-portal-gnome.service.d/unset-gdk.conf" \
          /home/zbuser/.config/systemd/user/xdg-desktop-portal-gnome.service.d/unset-gdk.conf
    chmod 755 "$DWAIT_SH" "$DACCEPT_PY"
    chown -R zbuser:zbuser /home/zbuser/.config/systemd/user /home/zbuser/.local/bin
    # Старый ПОЛЬЗОВАТЕЛЬСКИЙ юнит автоподтверждения (AT-SPI) больше не нужен:
    # AT-SPI не отмечал чекбокс, а клавиши через uinput уходили в оболочку.
    if [ -f /home/zbuser/.config/systemd/user/zb-portal-accept.service ]; then
        sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
            DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
            systemctl --user disable --now zb-portal-accept.service 2>/dev/null
        mv -f /home/zbuser/.config/systemd/user/zb-portal-accept.service \
              "/root/zb-portal-accept.user.service.retired-$(date +%Y%m%d)" 2>/dev/null
        log "старый user-юнит zb-portal-accept убран в /root (заменён системным)"
    fi
    # Пакет deskflow (apt) ставится отдельно: apt-get install -y deskflow
    command -v deskflow-client >/dev/null 2>&1 || \
        DEBIAN_FRONTEND=noninteractive apt-get install -y deskflow >/dev/null 2>&1
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user daemon-reload
    # Обвязка 06.12.2026 убрана: прокси zb-deskflow-proxy (правка DINF +
    # детектор активной стороны), парковщик zb-pointer-warp и сторож
    # роутера zb-deskflow-guard больше не нужны.  Если они остались от
    # прежней сборки - выключаем и убираем в /root (жёсткое удаление на
    # этой плате не делаем).
    OBSOLETE_DIR=/root/zb-deskflow-obsolete-$(date +%Y%m%d)
    mkdir -p "$OBSOLETE_DIR"
    for F in /home/zbuser/.config/systemd/user/zb-deskflow-proxy.service \
             /home/zbuser/.local/bin/zb-deskflow-proxy.py \
             /home/zbuser/.config/systemd/user/zb-deskflow-guard.service \
             /home/zbuser/.local/bin/zb-deskflow-guard.sh; do
        [ -f "$F" ] && mv -f "$F" "$OBSOLETE_DIR/" 2>/dev/null
    done
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user disable --now zb-deskflow-proxy.service 2>/dev/null
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user disable --now zb-deskflow-guard.service 2>/dev/null
    for F in /etc/systemd/system/zb-pointer-warp.service \
             /home/zbuser/.local/bin/zb-pointer-warp.py; do
        [ -f "$F" ] && mv -f "$F" "$OBSOLETE_DIR/" 2>/dev/null
    done
    systemctl disable --now zb-pointer-warp.service 2>/dev/null
    systemctl daemon-reload
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user daemon-reload
    log "старая обвязка (прокси/парковщик/сторож роутера) убрана в $OBSOLETE_DIR"
    # 7b-0) Общая чистка устаревших копий: живые файлы лежат в
    #        /usr/local/{bin,sbin} и /etc/systemd/system, поэтому .bak*,
    #        .new и снятые каталоги в /root больше не нужны.
    CLEAN_DIR=/root/zb-obsolete-$(date +%Y%m%d)
    mkdir -p "$CLEAN_DIR"
    for F in /root/*.bak /root/*.bak.* /root/*.new /root/*.old \
             /root/backup-zb-* /root/backup-deskflow-client.service.bak \
             /root/deskflow-client.service.bak* /root/extension.js.bak* \
             /root/zb-deskflow-guard.*.bak* /root/zb-gnome-tune.sh.bak* \
             /root/zb-kvm-uinput.py.bak* /root/zb-perf-tune.sh.bak-orig \
             /root/zb-portal-accept.*.bak* /root/zb-screen-guard.anim.bak \
             /root/zb-screen-guard.py.bak* /root/zb-screen-guard.py.new \
             /root/zblist*.py /root/uxplay-window.service \
             /root/uxplay.service.disabled /root/zb-debug.conf.off; do
        [ -e "$F" ] && mv -f "$F" "$CLEAN_DIR/" 2>/dev/null
    done
    for D in /root/retired-* /root/zb-kvm-removed-* /root/zb-old-theme-spinner \
             /root/removed-browser-configs /root/backup-kde /root/backup-micbridge \
             /root/backup-uxplay /root/backup-cache /root/backup-chromium \
             /root/backup-autostart /root/backup-audio-paths \
             /root/backup-kvm-tests /root/backup-x11-coasts /root/backup-x11-hacks; do
        [ -d "$D" ] && mv -f "$D" "$CLEAN_DIR/" 2>/dev/null
    done
    log "устаревшие копии и снятые каталоги убраны в $CLEAN_DIR"
    # Клиент включаем (стартует при входе в сессию); --now не делаем - при
    # восстановлении сессия может быть ещё не поднята.
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user enable deskflow-client.service
    # Системные юниты (файлы скопированы шагом 1 из etc-scripts/etc).
    systemctl enable --now zb-portal-accept.service
    systemctl enable --now zb-screen-guard.service
    # Мост «логика треугольника»: расширение zb-ws-watch@local по событию
    # workspace-switched шлёт один UDP-пакет на 192.168.7.1:24805
    # (WS:1 - 1-й стол/зеркало AirPlay, WS:2 - 2-й стол/Linux).
    # Приёмник на MacBook: ~/bin/zb-triangle-bridge (см. mac-deskflow.tar.gz).
    log "Deskflow: клиент напрямую к 192.168.7.1:24800 + автоподтверждение диалога портала + мост треугольника"
fi
# Старый самописный мост KVM должен быть выключен: он занимал порт 24800
# и дублировал бы ввод вместе с Deskflow.  Юнит и скрипт переносим в
# /root/zb-kvm-removed-<дата>/ (жёсткое удаление на этой плате не делаем -
# при необходимости файлы можно достать обратно).
if systemctl list-unit-files 2>/dev/null | grep -q '^zb-kvm-uinput.service'; then
    systemctl disable --now zb-kvm-uinput.service 2>/dev/null
    KVM_RET=/root/zb-kvm-removed-$(date +%Y%m%d)
    mkdir -p "$KVM_RET"
    for F in /etc/systemd/system/zb-kvm-uinput.service \
             /usr/local/bin/zb-kvm-uinput.py; do
        [ -f "$F" ] && mv -f "$F" "$KVM_RET/" 2>/dev/null
    done
    systemctl daemon-reload
    log "zb-kvm-uinput снят и убран в $KVM_RET (заменён Deskflow)"
fi

# 7c) AirPlay: один анонс ZB10S.
#     /etc/avahi/avahi-daemon.conf содержит allow-interfaces=usb0 и
#     use-ipv6=no - иначе Mac видит два-три записи AirPlay.
#     ГРАБЛЯ: после рестарта avahi анонс пропадает (uxplay не
#     перерегистрирует службу) - поэтому uxplay перезапускается ПОСЛЕ.
if [ -f /etc/avahi/avahi-daemon.conf ]; then
    avahi-daemon --check && log "конфиг avahi корректен" || log "ВНИМАНИЕ: avahi-daemon --check не прошёл"
    systemctl restart avahi-daemon && log "перезапущен avahi-daemon"
    sleep 2
fi
# IPv6 на USB-линке выключаем: AAAA-запись имени хоста заставляла macOS
# показывать приёмник AirPlay ДВАЖДЫ (A + AAAA) и подключаться по
# link-local IPv6 без %scope - SDP ломался, клиент получал
# "Не удалось подключиться к ZB10S".
if [ -f /etc/sysctl.d/99-zb-usb0-ipv6.conf ]; then
    sysctl --system >/dev/null 2>&1
    sysctl -w net.ipv6.conf.usb0.disable_ipv6=1 >/dev/null 2>&1
    log "IPv6 на usb0 отключён (99-zb-usb0-ipv6.conf)"
fi
# Системный uxplay не нужен - работает только пользовательский.
# Сам файл юнита удаляем: он выключен и дублирует пользовательский.
if [ -f /etc/systemd/system/uxplay.service ]; then
    systemctl disable --now uxplay.service 2>/dev/null
    rm -f /etc/systemd/system/uxplay.service
    systemctl daemon-reload
    log "системный uxplay.service отключён и удалён"
fi
# 7c-1) Жесты от краёв: работает ПОЛЬЗОВАТЕЛЬСКИЙ zb-lisgd.service
#        (/home/zbuser/.config/systemd/user), он следит за поворотом экрана.
#        Системный zb-lisgd.service был выключен и заменён пользовательским -
#        его файла в сборке нет, старый тоже убираем.
if [ -f /etc/systemd/system/zb-lisgd.service ]; then
    systemctl disable --now zb-lisgd.service 2>/dev/null
    rm -f /etc/systemd/system/zb-lisgd.service
    systemctl daemon-reload
    log "системный zb-lisgd.service удалён (работает пользовательский)"
fi
if [ -f /home/zbuser/.config/systemd/user/uxplay.service ]; then
    chown -R zbuser:zbuser /home/zbuser/.config/systemd/user 2>/dev/null
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user enable --now uxplay.service 2>/dev/null
    log "запущен пользовательский uxplay.service (RTSP 7000)"
fi
# 7c-2) Автоповорот экрана (ZB_IDLE / акселерометр da223).
if [ -f /etc/systemd/user/zb-autorotate.service ]; then
    systemctl daemon-reload
    su - zbuser -c 'XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus systemctl --user enable --now zb-autorotate.service' 2>/dev/null
    log "включён zb-autorotate.service (автоповорот экрана)"
fi
# 7c-3) Жесты от краёв: с 09.12.2026 - расширение GNOME zb-ipad-gestures
#        (как на iPad), lisgd убран.  Старые снимки ещё содержат zb-lisgd -
#        выключаем и удаляем его, расширение ставим из сборки.
su - zbuser -c 'XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus systemctl --user disable --now zb-lisgd.service' 2>/dev/null
rm -f /home/zbuser/.config/systemd/user/zb-lisgd.service \
      /home/zbuser/.config/systemd/user/default.target.wants/zb-lisgd.service \
      /usr/local/bin/zb-lisgd
IPAD_SRC="$(cd "$(dirname "$0")" && pwd)/screen-control/zb-ipad-gestures@zb10s"
IPAD_DST=/home/zbuser/.local/share/gnome-shell/extensions/zb-ipad-gestures@zb10s
if [ -f "$IPAD_SRC/extension.js" ]; then
    mkdir -p "$IPAD_DST"
    cp "$IPAD_SRC/extension.js" "$IPAD_SRC/metadata.json" "$IPAD_DST/"
    chown -R zbuser:zbuser "$IPAD_DST"
    L=$(su - zbuser -c 'XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus gsettings get org.gnome.shell enabled-extensions')
    case "$L" in
        *zb-ipad-gestures@zb10s*) ;;
        *) L=$(echo "$L" | sed "s/]\$/, 'zb-ipad-gestures@zb10s']/")
           su - zbuser -c "XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus gsettings set org.gnome.shell enabled-extensions \"$L\"" ;;
    esac
    log "жесты как на iPad: zb-ipad-gestures (действует после входа в сессию)"
fi
# Столы статичные: стол 0 - зеркало AirPlay, 1 - Linux. Системный
# 00_org.gnome.shell.gschema.override для XDG_CURRENT_DESKTOP=GNOME включает
# динамические столы, и GNOME удалял пустой стол 0, как только с него уходили.
su - zbuser -c "XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus XDG_CURRENT_DESKTOP=GNOME gsettings set org.gnome.mutter dynamic-workspaces false" \
    && log "рабочие столы: статичные" || log "ВНИМАНИЕ: не удалось выключить динамические столы"
# «Повторные нажатия» (bounce keys) были включены: GNOME глотал повторное
# нажатие той же клавиши в течение 300 мс - клавиатура Mac «тупила».
su - zbuser -c "XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus XDG_CURRENT_DESKTOP=GNOME gsettings set org.gnome.desktop.a11y.keyboard bouncekeys-enable false" \
    && log "клавиатура: bounce keys выключены" || log "ВНИМАНИЕ: не удалось выключить bounce keys"
# Сочетания клавиш как на Mac.  Ядро Mac переводит ⌘/⌥/⌃ само (класс MacKeys):
# ⌘C/⌘V - Ctrl+Insert/Shift+Insert, ⌘+буква - Ctrl+буква, ⌥←/→ - Ctrl+←/→,
# ⌃←/→ - Super+PageUp/PageDown (столы), ⌃↑ и ⌘Пробел - Super+пробел (обзор),
# ⌘Q/⌘H/⌘M/⌘⇧3/4/5 - Super+то же.  Здесь - привязки GNOME для этих Super:
# Ctrl+←/→ и Ctrl+↑ оставлены приложениям (переход по словам).
su - zbuser -c 'export XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus XDG_CURRENT_DESKTOP=GNOME
W=org.gnome.desktop.wm.keybindings; SH=org.gnome.shell.keybindings
gsettings set $W switch-to-workspace-left  "[\"<Super>Page_Up\", \"<Super><Alt>Left\", \"<Control><Alt>Left\"]" &&
gsettings set $W switch-to-workspace-right "[\"<Super>Page_Down\", \"<Super><Alt>Right\", \"<Control><Alt>Right\"]" &&
gsettings set $W switch-input-source "[\"<Control>space\"]" &&
gsettings set $W switch-input-source-backward "[\"<Control><Alt>space\"]" &&
gsettings set $W close "[\"<Alt>F4\", \"<Super>q\"]" &&
gsettings set $W minimize "[\"<Super>h\", \"<Super>m\"]" &&
gsettings set $SH toggle-overview "[\"<Super>space\"]" &&
gsettings set $SH screenshot "[\"<Shift>Print\", \"<Shift><Super>3\"]" &&
gsettings set $SH show-screenshot-ui "[\"Print\", \"<Shift><Super>4\", \"<Shift><Super>5\"]"' \
    && log "клавиатура: сочетания как на Mac" || log "ВНИМАНИЕ: не удалось задать сочетания клавиш"

# 7d) Watchdog uxplay: перезапускает клиент, если GNOME Shell пересоздал
#     сокет /run/user/1001/wayland-0 (uxplay держит мёртвый сокет -> окно
#     зеркала не появляется).  Скрипт: /usr/local/bin/uxplay-watchdog.py
if [ -f /usr/local/bin/uxplay-watchdog.py ]; then
    chmod 755 /usr/local/bin/uxplay-watchdog.py
    if [ -f /etc/systemd/system/uxplay-watchdog.service ]; then
        systemctl daemon-reload
        systemctl enable --now uxplay-watchdog.service
        systemctl restart uxplay-watchdog.service
        log "запущен uxplay-watchdog.service (контроль wayland-сокета)"
    fi
fi

# 7e) Plymouth: чёрная заставка (белый логотип Debian + крутилка).
#
#     Заставку рисует plymouthd ИЗ ROOTFS: initramfs на этой плате вообще
#     не используется (в extlinux.conf нет строки initrd, в dmesg нет
#     распаковки initrd), поэтому initramfs и загрузочный раздел
#     (uboot/boot/extlinux.conf) НЕ трогаем.
#
#     Темы (файлы копируются шагом 1 из etc-scripts/usr/share/plymouth):
#       zb-debian-boot   - логотип-спираль по центру + белая крутилка снизу
#       zb-debian-reboot - крупный логотип с надписью debian, без крутилки
#     Обязательные файлы темы two-step: watermark.png, lock.png (без lock.png
#     show_splash_screen падает и plymouthd откатывается на синий ceratopsian),
#     кадры крутилки называются throbber-0001.png ... (animation-*.png
#     современный two-step не читает).
#
#     У plymouthd нет опции --theme, поэтому для перезагрузки/выключения
#     тема подменяется через /run/plymouth/themes (его plymouthd проверяет
#     первым) - drop-in'ы plymouth-{reboot,halt,poweroff}.service.d/zb-theme.conf.
THEME=/usr/share/plymouth/themes/zb-debian-boot/zb-debian-boot.plymouth
if [ -f "$THEME" ]; then
    update-alternatives --install /usr/share/plymouth/themes/default.plymouth \
        default.plymouth "$THEME" 100 >/dev/null 2>&1 || true
    update-alternatives --set default.plymouth "$THEME" >/dev/null 2>&1 || true
    if [ -f /etc/plymouth/plymouthd.conf ]; then
        sed -i 's/^Theme=.*/Theme=zb-debian-boot/' /etc/plymouth/plymouthd.conf
    else
        printf '[Daemon]\nTheme=zb-debian-boot\nShowDelay=0\n' > /etc/plymouth/plymouthd.conf
    fi
    systemctl daemon-reload
    log "тема Plymouth: zb-debian-boot (логотип + крутилка), zb-debian-reboot (перезагрузка)"
fi

# 8) Перезапуск
# NCM-модули (usbnet, u_ether, usb_f_ncm) ставим ДО перезапуска гаджета:
# usb-gadget.sh делает modprobe u_ether/usb_f_ncm и без них соберёт гаджет
# без ncm.usb0 (не будет usb0/192.168.7.2).
log "установка NCM-модулей из golden build"
bash "$BACKUP/install-ncm-modules.sh" "$BACKUP/modules-ncm" || log "ВНИМАНИЕ: install-ncm-modules.sh не отработал"
log "перезапуск usb-gadget и аудио-сервисов"
systemctl restart usb-gadget.service
sleep 18
systemctl restart rk-alsa-init.service 2>/dev/null || true

# 8a) PipeWire перечитывает override-пути только при старте демона,
#     поэтому после восстановления конфигов перезапускаем пользовательский стек.
#     ПЕРЕД рестартом фиксируем маршрут микрофона rk817:
#       Capture MIC Path = Main Mic (внутренний микрофон),
#       TDM-линия SAI0 = SDIx1 (на SDIx2/3/4 кодек отдаёт одинаковый
#       шум в обоих каналах - Mac слышал "ровный шум без голоса").
if [ -f /home/zbuser/.config/systemd/user/zb-mic-uac2.service ]; then
    rk_card=$(amixer -c 0 scontrols >/dev/null 2>&1 && echo 0)
    if [ -n "$rk_card" ]; then
        amixer -q -c "$rk_card" cset name='Capture MIC Path' 'Main Mic' >/dev/null 2>&1 || true
        amixer -q -c "$rk_card" sset 'SAI0 Receive SDIx Select' 'SDIx1' >/dev/null 2>&1 || true
        amixer -q -c "$rk_card" sset 'Main Mic' on >/dev/null 2>&1 || true
        # MIC Boost Gain: 3 (30 dB) клиппит левый канал (0 dBFS) - Mac слышит
        # хрип.  2 (20 dB, 67% шкалы) - чистый сигнал с запасом ~20 dB.
        amixer -q -c "$rk_card" sset 'MIC Boost Gain' 2,2 >/dev/null 2>&1 || true
        amixer -q -c "$rk_card" sset 'ADC PGA Gain' 15,15 >/dev/null 2>&1 || true
        log "маршрут микрофона: Main Mic + SDIx1, MIC Boost 2 (20 dB)"
    fi
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null
    sleep 6
    sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
        systemctl --user restart zb-mic-uac2.service 2>/dev/null
    log "перезапущены pipewire/wireplumber/zb-mic-uac2"
fi

# 8b) NetworkManager перечитывает conf.d при перезапуске; без этого
#     wifi.powersave=2 применится только при следующем подключении.
if [ -f /etc/NetworkManager/conf.d/default-wifi-powersave-on.conf ]; then
    systemctl restart NetworkManager && log "перезапущен NetworkManager"
    sleep 10
fi

log "=== Готово. Проверка ==="
echo "--- состояние UDC ---"
cat /sys/class/udc/fe500000.usb/state 2>/dev/null
echo "--- SDIx (должно быть SDIx2) ---"
amixer -c 0 sget 'SAI0 Receive SDIx Select' 2>/dev/null | tail -2
echo "--- аудио ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    pactl list short sources 2>/dev/null
echo "--- порт ввода (должно быть 'availability unknown', не 'not available') ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    pactl list cards 2>/dev/null | grep -A1 "analog-input" | head -2
echo "--- UVC (должно быть 1280x960) ---"
cat /sys/kernel/config/usb_gadget/g1/functions/uvc.uvc0/streaming/mjpeg/mjpeg/1/wWidth 2>/dev/null
cat /sys/kernel/config/usb_gadget/g1/functions/uvc.uvc0/streaming/mjpeg/mjpeg/1/wHeight 2>/dev/null
echo "--- Wi-Fi power save (должно быть 'off') ---"
iw dev wlan0 get power_save 2>/dev/null
echo "--- журнал (должно быть ~200M) ---"
journalctl --disk-usage 2>/dev/null
echo "--- старый KVM-мост (должно быть not-found / пусто) ---"
systemctl is-enabled zb-kvm-uinput.service 2>/dev/null || echo "zb-kvm-uinput: отсутствует (OK)"
ls /usr/local/bin/zb-kvm-uinput.py /etc/systemd/system/zb-kvm-uinput.service 2>/dev/null
echo "--- Deskflow: версия клиента ---"
deskflow-client --version 2>/dev/null | head -1
echo "--- Deskflow: клиент (должен быть active) и куда подключён ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    systemctl --user is-active deskflow-client.service 2>/dev/null
grep -h 'ExecStart=.*deskflow-client' \
    /home/zbuser/.config/systemd/user/deskflow-client.service 2>/dev/null
echo "--- Deskflow: автоподтверждение диалога портала (active) ---"
systemctl is-active zb-portal-accept.service 2>/dev/null
echo "--- Старая обвязка (должно быть not-found) ---"
systemctl is-enabled zb-pointer-warp.service 2>/dev/null || echo "zb-pointer-warp: отсутствует (OK)"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    systemctl --user is-enabled zb-deskflow-proxy.service 2>/dev/null || \
    echo "zb-deskflow-proxy: отсутствует (OK)"
echo "--- Deskflow: порядок порталов (бэкенд до фронтенда) ---"
cat /home/zbuser/.config/systemd/user/xdg-desktop-portal.service.d/zb-backend.conf 2>/dev/null
echo "--- позиция указателя Linux (обновляется расширением) ---"
cat /run/user/1001/zb-pointer-pos 2>/dev/null
echo "--- флаги расширения (zb-uxplay-visible / zb-active-ws / unredirect) ---"
for f in zb-uxplay-visible zb-active-ws zb-unredirect-state; do
    printf '%s: %s\n' "$f" "$(cat /run/user/1001/$f 2>/dev/null)"
done
echo "--- анимации GNOME (должно быть true) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gsettings get org.gnome.desktop.interface enable-animations 2>/dev/null
echo "--- таймаут остановки сервисов (должно быть 3s) ---"
systemctl show -p DefaultTimeoutStopUSec 2>/dev/null
echo "--- безопасный режим GNOME (должно быть false) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gsettings get org.gnome.shell disable-user-extensions 2>/dev/null
echo "--- порт 24800 на планшете (должен быть СВОБОДЕН: сервер на Mac) ---"
ss -tlnp 2>/dev/null | grep 24800 || echo "порт 24800 свободен (OK)"
echo "--- виртуальные устройства ввода ---"
ls /dev/uinput 2>/dev/null && echo "uinput: OK"
echo "--- портал RemoteDesktop (должен быть интерфейс) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    busctl --user introspect org.freedesktop.impl.portal.desktop.gnome \
    /org/freedesktop/portal/desktop 2>/dev/null | grep -c RemoteDesktop
echo "--- вход: greetd (должен быть enabled) ---"
systemctl is-enabled greetd.service 2>/dev/null
echo "--- LightDM (должен быть disabled/inactive) ---"
systemctl is-active lightdm.service 2>/dev/null
echo "--- X11-костыли (должно быть пусто) ---"
ls /etc/X11/xorg.conf.d/30-panel-landscape.conf \
   /etc/X11/xorg.conf.d/40-gsl3673-touchscreen.conf 2>/dev/null
echo "--- AirPlay-приёмник: порт 7000 (RTSP) ---"
ss -ltnp 2>/dev/null | grep 7000 || echo "порт 7000 не слушается"
echo "--- GNOME-сессия: тип и класс (должны быть wayland/user) ---"
loginctl list-sessions --no-legend 2>/dev/null
echo "--- разрешение экрана (должно быть 1280x800) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gdbus call --session --dest org.gnome.Mutter.DisplayConfig \
    --object-path /org/gnome/Mutter/DisplayConfig \
    --method org.gnome.Mutter.DisplayConfig.GetCurrentState 2>/dev/null \
    | grep -o "1280x800@[0-9.]*" | head -1
echo "--- accounts-daemon (должен быть active: без него пустые док и меню) ---"
systemctl is-active accounts-daemon.service 2>/dev/null
echo "--- upower (должен быть active: индикатор АКБ) ---"
systemctl is-active upower.service 2>/dev/null
upower -d 2>/dev/null | grep -E "present|state:" | head -3
echo "--- SD-карта (должна быть смонтирована) ---"
mountpoint -q /mnt/sdcard && echo "SD: смонтирована" || echo "SD: не смонтирована"
df -h /mnt/sdcard 2>/dev/null | tail -1
echo "--- zram (должен быть ~50% RAM) ---"
swapon --show 2>/dev/null | grep zram
echo "--- Plymouth-тема (должна быть zb-debian-boot) ---"
grep '^Theme' /etc/plymouth/plymouthd.conf 2>/dev/null
echo "--- safe mode выключен (должно быть false) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gsettings get org.gnome.shell disable-user-extensions 2>/dev/null
echo "--- фавориты дока (не должно быть пусто) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    gsettings get org.gnome.shell favorite-apps 2>/dev/null
echo "--- МИКРОФОН: мост rk817 -> UAC2 (должен быть active) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    systemctl --user is-active zb-mic-uac2.service 2>/dev/null
echo "--- МИКРОФОН: UAC2-гаджет на хосте (должен быть ALSA-приёмник) ---"
ls /sys/kernel/config/usb_gadget/g1/functions/uac2b.usb0/ 2>/dev/null | head -3
echo "--- КАМЕРА: мост zbcam (должен быть active) ---"
systemctl is-active zbcam-stream.service 2>/dev/null
echo "--- ЖЕСТЫ: пользовательский zb-lisgd (должен быть active) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    systemctl --user is-active zb-lisgd.service 2>/dev/null
echo "--- АВТОПОВОРОТ: zb-autorotate (должен быть active) ---"
sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
    systemctl --user is-active zb-autorotate.service 2>/dev/null
echo "--- МЁРТВЫЕ ФАЙЛЫ (должно быть пусто) ---"
ls /etc/systemd/system/uxplay.service \
   /etc/systemd/system/zb-lisgd.service \
   /usr/local/bin/zb-screen-guard.py.bak.* \
   /root/zb-kvm-uinput.py /root/zb-deskflow-proxy.py 2>/dev/null
echo "--- СКРИПТЫ В /root (должны быть живыми) ---"
ls /root/zbcam-stream.py /root/usb-gadget.sh /root/gadget-extra.sh 2>/dev/null
echo "--- КАМЕРА: узел UVC-гаджета (должен быть /dev/video32) ---"
ls -l /dev/video32 2>/dev/null || echo "нет /dev/video32"
echo "--- КАМЕРА: исходники rkcif/rkisp (фронталка = GC02M1) ---"
v4l2-ctl --list-devices 2>/dev/null | grep -E "^dwc3|video32" -A1 | head -4
echo "--- AirPlay: постоянный MAC приёмника (должен быть 02:5A:42:31:30:53) ---"
grep -E "^MAC=" /home/zbuser/uxplay-run.sh 2>/dev/null
echo "--- Лог uxplay (последние строки) ---"
tail -5 /tmp/uxplay.log 2>/dev/null
log "=== Восстановление завершено ==="
