#!/bin/bash
# install.sh — накат золотой сборки ZB10S поверх уже живого Debian.
#
# Что делает:
#   1. определяет целевого пользователя (UID >= 1000) и его домашний каталог;
#   2. делает резервную копию ВСЕХ файлов, которые будет перезаписывать,
#      и пишет рядом rollback.sh (откат одной командой);
#   3. подставляет в payload имя пользователя, домашний каталог и UID
#      (вместо плейсхолдеров @ZBUSER@/@ZBHOME@/@ZBUID@);
#   4. копирует скрипты, systemd-юниты, правила udev, конфиги greetd,
#      Plymouth, расширения GNOME, модули ядра и пользовательские файлы;
#   5. доустанавливает недостающие пакеты (apt или кэш .deb в payload/debs);
#   6. включает и маскирует юниты как в золотой сборке, перезагружает udev,
#      пересобирает initramfs с темой Plymouth;
#   7. загружает обезличенный дамп dconf (без Wi-Fi-паролей).
#
# Запуск: sudo ./install.sh [--user ИМЯ] [--yes] [--start] [--no-packages]
#                            [--no-dconf] [--no-initramfs] [--dry-run]
#                            [--backup-dir КАТАЛОГ]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PAYLOAD="$HERE/payload"
TREE="$PAYLOAD/tree"

ZBUSER=""; ZBHOME=""; ZBUID=""; ZBGID=""
NO_PACKAGES=0; NO_DCONF=0; NO_INITRAMFS=0; START_UNITS=0
ASSUME_YES=0; DRY=0; BACKUP_DIR=""

log()  { printf '%s\n' "$*"; }
warn() { printf 'ВНИМАНИЕ: %s\n' "$*" >&2; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Использование: install.sh [опции]

  --user ИМЯ        целевой пользователь (по умолчанию — первый с UID >= 1000
                    или $SUDO_USER)
  --backup-dir КАТ  каталог резервной копии
                    (по умолчанию /root/zb-installer-backup-<дата-время>)
  --start           сразу запустить включаемые юниты (по умолчанию только enable)
  --no-packages     не доустанавливать пакеты
  --no-dconf        не применять дамп настроек GNOME
  --no-initramfs    не пересобирать initramfs и не менять тему Plymouth
  --dry-run         показать план и выйти
  --yes             без подтверждения
  -h, --help        эта справка
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --user)        ZBUSER="${2:-}"; shift 2 ;;
    --backup-dir)  BACKUP_DIR="${2:-}"; shift 2 ;;
    --start)       START_UNITS=1; shift ;;
    --no-packages) NO_PACKAGES=1; shift ;;
    --no-dconf)    NO_DCONF=1; shift ;;
    --no-initramfs) NO_INITRAMFS=1; shift ;;
    --dry-run)     DRY=1; shift ;;
    --yes|-y)      ASSUME_YES=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "неизвестная опция: $1 (см. --help)" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "запускать от root (sudo ./install.sh)"
[ -d "$TREE" ] || die "нет каталога payload/tree рядом со скриптом ($TREE)"
[ -f "$PAYLOAD/manifest.json" ] || die "нет payload/manifest.json"

# ---------------------------------------------------------------- пользователь
if [ -z "$ZBUSER" ]; then
  if [ -n "${SUDO_USER:-}" ] && getent passwd "$SUDO_USER" >/dev/null 2>&1; then
    ZBUSER="$SUDO_USER"
  else
    ZBUSER="$(getent passwd | awk -F: '$3>=1000 && $3<65000 && $7 !~ /(nologin|false)$/ {print $1; exit}')"
  fi
fi
[ -n "$ZBUSER" ] || die "не нашёл обычного пользователя — укажите --user ИМЯ"
getent passwd "$ZBUSER" >/dev/null 2>&1 || die "пользователя $ZBUSER не существует"
ZBHOME="$(getent passwd "$ZBUSER" | cut -d: -f6)"
ZBUID="$(getent passwd "$ZBUSER" | cut -d: -f3)"
ZBGID="$(getent passwd "$ZBUSER" | cut -d: -f4)"
[ -d "$ZBHOME" ] || die "нет домашнего каталога $ZBHOME"

KVER="$(uname -r)"
[ -n "$BACKUP_DIR" ] || BACKUP_DIR="/root/zb-installer-backup-$(date +%Y%m%d-%H%M%S)"

