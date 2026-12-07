# ZB10S Golden Build — 06.12.2026 (чистка: звук, KVM-мост, роутер)

Планшет **ZB10S** (Rockchip RK3562, Wayland/GNOME 48) как второй экран и
клавиатура MacBook. Управление — штатным **Deskflow** (KVM по сети) +
зеркало экрана **uxplay** (AirPlay).

С 06.12.2026 схема **простая и прямая**: между клиентом и сервером больше нет
ничего — ни TCP-прокси, ни парковщика указателя, ни роутера на Mac.
В тот же день снят принудительный переброс звука macOS на колонку планшета
(`zb10s-audio-guard`) и вычищены мёртвые компоненты с обеих сторон.

```
 MacBook ── USB-линк (192.168.7.1) ──► ZB10S (192.168.7.2)
   │                                        │
   │ Deskflow server (порт 24800)           │ deskflow-client → 192.168.7.1:24800
   │   экран macbook (основной дисплей)     │   (НАПРЯМУЮ, без прокси)
   │   экран zb10s   (СТРОГО НИЖЕ)         │
   │                                        │
   │ AirPlay-зеркало: экран планшета         │ uxplay.service (-s 1280x800@60, sync=false)
   └────────────────────────────────────────┘
```

## Топология и переходы

Раскладка Deskflow (`~/Library/Deskflow/deskflow-server.conf`):

```
section: links
	macbook:
		down = zb10s
	zb10s:
		up = macbook
end

section: options
	keystroke(Control+Alt+Down) = switchInDirection(down)
	keystroke(Control+Alt+Up)   = switchInDirection(up)
end
```

- Указатель/управление уходит **вниз** на планшет, движением вверх возвращается
  на MacBook.
- Горячие клавиши: **Control+Alt+Down** — мгновенный прыжок на планшет,
  **Control+Alt+Up** — мгновенный возврат на MacBook.
- Почему только `down`: экран `zb10s` в раскладке стоит строго **ниже**
  объединения дисплеев Mac. Ссылка `left` означала бы перехват **левого края
  экрана Mac** (курсор у левой границы уводил бы на планшет) — это неудобно и
  не нужно, поэтому `left` не включаем.

## Мост «логики треугольника» (06.12.2026, вечер)

Свайп рабочего стола на планшете теперь **сам** переносит управление между
MacBook и Linux — без хоткеев и без парковки курсора.

```
планшет: GNOME  WorkspaceManager «workspace-switched»
   ├─ 1-й стол (зеркало AirPlay): Meta.CursorTracker.set_pointer_visible(false)
   │                              + один UDP-пакет «WS:1» → 192.168.7.1:24805
   └─ 2-й стол (нативный Linux): Meta.CursorTracker.set_pointer_visible(true)
                                  + один UDP-пакет «WS:2» → 192.168.7.1:24805
MacBook: ~/bin/zb-triangle-bridge — UDP-слушатель 24805, спит на recvfrom()
```

Механика переключения (проверено на живой системе, журнал `deskflow-core`):

- экран сервера Deskflow = **объединение дисплеев Mac**: `computer shape:
  center=0,0 size=2560x2240 on 2 displays` (основной 2560×1440 + нижний
  AirPlay-дисплей 1280×800 в точке 599,1440);
- клиент `zb10s` = 1280×800, его область начинается с нижней границы
  объединения; сервер пишет `switch from "macbook" to "zb10s" at X,Y`,
  где X,Y — позиция курсора **в системе координат клиента**;
- `WS:2`: мост читает положение курсора macOS на нижнем AirPlay-дисплее,
  считает `(relX, relY)` в матрице 1280×800, уводит курсор за нижнюю
  границу объединения (это и есть переключение на `zb10s`), затем
  относительным движением (его сервер пересылает клиенту) доводит курсор
  клиента **точно** до `(relX, relY)`;
- `WS:1`: мост уводит курсор клиента за его верхнюю границу (управление
  возвращается в macOS) и ставит курсор macOS в `(599+relX, 1440+relY)`.

Проверено вживую: `WS:2` с курсором macOS в (649,1730) → курсор на планшете
**301,360** (relX/relY 1:1); `WS:1` → курсор macOS ровно в (599+301, 1440+360).

### Зависимость от /usr/bin/python3 (как мост двигает курсор)

Мост постит события ввода в macOS, а это умеет только процесс, которому
macOS доверяет (Accessibility). Проверено 06.12.2026 на живой системе:

