#!/bin/bash
# flash-maskrom.sh — прошивка ZB10S с Mac через rkdeveloptool.
#
# Заливает разделы по точным LBA-смещениям из images/manifest.json:
#   idbloader  LBA 64        (сырой)
#   uboot      LBA 16384     (сырой)
#   boot       LBA 32768     (сырой)
#   rootfs     LBA 557056    (images/rootfs.img.gz, распаковывается во временный файл)
#
# Таблица разделов (GPT) не трогается — пишем только данные разделов.
#
# Режимы устройства:
#   Maskrom — нужен загрузчик: rkdeveloptool db <loader>, затем wl.
#             Файла MiniLoaderAll.bin / rk3562_spl_loader_*.bin в образе нет,
#             поэтому его нужно передать через --loader (см. tools/get-loader.sh).
#   Loader  — загрузчик уже в памяти (планшет вошёл в режим загрузчика сам),
#             db не нужен, пишем сразу wl.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGES="$HERE/images"
RK=""
LOADER=""
MODE="auto"
TMP_DIR=""
VERIFY=0
KEEP_TEMP=0
ASSUME_YES=0
DRY=0

log()  { printf '%s\n' "$*"; }
warn() { printf 'ВНИМАНИЕ: %s\n' "$*" >&2; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Использование: flash-maskrom.sh [опции]

  --loader ФАЙЛ      загрузчик для Maskrom (MiniLoaderAll.bin /
                     rk3562_spl_loader_*.bin / rk3562_loader_*.bin)
  --mode maskrom|loader|auto   режим устройства (по умолчанию auto — определяется
                     по выводу rkdeveloptool ld)
  --rkdeveloptool ПУТЬ  путь к rkdeveloptool (по умолчанию tools/bin/rkdeveloptool
                     или из PATH)
  --tmp-dir КАТ      куда распаковывать rootfs (нужно ~29 ГБ свободного места;
                     по умолчанию — каталог images)
  --verify           после записи прочитать разделы обратно и сверить с образом
  --keep-temp        не удалять распакованный rootfs
  --dry-run          показать план и выйти
  --yes              без подтверждения
  -h, --help         эта справка
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --loader)        LOADER="${2:-}"; shift 2 ;;
    --mode)          MODE="${2:-}"; shift 2 ;;
    --rkdeveloptool) RK="${2:-}"; shift 2 ;;
    --tmp-dir)       TMP_DIR="${2:-}"; shift 2 ;;
    --verify)        VERIFY=1; shift ;;
    --keep-temp)     KEEP_TEMP=1; shift ;;
    --dry-run)       DRY=1; shift ;;
    --yes|-y)        ASSUME_YES=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               die "неизвестная опция: $1 (см. --help)" ;;
  esac
done

# ------------------------------------------------------------- rkdeveloptool
if [ -z "$RK" ]; then
  if [ -x "$HERE/tools/bin/rkdeveloptool" ]; then
    RK="$HERE/tools/bin/rkdeveloptool"
  elif command -v rkdeveloptool >/dev/null 2>&1; then
    RK="$(command -v rkdeveloptool)"
  else
    die "rkdeveloptool не найден. Соберите его: tools/install-rkdeveloptool-mac.sh"
  fi
fi
[ -x "$RK" ] || die "$RK не исполняемый"

# ------------------------------------------------------------------- образы
[ -f "$IMAGES/manifest.json" ] || die "нет $IMAGES/manifest.json (сначала tools/extract-partitions.py)"
for f in idbloader.img uboot.img boot.img rootfs.img.gz; do
  [ -f "$IMAGES/$f" ] || die "нет файла образа $IMAGES/$f"
done

# читаем манифест: имя, файл, first_lba, размер
PARTS_FILE="$(mktemp /tmp/zb-parts.XXXXXX)"
ROOTFS_TMP=""
cleanup() {
  rm -f "$PARTS_FILE"
  if [ -n "$ROOTFS_TMP" ] && [ $KEEP_TEMP -eq 0 ] && [ -f "$ROOTFS_TMP" ]; then
    rm -f "$ROOTFS_TMP"
  fi
}
trap cleanup EXIT
python3 "$HERE/tools/manifest-parts.py" "$IMAGES/manifest.json" > "$PARTS_FILE" \
  || die "не удалось прочитать $IMAGES/manifest.json"
PART_COUNT="$(wc -l < "$PARTS_FILE" | tr -d ' ')"
[ "$PART_COUNT" -eq 4 ] || die "в манифесте ожидалось 4 раздела, найдено $PART_COUNT"

# --------------------------------------------------------------- устройство
LD_OUT="$("$RK" ld 2>&1 || true)"
if printf '%s' "$LD_OUT" | grep -qi "not found any devices"; then
  log "$LD_OUT"
  die "устройство не найдено. Введите планшет в Maskrom/Loader и подключите к Mac."
fi
log "== Устройство =="
log "$LD_OUT"

if printf '%s' "$LD_OUT" | grep -qi "maskrom"; then
  DEV_MODE="maskrom"
elif printf '%s' "$LD_OUT" | grep -qi "loader"; then
  DEV_MODE="loader"
else
  DEV_MODE="unknown"
fi
if [ "$MODE" != "auto" ] && [ "$MODE" != "$DEV_MODE" ]; then
  warn "запрошен режим $MODE, а устройство в $DEV_MODE"
fi

# ------------------------------------------------------------------ загрузчик
if [ "$DEV_MODE" = "maskrom" ]; then
  if [ -z "$LOADER" ]; then
    for cand in "$IMAGES"/loader/MiniLoaderAll.bin \
                "$IMAGES"/loader/rk3562_spl_loader_*.bin \
                "$IMAGES"/loader/rk3562_loader_*.bin; do
      [ -f "$cand" ] && { LOADER="$cand"; break; }
    done
  fi
  if [ -z "$LOADER" ]; then
    die "устройство в Maskrom, а файла загрузчика нет.