# ---------------------------------------------------------------------- план
log "== План =="
log "пользователь:      $ZBUSER (uid $ZBUID, gid $ZBGID)"
log "домашний каталог:  $ZBHOME"
log "ядро:              $KVER"
log "резервная копия:   $BACKUP_DIR"
log "пакеты:            $([ $NO_PACKAGES -eq 1 ] && echo 'пропустить' || echo 'доустановить недостающие')"
log "dconf:             $([ $NO_DCONF -eq 1 ] && echo 'пропустить' || echo 'применить')"
log "initramfs:         $([ $NO_INITRAMFS -eq 1 ] && echo 'пропустить' || echo 'пересобрать')"
log "юниты:             $([ $START_UNITS -eq 1 ] && echo 'enable + start' || echo 'только enable')"
if [ "$KVER" != "6.1.162" ]; then
  warn "модули ядра в payload собраны под 6.1.162, а сейчас $KVER — v4l2loopback,"
  warn "usb_f_ncm, usb_f_uac2b, gc02m1 и rkcif_late_bind не загрузятся."
fi
if [ $DRY -eq 1 ]; then
  log "(dry-run) ничего не меняю."
  exit 0
fi
if [ $ASSUME_YES -eq 0 ]; then
  printf 'Продолжить? [y/N] '
  read -r ans || ans=""
  case "$ans" in y|Y|yes|д|да) ;; *) log "Отменено."; exit 0 ;; esac
fi

mkdir -p "$BACKUP_DIR"

# ------------------------------------------------- подстановка плейсхолдеров
STAGE="$(mktemp -d /tmp/zb-install.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
cp -a "$TREE/." "$STAGE/"

python3 - "$STAGE" "$ZBUSER" "$ZBHOME" "$ZBUID" <<'PY'
import os
import sys

stage, user, home, uid = sys.argv[1:5]
pairs = [("@ZBUSER@", user), ("@ZBHOME@", home), ("@ZBUID@", uid)]
changed = 0
for root, dirs, files in os.walk(stage):
    for name in files:
        path = os.path.join(root, name)
        try:
            with open(path, "rb") as f:
                raw = f.read()
        except OSError:
            continue
        if b"\x00" in raw[:8192]:
            continue
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            continue
        new = text
        for key, value in pairs:
            new = new.replace(key, value)
        if new != text:
            with open(path, "w", encoding="utf-8") as f:
                f.write(new)
            changed += 1
print("подставлено плейсхолдеров в файлах: %d" % changed)
PY

# ------------------------------------------------------------ резервная копия
python3 - "$PAYLOAD/manifest.json" "$BACKUP_DIR" "$ZBHOME" <<'PY'
import json
import os
import shutil
import sys

manifest_path, backup_dir, home = sys.argv[1:4]
with open(manifest_path, encoding="utf-8") as f:
    files = json.load(f)["files"]

files_root = os.path.join(backup_dir, "files")
created = []
backed = 0
for item in files:
    rel = item["path"]
    if rel.startswith("home/USER/"):
        target = os.path.join(home, rel[len("home/USER/"):])
    else:
        target = os.path.join("/", rel)
    if os.path.lexists(target):
        dst = os.path.join(files_root, target.lstrip("/"))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.islink(target):
            link = os.readlink(target)
            if os.path.lexists(dst):
                os.remove(dst)
            os.symlink(link, dst)
        else:
            shutil.copy2(target, dst)
        backed += 1
    else:
        created.append(target)

with open(os.path.join(backup_dir, "created.txt"), "w", encoding="utf-8") as f:
    for path in created:
        f.write(path + "\n")

rollback = """#!/bin/bash
# Откат установщика ZB10S: восстановить перезаписанные файлы и убрать созданные.
set -e
BACKUP_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$BACKUP_DIR/files" ]; then
  (cd "$BACKUP_DIR/files" && tar -cf - .) | (cd / && tar -xf -)
fi
if [ -f "$BACKUP_DIR/created.txt" ]; then
  while read -r p; do
    [ -n "$p" ] && rm -f "$p"
  done < "$BACKUP_DIR/created.txt"
fi
systemctl daemon-reload || true
echo "Откат выполнен. Перезагрузите планшет."
"""
with open(os.path.join(backup_dir, "rollback.sh"), "w", encoding="utf-8") as f:
    f.write(rollback)
os.chmod(os.path.join(backup_dir, "rollback.sh"), 0o755)

print("резервная копия: перезаписываемых файлов %d, новых файлов %d"
      % (backed, len(created)))
PY

# снимок состояния systemd — на случай ручного отката
systemctl list-unit-files --no-pager > "$BACKUP_DIR/systemd-unit-files.txt" 2>&1 || true
systemctl list-units --all --no-pager > "$BACKUP_DIR/systemd-units.txt" 2>&1 || true

# ------------------------------------------------------------------ установка
log "== Установка файлов =="
for d in etc usr lib root; do
  [ -d "$STAGE/$d" ] || continue
  cp -a "$STAGE/$d/." "/$d/"
  log "  /$d обновлён"
done

if [ -d "$STAGE/home/USER" ]; then
  tar -C "$STAGE/home/USER" -cf - . \
    | tar -C "$ZBHOME" -xf - --no-same-owner --owner="$ZBUID" --group="$ZBGID"
  log "  $ZBHOME обновлён"
fi