| Как запущен | `AXIsProcessTrusted()` | курсор двигается |
|---|---|---|
| из MiniMax Code / доверенного терминала | `true` | да |
| из Terminal.app | `false` | нет |
| из launchd (LaunchAgent), напрямую | `false` | нет |
| **`/usr/bin/python3` из launchd (LaunchAgent), напрямую** | **`true`** | **да** |

Отсюда рабочая схема — **два агента**:

```
LaunchAgent local.zb10s.input-helper
   → /usr/bin/python3 ~/bin/zb-input-helper.py
     ДОВЕРЕННЫЙ процесс. Он постит события ввода и двигает курсор.
     Слушает UNIX-сокет ~/Library/Logs/zb-input.sock.

LaunchAgent local.zb10s.triangle-bridge
   → ~/bin/zb-triangle-bridge
     Обычный агент, доверия НЕ требует. Он общается с помощником
     через сокет и просит его двигать курсор.
```

Ответственный процесс для TCC — **отдельный LaunchAgent**, а не дочерний
процесс `.app`. Это принципиально: доверие не наследуется по дереву
процессов (проверено: python3, запущенный из `bash -c`, доверия не
получает — `AXIsProcessTrusted() == false`). Поэтому в plist программа
указана **напрямую** (`ProgramArguments = /usr/bin/python3 ...`), без
обёртки в shell.

**Что может сломаться.** Запись CLT для `/usr/bin/python3` — системная, не
в пользовательских настройках, но при обновлении macOS/Command Line Tools
она может измениться. Симптом: в логе моста

```
помощник ввода НЕ доступен (сокет /Users/zbuser/Library/Logs/zb-input.sock)
```

или мост пишет «ОТКАЗ: нет доверия Accessibility и нет помощника».

**Как проверить:**

```bash
# 1) помощник поднят и отвечает
ls -l ~/Library/Logs/zb-input.sock
/usr/bin/python3 -c "import socket;s=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM);s.connect('/Users/zbuser/Library/Logs/zb-input.sock');s.sendall(b'P\n');print(s.recv(64))"

# 2) агент на месте
launchctl list | grep -iE "input-helper|triangle-bridge"

# 3) доверие именно того процесса, что реально постит
/usr/bin/python3 -c "
import ctypes,ctypes.util
cs=ctypes.cdll.LoadLibrary(ctypes.util.find_library('ApplicationServices'))
cs.AXIsProcessTrusted.restype=ctypes.c_bool
print('trusted =', cs.AXIsProcessTrusted())"
```

**Как восстановить,** если доверие python3 пропало:

1. «Системные настройки → Конфиденциальность и безопасность → Управление
   доступом» → найти строку `python3` → включить тумблер;
2. если строки нет — добавить `/usr/bin/python3` кнопкой «+» (файл
   выбирается через Cmd+Shift+G, путь `/usr/bin/python3`);
3. перезапустить агентов:
   `launchctl kickstart -k gui/$(id -u)/local.zb10s.input-helper`;
4. повторить проверку из блока выше.

**Запасной путь** (без python3): `.app`-обёртка
`~/Applications/ZBTriangleBridge.app` + доступ в «Управление доступом»,
выданный пользователем вручную. Подпись `.app` сделана стабильной:
сертификат «ZB10S Local Dev», designated requirement — по сертификату
(`identifier "local.zb10s.triangle-bridge" and certificate leaf = H"37a8…"`),
а не по cdhash, поэтому пересборка бинарника подпись не рвёт. Но сам
`install-mac.sh` мост **не пересобирает** — берёт готовый бинарник:
пересборка swiftc меняет cdhash и рвёт выданный доступ.

Журнал моста: `~/Library/Logs/zb-triangle-bridge.log`.
Журнал помощника: `/tmp/zb-input-helper.log`.

## Что убрано 06.12.2026 (чистка)

### MacBook

