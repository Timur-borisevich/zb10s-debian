# Установщик ZB10S (RK3562) — два режима

Каталог пересобран 09.12.2026 из золотой сборки планшета ZB10S (Debian trixie, ядро 6.1.162).

| Режим | Что делает | Размер | Когда нужен |
|---|---|---|---|
| 1 — `flash-maskrom.sh` | прошивка с Mac через `rkdeveloptool` по точным LBA | `images/` ≈ 3,7 ГБ | планшет не загружается / нужна чистая система |
| 2 — `install.sh` | накат скриптов, юнитов, конфигов и настроек поверх живого Debian | `payload/` ≈ 5,8 МБ | система загружается, нужно привести её к золотому виду |

## Состав каталога

```
flash-maskrom.sh              режим 1: прошивка с Mac
install.sh                    режим 2: накат на живой Debian
images/                       idbloader.img, uboot.img, boot.img, rootfs.img.gz, manifest.json
payload/tree/                 440 файлов, которые копируются в / и в домашний каталог
payload/dconf/gnome.dconf     обезличенный дамп настроек GNOME (без Wi-Fi-паролей)
payload/system/*.txt          списки: что включить, что замаскировать, какие юниты пользователя
payload/packages/*.txt        списки пакетов (нужные, ручные, точные версии)
payload/reference/            fstab — только для справки, не перезаписывается
payload/manifest.json         путь, режим и sha256 каждого файла payload
tools/extract-partitions.py   разбор полного образа на разделы
tools/build-payload.py        сборка payload из вытянутого с планшета дерева
tools/manifest-parts.py       разбор manifest.json для flash-maskrom.sh
tools/install-rkdeveloptool-mac.sh  сборка rkdeveloptool на macOS
tools/get-loader.sh           сборка загрузчика RK3562 для Maskrom
tools/bin/rkdeveloptool       уже собранный бинарник (macOS arm64, ver 1.3)
```

---

## Режим 1 — прошивка из Maskrom / Loader

### Что лежит в `images/`

Разделы вырезаны из полного образа диска `full-image-20261209/mmcblk2.img.zst` (31 268 536 320 байт,
sha256 всего диска `bdf45dcde5a5f5cebd9b00655a83ff2fc2896c978653fa719730fe2b9924e219`)
по его же таблице разделов GPT. Смещения — из `images/manifest.json`:

| раздел | файл | первый LBA | размер (сырой) | sha256 сырых данных |
|---|---|---|---|---|
| idbloader | `idbloader.img` | 64 | 313 344 | `e26752af5eb70346b5ccd5059fc25cf0897afbb1cf5113b915c8fdcecc4c8b0f` |
| uboot | `uboot.img` | 16 384 | 4 194 304 | `d3fd755fed0365c681a5798d80ae45835da7d8c3a4ac93adc7c10a3009abc631` |
| boot | `boot.img` | 32 768 | 268 435 456 | `8226fe0965b3089347aab81fa995c0142fbf0f304dad6c9fa5b48c66895d6379` |
| rootfs | `rootfs.img.gz` | 557 056 | 30 983 306 752 | `b8844c35a68ea3f1` (полная сумма — в `images/manifest.json`) |

`rootfs.img.gz` весит 3,69 ГБ вместо 28,9 ГБ: свободное место сжато gzip, сырой размер
раздела сохранён, поэтому смещения LBA не меняются. Таблица разделов (GPT) не трогается —
пишутся только данные разделов.

### Подготовка

1. Установите `rkdeveloptool` (уже лежит в `tools/bin/`, проверен: `rkdeveloptool -v` → 1.3).
   Пересобрать: `tools/install-rkdeveloptool-mac.sh` (нужны Homebrew и Xcode CLT).
2. Проверьте, что Mac видит планшет в нужном режиме: `tools/bin/rkdeveloptool ld`.

### Как ввести планшет в нужный режим

Точная комбинация кнопок на ZB10S **не проверялась** — ниже стандартная процедура Rockchip,
её нужно подтвердить по `rkdeveloptool ld` (в выводе должно быть `Maskrom` или `Loader`):

- выключите планшет полностью (не сон);
- зажмите кнопку увеличения громкости (на некоторых платах — отдельная кнопка
  `recovery`/`upgrade`) и, не отпуская, подключите USB-C кабелем к Mac;
- если устройство определилось как `Maskrom` — нужен загрузчик (см. ниже);
- если как `Loader` — загрузчик не нужен, скрипт сразу зальёт разделы.

### Загрузчик для Maskrom

**В образе загрузчика нет.** В полном образе есть только разделы `idbloader` и
`uboot`; файла `MiniLoaderAll.bin` / `rk3562_spl_loader_*.bin` нет ни в образе, ни на SSD,
ни на планшете. Поэтому:

