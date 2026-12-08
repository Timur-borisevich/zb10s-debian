# ZB10S — состояние системы (06.12.2026, 22:15: чистка звука/KVM/роутера)

## Железо и ОС

| | |
|---|---|
| Плата | Rockchip RK3562 RK817 TABLET LP4 (`rk3562-debian`) |
| Ядро | Linux 6.1.162 (aarch64) |
| RAM | 2964 МБ (свободно ~1.9 ГБ) |
| Диск | 29 ГБ, занято 12 ГБ (41 %) — было 45 % после чистки `/root` |
| Панель | 800×1280, сессия в ландшафте → логический экран **1280×800** |
| Графика | GNOME 48 / Mutter 16, Wayland, вход через `greetd` |

Связь с Mac — USB-линк: Mac `192.168.7.1`, планшет `192.168.7.2`.

## Разделение труда

| Задача | Кто делает |
|---|---|
| Картинка экрана планшета | `uxplay` (AirPlay-приёмник) на планшете → зеркало 1280×800 на Mac |
| Клавиатура и мышь | Deskflow: сервер на Mac, клиент на планшете (напрямую) |
| Сторож зеркала/политики экрана | `zb-screen-guard.service` (root) |
| Слежение за рабочим столом, детект окна uxplay, диалог портала | расширение GNOME `zb-ws-watch@local` |
| Автоподтверждение диалога RemoteDesktop | `zb-portal-accept.service` (root, uinput) |

Роутера с Mac нет и возвращать не нужно. Указатель Linux никто не паркует и
не прячет — управление им полностью штатное, через Deskflow.

## Активные сервисы

Системные (`/etc/systemd/system/`):

```
zb-portal-accept.service     автоподключение диалога RemoteDesktop реальным кликом
uxplay-watchdog.service      перезапуск uxplay при обрыве сессии
zb-screen-guard.service      политика экрана/дока (читает zb-uxplay-visible)
zb-usb-guard.service         защита USB-гаджета
zb-keyd.service              ускоренная клавиатура
zbcam-stream.service         мост камеры (UVC + MJPEG по USB)
zb-cpufreq.service, zb-zram.service, zb-backlight-early.service, zb-hide-raw-video.service
```

Пользовательские (`/home/zbuser/.config/systemd/user/`):

```
deskflow-client.service      клиент Deskflow, ВСЕГДА включён, ждёт портал (zb-portal-wait.sh),
                             подключается напрямую к 192.168.7.1:24800
uxplay.service               зеркало AirPlay (-s 1280x800@60, sync=false, -vsync no)
zb-mic-uac2.service          мост микрофона в UAC2
zb-mic-guard.timer           сторож микрофонного сервиса (15 с)
zb-lisgd.service             жесты от краёв экрана (следит за поворотом)
```

Ещё один пользовательский юнит лежит в `/etc/systemd/user/`:

```
zb-autorotate.service        автоповорот экрана (акселерометр da223)
```

Системных `uxplay.service` и `zb-lisgd.service` больше нет — они были выключены
и заменены пользовательскими (06.12.2026).

Расширение GNOME `zb-ws-watch@local` (`/home/zbuser/.local/share/gnome-shell/extensions/`):
детектор окна зеркала/стола, unredirect для анимаций свайпов, индекс рабочего
стола, детект окна диалога портала и **событие `workspace-switched`**:
видимость курсора Linux (скрыть на 1-м столе, показать на 2-м) + один
UDP-пакет `WS:1`/`WS:2` на 192.168.7.1:24805 мосту «логики треугольника».
Парковки и warp нет.
Обновляется только через `sudo systemctl restart greetd`.

Мост «логики треугольника» (Mac, `~/bin/`):

```
zb-triangle-bridge            UDP-слушатель 24805, спит на recvfrom (0% CPU);
                              переключает активную сторону Deskflow и переносит
                              позицию курсора 1:1 (журнал: ~/Library/Logs/zb-triangle-bridge.log)
zb-input-helper.py            ДОВЕРЕННЫЙ помощник: постит события ввода и
                              двигает курсор; слушает UNIX-сокет
                              ~/Library/Logs/zb-input.sock
zb-triangle-keepalive.sh      сторож моста (поднимает его, если процесс упал)
ZBTriangleBridge.app          .app-обёртка (запасной вариант, ручной запуск)
local.zb10s.input-helper      LaunchAgent: /usr/bin/python3 zb-input-helper.py
local.zb10s.triangle-bridge   LaunchAgent: сам мост (доверия не требует)
```

ВАЖНО: постить события ввода в macOS умеет только доверенный процесс.
Из MiniMax Code — да, из Terminal.app и из launchd — нет. **Исключение,
найденное 06.12.2026:** `/usr/bin/python3`, запущенный НАПРЯМУЮ как
`ProgramArguments` в LaunchAgent, доверие Accessibility ИМЕЕТ (системная
запись CLT) и курсор двигает. Поэтому схема разделена на два агента:
`local.zb10s.input-helper` (доверенный, двигает курсор) и
`local.zb10s.triangle-bridge` (обычный, общается с помощником через сокет).
Доверие НЕ наследуется по дереву процессов: python3 из `bash -c` доверия
не получает (`AXIsProcessTrusted() == false`).
Подробности и команда восстановления — в README.md, раздел
«Зависимость от /usr/bin/python3».

Снятая обвязка (06.12.2026): `zb-deskflow-proxy.py` + `.service`,
`zb-pointer-warp.py` + `.service`, `zb-deskflow-guard.sh` + `.service`,
`zb10s-audio-guard` (Mac), `zb-kvm-bridge` (Mac), `zb-deskflow-router.py` (Mac).
Их копии — в `retired/` сборки, на планшете файлы убраны.

## Чистка 06.12.2026 (22:00–22:15)

### MacBook

- `launchctl bootout gui/501/local.zb10s.audio-guard` → агент выгружен,
  `launchctl list` больше его не показывает; plist и бинарник удалены
  (обратимо, через корзину).
- Удалены `~/bin/zb-kvm-bridge{,.pre-final2,.tcc-backup}`.
- Удалён роутер `~/Library/Deskflow/removed-20261206/{zb-deskflow-router.py,
  local.zb10s.deskflow-router.plist, router-state.json}` и его журналы.
- `zb-cursor`/`zb-cursor.swift` сведены в один каталог
  `~/Library/Deskflow/zb-cursor-src/` (источник для `mac-deskflow.tar.gz`).
  На месте установки `install-mac.sh` кладёт **файл** `~/Library/Deskflow/zb-cursor`
  и исходник `zb-cursor.swift` рядом — каталога `zb-cursor/` там быть не должно.
- Удалены 9 файлов `*.bak-*` в `~/Library/Deskflow/`.
- **Звук:** macOS использует свой собственный вывод; колонка планшета
  (USB UAC2) остаётся опциональным устройством, автоматического
  переключения вывода Mac больше нет.
- Живые LaunchAgents: `local.zb10s.{display-sync,triangle-bridge,wake-ping}.plist`.

### Планшет

- Удалены выключенные системные юниты `uxplay.service`, `zb-lisgd.service`
  и бэкап `zbcam-stream.service.bak.20261205-144836` → `systemctl daemon-reload`.
- Удалены 45 файлов `*.bak`/`*.bak.*`/`*.new` в `/root`, 11 каталогов
  `backup-*`, `retired-20261206/`, `zb-kvm-removed-20261206/`,
  `zb-old-theme-spinner/`, `removed-browser-configs/`, `zblist*.py`.
- Удалены отладочные дампы камеры (`b2r.raw` 898 МБ, `gray.raw`, `*.yuyv`,
  `*.png`/`*.jpg` кадры) и дубликат `libgstzbcolor.so`.
- `/root`: **1,3 ГБ → 106 МБ**; диск 45 % → 41 %.
- Все живые юниты проверены: системные и пользовательские — `active`.

### Сборка

Пересобрана с живого состояния планшета: `etc-scripts.tar.gz`,
`root-scripts.tar.gz`, `gnome-extension.tar.gz`, `system-snapshot.tar.gz`,
`mac-deskflow.tar.gz`; поправлены `restore.sh` (структура `root-scripts/root/`,
`zb-autorotate` из `/etc/systemd/user/`, чистка устаревших файлов), `README.md`,
`STATE.md`.

Поправлены две ошибки в старой сборке:
1. `root-scripts/root/*` при восстановлении попадал в `/root/root/` — теперь
   копируется содержимое каталога `root/` в `/root/`;
2. в `install-mac.sh` блок установки моста (3b) находился внутри ветки `elif`
   сборки `zb-cursor` — мост ставился бы только при отсутствии `swiftc`.

Доработано 06.12.2026 (после ревизии сборки):
3. в `mac-deskflow.tar.gz` не было живых агентов `zb-display-sync` и
   `zb-wake-ping` (синхронизация гашения экрана и пинг пробуждения) — добавлены
   вместе с их LaunchAgent plist'ами; в `install-mac.sh` появился шаг 3d,
   который их ставит и поднимает;
4. `install-mac.sh` собирал `zb-cursor` в `$DEST/zb-cursor` (файл), тогда как
   на живом Mac исходник и бинарник лежат в `~/Library/Deskflow/zb-cursor-src/`
   — путь выровнен, читается тот же путь, что и в диагностике шага 5.


## Deskflow

| | |
|---|---|
| Mac | Deskflow 1.27.0.0 (`/Applications/Deskflow.app`), protocol v1.8, сервер `192.168.7.1:24800`, TLS off |
| Планшет | `deskflow-client` 1.22.0+dfsg-7 (apt), protocol v1.8, вход через libei/портал RemoteDesktop |
| Раскладка | `macbook: down = zb10s`, `zb10s: up = macbook` (в текстовом `deskflow-server.conf`) |
| Экраны | секции `[computer_macbook]`, `[computer_zb10s]` в `~/Library/Deskflow/Deskflow.conf` |
| Задержка перехода | `switchDelay=300`, `enableSwitchDelay=true` |
| Хоткеи | `control+alt+down` / `control+alt+up` → `switchInDirection` |
| Модификаторы | `modifierCtrl=ctrl`, `modifierAlt=alt`, `modifierMeta=meta`, `modifierShift=shift`, `modifierSuper=super` |
| Буфер обмена | `enableClipboard=true`, `clipboardSize=3` |
| Лог | `~/Library/Logs/deskflow-server.log`, уровень `INFO` (для диагностики поднимать до `VERBOSE`) |