| Было | Стало | Почему |
|---|---|---|
| `~/Library/LaunchAgents/local.zb10s.audio-guard.plist` + `~/bin/zb10s-audio-guard` (LaunchAgent, KeepAlive — принудительно переводил вывод macOS на колонку планшета) | выгружен и удалён | звук Mac и звук Linux раздельны; USB UAC2 на планшете остаётся опциональным устройством, но вывод Mac на него не переключается автоматически |
| `~/bin/zb-kvm-bridge` (+ `.pre-final2`, `.tcc-backup`) — самописный KVM-мост, заменён Deskflow | удалён | не используется, в сборку не входит |
| `~/Library/Deskflow/removed-20261206/zb-deskflow-router.py`, `local.zb10s.deskflow-router.plist`, `router-state.json` — роутер Deskflow | удалены | роутер убран из схемы 06.12.2026 (клиент ходит напрямую на `192.168.7.1:24800`) |
| `~/Library/Deskflow/*.bak-*`, `zb-cursor.bak-*`, `zb-cursor.new`, `zb-deskflow-router.py.bak-*` | удалены | копии прежних версий конфигов |
| `~/Library/Logs/zb-deskflow-router.{log,err,out}` | удалены | журналы снятого роутера |
| дубли `zb-cursor` (в `~/bin/`, `~/Library/Deskflow/`, `removed-20261206/`) | оставлен один экземпляр: `~/Library/Deskflow/zb-cursor-src/{zb-cursor,zb-cursor.swift}` — исходник для `mac-deskflow.tar.gz` | один источник истины; установка `install-mac.sh` кладёт **файл** `~/Library/Deskflow/zb-cursor-src/zb-cursor` + исходник `zb-cursor.swift` рядом (тот же путь, что и на живом Mac) |

Живые компоненты Mac после чистки:

```
~/bin/zb-triangle-bridge (+ .swift)     мост «логики треугольника»
~/bin/zb-triangle-keepalive.sh          сторож моста
~/bin/zb-display-sync                   синхронизация гашения экрана
~/bin/zb-wake-ping                      пинг пробуждения
~/Applications/ZBTriangleBridge.app     .app-обёртка (для доверия Accessibility)
~/Library/LaunchAgents/local.zb10s.{display-sync,triangle-bridge,wake-ping}.plist
~/Library/Deskflow/{Deskflow.conf,deskflow-server.conf,zb-cursor-src/}
```

### Accessibility: реальный список и что с ним сделано

База TCC (`/Library/Application Support/com.apple.TCC/TCC.db`) читается только
с правами root, `tccutil reset Accessibility <id>` для не-bundle клиентов
всегда возвращает `-10814` (в базе лежит путь, а не bundle-id). Поэтому список
прочитан напрямую через Accessibility API из доверенного процесса
(AXOutline → AXRows → AXStaticText + AXCheckBox).

**Прочитанный список (18 строк):**
Терминал (OFF) · AnyDesk · Baldur's Gate 3 · BetterDisplay · Claude ·
Codex Computer Use · CuaDriver · Deskflow · LinearMouse · MiniMax Code ·
MiniMax Computer Use · post · python3 · python3.11 · Steam ·
zb-cursor ×2 · zb-kvm-bridge

**Отключено тумблером (AXPress по AXCheckBox, устойчиво после рестарта
System Settings) — 6 записей:**
- `zb-kvm-bridge` — снятый самописный KVM-мост;
- `zb-cursor` ×2 — дубликаты снятого курсорного клиента;
- `python3`, `python3.11` — были нужны роутеру `zb-deskflow-router.py`;
- `post` — остаток снятого тестового скрипта.

Отзыв доверия подтверждён из недоверенного launchd-контекста:
`python3.11` → `AXIsProcessTrusted: false`.

**Оставить включёнными:**
- `Deskflow` — сервер Deskflow обязан ловить ввод;
- `MiniMax Code` — из этой сессии работает мост «логики треугольника»;
- остальные (`AnyDesk`, `BetterDisplay`, `Claude`, `Steam`, `Terminal`, …) —
  это ваши обычные приложения, к zb-схеме отношения не имеют.

**Удалить вручную (нужен пароль администратора, программно невозможно):**
- `zb-kvm-bridge`, `zb-cursor` ×2, `post` — записи уже отключены, но строки
  остаются в списке; `AXPress` по кнопке «Удалить» требует авторизации
  админа и не срабатывает из сессии без пароля;
- `axcheck`, `axcheck-cursor` — тестовые бинарники диагностики (файлы уже
  удалены, строки остались; обе OFF).

**Добавить вручную (нужен пароль):**
- `ZBTriangleBridge` — `.app`-обёртка моста «логики треугольника». Сейчас её
  в списке **нет**, поэтому вне сессии MiniMax Code мост не может постить
  события ввода. Пока не добавлена, мост работает только из MiniMax Code.

Путь: «Системные настройки → Конфиденциальность и безопасность → Управление
доступом» → выбрать строку → «−».

**Отдельно:** `/usr/bin/python3` (системная запись Command Line Tools) остаётся
доверенным — это не та строка списка. На `model-sync` / `nim-model-sync` это
не влияет: скрипты не используют CGEvent и Accessibility.

### Планшет ZB10S