- в режиме **Loader** прошивка работает сразу, без загрузчика;
- в режиме **Maskrom** загрузчик нужно собрать: `tools/get-loader.sh`
  (компоненты `rkbin` + `boot_merger`; `boot_merger` — бинарник Linux x86-64, поэтому на
  macOS нужен запущенный Docker, либо выполните скрипт на любой Linux-машине x86-64).

Версии компонентов в rkbin новее тех, что стоят на планшете
(планшет: `ddr-v1.07`, `spl-v1.06`; rkbin: ddr v1.10, spl v1.08). Загрузчик нужен только
чтобы инициализировать DDR в Maskrom, содержимое eMMC он не меняет.

### Запуск

```bash
cd "/Volumes/SSD 1TB/zb10s-installer"

# планшет в Loader — загрузчик не нужен
./flash-maskrom.sh --verify

# планшет в Maskrom — нужен загрузчик
./flash-maskrom.sh --loader images/loader/rk3562_loader_v1.10.108.bin --verify

# посмотреть план, ничего не записывая
./flash-maskrom.sh --dry-run
```

Опции: `--mode maskrom|loader|auto`, `--tmp-dir КАТ` (куда распаковывать rootfs, нужно
~29 ГБ), `--keep-temp`, `--verify`, `--yes`.

Скрипт сам: проверяет наличие `rkdeveloptool`, читает режим устройства, сверяет таблицу
разделов устройства с манифестом, распаковывает `rootfs.img.gz`, пишет разделы по LBA,
при `--verify` читает их обратно и сверяет, в конце сбрасывает устройство (`rd`).

### После прошивки

1. Образ снят с **живой** системы, поэтому первой загрузке может понадобиться
   `e2fsck -fy /dev/mmcblk2p4` (делается с внешнего носителя).
2. Образ — состояние на 09.12.2026, 22:24 (ядро Mac v2, жесты, камеры, GPU 600 МГц,
   микрофон «ZB10S Tablet Mic»). idbloader, uboot и boot побайтно совпадают со сборкой
   08.12.2026, изменился только rootfs.
3. Разделы `mmcblk2boot0/boot1` и раздел данных `mmcblk0` (`/mnt/sdcard`) режим 1 не трогает.

---

## Режим 2 — накат на живой Debian

### Как накатить

```bash
# 1) собрать чистый архив на маке (без macOS-метаданных)
cd "/Volumes/SSD 1TB/zb10s-installer"
COPYFILE_DISABLE=1 tar --no-mac-metadata -czf /tmp/zb10s-installer-payload.tar.gz install.sh payload

# 2) перекинуть на планшет и распаковать
adb push /tmp/zb10s-installer-payload.tar.gz /tmp/
adb shell 'mkdir -p /root/zb10s-installer && tar -xzf /tmp/zb10s-installer-payload.tar.gz -C /root/zb10s-installer'

# 3) сначала план, потом установка
adb shell '/root/zb10s-installer/install.sh --dry-run'
adb shell '/root/zb10s-installer/install.sh --user ИМЯ_ПОЛЬЗОВАТЕЛЯ'
```

Опции: `--user ИМЯ`, `--backup-dir КАТ`, `--start` (сразу запустить юниты),
`--no-packages`, `--no-dconf`, `--no-initramfs`, `--dry-run`, `--yes`.

### Что делает `install.sh`

1. определяет пользователя (по умолчанию первый с UID ≥ 1000 или `$SUDO_USER`);
2. делает резервную копию **всех** перезаписываемых файлов в
   `/root/zb-installer-backup-<дата-время>/` и пишет рядом `rollback.sh`;
3. подставляет вместо плейсхолдеров `@ZBUSER@`, `@ZBHOME@`, `@ZBUID@` реальные значения;
4. копирует `payload/tree` в `/` (`etc`, `usr`, `lib`, `root`) и в домашний каталог;
5. выполняет `depmod` для модулей ядра;
6. доустанавливает недостающие пакеты из `payload/packages/zb-required.txt`
   (или из кэша `payload/debs/*.deb`, если он есть);
7. включает 32 системных юнита, маскирует 24, создаёт симлинки для 8 пользовательских;
8. перезагружает правила udev, меняет тему Plymouth на `zb-debian-boot` и пересобирает initramfs;
9. применяет дамп dconf от имени пользователя.

### Откат

```bash
adb shell '/root/zb-installer-backup-<дата-время>/rollback.sh'
```

Скрипт восстанавливает перезаписанные файлы, удаляет созданные и делает `daemon-reload`.

### Что входит в payload

- `/usr/local/bin` (25 скриптов), `/usr/local/sbin` (21), `/root` (`usb-gadget.sh`,
  `zbcam-stream.py`, `uvc-setup.py`);