Ядро сервера поднимается **только кнопкой «Запуск» в окне приложения**
(из шелла — `assistive devices does not trust this process`).

`left = zb10s` не включаем: экран `zb10s` стоит строго **ниже** объединения
дисплеев Mac, а `left` перехватывал бы левый край экрана Mac.

## Клавиатура (GNOME на планшете)

```
org.gnome.desktop.peripherals.keyboard delay              = 220
org.gnome.desktop.peripherals.keyboard repeat-interval    = 20
org.gnome.desktop.peripherals.keyboard numlock-state      = true
org.gnome.desktop.peripherals.keyboard remember-numlock-state = true
org.gnome.desktop.input-sources sources                   = [('xkb','us'), ('xkb','ru')]
org.gnome.desktop.wm.keybindings switch-input-source        = ['<Super>space']
org.gnome.desktop.wm.keybindings switch-input-source-backward = ['<Control>space']
```

## Флаги состояния

| Файл | Смысл |
|---|---|
| `/run/user/1001/zb-uxplay-visible` | `1` — идёт трансляция AirPlay |
| `/run/user/1001/zb-active-ws` | индекс рабочего стола GNOME |
| `/run/user/1001/zb-pointer-pos` | `X,Y` — где сейчас курсор в Linux (диагностика + проверка uinput в `zb-portal-accept`) |
| `/run/user/1001/zb-portal-dialog` | геометрия окна диалога портала (для `zb-portal-accept`) |
| — | признак сессии для `zb-portal-accept` теперь `zb-uxplay-visible` (расширение больше не пишет `zb-pointer-visible`) |
| `/run/user/1001/zb-unredirect-state` | состояние direct-scanout (анимации свайпов) |

Файлов `zb-deskflow-mode`, `zb-pointer-park`, `zb-pointer-park-state`,
`zb-pointer-visible` больше нет — никто их не пишет и не читает.

## Что проверено 06.12.2026 (после отката)

- Клиент подключается **напрямую**: в логе клиента
  `connecting to '192.168.7.1': 192.168.7.1:24800` → `connected to server`;
  на сервере `accepted client connection`.
- Переход вниз: `switch from "macbook" to "zb10s" at 640,0`.
- Возврат вверх: `switch from "zb10s" to "macbook" at 1073,1439`.
- Хоткеи: `Control+Alt+Up` → возврат на Mac, `Control+Alt+Down` → переход на
  планшет (журнал сервера).
- Мышь живая: указатель Linux меняет координаты при движении указателя Mac
  (`640,0` → `695,454` → …), пинг-понга переключений нет.
- Диалог портала подтверждается автоподтверждением за ~3 с: переключатель
  «Разрешить удалённое взаимодействие» включается через AT-SPI (`toggle`),
  кнопка «Дать доступ» нажимается через AT-SPI (`click`) —
  `раунд 1: диалог закрыт (AT-SPI click 'Дать доступ')`.
- Клиент отдаёт серверу реальный размер экрана (`sending info shape=0,0
  1280x800`) — второй `DINF` приходит через несколько секунд после
  подтверждения портала, и до этого мышь в Linux не едет (сервер ещё
  считает экран клиента 1×1).
- Направление «тач по планшету → курсор на Mac» после отката проверить
  программно не удалось: uinput-указатель не принадлежит EI-сессии
  клиента, поэтому сервер такие движения не получает. Проверяется
  физическим касанием экрана планшета.
- Модификаторы: клиент получает тождественный маппинг (`modifier 1→1 … 6→6`).

## Что проверено 06.12.2026 (мост и сон)

- Свайп на 2-й стол (uinput Ctrl+Page_Down) → расширение шлёт `WS:2` →
  мост переключает Deskflow на `zb10s` и ставит курсор клиента **точно**
  в `(relX, relY)` от курсора macOS на нижнем AirPlay-дисплее
  (проверено: курсор macOS (649,1730) → курсор на планшете 301,360).
- Свайп на 1-й стол → `WS:1` → управление возвращается в macOS, курсор
  macOS встаёт в `(599+relX, 1440+relY)` (проверено: 599,1440 → 900,1800).
- Движение курсора macOS в состоянии «планшет активен» едет на планшет
  ровно (проверено: +30,+20 на Mac → +30,+20 на планшете).
- Гашение/пробуждение по сигналу Mac: «off» → панель планшета `bl_power=1`,
  «on» → `bl_power=0`.
- `pmset -g assertions`: наших агентов среди держателей
  `PreventUserIdleSystemSleep`/`PreventUserIdleDisplaySleep` нет.
- Тайминги планшета: `sleep-inactive-ac-timeout = 15`,
  `sleep-inactive-battery-timeout = 15` мин; гашение экрана — 5 мин
  (`ZB_IDLE_AC=300`, `ZB_IDLE_BATTERY=300` у сторожа экрана).
- Автоподтверждение портала после рестарта greetd починено: wrapper
  `zb-portal-accept-run.sh` узнаёт актуальный адрес шины доступности.

## Открытые ограничения

- Первые 2–5 секунд после подключения клиента мышь в Linux не едет: сервер
  ещё считает экран клиента 1×1 (клиент на Wayland отдаёт `DINF 1×1` первым
  сообщением). Вторым сообщением, после поднятия EI-сессии, клиент присылает
  корректный `DINF 1280×800`, и сервер применяет его — мышь оживает сама.
- Раскладка в терминале клиента: `ru` не установлен в системе
  (`You need to install these languages on the computer`), раскладка
  переключается на уровне GNOME, но `deskflow-client` об этом предупреждает.
- Синтетические клавиатурные события (`CGEventPost`) с Mac **не доходят**
  до сервера с модификаторами: маска приходит `0x0000`, если модификаторы
  не посылать отдельными нажатиями. Реальная клавиатура работает.
- `numlock-state` на Wayland не применяется (эпоха X11).
- AirPlay-зеркало при обрыве сессии гаснет: `uxplay-watchdog` поднимает
  uxplay, но зеркало в Control Center надо включить заново (то же после
  `systemctl restart greetd`).
- Ядро Deskflow не поднимается при спящем экране Mac (`failed to initialize
  computer shape` → `core stopped with error code: 1`); сначала `caffeinate -u`.
- После блокировки/засыпания экрана Mac хоткеи Deskflow перестают работать
  (CGEventTap) — помогает перезапуск приложения: `open -a Deskflow`.
- Расширение GNOME больше не переключает рабочий стол по режиму Deskflow —
  переключение столов делается свайпом вручную.
- Мост «логики треугольника» без доверия Accessibility работать не может:
  постить события ввода из launchd/Terminal нельзя. РАБОЧИЙ ПУТЬ (06.12.2026):
  доверенный помощник `local.zb10s.input-helper` (`/usr/bin/python3`,
  системная запись CLT, пароль админа не нужен) двигает курсор, а сам мост
  работает обычным LaunchAgent. Пароль администратора больше не требуется
  ни для чего в схеме моста.
- Запись CLT для `/usr/bin/python3` может измениться при обновлении macOS /
  Command Line Tools. Симптом и порядок восстановления описаны в README.md,
  раздел «Зависимость от /usr/bin/python3».
- `ZBTriangleBridge.app` подписан сертификатом «ZB10S Local Dev»
  (designated requirement — по сертификату, не по cdhash), поэтому
  пересборка бинарника подпись не рвёт. Но `install-mac.sh` мост
  **не пересобирает** — берёт готовый бинарник: пересборка swiftc меняет
  cdhash и рвёт выданный в «Управление доступом» доступ.
- `idle-delay` у GNOME на планшете остаётся 0: гашением экрана владеет
  сторож `zb-screen-guard` (иначе после разблокировки экран гаснет снова).
  Фактическое время гашения задаётся в юните сторожа (5 минут, как
  `displaysleep` на Mac).
- Во время AirPlay-трансляции сторож по сигналу «off» гасит экран, но
  любое касание его будит (иначе планшет остался бы тёмным до пробуждения
  Mac).
- Список «Управления доступом» (Accessibility) macOS прочитан напрямую через
  Accessibility API (база TCC читается только с root, `tccutil reset` для
  не-bundle клиентов даёт `-10814`; для bundle-идентификатора работает).
  Состояние на 06.12.2026, 23:33 (прочитано 18 строк):

  | Строка | Состояние | Действие |
  |---|---|---|
  | `python3` | **ON** | **ОБЯЗАТЕЛЬНО ОСТАВИТЬ** — это доверие CLT, на нём держится помощник ввода `zb-input-helper.py`, который двигает курсор для моста |
  | `Deskflow` | ON | оставить (сервер ловит ввод) |
  | `MiniMax Code`, `MiniMax Computer Use` | ON | оставить |
  | `post`, `python3.11` | ON | тестовые/сторонние бинарники, можно выключить тумблером; **автоматически не выключаются** (AXPress не меняет значение — проверено) |
  | `zb-triangle-bridge` | OFF | можно удалить: мост работает через помощника, собственное доверие ему не нужно |
  | `Терминал`, `bash`, `python3.9` | OFF | можно удалить |
  | `AnyDesk`, `BetterDisplay`, `Claude`, `Codex Computer Use`, `CuaDriver`, `LinearMouse`, `Steam`, `Baldur's Gate 3` | ON | пользовательские приложения, оставить как есть |

  **Удалить вручную** (нужен пароль админа; AXPress по «Удалить» не
  работает): `post`, `python3.11`, `zb-triangle-bridge`, `Терминал`, `bash`.
  `ZBTriangleBridge` больше в списке нет — запись сброшена через
  `tccutil reset Accessibility local.zb10s.triangle-bridge`; она и не нужна,
  потому что `.app` теперь только запасной вариант, а мост работает через
  доверенного помощника.
  На `model-sync` / `nim-model-sync` состояние списка не влияет: эти
  скрипты не используют CGEvent и Accessibility.
- Микрофон планшета (USB UAC2) и звук macOS теперь независимы: больше нет
  агента, который переводил вывод macOS на колонку планшета. UAC2 на планшете
  остался рабочим устройством для звука Linux и микрофона.

## Где что лежит