| Было | Стало | Почему |
|---|---|---|
| `/etc/systemd/system/uxplay.service` (выключен) | удалён | работает пользовательский `uxplay.service` (с `-fs`, Wayland) |
| `/etc/systemd/system/zb-lisgd.service` (выключен) | удалён | работает пользовательский `zb-lisgd.service` (`/home/zbuser/.config/systemd/user`), он следит за поворотом экрана |
| `/etc/systemd/system/zbcam-stream.service.bak.20261205-144836` | удалён | бэкап юнита |
| `/usr/local/bin/zb-screen-guard.py.bak.20261205-154531` | удалён | бэкап скрипта (живой — `/usr/local/bin/zb-screen-guard.py`) |
| `/root/retired-20261206/`, `/root/zb-kvm-removed-20261206/`, `/root/zb-old-theme-spinner/` | удалены | копии сохранены в `retired/` этой сборки |
| `/root/backup-*` (11 каталогов), `/root/removed-browser-configs/` | удалены | бэкапы снятых сессий (KDE, микрофон-мост, uxplay, кэш, Chromium) |
| `/root/*.bak`, `*.bak.*`, `*.new` (45 файлов) | удалены | устаревшие копии скриптов и юнитов |
| `/root/zblist*.py` | удалены | отладочные скрипты без ссылок |
| отладочные дампы камеры (`b2r.raw` 898 МБ, `gray.raw`, `*.yuyv`, `*.png` кадры и др.) | удалены | ~1.2 ГБ, ни на что не ссылались |
| `/root/libgstzbcolor.so` | удалён | дубликат установленного плагина (`/usr/lib/aarch64-linux-gnu/gstreamer-1.0/`, тот же md5) |
| `/root/rkcam-stream.py.new` | удалён | живой `zbcam-stream.py` заменяет его |

Итог: `/root` сжат с **1,3 ГБ до 106 МБ**, диск — 41 % (было 45 %).

**Не тронули (нужны как страховка, не компоненты):**
`/root/zb-initrd-orig-20261203.img` (18 МБ — резервный initrd),
`/root/rk3562.dtb.bak-usb`, `/root/rk3562-hw-accel.bak*`, `/root/old-setup-backup/`
(15 МБ — исходные DTB и история настройки).

Живые юниты после чистки (все `active`):

```
система:  zb-backlight-early  zb-cpufreq  zb-hide-raw-video  zb-keyd
          zb-portal-accept   zb-screen-guard  zb-usb-guard  zb-zram
          uxplay-watchdog     zbcam-stream
пользователь (zbuser):  deskflow-client  uxplay  zb-autorotate  zb-lisgd
                     zb-mic-uac2  zb-mic-guard.timer
```

Обратите внимание: `zb-autorotate.service` лежит в `/etc/systemd/user/`
(системный, но запускается в сессии zbuser), а `zb-lisgd.service` — в
`/home/zbuser/.config/systemd/user/`. Оба включены через
`default.target.wants`.

### Откат прокси-обвязки (06.12.2026, раньше чистки)

| Было | Стало | Почему |
|---|---|---|
| `zb-deskflow-proxy.service` + `zb-deskflow-proxy.py` (TCP-прокси 127.0.0.1:24800 → 192.168.7.1:24800, правка `DINF` 1×1 → 1280×800, детектор стороны по `CINN`/`COUT`) | удалено, клиент подключается напрямую к `192.168.7.1:24800` | клиент сам присылает корректный `DINF` вторым сообщением, когда поднимается EI-сессия, и сервер Deskflow его применяет (`ClientProxy1_0::recvInfo`) |
| `zb-pointer-warp.service` + `zb-pointer-warp.py` (парковка указателя Linux в центре 640,400 каждые 100 мс + команды роутера Mac) | удалено | парковка ломала мышь: клиент возвращал серверу позицию у края экрана → сервер откатывал переход обратно на Mac |
| `zb-deskflow-guard.service` + `.sh` (пуш флага трансляции на роутер Mac) | удалено | роутера на Mac больше нет |
| в расширении `zb-ws-watch@local`: `parkPointer`/`unparkPointer`/`warpPointerOnce`, запись `zb-pointer-park`, чтение `zb-deskflow-mode`, переключение стола по режиму Deskflow | удалено | расширение оставлено «лёгким»: только слежение за рабочим столом |
| `/run/user/1001/zb-deskflow-mode` | файл больше не создаётся | активная сторона Deskflow больше не нужна расширению |

Что **не тронули** ни при откате, ни при чистке: `uxplay` (`-vsync no`,
`waylandsink sync=false`), Plymouth-заставки, камера (UVC), микрофон
(UAC2/PipeWire), ускоренная клавиатура (`delay=220`, `repeat-interval=20`,
раскладки `us`/`ru`, `Ctrl+Space`/`Super+Space`).