- 40 системных юнитов, 2 пользовательских юнита в `/etc/systemd/user`,
  14 пользовательских юнитов и 2 drop-in-каталога в `~/.config/systemd/user`;
- 11 правил udev, `greetd/config.toml`, `modprobe.d`, `modules-load.d`, `plymouthd.conf`;
- темы Plymouth `zb-debian-boot` и `zb-debian-reboot`;
- расширения GNOME: 8 пользовательских + `dash-to-dock` системный;
- модули ядра из `/lib/modules/6.1.162/extra`: `v4l2loopback`, `usb_f_ncm`, `usb_f_uac2b`,
  `u_ether`, `usbnet`, `gc02m1`, `rk817_late_bind`, `rkcif_late_bind`;
- дамп dconf (252 строки, Wi-Fi-паролей нет — они хранятся в
  `/etc/NetworkManager/system-connections`, а не в dconf).

### Ограничения режима 2

- **Ядро.** Модули собраны под 6.1.162. На другом ядре `install.sh` предупредит, но
  модули не загрузятся (`v4l2loopback`, USB-гаджет, камера).
- **`librockchip-mpp1`, `librockchip-vpu0`, `librockchip-mpp-dev`** установлены из
  локальных `.deb` — в репозиториях Debian их нет, `install.sh` их не ставит.
- **`phosh-volume-keys.service`** (пользовательский юнит) ссылается на
  `/home/chaos/.local/bin/phosh-volume-keys.sh` — путь от старой сборки, файла нет.
  Юнит не включён, на работу не влияет; файл скопирован как есть.
- Кастомных конфигов PipeWire на планшете нет (только штатные из пакета) — звук
  настраивается юнитами `rk-alsa-init`, `rk-audio-session-fix.sh` и `rk-audio-pro.service`.
- Полный список ручных пакетов золотой сборки — `payload/packages/apt-manual.txt`
  (313 пакетов), точные версии — `dpkg-versions.txt` (1849 строк).

---

## Как пересобрать

```bash
cd "/Volumes/SSD 1TB/zb10s-installer"

# полный образ eMMC с планшета (zstd на 4 ядрах, по USB ~9 минут):
#   на планшете: cat /dev/mmcblk2 | zstd -T4 -1 -c | busybox nc -l -p 9021
#   на Mac:      nc -d 192.168.7.2 9021 > .../full-image-YYYYMMDD/mmcblk2.img.zst
# образы разделов из полного образа диска (chunk-*.gz или *.img.zst, ~6 минут)
python3 tools/extract-partitions.py \
  "/Volumes/SSD 1TB/zb10s-golden-build/full-image-20261209" images

# payload: вытянуть с планшета в .stage и собрать
# (tar с путями usr/local/bin, usr/local/sbin, etc/..., home/<user>/... )
python3 tools/build-payload.py .stage payload
```

`build-payload.py` выкидывает `*.bak*`, `*.orig*`, `__pycache__`, каталоги `*.wants`,
переносит `os-release`/`fstab` в `reference/` и заменяет имя пользователя, домашний
каталог и UID на плейсхолдеры.

---

## Что проверено, а что нет

Проверено:
- образы разделов извлечены, sha256 сырых данных записан в `images/manifest.json`;
- `rootfs.img.gz` = 3 379 728 247 байт (цель 3–4 ГБ выполнена);
- `rkdeveloptool` собран и запускается на macOS (`ld` → «not found any devices», устройства
  в Maskrom не было);
- логика `flash-maskrom.sh` проверена на фейковом устройстве в режиме `--dry-run`
  (определение режима, сверка таблицы разделов, план записи, понятная ошибка без загрузчика);
- `install.sh --dry-run` отработал на живом планшете: пользователь и ядро определены верно.

Не проверено:
- **прошивка на живом устройстве** — планшет не вводился в Maskrom/Loader;
- **загрузчик из `tools/get-loader.sh`** — Docker на маке не был запущен, файл не собирался;
- **полный прогон `install.sh`** — на живом планшете выполнялся только `--dry-run`,
  чтобы не менять рабочую систему;
- **комбинация кнопок для входа в Maskrom** на ZB10S.

---

## Что не попадает в git

В репозиторий `zb10s-debian` выкладываются только текстовые файлы: `install.sh`,
`flash-maskrom.sh`, `README.md`, `tools/*` (кроме `tools/bin`), списки юнитов и
пакетов, дамп dconf и `manifest.json`.

Не выкладываются (см. `installer/.gitignore`):

- `images/` — образы разделов, 3,7 ГБ;
- `payload/tree/` — снятые с планшета файлы, включая модули ядра `.ko` и PNG тем Plymouth;
- `tools/bin/` — собранный `rkdeveloptool`.

Ключей Wi-Fi в установщике нет: дамп dconf их не содержит (пароли хранятся в
`/etc/NetworkManager/system-connections`, которые в payload не входят).