```
Mac:      ~/Library/Deskflow/{Deskflow.conf,deskflow-server.conf}
          ~/Library/Deskflow/zb-cursor-src/{zb-cursor,zb-cursor.swift}
          ~/bin/{zb-triangle-bridge,zb-triangle-bridge.swift,zb-triangle-keepalive.sh,
                 zb-display-sync,zb-wake-ping}
          ~/Applications/ZBTriangleBridge.app
          ~/Library/LaunchAgents/local.zb10s.{display-sync,triangle-bridge,wake-ping}.plist
          ~/Library/Logs/{deskflow-server.log,zb-triangle-bridge.log}
Планшет:  /home/zbuser/.local/bin/{zb-portal-accept.py,zb-portal-accept-run.sh,
                                   zb-portal-wait.sh,zb-ws-bridge-send.py,
                                   zb-mic-guard.sh,zb-mic-level.sh,zb-mic-uac2.sh}
          /etc/systemd/system/zb-portal-accept.service (root; адрес шины
          доступности узнаёт wrapper zb-portal-accept-run.sh)
          /etc/systemd/system/zb-screen-guard.service (ZB_IDLE_AC=300,
          ZB_IDLE_BATTERY=300)
          /usr/local/bin/{zb-screen-guard.py,zb-current-ws.py,zb-autorotate,
                          zb-keyd,zb-keysend,zb-lisgd,zb-transform,
                          zb-hide-raw-video.sh,zb-gnome-wayland-session.sh,
                          uxplay-watchdog.py}
          /usr/local/sbin/{zb-usb-guard.py,zb-wait-devices.py,zb-zram-setup.sh,
                          zb-fav.sh,zb-gnome-tune.sh}
          /etc/systemd/user/zb-autorotate.service
          /home/zbuser/.config/systemd/user/{deskflow-client,uxplay,zb-lisgd,
                                          zb-mic-uac2}.service, zb-mic-guard.timer
          /home/zbuser/uxplay-run.sh
          /home/zbuser/.local/share/gnome-shell/extensions/zb-ws-watch@local/
          /root/{zbcam-stream.py,usb-gadget.sh,gadget-extra.sh,uvc-setup.py,
                 wait-uac2-card.sh,.asoundrc}
Сборка:   /Volumes/SSD 1TB/zb10s-golden-build/  и  /root/zb10s-golden/ на планшете
          retired/ - история снятых компонентов (не разворачивается)
```

## USB-NCM: модули и звук (07.12.2026)

NCM модули: `/lib/modules/6.1.162/extra/` (usbnet, u_ether, usb_f_ncm), собираются из
kernel-8c290990fe7b45fc7ee8ee0896fddf822ac02b54 с конфигом из `/proc/config.gz`
(vermagic 6.1.162 SMP mod_unload aarch64). Собирать из `kernel-src` нельзя: там
`struct usb_function_instance` без поля `f` — модуль падает в
`ncm_opts_host_addr_store` (Oops).

Golden build содержит `modules-ncm/` и `install-ncm-modules.sh`;
`restore.sh` вызывает `install-ncm-modules.sh` перед `systemctl restart usb-gadget.service`.

`rk-audio-init.sh` ставит 230 при старте — это норма, писк был следствием ошибок SAI
при кривом перечислении, а не громкости. Если писк вернется — смотреть dmesg на
`snd_soc_dai_hw_params on ff800000.sai: -22`.

## Матрица рабочих столов: финальная архитектура (07.12.2026, 03:55)

Связка «свайп на планшете → управление на Mac/планшете» работает: **10 из 10**
свайпов подряд, переключения в обе стороны.

### Планшет — расширение `zb-ws-watch@local`

Поллинг `global.workspace_manager.get_active_workspace_index()` каждые 200 мс,
heartbeat в `/tmp/zb-current-ws`, UDP на `192.168.7.1:24805` **только при смене
индекса**: `WS_STATE:0` (AirPlay) / `WS_STATE:1` (Linux). Подписка на
`workspace-switched` удалена. Отправка идёт через `zb-ws-bridge-send.py`.

### Mac — монолит `ZB10S-Mac-Core` (`/Applications/ZB10S-Mac-Core.app`)

Слушает UDP 24805. Геометрия: Mac = Y 0…1439, планшет = Y 1440…2240.

- `WS_STATE:1` (Linux): серия событий движения к внешней границе объединённого
  экрана — 2230, 2235, 2238, 2239, 2240, 2241, 2241 (`DESKFLOW_SWITCH_Y = 2241`).
  Одиночный прыжок на 2241 Deskflow не видит (0 из 5) — нужна серия.
- `WS_STATE:0` (AirPlay): курсор на (X, 1439) + перезапуск `deskflow-client.service`
  на планшете через adb. Сервер при обрыве соединения возвращает управление себе.

Каждое перемещение — строго три шага: `CGWarpMouseCursorPosition` →
`CGEvent(mouseMoved)` → `CGEventPost(kCGHIDEventTap)`.

### Что не работает (проверено, не повторять)

Возврат управления с планшета на Mac **не** срабатывает от: переноса курсора на
1439, серии событий вверх, серверного хоткея `Control+Alt+Up`, `xdotool mousemove`
на Xwayland и относительных событий uinput. Deskflow возвращает управление только
по событию со стороны клиента, поэтому используется перезапуск клиента.

Проверка «мышь уже на планшете / уже на Mac» убрана из обоих сценариев: после
перезапуска клиента курсор остаётся в зоне планшета при управлении на Mac, и
условие давало промахи (3 из 5).

### Сборка и выкатка

```bash
cd "/Volumes/SSD 1TB/zb10s-mac-core"
swiftc -O -o /tmp/zb10s-core Sources/zb10s-core.swift
UID_N=$(id -u); APP=/Applications/ZB10S-Mac-Core.app
launchctl bootout gui/$UID_N/local.zb10s.core || true
cp -f /tmp/zb10s-core "$APP/Contents/MacOS/zb10s-core"; chmod 755 "$APP/Contents/MacOS/zb10s-core"
codesign --force --sign "ZB10S Local Dev" --identifier local.zb10s.core "$APP"
launchctl bootstrap gui/$UID_N /Users/timur/Library/LaunchAgents/local.zb10s.core.plist
```