## Состав архива

| Файл | Что внутри |
|---|---|
| `etc-scripts.tar.gz` | `/etc` (живые юниты `zb-*`, `uxplay-watchdog`, `zbcam-stream`, avahi, greetd, ALSA…), `/usr/local/{bin,sbin}` (все живые `zb-*`-скрипты), `/home/zbuser` (юниты пользователя, `~/.local/bin`, `uxplay-run.sh`) |
| `root-scripts.tar.gz` | скрипты root: `zbcam-stream.py`, `usb-gadget.sh`, `gadget-extra.sh`, `uvc-setup.py`, `wait-uac2-card.sh`, `.asoundrc` |
| `gnome-extension.tar.gz` | расширение GNOME `zb-ws-watch@local` (детектор стола/зеркала, unredirect, детект диалога портала) |
| `mac-deskflow.tar.gz` | конфиги и `zb-cursor` для Mac, мост треугольника (`zb-triangle-bridge` + `.swift`, `zb-triangle-keepalive.sh`, `ZBTriangleBridge.app`), **доверенный помощник ввода `zb-input-helper.py` + его LaunchAgent `local.zb10s.input-helper.plist`**, LaunchAgent моста `local.zb10s.triangle-bridge.plist`, агенты сна/пробуждения (`zb-display-sync`, `zb-wake-ping` + их plist), `install-mac.sh`, `README-MAC.md` |
| `system-snapshot.tar.gz` | снимок системы для справки: ALSA-состояние, расширения Chromium/GNOME, дампы dconf/gsettings, маски юнитов, конфиг USB-гаджета, списки пакетов |
| `restore.sh` | восстановление планшета из архива (root) |
| `README.md`, `STATE.md` | этот файл и состояние системы |
| `retired/` | история снятых компонентов (прокси, pointer-warp, mac-kvm, снятые каталоги планшета) — **не разворачивается**, только для справки |

В сборке **нет** мёртвых компонентов: звукового guard (`zb10s-audio-guard`),
KVM-моста (`zb-kvm-bridge`, `zb-kvm-uinput.py`), роутера
(`zb-deskflow-router.py`), прокси и парковщика указателя, выключенных
юнитов `uxplay.service`/`zb-lisgd.service` (системных), `.bak`/`.new` копий.

### Что исправлено в этой сборке (по сравнению с предыдущей)

0. **Схема доверия переделана (06.12.2026, вечер).** Раньше мост требовал
   доверия Accessibility и без `.app`-обёртки (нужен пароль админа) не
   работал; из launchd доверия не получал вообще. Теперь курсор двигает
   **доверенный помощник** `zb-input-helper.py`, запускаемый как
   `/usr/bin/python3` напрямую в отдельном LaunchAgent
   `local.zb10s.input-helper` (системная запись CLT, пароль админа не
   нужен, не слетает при пересборке моста). Сам мост — обычный
   LaunchAgent `local.zb10s.triangle-bridge`, доверия не требует.
   `install-mac.sh` мост больше **не пересобирает** swiftc (пересборка
   меняет cdhash и рвёт выданный доступ), а берёт готовый бинарник.

1. **`root-scripts/root/*` попадал в `/root/root/`** при восстановлении —
   теперь `restore.sh` копирует *содержимое* каталога `root/` в `/root/`
   (иначе `zbcam-stream.py` и `usb-gadget.sh` не находились бы юнитами).
2. **В `install-mac.sh` блок установки моста (3b) был внутри ветки `elif`
   сборки `zb-cursor`** — мост ставился бы только при отсутствии `swiftc`.
   Вынесен на уровень шага 3b.
3. **`install-mac.sh` писал бинарник в `$DEST/zb-cursor`**, а на Mac там
   оказался каталог с тем же именем. Теперь исходник лежит в
   `~/Library/Deskflow/zb-cursor-src/`, а установка кладёт файл
   `~/Library/Deskflow/zb-cursor` + `zb-cursor.swift` рядом.
4. **`masked-by-zb.txt` был фактически пуст** (фильтр отбрасывал все
   `.service`/`.timer`) — теперь список масок снят с живого планшета
   (19 системных + 15 пользовательских + таймеры).
5. **`chromium-pwcam` лежал в снимке по пути `scripts/`,** а `restore.sh`
   читал `scripts/home/` — теперь `restore.sh` принимает оба пути, а в
   снимке файл переложен в `scripts/home/`.