В образе full-image-20261208 загрузчика нет (только разделы idbloader и uboot),
на диске и на планшете MiniLoaderAll.bin / rk3562_spl_loader тоже не найден.
Варианты:
  1) собрать загрузчик:  tools/get-loader.sh   (rkbin + boot_merger, нужен Docker
     или любой Linux x86-64), затем повторить с --loader ПУТЬ;
  2) войти в режим Loader (не Maskrom) — тогда db не нужен, скрипт зальёт разделы сразу."
  fi
  [ -f "$LOADER" ] || die "загрузчик $LOADER не найден"
fi

# ---------------------------------------------------------------------- план
[ -n "$TMP_DIR" ] || TMP_DIR="$IMAGES"
mkdir -p "$TMP_DIR"
ROOTFS_RAW_BYTES="$(awk -F'\t' '$1=="rootfs"{print $4}' "$PARTS_FILE")"
AVAIL_KB="$(df -k "$TMP_DIR" | awk 'NR==2{print $4}')"
NEED_KB=$(( ROOTFS_RAW_BYTES / 1024 + 1048576 ))

log ""
log "== План записи =="
printf '%-10s %-16s %-12s %s\n' "раздел" "файл" "первый LBA" "размер"
while IFS=$'\t' read -r name file lba size; do
  printf '%-10s %-16s %-12s %s\n' "$name" "$file" "$lba" "$size"
done < "$PARTS_FILE"
log ""
log "режим устройства:   $DEV_MODE"
[ -n "$LOADER" ] && log "загрузчик:          $LOADER"
log "временный каталог:  $TMP_DIR (нужно ~$(( NEED_KB / 1048576 )) ГБ, доступно $(( AVAIL_KB / 1048576 )) ГБ)"

if [ "$AVAIL_KB" -lt "$NEED_KB" ]; then
  die "недостаточно места в $TMP_DIR для распакованного rootfs"
fi

if [ "$DEV_MODE" != "maskrom" ] && [ "$DEV_MODE" != "loader" ]; then
  warn "не удалось определить режим устройства (нет ни Maskrom, ни Loader в выводе ld)."
fi

# сверка таблицы разделов с манифестом (если устройство отвечает)
if PPT="$("$RK" ppt 2>&1 || true)"; then
  if printf '%s' "$PPT" | grep -qi "error\|fail"; then
    warn "rkdeveloptool ppt не дал таблицу разделов — сверку пропускаю"
  else
    log ""
    log "== Таблица разделов на устройстве =="
    log "$PPT"
    while IFS=$'\t' read -r name file lba size; do
      if ! printf '%s' "$PPT" | grep -qi "$name"; then
        warn "на устройстве не найден раздел $name — смещения могут не совпасть!"
      fi
    done < "$PARTS_FILE"
  fi
fi

if [ $DRY -eq 1 ]; then
  log ""
  log "(dry-run) ничего не записываю."
  exit 0
fi

if [ $ASSUME_YES -eq 0 ]; then
  log ""
  printf 'Записать разделы на устройство? [y/N] '
  read -r ans || ans=""
  case "$ans" in y|Y|yes|д|да) ;; *) log "Отменено."; exit 0 ;; esac
fi

# ------------------------------------------------------------------- запись
if [ "$DEV_MODE" = "maskrom" ]; then
  log ""
  log "== Загрузка загрузчика в память (db) =="
  "$RK" db "$LOADER"
  sleep 2
  log "$("$RK" ld 2>&1 || true)"
fi

log ""
log "== Запись разделов =="
while IFS=$'\t' read -r name file lba size; do
  src="$IMAGES/$file"
  if [ "${file##*.}" = "gz" ]; then
    ROOTFS_TMP="$TMP_DIR/${name}.img"
    log "  распаковываю $file -> $ROOTFS_TMP"
    gunzip -c "$src" > "$ROOTFS_TMP"
    src="$ROOTFS_TMP"
  fi
  log "  $name: LBA $lba, $(du -h "$src" | cut -f1)"
  "$RK" wl "$lba" "$src"
done < "$PARTS_FILE"

# ------------------------------------------------------------------ проверка
if [ $VERIFY -eq 1 ]; then
  log ""
  log "== Обратное чтение и сверка =="
  while IFS=$'\t' read -r name file lba size; do
    src="$IMAGES/$file"
    if [ "${file##*.}" = "gz" ]; then
      src="$TMP_DIR/${name}.img"
    fi
    sectors=$(( size / 512 ))
    if [ "$name" = "rootfs" ]; then
      # весь rootfs читать долго — сверяем первые 2048 секторов (1 МБ)
      sectors=2048
      back="$TMP_DIR/${name}-readback.bin"
      "$RK" rl "$lba" "$sectors" "$back"
      if head -c $(( sectors * 512 )) "$src" | cmp -s - "$back"; then
        log "  $name: первые $sectors секторов совпали"
      else
        warn "$name: первые $sectors секторов НЕ совпали"
      fi
      rm -f "$back"
    else
      back="$TMP_DIR/${name}-readback.bin"
      "$RK" rl "$lba" "$sectors" "$back"
      if cmp -s "$src" "$back"; then
        log "  $name: совпал полностью"
      else
        warn "$name: НЕ совпал"
      fi
      rm -f "$back"
    fi
  done < "$PARTS_FILE"
fi

log ""
log "== Сброс устройства =="
"$RK" rd || warn "rkdeveloptool rd не отработал"
log "Готово. Планшет должен загрузиться с записанной системой."
log "Если не загрузится — снова в Maskrom/Loader и повторите с --verify."