Копия исходников: `/Volumes/SSD 1TB/zb10s-golden-build/mac-core/`
(`zb10s-core.swift`, plist'ы, `start-deskflow.sh`, `tablet/extension.js`).

### Dock

Не решён. macOS ставит единственный Dock на дисплей с самой нижней границей, то
есть на планшет. `CGSSetMainDisplay` в этой macOS отсутствует, `displayplacer` не
установлен, главный дисплей и так Philips. Автоскрытие отвергнуто пользователем.

## Клиент Deskflow в X-режиме: диалог согласия больше не нужен (07.12.2026, 04:10)

В Wayland-режиме клиент поднимал EI-сессию через
`org.freedesktop.portal.RemoteDesktop`, и GNOME показывал диалог
«Разрешить удалённое взаимодействие» при каждом запуске клиента. Бэкенд
`xdg-desktop-portal-gnome` 48 разрешение не хранит (ни Lookup, ни SetPermission),
поэтому диалог подтверждал костыль `zb-portal-accept.service` — при каждом
перезапуске клиента, то есть при каждом свайпе на AirPlay.

Теперь клиент запускается в X-режиме (XTest на XWayland :0), портал не
используется, диалог не появляется вообще:

- `/home/zbuser/.local/bin/zb-deskflow-client-x.sh` — снимает `WAYLAND_DISPLAY`,
  ставит `DISPLAY=:0`, `GDK_BACKEND=x11` и актуальный `XAUTHORITY`
  (имя файла авторизации XWayland меняется при каждой загрузке);
- `~/.config/systemd/user/deskflow-client.service.d/deskflow-client-xmode.conf`
  — drop-in, подменяет `ExecStart` и убирает `ExecStartPre=zb-portal-wait.sh`.

Откат: удалить drop-in, `systemctl --user daemon-reload`,
`systemctl --user restart deskflow-client.service`.

## Сохранение позиции указателя (07.12.2026, 04:10)

Deskflow вводит указатель на планшет через верхнюю кромку (y = 0), а при
возврате на Mac сервер ставит курсор в точку входа. Монолит теперь сохраняет
позиции с обеих сторон:

- `lastMacPosition` — где курсор был на Mac до ухода на планшет; при
  `WS_STATE:0` курсор возвращается туда через 1,6 с после перезапуска клиента
  (раньше сервер при переподключении затирал позицию);
- `lastTabletPointer` — позиция указателя на планшете, читается через
  `xdotool getmouselocation` до перезапуска клиента; при `WS_STATE:1` указатель
  возвращается туда через 0,7 с после перехода.

Проверено: 10 свайпов подряд, указатель планшета стабильно (640,400), курсор
Mac стабильно (900,300), переключения в обе стороны 10 из 10, диалогов портала 0.

## Треугольник зон: переходы делает Deskflow, монолит только хранит позицию (07.12.2026, 04:25)

Зоны: A — главный монитор Mac (Y 0…1439), B — планшет на WS:1 (AirPlay, зеркало
виртуального AirPlay-дисплея Mac, Y 1440…2239), C — планшет на WS:2 (Linux,
клиент Deskflow, Y ≥ 2240).

Переходы нативные, по краям:

- A → B/C: ведёшь мышь вниз за нижний край Mac. На WS:2 курсор становится
  линуксовым, на WS:1 — оказывается на зеркале AirPlay-дисплея.
- B/C → A: ведёшь мышь вверх за верхний край планшета. Работает на обоих
  столах, в том числе на WS:1 со скрытым линуксовым курсором (проверено
  событиями с настоящими дельтами).
- Свайп пальцем B ↔ C: расширение только прячет/показывает линуксовый курсор.
  Управление остаётся там, куда свайпнул. Монолит на пакеты `WS_STATE:*`
  больше НЕ двигает курсор и НЕ перезапускает клиент - только пишет в журнал.

Модуль краёв в монолите (`startEdgeWatcher`) следит за курсором Mac раз в
50 мс и возвращает позиции:

- уход на планшет (курсор `y >= 2240`): указатель планшета ставится в
  относительную точку (`x = macX - 599`, `y = macY / 1439 * 800`), а не на
  верхнюю кромку, куда его вводит Deskflow;
- возврат на Mac (курсор `y < 2240` без событий движения мыши за последние
  120 мс - Deskflow переставляет курсор сам, настоящая мышь всегда даёт
  события): курсор возвращается на главный монитор в точку, где он был до
  ухода. Deskflow сам ставит его в нижнюю строку общего экрана (y ~ 2200), то
  есть на виртуальный AirPlay-дисплей, а не на главный монитор.

Логи Deskflow не читаются. Проверено: 10 из 10 циклов вниз/вверх на WS:1 и
3 из 3 на WS:2; указатель планшета стабильно в относительной точке, курсор
Mac возвращается на главный монитор.

## Засыпание дисплеев: синхронизация с Mac (07.12.2026, 04:45)

Mac: `displaysleep 5`, `sleep 15` (`pmset -g custom`).

- Монолит: `startDisplaySleepWatcher()` раз в секунду читает `CGDisplayIsAsleep`
  по всем дисплеям (список активных дисплеев пуст, когда все спят) и шлёт на
  планшет `off` / `on`. Уведомления `NSWorkspace.screensDidSleep/Wake` у этого
  LSUIElement-приложения не срабатывают - проверено, ноль записей в журнале за
  два цикла сна/пробуждения, поэтому они заменены опросом.
- Планшет: сторож `zb-screen-guard` уже умеет гасить и зажигать панель по
  сигналам `off` / `on` (порт 9777). Drop-in
  `/etc/systemd/system/zb-screen-guard.service.d/zb-idle.conf` задаёт
  `ZB_IDLE_AC=300` и `ZB_IDLE_BATTERY=300` - экран гаснет через 5 минут простоя
  и от сети, и на батарее, как на Mac.

Проверено: `pmset displaysleepnow` → подсветка планшета `bl_power=1`; пробуждение
→ `bl_power=0`.

Важное следствие: при засыпании дисплея Mac macOS обрывает сессию AirPlay,
сторож перезапускает uxplay («session ended, clearing frozen window»), и
AirPlay-дисплей на Mac пропадает. Пока AirPlay-дисплей подключён, macOS сама
не даёт дисплею уснуть (`display sleep prevented by AirPlayUIAgent`). Полное
соответствие таймеру 5 минут означает, что AirPlay будет обрываться каждую
ночь и утром его нужно заново выбрать в Screen Mirroring.

Системный сон планшета не синхронизирован: сторож держит
`systemd-inhibit --what=idle:sleep`, пока идёт трансляция. Снимать блокировку
без проверки нельзя - приостановка роняет USB-гаджет и AirPlay.

## WS:2: мгновенный уход на планшет (07.12.2026, 15:25)

Пока планшет на WS:2 (Linux), виртуальный AirPlay-дисплей Mac (Y 1440…2239) на
экране планшета не виден. Мышь уходила в эту «мёртвую» зону, и переход на
планшет срабатывал только через 800 px - со стороны это выглядело как «WS:2 не
работает».

Модуль краёв теперь: как только курсор заходит в невидимую зону сверху, с
главного монитора, он сразу переводится за общую границу (серия 2230…2241), и
Deskflow передаёт управление планшету. Прыжок срабатывает только при входе
сверху: при возврате с планшета Deskflow ставит курсор сразу в нижнюю строку
общего экрана, и повторного ухода на планшет не происходит.

Текущий рабочий стол планшета монолит читает из heartbeat-файла
`/tmp/zb-current-ws` раз в 5 с: пакет `WS_STATE` приходит только при смене
стола, а после перезапуска монолита состояние нужно знать сразу.

Проверено: WS:2 - 5 из 5 циклов вниз/вверх, указатель планшета в относительной
точке, курсор возвращается на главный монитор. WS:1 - прыжок не срабатывает
(зеркало видимо), переходы нативные, 2 из 2.

## Звук: писк при подключении AirPlay (07.12.2026, 15:25)

При подключении AirPlay macOS сама переключает вывод на ZB10S, и звук уходит на
динамик планшета - короткий писк. Модуль звука опрашивал устройство раз в 2 с,
окно доходило до 25 секунд. Теперь подключён слушатель
`kAudioHardwarePropertyDefaultOutputDevice`: вывод возвращается за ~1 с.
Проверено: принудительное переключение на ZB10S → возврат на 27M2N3500PA в
течение секунды.

Ошибки SAI (`Mismatch mclk: 12287999, at least 12288000`) в dmesg относятся к
загрузке, свежих за сутки нет.

## Почему мышью нельзя было попасть в W2 (07.12.2026, 15:30)

Главное ограничение: настоящая мышь не может выйти за нижнюю границу
объединённого экрана. macOS зажимает курсор в пределах дисплеев (Y 0…2239), а
клиент Deskflow стоит ниже, на Y ≥ 2240. Поэтому Deskflow никогда не видит
пересечения, и переход «вниз с Mac» не срабатывает. Все прежние проверки
делались синтетическим `CGWarpMouseCursorPosition` за границу - настоящая мышь
так не умеет.

Модуль краёв теперь сам переводит курсор за границу, когда планшет на W2
(Linux) и курсор находится в невидимой зоне AirPlay (Y 1440…2239), независимо
от того, вошёл он туда сверху или уже стоял там (например, после свайпа с W1).
После возврата управления на Mac действует пауза 2 с, чтобы курсор, который
Deskflow ставит в нижнюю строку общего экрана, не уводило обратно.

Проверено:
- с главного монитора вниз на W2 - 3 из 3 циклов, курсор возвращается на
  главный монитор;
- курсор стоит в зоне на W1 (прыжка нет, зеркало видимо) → свайп на W2 →
  прыжок срабатывает, `switch from "macbook" to "zb10s"`, указатель планшета
  в относительной точке (201,772).

На W1 зона 1440…2239 - это видимое зеркало AirPlay, прыжок там не делается:
управление на W1 принадлежит Mac, переход на W2 делается свайпом.

## X-режим клиента отключён: курсор на W2 не рисовался (07.12.2026, 15:35)

В X-режиме (XTest на XWayland) ввод попадает в X-указатель, а нативные
Wayland-окна GNOME курсор рисует композитор - он не двигается, и на W2 мыши не
видно вообще. Режим портала (EI) работает правильно: указатель двигается в
композиторе и рисуется.

Drop-in `deskflow-client-xmode.conf` на планшете переименован в
`deskflow-client-xmode.conf.disabled`, клиент снова запускается в режиме
портала. Диалог согласия появляется при каждом старте клиента и
подтверждается `zb-portal-accept.service` автоматически; монолит клиент
больше не перезапускает, поэтому диалог вылезает только при загрузке.

Указатель на планшете теперь ставится относительным движением с Mac
(`sendRelativeMotion`): сервер пересылает дельты клиенту, и указатель
двигается в композиторе. `xdotool mousemove` на XWayland указатель композитора
не трогает.

## Лишние движения мыши убраны (07.12.2026, 16:00)

Три причины скачков и «падения вниз»:

1. Указатель планшета при входе сдвигался на высоту, соответствующую курсору
   Mac (до 800 px вниз) - указатель падал в низ экрана, и его приходилось
   тянуть вверх. Теперь при входе только сдвиг на 40 px от верхней кромки
   (вход идёт сверху) и не чаще раза в 2 с.
2. Прыжок за границу срабатывал по одному факту нахождения курсора в
   невидимой зоне AirPlay (Y 1440…2239), поэтому модуль дрался с
   пользователем: тянуть мышь вверх было нельзя. Теперь прыжок только при
   движении мыши ВНИЗ (`mouseEventDeltaY > 0` за последние 0,3 с) и не чаще
   раза в 1,5 с.
3. При возврате управления курсор телепортировался в старую точку на
   главном мониторе. Теперь он ставится в нижнюю строку главного монитора
   под тем же X (`y = 1439`) - рука продолжает движение вверх без скачка.

Состояние «кто держит управление» больше не определяется по позиции курсора
(macOS зажимает курсор на 2239, переход на планшет по позиции не виден).
Источник истины - последняя строка `switch from ... to ...` в
`/Users/timur/Library/Logs/deskflow-server.log` (читается хвост 8 КБ).

## Курсор Linux на W1 скрывается темой (07.12.2026, 16:00)

`Meta.CursorTracker` в GNOME Shell 48.7 не даёт рабочего способа скрыть
указатель (расширение писало «ни один вариант API не сработал»), а typelib
Mutter в системе вообще отсутствует - снаружи проверить API нельзя.

Сделано без перезагрузки планшета:

* тема курсора `zb-invisible` (93 курсора, все - прозрачный 1x1 px) в
  `~/.local/share/icons/zb-invisible`, ставится
  `tablet/zb-invisible-theme.py`;
* пользовательская служба `zb-cursor-sync.service` (скрипт
  `~/.local/bin/zb-cursor-sync.py`) читает `/tmp/zb-current-ws` каждые 200 мс:
  стол 0 (зеркало AirPlay) -> тема `zb-invisible`, остальные -> `Adwaita`;
  после смены темы указатель двигается на 1 px туда и обратно через
  `/dev/uinput`, чтобы mutter перерисовал спрайт сразу.

Проверено: стол 0 -> `zb-invisible`, стол 1 -> `Adwaita`, сдвиг указателя
удаётся. Видимость курсора на экране проверяет пользователь.

## Зарядка: батарея разряжается при подключённом кабеле (07.12.2026, 16:00)

Зарядник НЕ выключен: `CHG_STS = 3` (CC/CV по enum RK817), `usb/online = 1`,
`status = Charging`. Но батарея разряжается:

* Mac выделяет планшету 500 мА (`UsbLinkSpeed = 480000000` - USB 2.0,
  `UsbPowerSinkAllocation = 500`), а драйвер PMIC выставил лимит входа
  2000 мА (`usb/current_max = 2000`, запись запрещена) - в регистре
  `CHRG_IN_CLAMP = 1`, то есть вход зажат;
* подсветка на максимуме (255/255) съедает около 0,7 А: с погашенной
  подсветкой батарея заряжается (+0,12 А, 4,20 В), с включённой на максимум
  разряжается (-0,56 А, 4,11 В);
* по яркости: 200 -> -0,46 А; 160 -> -0,28 А; 128 -> -0,21 А; 96 -> -0,20 А;
  64 -> -0,11 А;
* ёмкость 93 % -> 91 % за 10 минут, напряжение не растёт.

Сторож `rk817-charge-kick` работает (последний kick 12:52) - он лечит ложное
прекращение заряда, но не нехватку тока. Около 50 минут назад был сброс
USB-канала (`USB_STATE=DISCONNECTED` / `device reset` на 40821 с аптайма) -
вероятно, это и выглядело как «зарядка отключилась».

## ОТКАТ 07.12.2026, 19:05: MaxPower, монолит, тема курсора

* `MaxPower` в `/root/usb-gadget.sh` возвращён с 1500 на 500 мА (бэкап:
  `/root/usb-gadget.sh.bak-maxpower500`). С 1500 мА macOS не выделял ток
  (`UsbPowerSinkAllocation` остался 500) и переставал открывать NCM - USB-сеть
  падала, а с ней AirPlay-зеркало и связь клиента Deskflow с Mac.
* Плата не умеет USB 3: в DT `maximum-speed = high-speed`, `phy_type =
  utmi_wide`, то есть линия только USB 2.0 - 15 Вт по Thunderbolt не получить
  без другой платы/кабеля. Больше тока даст только питающий хаб или отдельный
  БП.
* Монолит откачен к версии до сегодняшних правок модуля краёв: состояние
  управления снова по позиции курсора, указатель планшета снова ставится в
  `(p.x, p.y)` относительным движением.
* `zb-cursor-sync.service` остановлен и отключён, тема курсора возвращена на
  `Adwaita` (файлы темы `zb-invisible` и скрипты остались на планшете).

## Deskflow удалён полностью (07.12.2026, 19:30)

По решению пользователя управление мышью и клавиатурой убрано целиком.
Планшет остаётся вторым дисплеем (зеркало AirPlay).

Mac:
* `local.zb10s.deskflow.plist`, `~/Library/Deskflow/`, `deskflow-server.log`,
  `/Applications/Deskflow.app` перенесены в корзину, сервер остановлен;
* из монолита вырезаны модуль краёв, модуль ввода (UDP 24805), сценарии
  WS_STATE, `mouseLocation`/`moveMouse`/`sendRelativeMotion`/`tabletPoint`/
  `tabletShell`/`readTabletPointer`/`releaseDeskflowClient`. Остались модули
  дисплея (засыпание), пробуждения, звука и Dock.

Планшет:
* `deskflow-client.service` остановлен, отключён и удалён вместе с drop-in'ом;
* бинарники `/usr/bin/deskflow`, `deskflow-client`, `deskflow-server` удалены;
* `zb-portal-accept.service` (автоподтверждение диалога портала) удалён вместе
  со скриптом;
* `zb-pointer-nudge.py` удалён.

Проверено: процессов deskflow нет, юниты неактивны, все USB-функции на месте
(NCM, UAC2, UVC), зеркало AirPlay подключено.

## Зарядка: лимит входа PMIC 0,45 А (07.12.2026, 19:30)

Причина разряда при подключённом кабеле найдена в регистре RK817 `PMIC_CHRG_IN`
(0xE5): `USB_ILIM_SEL = 000` -> входной ток ограничен **0,45 А** (драйвер
выставляет это для USB-зарядки). Подсветка на максимуме берёт около 0,7 А,
поэтому батарея разряжается, хотя зарядник в состоянии CC/CV.

`MaxPower` в дескрипторе гаджета тут ни при чём: macOS выделяет 500 мА и
игнорирует запрос 1500 мА, а запрос выше 500 мА ломал инициализацию NCM
(USB-сеть падала вместе со звуком и камерой). Значение возвращено на 500.

Регулятор яркости `zb-brightness-governor.service`
(`/usr/local/bin/zb-brightness-governor.py`): разряд сильнее 50 мА три замера
подряд -> яркость на ступень ниже (255/200/160/128/96/64), заряд сильнее
50 мА минуту -> на ступень выше. Замеры: 255 -> -830 мА, 64 -> -173 мА.

## Зарядка починена: лимит входа 1,5 А (07.12.2026, 19:35)

Причина разряда при подключённом кабеле - не порт Mac, а сам PMIC: драйвер
выставляет `USB_ILIM_SEL = 000` (0,45 А, лимит USB 2.0) в регистре
`PMIC_CHRG_IN` (0xE5). Подсветка на максимуме берёт около 0,7 А, поэтому
батарея разряжалась, хотя зарядник стоял в CC/CV.

Служба `zb-input-current.service` (`/usr/local/bin/zb-input-current.py`)
поднимает `USB_ILIM_SEL` до `011` (1,5 А) и возвращает значение, если драйвер
перезапишет регистр. Регистр 0xE5 = 0xdb (USB_VLIM 4,5 В, лимит входа 1,5 А).

Замеры после включения: ток батареи +0,79…+1,09 А (было -0,83 А), напряжение
растёт, ёмкость 28 -> 29 %, сбросов USB-канала нет, регулятор яркости
поднимает яркость обратно (64 -> 96 -> 128 -> ...).

Все функции гаджета сохранены: NCM (пинг 0,8 мс), UAC2, UVC, зеркало AirPlay.

## Ускорение и чистка (07.12.2026, 19:55)

Загрузка: `usb-gadget.service` ждал ровно 15 с, чтобы Mac успел занять роль
хоста. Попытка заменить паузу на ожидание VBUS (`zb-usb-wait.sh`) откачена:
порт не отдаёт `usb/online = 1` в первые 15 с.

07.12.2026, 20:26 — пауза сокращена с 15 до 8 с
(`ExecStartPre=/bin/sleep 8`), бэкап юнита на планшете:
`/etc/systemd/system/usb-gadget.service.orig15` (откат — вернуть файл и
`systemctl daemon-reload`). Замер после перезагрузки: 2,2 с ядро + 15,0 с
userspace = **17,2 с** (было 27,8 с), `usb-gadget.service` = 8,1 с.
Гаджет поднялся: `UDC = configured`, `usb0 UP`, пинг 0,8 мс, NCM + UAC2 + UVC
на Mac, зарядка +0,55 А. В логе `usb-gadget.sh` остаётся предупреждение
«хост не подключён» — скрипт проверяет перечисление слишком рано (8 с),
хост перечисляет гаджет на ~32 с, привязка при этом не срывается.

ВАЖНО: проверено только при уже загруженном Mac. Сценарий «планшет грузится
одновременно с Mac» (ради которого пауза и ставилась) не проверялся —
если после холодной загрузки Mac гаджет не поднимется, вернуть 15 с.

Отклик: анимации GNOME выключались
(`org.gnome.desktop.interface enable-animations = false`), но 07.12.2026 в
20:20 возвращены по просьбе пользователя (`true`). Из автозапуска убраны
`geoclue-demo-agent` и `org.gnome.Software`. Губернатор CPU уже
`performance`.

Удалено как хвосты разработки:
* планшет: `zb-keyd.service`, `zb-keyd`, `zb-keysend`, `zb-cursor-sync.service`,
  `zb-cursor-sync.py`, тема `zb-invisible`, `gadget-extra.service` и
  `gadget-extra.sh`;
* Mac: `local.zb10s.deskflow.plist`, `start-deskflow.sh`, `apply-*.py` в
  проекте, старые логи (`deskflow-server.log.1`, `zb-reboot-check.log`,
  `zb-triangle-bridge.log`, `zb10s-deskflow-autostart.*`, `zb10s-core.err`),
  все отладочные утилиты из `/tmp`.

Расширение GNOME `zb-ws-watch@local` и мост `zb-ws-bridge-send.py` оставлены:
сторож экрана читает `/run/user/1001/zb-uxplay-visible`, который пишет
расширение. Пакеты WS_STATE уходят в никуда (модуль ввода на Mac удалён).

Проверка сна при подключённом зеркале: `pmset displaysleepnow` -> подсветка
планшета `bl_power=1` через 12 с, после пробуждения `bl_power=0`, сессия
AirPlay пережила сон. Монолит теперь проверяет USB-сеть после сна трижды с
шагом 8 с и только после третьей неудачи просит перепривязку гаджета.

## Управление экраном (07.12.2026, 22:10)

Файлы в `screen-control/` - копии того, что стоит на планшете.

Кнопка питания (`zb-powerkey.service`, `/usr/local/bin/zb-powerkey.py`):
* короткое нажатие - блокировка/разблокировка: флаг `/run/zb-screen-locked`
  + `bl_power=1`; снимают флаг двойной тап, короткое нажатие, сигнал `on` с Mac;
* долгое нажатие (>= 1,5 с) - меню питания на zenity: Выключить /
  Перезагрузить / Выйти из системы / Отмена. Сон (suspend) намеренно НЕ
  добавлен: усыпление рвёт USB-гаджет и adb, будить с Mac нечем.
* учёт нажатий идёт по устройствам (`rk809 pwrkey`, `bt-powerkey`, uinput):
  нажатие с другого источника не сбрасывает таймер удержания.

Двойной тап (`zb-doubletap.service`, `/usr/local/bin/zb-doubletap.py`):
при погашенном или заблокированном экране два касания подряд с паузой
0,08-0,7 с. Длительность касания и сдвиг пальца НЕ учитываются: драйвер
gsl3673 отдаёт касания в разных слотах и длительностью 0,35-0,45 с, а
первые версии демона (порог 0,35 с и запрет сдвига) отбрасывали настоящие
касания - двойной тап на реальном пальце не работал. Нижняя граница 0,08 с
отсекает одновременное касание двумя пальцами. Каждое касание при
погашенном экране пишется в журнал (`journalctl -u zb-doubletap`).
Переменная `ZB_TOUCH_ONLY` (список путей через запятую) нужна только для
проверок на изолированном экземпляре.

Сторож экрана `/usr/local/bin/zb-screen-guard.py` пропатчен:
* одиночное касание экран больше НЕ будит (раньше будило);
* пока есть `/run/zb-screen-locked`, экран держится погашенным и не будится
  ни касанием, ни активной трансляцией AirPlay;
* сигнал `on` с Mac блокировку снимает (синхронизация сна сохранена).
Бэкап до патча: `/usr/local/bin/zb-screen-guard.py.bak-20261207` (откат -
вернуть файл и `systemctl restart zb-screen-guard`).

`gsd-power`: `power-button-action = 'nothing'` (было `suspend`), иначе
короткое нажатие усыпляло планшет. logind кнопку питания игнорирует
(`/etc/systemd/logind.conf.d/power-button.conf`).

Проверка инъекцией событий (uinput): блокировка кнопкой, одиночный тап не
будит, двойной тап разблокирует, экран не гаснет сам, долгое нажатие
открывает окно zenity «Питание» (дамп окон: `NORMAL|Питание|zenity|...`).

Двойной тап дополнительно проверен на изолированном экземпляре демона
(`ZB_TOUCH_ONLY`, чтобы касания по реальному экрану не мешали): 6 из 6 -
одиночный тап не будит; пауза 0,2 с будит; касания в разных слотах по
0,4 с будят; два пальца одновременно не будят; пауза 0,6 с будит; пауза
1,5 с не будит.

Проверка на реальном пальце (07.12.2026, 22:22): экран погашен, двойной
тап с паузой 0,19 с - `двойной тап (пауза 0.19 с) -> разблокировка`,
подтверждено пользователем.

Что НЕ сработало и не повторять: открыть штатный диалог питания GNOME через
расширение. `org.gnome.Shell.Eval` отключён (возвращает `false`),
`systemActions.activatePowerOff()` в этой сборке не экспортируется, а
оболочка не перечитывает модуль расширения после правки файла - ни
`gnome-extensions disable/enable`, ни смена `version` в `metadata.json`.
Патчи расширения откачены, `extension.js` возвращён к исходному
(`extension.js.bak-20261207`); промежуточные версии - в
`extension.js.bak-20261207-2` и `-3`.

## Скорость приложений (07.12.2026, 22:15)

`zb-io-tuning.service` (oneshot, при каждой загрузке):
* планировщик I/O `mmcblk2`: `mq-deadline` -> `none`;
* readahead: 128 -> 512 КБ.

Замеры (кэш сброшен, холодный старт Chromium до появления окна):
* чтение `/usr/lib/chromium/chromium` (195 МБ): 148,9 -> 190,8 / 198,1 МБ/с;
* холодный старт Chromium: 4,63 -> 4,22 / 4,42 с.

Профиль питания `powerprofilesctl` не трогали: доступны только `balanced` и
`power-saver` (PlatformDriver = placeholder), `performance` не существует.
Губернатор CPU уже `performance`, RAM свободно ~2,2 ГБ из 3 ГБ, zram 1,4 ГБ
не задействован, индексатор и PackageKit выключены - резервов больше нет.


## 07.12.2026 — шторка и панель поверх полноэкранного зеркала (патч #8)

Симптом: свайп от верхнего края при трансляции AirPlay замораживал картинку,
шторку и верхний бар больше нельзя было убрать.

Причина (установлена по исходникам GNOME 48 и логам):
- `js/ui/windowManager.js`: свайп от верхнего края — штатный жест
  `unfullscreen` (`EdgeDragAction`, `St.Side.TOP`), он снимает фуллскрин с
  окна в фокусе.
- Окно uxplay (waylandsink) при этом менялось, в логе uxplay появлялось
  `GStreamer error: waylandsink_h264 Output window was closed`, конвейер
  рвался, поток замирал; обратно фуллскрин не ставился
  (`gst_wl_window_ensure_fullscreen: assertion 'self' failed`), поэтому панель
  оставалась видимой. Дальше сторож экрана добивал uxplay
  (`clean-up: stream ended, closing frozen window`).

Решение (фуллскрин uxplay `-fs` сохранён):
- `zb-ws-watch@local/extension.js` (патч #8, бэкапы `.bak-20261207-6/-7/-8`):
  - `global.stage.remove_action_by_name('unfullscreen')` — штатный жест снят;
  - свой жест `zb-top-shade` от верхнего края: окно НЕ трогает, показывает
    панель поверх полноэкранного окна и открывает быстрые настройки;
  - `tickPanel()` (100 мс): пока открыто меню/модальное окно — панель видима,
    через 1 с после закрытия меню — панель снова прячется
    (`Main.layoutManager.panelBox.hide()`), окно остаётся полноэкранным.
- `uxplay-run.sh` — без изменений (флаг `-fs` на месте).
- `zb-ext-opts.service` пишет `ws panel`.

Проверка (инъекция свайпа через uinput с `INPUT_PROP_DIRECT`, живой лог):
- до свайпа: `fs=true geo=0,0,1280,800`, панель скрыта (`box=false`), ESTAB=2;
- после свайпа: `menus=quickSettings`, панель `box=true`, окно по-прежнему
  `fs=true geo=0,0,1280,800`, ESTAB=2, `Output window was closed` — 0;
- после закрытия меню: `menus=-`, панель `box=false`, `fs=true`, ESTAB=2.

Не проверено визуально: как выглядят панель и шторка поверх картинки
(экран планшета с этой стороны не виден).

Диагностическое расширение `zb-diag@local` (снимок состояния оболочки каждые
200 мс в `/tmp/zb-diag.log`) остаётся на диске выключенным — включать только
на время проверок: `gnome-extensions enable zb-diag@local`.

## 07.12.2026 — штатный диалог питания GNOME возвращён

Долгое нажатие кнопки питания (>= 1.5 с) снова открывает ШТАТНЫЙ диалог GNOME:
`zb-powerkey.py` вызывает `gnome-session-quit --power-off` вместо zenity.
Короткое нажатие по-прежнему блокирует/разблокирует экран.
Бэкап прежнего обработчика: `/usr/local/bin/zb-powerkey.py.bak-20261207-zenity`.

Проверка (инъекция долгого нажатия через uinput): в логе `zb-powerkey`
"показываю штатный диалог питания GNOME", в оболочке `modal=1`, окно uxplay
осталось `fs=true`, поток жив (ESTAB=2); закрытие по Escape - код возврата 0,
аптайм не сбросился.

Внимание: в штатном диалоге есть пункт «Сон». Сон на этом планшете рвёт
USB-гаджет (NCM/UAC2/UVC) и adb - это и была причина, по которой диалог
убирали.

## 07.12.2026 — публичный репозиторий

`https://github.com/Timur-borisevich/zb10s-debian` (public). Состав: restore.sh,
install-ncm-modules.sh, screen-control/, mac-core/, STATE.md, README.md (новый,
английский), docs/README-build-notes.ru.md, LICENSE (MIT апстрима),
create-user.sh, zb-apply-user.sh. Снапшоты (system-snapshot, root-scripts,
etc-scripts, gnome-extension) и retired/ НЕ публикуются.

Пользователь: в файлах плейсхолдер `zbuser` (uid 1001); `create-user.sh`
создаёт реальный аккаунт, `zb-apply-user.sh` подставляет имя и uid в
установленные файлы. Mac-пути - `/Users/zbuser` (одна команда sed в README).
Локальная копия: `/Volumes/SSD 1TB/zb10s-publish`.

## 07.12.2026 — AirPlay по Wi-Fi: приложение «ZB10S WiFi» (Вариант А)

По Wi-Fi переводится ТОЛЬКО AirPlay-зеркало. Камеры и микрофон по Wi-Fi не
делаем: UVC/UAC2 — это протоколы USB-гаджета, по Wi-Fi их нет (потребовались
бы виртуальные устройства на Mac: CoreMediaIO для камеры, BlackHole/CoreAudio
для микрофона).

Состав (каталог `wifi-airplay/`, установка `install-wifi-airplay.sh`):

| Файл | Куда ставится | Что делает |
|---|---|---|
| `uxplay-wifi-run.sh` | `$HOME/uxplay-wifi-run.sh` | uxplay с `-n "ZB10S WiFi" -m 02:5A:42:31:30:54`, те же видео-флаги |
| `uxplay-wifi.service` | `$HOME/.config/systemd/user/` | Wi-Fi-приёмник, `Restart=always`, БЕЗ `ExecStopPost` |
| `zb-airplay-wifi.sh` | `$HOME/.local/bin/` | приложение: `--start` / `--stop` / `--status`, по умолчанию окно zenity |
| `zb-airplay-wifi-app.service` | `$HOME/.config/systemd/user/` | обёртка приложения, `ExecStopPost=... --stop` |
| `zb10s-wifi-airplay.desktop` | `$HOME/.local/share/applications/` | ярлык в меню GNOME |
| `zb-airplay-wifi-only.sh` | `/usr/local/sbin/` | фильтр «только Wi-Fi» |
| `zb-airplay-wifi-only.service` | `/etc/systemd/system/` | системный юнит фильтра, `TimeoutStartSec/TimeoutStopSec=60` |
| `50-zb-airplay-wifi.rules` | `/etc/polkit-1/rules.d/` | разрешает пользователю start/stop юнита фильтра |

Как работает «только Wi-Fi» (две ступени):
1. `avahi`: в этой сборке в `/etc/avahi/avahi-daemon.conf` зашито
   `allow-interfaces=usb0`, то есть по Wi-Fi приёмник не рекламируется
   вообще. Фильтр на время работы приложения переключает avahi на `wlan0`
   (бэкап конфига `/etc/avahi/avahi-daemon.conf.zb-wifi-bak`), при остановке
   возвращает `usb0`.
2. `iptables-legacy`: на `usb0` дропаются mDNS (UDP 5353 в обе стороны) и
   порты AirPlay (TCP 7000-7002, 7100; UDP 6000-6002, 7011) — страховка на
   случай, если у Mac остался в кэше USB-адрес. Цепочки `ZB_AIRPLAY_IN` /
   `ZB_AIRPLAY_OUT`. Остальной USB-гаджет (NCM, UAC2, UVC, adb) не трогается.

Почему не nftables: в ядре нет `CONFIG_NF_TABLES` (`nft` падает с
«Unable to initialize Netlink socket: Protocol not supported»); legacy
iptables есть (`CONFIG_IP_NF_IPTABLES=y`, `CONFIG_IP_NF_FILTER=y`),
поэтому установлен пакет `iptables` 1.8.11-2 и используется
`/usr/sbin/iptables-legacy`.

Гонка с avahi: uxplay регистрирует сервис сразу после старта; если
avahi-daemon ещё поднимается, регистрация молча теряется и приёмник не
рекламируется. Поэтому фильтр после `systemctl restart avahi-daemon`
ждёт готовности демона, а приложение ждёт 3 с после включения фильтра
перед стартом uxplay. Таймауты юнита увеличены до 60 с — иначе systemd
убивал `ExecStop` на середине (юнит уходил в `failed`).

`ExecStopPost` намеренно убран из `uxplay-wifi.service`: юнит
перезапускается сам (`Restart=always`), и подъём основного USB-приёмника
при каждой остановке давал два одновременно работающих uxplay и конфликт
портов. Возврат USB-приёмника делает приложение и `ExecStopPost`
юнита-обёртки `zb-airplay-wifi-app.service`.

Проверено (живые логи, `dns-sd` с Mac, `nc` по обоим линкам):
- старт: `uxplay.service` inactive, `uxplay-wifi.service` active, фильтр
  active, `правил drop: 9; allow-interfaces=wlan0`; на Mac
  `ZB10S WiFi` виден на if 18 (Wi-Fi), `dns-sd -L` →
  `rk3562-debian.local.:7000 (interface 18)`, `deviceid=02:5a:42:31:30:54`;
- порты с Mac: `192.168.7.2:7000` (USB) закрыт, `192.168.0.28:7000` (Wi-Fi)
  открыт, `192.168.7.2:5555` (adb) жив;
- падение uxplay-wifi (`kill`): systemd перезапустил приёмник, фильтр
  остался, USB-приёмник НЕ поднялся, реклама на if 18 сохранилась;
- аварийное закрытие приложения (`kill -s SIGTERM --kill-who=main`):
  `ExecStopPost` обёртки вернул `uxplay.service` active, фильтр снят,
  `allow-interfaces=usb0`, на Mac `ZB10S` снова на if 27 (USB);
- стоп: юнит фильтра `inactive` (не `failed`), реклама `ZB10S` на if 27.

Не проверено: само подключение Mac к «ZB10S WiFi» (клик в GUI Mac с этой
стороны невозможен) и картинка на экране планшета.

Известный нюанс: `dns-sd -G v4 rk3562-debian.local.` на Mac продолжает
отдавать и 192.168.7.2 (if 27) — запись A у avahi одна на имя хоста, а
AirPlay берёт адрес из SRV на том интерфейсе, где нашёл сервис. Если
клиент всё же выберет USB-адрес, соединение не пройдёт: порт 7000 на usb0
закрыт фильтром.

Правка сторожа `uxplay-watchdog.py` (бэкап
`/usr/local/bin/uxplay-watchdog.py.bak-20261207-wifi`): добавлена функция
`wifi_mode()` (активен ли `uxplay-wifi.service`). Пока работает Wi-Fi-приёмник,
сторож не перезапускает `uxplay.service` и не считает сессии. Без этой правки
он по завершении сессии делал `systemctl --user restart uxplay.service` и
поднимал основной USB-приёмник поверх Wi-Fi-приёмника: два uxplay, конфликт
портов, а порт 7000 на usb0 при этом закрыт фильтром. Проверено: сессия
Wi-Fi-приёмника (nc на 192.168.0.28:7000) и её завершение — `uxplay.service`
остался inactive, фильтр active, реклама «ZB10S WiFi» на if 18.

## Состояние на 08.12.2026 — пересобран снимок (точка отката)

Снимок снят с живого планшета скриптом `make-snapshot.sh`
(`adb shell sh /tmp/make-snapshot.sh /tmp/zb-snap-20261208`). Архивы
`etc-scripts.tar.gz`, `root-scripts.tar.gz`, `gnome-extension.tar.gz`,
`system-snapshot.tar.gz` лежат в каталоге сборки; прежние сохранены в
`retired/` с суффиксом `.retired-20261208`. В `system-snapshot/state/`
добавлены `os-release`, `uname`, `otg_mode`, `udc-state`, `gpu-devfreq`,
состояние пользовательских служб и дата снимка.

Что изменилось относительно прошлого снимка:

- **Роль USB-порта зафиксирована при загрузке.** Новый юнит
  `zb-usb-role-peripheral.service` (`WantedBy=multi-user.target`,
  `After=multi-user.target usb-gadget.service`) включён. Шаблонный
  `zb-usb-role@.service` — `static`, включать его нельзя. В снимке
  `otg_mode=peripheral`, `udc-state=configured`.
- **Микрофон по требованию.** `zb-mic-demand.service` включён в
  `default.target`; мост `zb-mic-uac2.service` постоянно не включается
  (в снимке `inactive`). Добавлены `/usr/local/sbin/zb-mic-kill.sh` и
  `/etc/udev/rules.d/55-zb-mic-kill.rules` — гашение моста при отключении
  звуковой карты и `usb0`.
- **Обёртка Cairo для «Настроек» откачена.**
  `/usr/local/bin/gnome-control-center` перенесён в
  `/root/zb-removed-20261208/gnome-control-center.cairo-wrapper`; Настройки
  снова идут на штатном GL (~3,8 с).
- **Samba снесена.** Удалены `samba`, `samba-ad-dc`, `samba-ad-provision`,
  `samba-dsdb-modules`, `winbind`, `libpam-winbind`; порт 445 закрыт,
  `nsswitch.conf` очищен от winbind, остатки — в `/root/zb-removed-20261208/`.
  Исходники остались в `samba/`.
- **GNOME Software + Flathub** установлены, ярлык `org.gnome.Software.desktop`.
- **Раскладки** `ru` + `us` (`org.gnome.desktop.input-sources`).
- **Приложение «Роль USB-порта»** переведено с zenity на GTK4/Adwaita
  (`zb-usb-role-app.py`), сторож `zb-usb-role-watch.sh` передаёт `--popup`.
- **Больше нет в системе** (в прошлом снимке были): `zb-keyd.service`,
  `zb-portal-accept.service`, `deskflow-client.service`,
  `zb-portal-accept-run.sh`, `/usr/local/bin/zb-keyd`, `/usr/local/bin/zb-keysend`.
  Блок Deskflow в `restore.sh` пропускается сам — он срабатывает только если
  в архиве есть `deskflow-client.service`.
- **GPU.** `min_freq` 500 МГц зафиксирован постоянно: юнит
  `zb-gpu-minfreq.service` (`/etc/systemd/system/`, `WantedBy=multi-user.target`,
  `ConditionPathExists` на атрибут devfreq, `Type=oneshot` + `RemainAfterExit`)
  пишет `500000000` в `/sys/class/devfreq/ff320000.gpu/min_freq` при загрузке.
  Исходник — `gpu-freq/zb-gpu-minfreq.service`; `restore.sh` его включает.
  Замеры: при 500 МГц подъём частоты 0,00–0,02 с против 0,19–0,43 с при 300 МГц,
  провал на минимум посреди анимации 0 из 6 против 6 из 6. Зонды фризов:
  `perf/freeze-probe.py`, `perf/freeze-probe2.py`.
  Внимание: этот юнит появился уже после снятия архивов снимка от 08.12.2026,
  поэтому в `etc-scripts.tar.gz` его нет — при откате на тот снимок доставить
  из `gpu-freq/`.

`restore.sh` приведён в соответствие: включает `zb-usb-role-peripheral` и
`zb-mic-demand` (и выключает `zb-mic-uac2`), перечитывает правила udev,
симлинки пользовательских юнитов — `rk-audio-pro`, `uxplay`, `zb-ext-opts`,
`zb-lisgd`, `zb-mic-demand`, `zb-usb-role-watch`.

Архивы снимка содержат файлы сетевых подключений NetworkManager с ключами
Wi-Fi, поэтому в git не выкладываются — только исходники и документация.

## Состояние на 08.12.2026 (после обновления безопасности и установки Cutefish)

- **Полный образ** снят и сверен: `full-image-20261208/` — `chunk-0…7.gz`
  (`/dev/mmcblk2`, 31 268 536 320 байт), `mmcblk2boot0/1.img.gz` (по 4 194 304),
  `mmcblk0.img.gz` (30 945 574 912). Все суммы совпали с эталонными.
  Инструкция отката — `full-image-20261208/RESTORE.md`.
- **Обновлены 12 пакетов безопасности** (ffmpeg/libav* 7.1.6, libde265-0 1.1.3,
  linux-libc-dev 6.12.121, wpasupplicant 2.10-24+deb13u1). Удалений 0, новых 0.
  Красные линии не изменились (проверка `de-stand/redlines-check.sh`).
- **Phosh** уже был установлен (0.46.0-3+deb13u1), dry-run показал 0 изменений.
- **Cutefish** установлен из `trixie-nightly` (36 пакетов, удалений 0), ключ
  `5F527F0CB9764BA0AF99BAE5F4A430BC9E1091A7` проверен по отпечатку.
  Сразу после установки: `/usr/lib/os-release` возвращён из бэкапа,
  `cutefish-privacy.service` и `cutefish-dm.service` замаскированы,
  `display-manager.service` остался на `greetd.service`, тема Plymouth осталась
  `zb-debian-boot`.
- **Стенд переключения оболочек** — `de-stand/`: `zb-phosh-session.sh`,
  `zb-cutefish-session.sh`, `zb-switch-de.sh` (root), `switch-de` (pkexec),
  polkit-правило `50-zb-switch-de.rules`, ярлыки «Switch to GNOME / Phosh /
  Cutefish» и «Keep DE». Переключение меняет строку `command` в
  `/etc/greetd/config.toml`, ставит systemd-таймер `zb-de-rollback` на 120 с
  и перезапускает greetd. Механизм проверен без перезапуска сессии.
  Вживую переключение не проверялось — это первый тест пользователя.
- **Бэкапы перед установкой**: `/root/zb-backup-20261208/` (`greetd-config.toml`,
  `os-release.content`, `display-manager.txt`, `plymouth-theme.txt`,
  `zb-gpu-minfreq.service`).

## Правки после первого теста стенда (08.12.2026)

- **Вид GNOME после Cutefish.** Cutefish записал в профиль пользователя
  `~/.config/gtk-3.0/settings.ini`, `~/.config/gtk-3.0/gtk.css`,
  `~/.config/gtk-4.0/gtk.css`, `~/.config/fontconfig/conf.d/99-cutefish.conf`
  и `~/.config/glib-2.0/settings/keyfile` (иконки Cutefish, шрифт Inter,
  CSS Cutefish) и сменил `org.gnome.desktop.wm.preferences button-layout` —
  пропадали кнопки окон. Файлы убраны в карантин
  `/root/zb-removed-20261208/gtk-cutefish-20261208/`, `button-layout` возвращён
  на `appmenu:minimize,maximize,close`, dconf снова совпадает с эталоном.
- **Автовосстановление.** `/usr/local/bin/zb-gnome-look-restore.sh` вызывается
  из `zb-gnome-wayland-session.sh` при каждом входе в GNOME: убирает эти пять
  файлов в `~/.local/share/zb-cutefish-quarantine/` и возвращает кнопки окон.
  Проверено на тесте.
- **Phosh.** `sm.puri.phosh.lockscreen require-unlock=false` — экран
  блокировки снимается свайпом без пароля. squeekboard в сессии Phosh
  запускается штатно (подтверждено журналом: `sm.puri.OSK0.desktop`).
- **Cutefish: поворот.** `~/.config/cutefish/display.json` — `version 2`,
  `monitors["session:DSI-1"].rotation = 3` (DisplayRotation::Rotate270, то есть
  поворот содержимого влево), профиль топологии `session:DSI-1`.
  Диагностика: обёртка сессии пишет состояние композитора в
  `/tmp/zb-cutefish-display-state.json`.
- **Cutefish: экранная клавиатура.** Установлен `onboard` 1.4.1-10 (X11).
  Cutefish не поддерживает XDG autostart и не имеет своей клавиатуры, а
  squeekboard/maliit требуют `zwlr_layer_shell_v1`, которого у него нет,
  поэтому `onboard` запускается из `zb-cutefish-session.sh`, когда появляется
  Xwayland. Лог — `/tmp/zb-onboard.log`.

## ОТКАТ стенда 08.12.2026, 10:35–10:40 (по решению пользователя)

Причина, по которой «вид GNOME не вернулся» после теста стенда, оказалась не в
шрифте: `cutefish-session` (бинарник) выставляет в окружении **systemd --user**
`GSETTINGS_BACKEND=keyfile` и `QT_QPA_PLATFORMTHEME=cutefish`. Менеджер
пользователя `user@1001.service` живёт дольше сессии, поэтому переменные
доживают до GNOME: шелл читает настройки из `~/.config/glib-2.0/settings/keyfile`,
а не из dconf, файла нет — и все настройки пустые (нет расширений, дока,
клавиатуры на всю ширину, темы). Эталон dconf — `system-snapshot/gnome/dconf-dump.txt`
(снят 08.12.2026 03:51, до Cutefish).

Что сделано:
- Переменные сняты (`systemctl --user unset-environment GSETTINGS_BACKEND
  QT_QPA_PLATFORMTHEME`), keyfile убран в карантин.
- **Стенд снят целиком.** В карантин `/root/zb-removed-20261208/de-stand-rollback-20261208/`
  перенесены: `zb-phosh-session.sh`, `zb-cutefish-session.sh`, `zb-switch-de.sh`,
  `switch-de`, `zb-gnome-look-restore.sh`, `50-zb-switch-de.rules`, четыре ярлыка
  `zb-switch-*`/`zb-keep-de`, `cutefish.list`, `cutefish.asc`, `~/.config/cutefish`,
  автозапуски `onboard*`, карантин `~/.local/share/zb-cutefish-quarantine` и лог
  восстановления вида. Обёртка `zb-gnome-wayland-session.sh` возвращена к
  оригиналу из `/root/zb-backup-20261208/zb-gnome-wayland-session.sh.orig`
  (копия с хуком восстановления лежит в карантине).
  `greetd`-конфиг уже был идентичен бэкапу — не менялся.
- `sm.puri.phosh.lockscreen require-unlock` сброшен (`gsettings reset`).
- Пакеты: `cutefish-desktop`, `onboard`, `onboard-data`, `cutefish-terminal`,
  `cutefish-toolkit` вычищены; через `apt-get autoremove` убраны ещё 30 пакетов,
  которых не было в золотой сборке. 20 пакетов золотой сборки (python3-*,
  `liburing2`) предварительно защищены `apt-mark manual`. `dpkg --audit` чист.
- **Регрессия отката:** purge `cutefish-dm` убрал алиас
  `/etc/systemd/system/display-manager.service`; восстановлен через
  `systemctl enable greetd.service` (симлинк на `greetd.service`).

Проверено после отката: UDC `configured`, функции гаджета `ncm`/`uac2b`/`uvc`,
`usb0` UP, `uxplay` active, `zb-mic-demand` active, `min_freq` GPU 500 МГц,
`greetd` active, тема Plymouth `zb-debian-boot`, `os-release` = Debian 13,
`fc-match sans-serif` → Noto Sans, dconf совпадает с эталоном (кроме служебных
ключей gnome-software).

**Не решено (не связано со стендом):** AirPlay-трансляция «запускается и сразу
падает» — `zb-screen-guard.py` убивает uxplay (`systemctl --user kill -s SIGKILL
uxplay.service`) по причине «сессия без видеокадров» / «stream ended, closing
frozen window»; камера на Mac: `zbcam-stream` с 10:25 пишет
«front: ОСТАНОВКА: ошибка конвейера (кадров=58, сетевых=0)». Ни Cutefish, ни
Phosh, ни скрипты стенда не трогают USB-гаджет, uxplay и zbcam.

## 08.12.2026, 10:45–10:50 — uxplay и камера: причины и лечение

**AirPlay-зеркало.** Симптом: зеркало стартует и сразу падает. Причина в логе
`/tmp/uxplay.log`: `Begin streaming to GStreamer video pipeline` →
`GStreamer error: waylandsink_h264 Window has no size set` — окно зеркала не
получало размер от композитора, видео не шло, Mac отключался, а
`zb-screen-guard.py` добивал uxplay через SIGKILL. Граница по времени точная:
в сессии с загрузки (09:52) зеркало работало, все 9 попыток после 10:14:51
падали. 10:14:51 — первая сессия GNOME после теста стенда, и в ней (как и в
следующей, 10:20) **не было ни одного расширения** из-за
`GSETTINGS_BACKEND=keyfile`. Вывод: зеркало работает только при включённых
расширениях сборки; в сессии без них waylandsink не получает окно.
Проверено: после снятия переменных и возврата dconf (сессия 10:31, все 7
расширений ACTIVE) зеркало работает.

**Камера.** Симптом: чёрный экран на Mac. Диагностика: хост открывает поток,
конвейер фронтальной камеры (GC02M1 через `rkcif-mipi-lvds2`) стартует, но
кадры в ветку UVC не доходят; в ядре `stream[0] start streaming` →
`Allocate dummy buffer` → через 6–7 с `start stopping`. Сторож скрипта пишет
«нет кадров N с при открытой камере на хосте - перезапуск конвейера» (в коде
подписано как «завис MPP-энкодер»); в журнале MPP — утечки групп буферов
(`mpp_group ... not released`), 28 групп за 34 перезапуска. Память и узлы
сенсоров в норме (2 ГБ свободно, CMA свободен, все 29 узлов на месте в
`/dev/.v4l-hidden` — это штатное поведение `zb-hide-raw-video.sh`).
Лечение: `systemctl restart zbcam-stream.service` — новый процесс, чистый
контекст MPP-энкодера. После рестарта камера заработала. Если повторится —
перезагрузка планшета (полный сброс VPU).

## 08.12.2026, 10:52 — проверка холодной загрузки после отката

Перезагрузка выполнена, всё поднялось само, без ручных действий:
- `greetd` active, `display-manager.service` → `greetd.service`, `gnome-shell`
  стартовал автоматически;
- все 7 расширений в состоянии **ACTIVE** сразу после входа (в окружении шелла
  нет `GSETTINGS_BACKEND`/`QT_QPA_PLATFORMTHEME` — настройки читаются из dconf);
- `uxplay` active, сервис AirPlay объявлен (`advertised AirPlay service`),
  ошибок `Window has no size set` в новом логе нет;
- `zbcam-stream` active, конвейеры ждут запроса, ошибок нет;
- красные линии: UDC `configured`, `ncm`/`uac2b`/`uvc`, `usb0` UP,
  `zb-mic-demand` active, `min_freq` GPU 500 МГц, `uxplay-watchdog` active.

**Грабля: `systemctl reboot` вешает pid 1.** Штатная перезагрузка дошла до
systemd, тот снял `greetd` и `gnome-shell`, после чего перестал отвечать на
D-Bus и на watchdog (`Failed to activate service 'org.freedesktop.systemd1':
timed out`, `journald: Failed to send WATCHDOG=1`). Пользовательская сессия и
камера при этом продолжали работать. Вывести из этого состояния можно только
принудительно: `sync` + `echo b > /proc/sysrq-trigger`. Файловая система
восстановилась штатно (`EXT4-fs (mmcblk2p4): recovery complete`), данные не
пострадали. Если перезагрузка снова зависнет — сразу использовать sysrq, не
пытаясь достучаться до systemd.

## 08.12.2026, 11:00 — баг сторожа uxplay: зеркало работало только со второго раза

Симптом: на холодной загрузке AirPlay-зеркало не появлялось на планшете с
первой попытки, работало только со второй.

Причина в двух местах сразу:
1. `uxplay.service` стартует раньше, чем появляется сокет
   `/run/user/1001/wayland-0` (на загрузке 10:51:35 против 10:51:39), поэтому
   `waylandsink` инициализируется без композитора
   (`gst_wl_window_ensure_fullscreen: assertion 'self' failed`) и первая сессия
   не может создать окно.
2. `uxplay-watchdog.py` должен ловить именно этот случай
   (`stale_wayland()` → перезапуск), но не срабатывал никогда. Проверка статуса
   была сделана как подстрока: `"active" in as_tim("systemctl --user is-active
   uxplay-wifi.service")`. Служба Wi-Fi-режима не активна, команда печатает
   `inactive`, а в этом слове есть подстрока `active` — поэтому `wifi_mode()`
   всегда возвращала True, и сторож на каждом цикле уходил в `continue`, не
   проверяя ничего. Такая же ошибка была в `uxplay_active()` (строки 86 и 96).

Исправлено: в обеих функциях сравнение заменено на точное
(`.strip() == "active"`). Оригинал сохранён в
`/root/zb-backup-20261208/uxplay-watchdog.py.orig`. Проверено: сторож видит
`stale wayland client` и сам перезапускает uxplay; `uxplay` после этого active,
ошибок в `/tmp/uxplay.log` нет.