6. **`~/.local/bin` восстанавливался не полностью** — теперь `restore.sh`
   копирует весь живой набор (`zb-portal-accept.py`, `zb-ws-bridge-send.py`,
   микрофонные скрипты, `phosh-autorotate.sh`, `rkcam-webcam.sh`,
   `front-camera-preview.sh`, `rk-audio-pro.sh`, `phosh-volume-keys.sh`,
   `rkcam-rear-preview.sh`).
7. Добавлено восстановление `zb-autorotate.service` (лежит в
   `/etc/systemd/user/`) и симлинков включения пользовательских юнитов в
   `default.target.wants` / `timers.target.wants`.
8. В сборку добавлены живые `zb-*-скрипты`, которых в прошлой не было:
   `zb-autorotate`, `zb-keyd`, `zb-keysend`, `zb-lisgd`, `zb-transform`,
   `zb-hide-raw-video.sh`, `uxplay-watchdog.py`.
9. `backup-kde` и `backup-micbridge` (бэкапы снятых сессий) сохранены в
   `retired/`, а не удалены из сборки.

### Маски юнитов

`system-snapshot/packages/masked-by-zb.txt` — список масок в формате
`<scope> <unit>` (`system` / `user`). `restore.sh` (шаг 7a) маскует их заново;
операция идемпотентна, повторная маска безвредна. Файл сгенерирован с
живого планшета 06.12.2026.

## Восстановление

Планшет (root, по adb):

```bash
adb push restore.sh /sdcard/
adb shell su -c 'sh /sdcard/zb10s-restore.sh'
```

`restore.sh` сам выключает и убирает старую обвязку (прокси/парковщик/сторож
роутера) в `/root/zb-deskflow-obsolete-<дата>/`.

Mac:

```bash
tar xzf mac-deskflow.tar.gz -C /tmp
bash /tmp/mac/deskflow/install-mac.sh
# дальше - кнопка «Запуск» в окне приложения Deskflow
```

## Почему мышь в Linux «умирала» (находка 06.12.2026) и что с ней стало

Клиент Deskflow на Wayland (`EiComputer`) **не умеет сообщить серверу размер
экрана**: без region-reporting устройства в сессии портала он отдаёт `DINF`
с `w=1, h=1`. Сервер строит по этому прямоугольник клиента в один пиксель,
поэтому *любая* позиция курсора оказывается «за краем экрана», координаты
клампаются, и пакеты движения (`DMMV`) клиенту **не уходят**. Клики при этом
доходят (другой путь) — отсюда картина «кнопки работают, курсор не едет».

Раньше это лечилось правкой `DINF` в прокси. Сейчас прокси нет, и лечить не
нужно: клиент, как только поднимает EI-сессию (то есть после подтверждения
портала), присылает **второй** `DINF` с реальным размером `1280×800`, и сервер
применяет его.

Практическое следствие: **первые 2–5 секунд после подключения клиента мышь в
Linux не едет** — сервер ещё считает экран клиента 1×1. Дальше мышь оживает
сама: клиент присылает второй `DINF` (`sending info shape=0,0 1280x800`),
и сервер применяет его. Это штатное поведение, а не поломка.

Направление «касание экрана планшета → курсор на Mac» программно не
проверяется: uinput-указатель не входит в EI-сессию клиента, поэтому сервер
такие движения не получает. Проверяется физическим касанием экрана.

## Активная сторона Deskflow

Отдельного детектора больше нет. Определять сторону не нужно: ни расширение,
ни root-сервисы не читают её.

| Файл | Значения | Кто читает |
|---|---|---|
| `/run/user/1001/zb-uxplay-visible` | `1` / `0` | сторож экрана (`zb-screen-guard`) |
| `/run/user/1001/zb-active-ws` | индекс стола GNOME | расширение (диагностика свайпов) |
| `/run/user/1001/zb-pointer-pos` | `X,Y` | диагностика + проверка `zb-portal-accept` |
| `/run/user/1001/zb-portal-dialog` | геометрия окна диалога | `zb-portal-accept` |

## Клавиатура

- Автоповтор: `delay=220`, `repeat-interval=20`.
- `numlock-state=true`, `remember-numlock-state=true` (цифровой блок MacBook
  печатает цифры).
- Раскладки: `us`, `ru` (порядок как на MacBook).
- Переключение языка: `Ctrl+Space` (назад), `Super+Space` (вперёд).
- Модификаторы в Deskflow заданы явно в `Deskflow.conf`, секция
  `[computer_zb10s]` (`modifierCtrl=ctrl`, `modifierSuper=super`, …).

