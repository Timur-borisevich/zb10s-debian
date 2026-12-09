#!/bin/bash
# ZB10S: снять снимок текущего состояния планшета (точка отката).
#
# Запускать на планшете от root:
#   adb shell sh /tmp/make-snapshot.sh [каталог_вывода]
#
# Скрипт только читает систему и пишет в каталог вывода (по умолчанию
# /tmp/zb-snap-<дата>). Ничего в системе не меняет.
#
# Состав архивов повторяет прежний снимок (etc-scripts, root-scripts,
# gnome-extension, system-snapshot), чтобы restore.sh работал без правок,
# плюс добавлены файлы сегодняшних правок (udev, polkit, юниты роли порта,
# микрофон по требованию) и каталог state/ с текущим состоянием железа.

set -u

OUT="${1:-/tmp/zb-snap-$(date +%Y%m%d-%H%M)}"
STAGE="$OUT/stage"
T="setpriv --reuid=1001 --regid=1001 --clear-groups env HOME=/home/zbuser XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus"

mkdir -p "$STAGE"/etc-scripts "$STAGE"/root-scripts "$STAGE"/gnome-extension \
         "$STAGE"/system-snapshot

log() { echo "[$(date '+%F %T')] $*"; }

# Копировать пути (без ведущего /) с сохранением структуры каталогов.
copy_parents() {
    local dest="$1"; shift
    local p
    for p in "$@"; do
        if [ -e "/$p" ]; then
            cp -a --parents "/$p" "$dest/" 2>/dev/null || log "не скопирован: /$p"
        else
            log "нет в системе: /$p"
        fi
    done
}

# --- 1) etc-scripts -------------------------------------------------------
log "=== etc-scripts ==="
copy_parents "$STAGE/etc-scripts" \
    etc/NetworkManager etc/X11 etc/alsa-card-profile etc/asound.conf etc/avahi \
    etc/chromium.d etc/default etc/environment etc/fstab etc/greetd etc/pam.d \
    etc/plymouth etc/security etc/sysctl.d etc/systemd etc/xdg \
    etc/udev/rules.d etc/polkit-1/rules.d \
    home/zbuser/.config/systemd/user home/zbuser/.local/bin home/zbuser/uxplay-run.sh \
    usr/local/bin usr/local/sbin \
    usr/lib/aarch64-linux-gnu/gstreamer-1.0/rkbayerfix.so \
    usr/share/plymouth/themes/zb-debian-boot \
    usr/share/plymouth/themes/zb-debian-reboot \
    etc/zb10s usr/local/lib usr/local/share/zbnpu usr/lib/librknnrt.so \
    var/lib/zbcam \
    home/zbuser/.config/autostart home/zbuser/.config/environment.d \
    home/zbuser/.config/wireplumber

# --- 2) root-scripts ------------------------------------------------------
log "=== root-scripts ==="
copy_parents "$STAGE/root-scripts" \
    root/gadget-extra.sh root/zbcam-stream.py root/usb-gadget.sh \
    root/wait-uac2-card.sh root/.asoundrc root/uvc-setup.py \
    root/perf-experiments.sh root/gst-rkbayerfix \
    root/src/zb-mic.c root/src/rknn/zbnpu.c root/src/rknn/npu-test.c

# --- 3) gnome-extension ---------------------------------------------------
log "=== gnome-extension ==="
ext=/home/zbuser/.local/share/gnome-shell/extensions/zb-ws-watch@local
if [ -d "$ext" ]; then
    cp -a "$ext" "$STAGE/gnome-extension/"
else
    log "нет расширения zb-ws-watch@local"
fi

# --- 4) system-snapshot ---------------------------------------------------
log "=== system-snapshot ==="
S="$STAGE/system-snapshot"
mkdir -p "$S"/gnome "$S"/systemd/system "$S"/systemd/user "$S"/config \
         "$S"/scripts/root "$S"/scripts/usr-local-bin "$S"/scripts/home \
         "$S"/packages "$S"/usb-gadget "$S"/alsa/paths "$S"/state

# GNOME-настройки (от имени zbuser)
$T sh -c 'gsettings get org.gnome.desktop.wm.preferences' \
    > "$S/gnome/gsettings-org-gnome-desktop-wm-preferences.txt" 2>/dev/null
$T sh -c 'gsettings get org.gnome.desktop.interface' \
    > "$S/gnome/gsettings-org-gnome-desktop-interface.txt" 2>/dev/null
$T sh -c 'gsettings get org.gnome.shell' \
    > "$S/gnome/gsettings-org-gnome-shell.txt" 2>/dev/null
$T sh -c 'gsettings get org.gnome.desktop.input-sources sources' \
    > "$S/gnome/gsettings-org-gnome-desktop-input-sources.txt" 2>/dev/null
$T sh -c 'gsettings get org.gnome.desktop.interface toolkit-accessibility' \
    > "$S/gnome/gsettings-org-gnome-desktop-interface-toolkit-accessibility.txt" 2>/dev/null
$T sh -c 'dconf dump /' > "$S/gnome/dconf-dump.txt" 2>/dev/null

# Системные юниты
for f in /etc/systemd/system/zb-*.service /etc/systemd/system/zb-*.timer \
         /etc/systemd/system/uxplay*.service /etc/systemd/system/zbcam*.service; do
    [ -f "$f" ] && cp -a "$f" "$S/systemd/system/"