# ------------------------------------------------------------------- модули
if [ -d /lib/modules/6.1.162/extra ]; then
  depmod -a || warn "depmod завершился с ошибкой"
  if [ "$KVER" = "6.1.162" ]; then
    log "  модули ядра установлены и depmod выполнен"
  else
    warn "модули лежат в /lib/modules/6.1.162/extra, ядро $KVER их не увидит"
  fi
fi

# ------------------------------------------------------------------- пакеты
if [ $NO_PACKAGES -eq 0 ]; then
  log "== Пакеты =="
  if ls "$PAYLOAD"/debs/*.deb >/dev/null 2>&1; then
    log "  найден кэш .deb — ставлю из него"
    dpkg -i "$PAYLOAD"/debs/*.deb || apt-get -f install -y
  else
    MISSING=()
    while read -r pkg; do
      case "$pkg" in ''|\#*) continue ;; esac
      if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'ok installed'; then
        MISSING+=("$pkg")
      fi
    done < "$PAYLOAD/packages/zb-required.txt"
    if [ ${#MISSING[@]} -eq 0 ]; then
      log "  все нужные пакеты уже установлены"
    else
      log "  недостаёт ${#MISSING[@]} пакетов: ${MISSING[*]}"
      apt-get update
      apt-get install -y --no-install-recommends "${MISSING[@]}"
    fi
  fi
fi

# ------------------------------------------------------------------- systemd
log "== systemd =="
systemctl daemon-reload

while read -r unit; do
  case "$unit" in ''|\#*) continue ;; esac
  if systemctl enable "$unit" >/dev/null 2>&1; then
    if [ $START_UNITS -eq 1 ]; then
      systemctl start "$unit" || warn "не удалось запустить $unit"
    fi
  else
    warn "не удалось включить $unit"
  fi
done < "$PAYLOAD/system/enable-system.txt"

while read -r unit; do
  case "$unit" in ''|\#*) continue ;; esac
  systemctl mask "$unit" >/dev/null 2>&1 || true
done < "$PAYLOAD/system/mask-system.txt"

# greetd — единственный display manager золотой сборки
systemctl enable greetd.service >/dev/null 2>&1 || warn "не удалось включить greetd"

# пользовательские юниты: симлинки в ~/.config/systemd/user/<цель>.wants
while read -r unit target; do
  case "$unit" in ''|\#*) continue ;; esac
  [ -n "$target" ] || continue
  wants="$ZBHOME/.config/systemd/user/$target.wants"
  mkdir -p "$wants"
  ln -sfn "../$unit" "$wants/$unit"
  chown -R "$ZBUID:$ZBGID" "$ZBHOME/.config/systemd/user" 2>/dev/null || true
done < "$PAYLOAD/system/enable-user.txt"

# ---------------------------------------------------------------------- udev
udevadm control --reload-rules 2>/dev/null || warn "udevadm control не отработал"
udevadm trigger 2>/dev/null || true

# ------------------------------------------------------------------ Plymouth
if [ $NO_INITRAMFS -eq 0 ]; then
  log "== Plymouth и initramfs =="
  if command -v plymouth-set-default-theme >/dev/null 2>&1; then
    plymouth-set-default-theme -R zb-debian-boot || warn "plymouth-set-default-theme не отработал"
  else
    warn "plymouth-set-default-theme не найден — тему не меняю"
    update-initramfs -u -k all || warn "update-initramfs не отработал"
  fi
fi

# --------------------------------------------------------------------- dconf
if [ $NO_DCONF -eq 0 ]; then
  log "== Настройки GNOME (dconf) =="
  if [ -f "$PAYLOAD/dconf/gnome.dconf" ]; then
    if command -v setpriv >/dev/null 2>&1; then
      setpriv --reuid="$ZBUID" --regid="$ZBGID" --clear-groups \
        env HOME="$ZBHOME" XDG_RUNTIME_DIR="/run/user/$ZBUID" \
        dconf load / < "$PAYLOAD/dconf/gnome.dconf" \
        || warn "dconf load не отработал"
    else
      warn "setpriv не найден — примените дамп вручную:"
      warn "  dconf load / < $PAYLOAD/dconf/gnome.dconf"
    fi
  else
    warn "нет payload/dconf/gnome.dconf"
  fi
fi

# ------------------------------------------------------------------- итог
log ""
log "== Готово =="
log "резервная копия:  $BACKUP_DIR"
log "откат:            sudo $BACKUP_DIR/rollback.sh"
log ""
log "Дальше:"
log "  1) перезагрузите планшет (systemctl reboot; если зависнет — sync + sysrq b);"
log "  2) проверьте красные линии: USB-гаджет, звук, камеру, uxplay;"
log "  3) при необходимости перезапустите камеру: systemctl restart zbcam-stream.service"
if [ $START_UNITS -eq 0 ]; then
  log "  4) юниты только включены — запустятся после перезагрузки (или ./install.sh --start)."
fi