## Проверка (после восстановления)

```bash
# клиент подключается напрямую
adb shell "sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
  journalctl --user -u app-org.deskflow.deskflow-1.scope | tail -5"
# в логе: "connecting to '192.168.7.1'" и "connected to server"

# сервисы
adb shell "sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
  systemctl --user is-active deskflow-client uxplay"
adb shell "systemctl is-active zb-portal-accept"

# старой обвязки быть не должно
adb shell "systemctl is-enabled zb-pointer-warp.service"      # not-found
adb shell "sudo -u zbuser env XDG_RUNTIME_DIR=/run/user/1001 \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus \
  systemctl --user is-enabled zb-deskflow-proxy.service"      # not-found

# указатель Linux
adb shell cat /run/user/1001/zb-pointer-pos
```

На Mac: `grep "switch from" ~/Library/Logs/deskflow-server.log | tail -3`.

## После рестарта клиента: ~3 секунды на подтверждение портала

Каждый перезапуск `deskflow-client` поднимает диалог портала RemoteDesktop
(«Удалённый рабочий стол»: чекбокс «Разрешить удалённое взаимодействие»
+ кнопки «Отменить» / «Дать доступ»). Без ответа клиент не получает
EI-устройства, и мышь в Linux мертва.

Диалог подтверждает `zb-portal-accept.service` (root). Схема (06.12.2026):

1. **AT-SPI** (основной путь): элементы диалога GNOME 48 доступны —
   переключатель это вложенный `check box` с действием `toggle`,
   кнопка «Дать доступ» — `button` с действием `click`.
   Скрипт читает состояние переключателя (`Atspi.StateType.CHECKED`),
   включает его и нажимает «Дать доступ».
2. **uinput** (запасной путь): реальный клик указателем `/dev/uinput`
   по координатам элементов окна.

```
journalctl -u zb-portal-accept | tail -4
# 20:57:19 диалог geo=310,166 660x500 | AT-SPI: переключатель=True кнопка=True состояние=выключен
# 20:57:20 раунд 1: переключатель = True
# 20:57:21 раунд 1: диалог закрыт (AT-SPI click 'Дать доступ')
```

**Грабля, из-за которой диалог закрывался, но разрешение не выдавалось:**
кнопка «Дать доступ» лежит в НИЖНЕЙ строке окна (win-relative
`528..647 × 454..500`), а не в заголовке. Старый скрипт кликал в
win-relative `(595,22)` — это шапка окна: диалог закрывался, но клиент
оставался без EI-устройств (мышь в Linux мертва). Правильные оффсеты:
переключатель `(573,103)`, кнопка «Дать доступ» `(587,471)`.

Ещё две грабли:
- `AT-SPI frame.do_action("default.activate")` возвращает `True`, но кнопку
  оставляет неактивной — не использовать (после него клик uinput’ом уже
  не срабатывает).
- Юнит `zb-portal-accept.service` запускается от root, поэтому для AT-SPI
  нужны переменные `XDG_RUNTIME_DIR=/run/user/1001`,
  `AT_SPI_BUS_ADDRESS=unix:path=/run/user/1001/at-spi/bus`,
  `DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus`.

Раньше подтверждение занимало до 25 секунд: расширение в режиме `mac`
**каждые 100 мс парковало указатель в центр**, проверка устройства видела
вместо (100,100) центр экрана → «Mutter не слушает указатель» → диалог не
нажимался → у клиента нет EI-устройств → мышь в Linux мертва. Круг замыкался
сам. Сейчас парковки нет — диалог закрывается за ~3 секунды.

## Точка входа и «отскок» назад

Сервер вводит курсор в клиента на **верхнем краю** экрана планшета
(`switch from "macbook" to "zb10s" at 640,0`): планшет в раскладке стоит строго
под основным дисплеем Mac, геометрически это правильно. У края курсор ходит
по «зубцам» — движение вверх уводит его за прямоугольник клиента, и управление
возвращается на Mac (это и есть запрошенное поведение «движением вверх вернуться
в macOS»). Раньше расширение после входа один раз сдвигало курсор в Linux на
64 px вниз, чтобы он не лип на краю; сейчас указатель не трогается вообще —
если курсор на краю мешает, переключайтесь горячей клавишей
**Control+Alt+Down / Control+Alt+Up**.

ВНИМАНИЕ для диагностики: `zb-cursor click X Y` перед кликом двигает указатель
в указанную точку абсолютным событием (дельта считается от текущей позиции). В
клиентском режиме это большой прыжок, который выбивает клиента обратно на Mac.
Кликать в Linux нужно относительным движением (`zb-cursor move-rel`), а
абсолютный `click` использовать только в macOS.