done
ls -l /etc/systemd/system/*.wants 2>/dev/null > "$S/systemd/system/wants-symlinks.txt"
ls -l /etc/systemd/system/multi-user.target.wants 2>/dev/null \
    > "$S/systemd/system/multi-user-wants.txt"

# Пользовательские юниты
for f in /home/zbuser/.config/systemd/user/zb-* \
         /home/zbuser/.config/systemd/user/uxplay* \
         /home/zbuser/.config/systemd/user/rk-* \
         /home/zbuser/.config/systemd/user/rkcam* \
         /home/zbuser/.config/systemd/user/rkisp1* \
         /home/zbuser/.config/systemd/user/phosh-* \
         /home/zbuser/.config/systemd/user/deskflow*; do
    [ -f "$f" ] && cp -a "$f" "$S/systemd/user/"
done
ls -l /home/zbuser/.config/systemd/user/default.target.wants 2>/dev/null \
    > "$S/systemd/user/default-target-wants.txt"

# Конфигурация: расширения и chromium
[ -d /home/zbuser/.local/share/gnome-shell/extensions/window-close-always@zb10s ] && \
    cp -a /home/zbuser/.local/share/gnome-shell/extensions/window-close-always@zb10s \
          "$S/config/window-close-always"
[ -d /home/zbuser/.local/share/chromium-ext ] && \
    cp -a /home/zbuser/.local/share/chromium-ext "$S/config/chromium-ext"
[ -f /home/zbuser/.local/share/applications/chromium.desktop ] && \
    cp -a /home/zbuser/.local/share/applications/chromium.desktop "$S/config/chromium.desktop"

# Скрипты
for f in gadget-extra.sh zbcam-stream.py usb-gadget.sh wait-uac2-card.sh \
         .asoundrc uvc-setup.py perf-experiments.sh; do
    [ -f "/root/$f" ] && cp -a "/root/$f" "$S/scripts/root/"
done
cp -a /usr/local/bin/. "$S/scripts/usr-local-bin/" 2>/dev/null
cp -a /home/zbuser/.local/bin/. "$S/scripts/home/" 2>/dev/null

# Пакеты и юниты
dpkg -l > "$S/packages/installed.txt" 2>/dev/null
dpkg --get-selections > "$S/packages/selections.txt" 2>/dev/null
systemctl list-unit-files > "$S/packages/enabled-units.txt" 2>/dev/null
$T sh -c 'systemctl --user list-unit-files' > "$S/packages/enabled-user-units.txt" 2>/dev/null
$T sh -c 'systemctl --user list-units --all' > "$S/packages/user-units-all.txt" 2>/dev/null
systemctl list-unit-files --state=masked > "$S/packages/masked-units.txt" 2>/dev/null
$T sh -c 'systemctl --user list-unit-files --state=masked' \
    > "$S/packages/masked-user-units.txt" 2>/dev/null
systemctl list-units --type=service --state=running > "$S/packages/running-units.txt" 2>/dev/null

# Курируемый список масок: берём готовый, если положили рядом со снимком.
if [ -f "$OUT/masked-by-zb.txt" ]; then
    cp -a "$OUT/masked-by-zb.txt" "$S/packages/masked-by-zb.txt"
    log "masked-by-zb.txt взят из переданного файла"
else
    log "ВНИМАНИЕ: $OUT/masked-by-zb.txt не передан, список масок не попадёт в снимок"
fi

# USB-гаджет
for a in idVendor idProduct bcdUSB bcdDevice; do
    [ -r "/sys/kernel/config/usb_gadget/g1/$a" ] && \
        cat "/sys/kernel/config/usb_gadget/g1/$a" > "$S/usb-gadget/$a"
done
[ -f /root/usb-gadget.sh ] && cp -a /root/usb-gadget.sh "$S/usb-gadget/"

# ALSA
[ -f /var/lib/alsa/asound.state ] && cp -a /var/lib/alsa/asound.state "$S/alsa/"
for f in analog-input-headset-mic.conf analog-input-mic.conf.common; do
    [ -f "/etc/alsa-card-profile/mixer/paths/$f" ] && \
        cp -a "/etc/alsa-card-profile/mixer/paths/$f" "$S/alsa/paths/"
done

# Текущее состояние железа и служб
cat /etc/os-release > "$S/state/os-release" 2>/dev/null
uname -a > "$S/state/uname.txt" 2>/dev/null
cat /sys/devices/platform/ff740000.usb2-phy/otg_mode > "$S/state/otg_mode" 2>/dev/null
cat /sys/class/udc/*/state > "$S/state/udc-state" 2>/dev/null
for f in governor min_freq max_freq cur_freq polling_interval; do
    printf '%s=' "$f"
    cat "/sys/class/devfreq/ff320000.gpu/$f" 2>/dev/null || echo "нет"
done > "$S/state/gpu-devfreq.txt"
systemctl is-enabled zb-usb-role-peripheral.service \
    > "$S/state/zb-usb-role-peripheral.is-enabled" 2>&1
$T sh -c 'systemctl --user is-active uxplay.service zb-usb-role-watch.service zb-lisgd.service' \
    > "$S/state/user-services.txt" 2>&1
systemctl is-active zb-mic.service zb-link.service zbcam-stream.service zb-adb-usb-only.service \
    > "$S/state/system-services.txt" 2>&1
curl -s --max-time 2 http://127.0.0.1:8556/status > "$S/state/camera-status.txt" 2>&1
uptime > "$S/state/uptime.txt" 2>/dev/null
date '+%F %T' > "$S/state/snapshot-date.txt"

# --- 5) Упаковка ----------------------------------------------------------
log "=== упаковка ==="
cd "$STAGE" || exit 1
for d in etc-scripts root-scripts gnome-extension system-snapshot; do
    tar czf "$OUT/$d.tar.gz" "$d" && log "$d.tar.gz: $(du -h "$OUT/$d.tar.gz" | cut -f1)"
done

log "=== готово: $OUT ==="
ls -l "$OUT"/*.tar.gz