## Сон и гашение экрана (синхронизация с MacBook)

- На MacBook: `pmset -g` → `displaysleep 5`, `sleep 15` (минут).
  `pmset -g assertions`: `PreventUserIdleSystemSleep` держат только системные
  `powerd`/`bluetoothd`/`sharingd`, `PreventUserIdleDisplaySleep` — только
  `AirPlayUIAgent`. **Ни один наш агент ассертов не держит** (проверено
  06.12.2026). Удерживает `NoIdleSleepAssertion` только само приложение
  MiniMax Code (штатное поведение Electron, не наш агент).
- На планшете тайминги приведены к тем же: `sleep-inactive-ac-timeout = 15`
  и `sleep-inactive-battery-timeout = 15` минут (системный сон GNOME).
  Гашение экрана на 5 минут (`idle-delay = 300`) делает **сторож экрана**
  `zb-screen-guard.service`: он единственный владелец гашения, поэтому
  `idle-delay` у GNOME закреплён за 0 — иначе после разблокировки экран
  гаснет снова (GNOME не сбрасывает свой счётчик простоя). Таймеры сторожа
  задаются в юните: `ZB_IDLE_AC=300`, `ZB_IDLE_BATTERY=300`.
- `zb-display-sync` (LaunchAgent на Mac) ловит гашение/пробуждение дисплея
  Mac и отправляет на планшет UDP «off»/«on» на порт 9777. Сторож на
  планшете гасит панель по «off» и будит по «on»; во время трансляции
  экран также просыпается по касанию (иначе планшет остался бы тёмным до
  пробуждения Mac). Проверено вживую: «off» → `bl_power=1`, «on» →
  `bl_power=0`.

## Грабли (кратко)

- Сервер Deskflow поднимаем **только кнопкой в окне приложения** — из
  шелла/LaunchAgent падает `assistive devices does not trust this process`.
- Сервер поднимаем при **выключенном** AirPlay-зеркале: при активном зеркале
  клиент накрыт виртуальным дисплеем (`active sides: (0x00)`).
- Расширение GNOME обновляется только после `sudo systemctl restart greetd`
  (GJS кэширует модуль). **Рестарт greetd рвёт AirPlay-сессию Mac** — зеркало
  приходится включать заново вручную (Мониторы → «+» → ZB10S).
- Ядро Deskflow нельзя поднимать при **спящем экране** Mac: падает
  `FATAL: a display invalid exception error occurred: failed to initialize
  computer shape` → `core stopped with error code: 1`. Перед запуском —
  разбудить экран (`caffeinate -u`).
- После блокировки/засыпания экрана Mac **хоткеи перестают работать**
  (ломается CGEventTap сервера): в журнале `application "loginwindow" is
  blocking the keyboard`. Лечится перезапуском приложения Deskflow
  (`open -a Deskflow`) — ядро поднимается вместе с ним.
- `KEYCODE_SLEEP` на этом ROM **перезагружает планшет** — не использовать.
- `make_fullscreen()` на waylandsink в GNOME 48 роняет Mutter.
- `numlock-state` — эпоха X11, на Wayland фактически не применяется.
- В Deskflow 1.27 секция `screens` в текстовом конфиге не читается.
- `rm` в adb shell блокируется политикой — переносить файлы через `mv`.
- Сокет шины доступности пересоздаётся при каждом рестарте `at-spi`
  (`/run/user/1001/at-spi/bus`, потом `bus_0`, `bus_1`…). Юнит
  `zb-portal-accept.service` больше **не задаёт** `AT_SPI_BUS_ADDRESS`
  жёстко: wrapper `zb-portal-accept-run.sh` узнаёт актуальный адрес через
  сессионную шину (`org.a11y.Bus.GetAddress` от пользователя zbuser — root к
  сессионной шине не подключается). Со старым адресом AT-SPI отдавал
  кэшированное дерево диалога без действий, и автоподтверждение портала
  переставало работать.
- Синтетические `CGEvent` **не будит** Carbon-хоткеи Deskflow: переключение
  стороны делается пересечением края экрана, а не хоткеем.
- Событие `postToPid` в процесс `deskflow-core` сервер Deskflow **не видит**
  (он слушает tap сессии) — постить можно только в tap.

Подробная история (аудио/камера/Chromium/загрузка) — в
`retired/README-20261205-history.md` и `retired/STATE-20261205-history.md`.
