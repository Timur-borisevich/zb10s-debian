# ZB10S — состояние системы (09.12.2026, 01:50: ядро v2, треугольник без Deskflow, RNNoise, NPU)

> Этот раздел — актуальная картина. Всё, что ниже, — история; где она
> противоречит этому разделу, верен этот раздел.

* **10.12.2026: Dock, сон, тач на AirPlay, клавиши, Center Stage.**
  - Dock: перехват на уровне HID (упор 3 с у края и автовозврат Dock при
    подключении) пробовали и убрали: упор мешал мыши, а автовозврат не
    срабатывал. Ядро Dock не трогает. Вниз Dock уносит сама macOS при
    включённых «Отдельных пространствах на дисплеях».
  - Сон Mac: пока идёт повтор экрана, `AirPlayUIAgent` держит
    `PreventUserIdleDisplaySleep` («com.apple.airplay.disableUserIdleDisplaySleep»),
    а coreaudiod — такие же утверждения на звуковой поток к ZB10S (часами).
    Ядро раз в 15 с сверяет HIDIdleTime с `pmset displaysleep`. Если сон
    держат только эти утверждения — `pmset displaysleepnow`. Видеоплееры и
    прочее уважаются, их имена пишутся в журнал. Планшет гаснет и
    просыпается вместе с дисплеями Mac (как раньше: «off»/«on» и heartbeat).
  - Тач → Mac: `link/zb-touch-mac.py` (`zb-touch-mac.service`, root) читает
    gsl3673 без захвата. Оси сняты замером по углам: сырой Y (0..1280) — это X
    экрана слева направо, сырой X (0..800) — Y сверху вниз. Матрица udev
    тут не годится. Сырые координаты в журнал: `touch /run/zb-touch-debug`. Работает, только когда uxplay развёрнут на текущем
    столе (`/run/user/1001/zb-uxplay-visible`), экран включён и не
    заблокирован. Жесты: тап — щелчок (двойной тап — двойной щелчок), 0,55 с
    — правый щелчок, ведение — перетаскивание, два пальца — прокрутка. Три
    пальца остаются GNOME. Шлёт «PT …» на UDP 24805 собеседнику соединения
    uxplay (USB или Wi-Fi). Ядро по Wi-Fi принимает только от адреса с
    установленным AirPlay-соединением (порт 7000).
  - Уведомления «Приёмник Wi-Fi»/«AirPlay по USB»: временные (transient) и
    закрываются через 2 с.
  - Клавиши проверены журналом: медиаклавиши и сочетания доходят до uinput.
    Play/Pause и ⏭/⏮ работают, только если есть MPRIS-плеер. ⌘C/⌘V/⌘X
    уходят в Linux как Ctrl+C/V/X. Колесо и клавиши громкости сторонних
    клавиатур (M96BT1) macOS обрабатывает в HID, до перехвата (в перехват
    приходит только subtype 7). `MediaHID` слушает страницу Consumer
    клавиатуры через IOHID без захвата (E9/EA/E2/E0) и в режиме Linux шлёт
    KEY_VOLUMEUP/DOWN/MUTE. Повтор через перехват гасится окном 0,3 с.
    M96BT1 видна в IOHID двумя устройствами (AppleUserHIDEventService и
    IOHIDUserDevice), каждое событие приходит дважды через 0–1 мс — второе
    отбрасывается (окно 30 мс), иначе шаг был 10% вместо 5%.
    `VolumeMirror` только возвращает громкость Mac, если вывод её
    поддерживает (у монитора 27M2N3500PA громкости в CoreAudio нет;
    наушники, AirPlay, встроенные динамики — возвращается). Устройство вывода
    перечитывается каждые 40 мс, смена вывода во время работы в Linux
    учитывается. Шаг громкости GNOME — 5% (`media-keys volume-step=5`, в
    dconf установщика).
    Временная запись сочетаний («диагн.:») снята, в журнале остаются только
    неизвестные коды Mac и неизвестные медиа-события HID.
  - Общий буфер обмена (текст до 40 КБ, по USB). Mac: `ClipboardSync`
    (NSPasteboard.changeCount раз в 0,5 с, «C <base64>» в zb-link). Linux:
    расширение `zb-ws-watch` (owner-changed выделения CLIPBOARD →
    `/run/user/1001/zb-clip-out` → zb-link → Mac, и `zb-clip-in` →
    St.Clipboard). Сокет ядра поднимает SO_SNDBUF: macOS режет UDP на 9 КБ.
  - Клавиатура: модификатор Super для сочетаний — правый (126). У левого в
    раскладке `compose:lwin`, а его отпускание закрывало обзор после
    Super+Пробел. Яркость (144/145), Mission Control, Launchpad и Spotlight
    с новых клавиатур → яркость и Super. Неизвестные коды Mac пишутся в
    журнал. EN/RU: ⌃Пробел (как на Mac) = Ctrl+Пробел планшета. Медиаклавиши
    (громкость, mute, яркость, ▶︎/⏭/⏮) проверены через uinput в Wayland.
  - Center Stage: EMA цели (0,35), мёртвая зона 56×40 пикс, скорость до
    220 пикс/с, ускорение до 520 пикс/с², такт 15 Гц, S_CROP только на
    квант 16/8. Масштаба нет: окно rkcif фиксировано (1280x960 из
    1600x1200), FPS UVC не зависит от ведения. Вкл/выкл (`/cs/on|off`) — без
    перезапуска конвейера.
  - Cutefish: только анализ, `CUTEFISH-ANALYSIS.md`. Рекомендация — не
    переходить, ждёт решения.

* **Приём с Android: Miracast, DLNA, Google Cast (AirShow).** Кнопка «Приёмник
  Wi-Fi» вместе с AirPlay запускает AirShow (`airshow.service`, пользовательская)
  и `zb-miracast-p2p.service` (Wi-Fi Direct). Всё в `miracast/`, установка
  `sh install-miracast.sh` (собирает AirShow с правками `airshow-*.py`).
  - Miracast с Honor: работает, видео mppvideodec → waylandsink на весь экран,
    звук синхронен, задержка снижена (tsdemux 100 мс, jitterbuffer 60 мс).
    NetworkManager 1.52 сам снимает чужую P2P-группу: пока служба работает,
    его D-Bus `RemoveInterface` к wpa_supplicant запрещён
    (`/etc/dbus-1/system.d/zz-zb-miracast-deny.conf`, снимается при остановке).
  - DLNA: работает для 8-битного видео (до 4K, кадр уменьшается RGA до 1080p).
    4K HDR HEVC 10 бит с телефонов не идёт: RGA RK3562 не переводит 10 бит,
    waylandsink его не берёт.
  - Google Cast на приём: только старые клиенты (Steam на Mac). Android и
    свежий Chrome отвергают подпись AirShow - обойти нельзя.
  - Huawei Cast+ нет; управления касанием (UIBC) нет.
  - AirPlay из AirShow проверен 10.12 вместо uxplay: хуже (и без HEVC/HiDPI).
    AirPlay остаётся за uxplay; в AirShow он выключен (AIRSHOW_NO_AIRPLAY).
* **Сон экрана следует за Mac.** Ядро шлёт сторожу экрана `hb on`/`hb off`
  каждые 5 с; пока Mac на связи (сигнал свежее 20 с), планшет гаснет и
  просыпается только вместе с дисплеями Mac (KVM и трансляция), без своего
  таймера простоя. Окно видео AirShow тоже считается трансляцией.

* **Wi-Fi-трансляция: AWDL и кнопки в шторке.** Микрофризы AirPlay по Wi-Fi шли
  от AWDL Mac (пики 100-200 мс каждые 6-7 с; у планшета к роутеру пиков нет).
  Служба `com.zb10s.awdl` (mac-core/awdl, ставится `sudo sh install-awdl.sh`)
  гасит awdl0 только пока подключён экран «ZB10S WiFi» (флаг
  `/Users/Shared/ZB10S/awdl-off` от ядра); пиков стало 2-5 из 200 вместо 12-13.
  Wi-Fi-приёмник: 1280x800 H.264 30 к/с без буфера (HiDPI по Wi-Fi глючил).
  Ядро ищет экран планшета по имени, а не по размеру. В шторке: «Приёмник
  Wi-Fi» и «Транслятор» (GNOME Network Displays); приложение с окном убрано.

* **Трансляция в HiDPI.** Приёмник AirPlay запускается с `-h265 -s 2560x1600@60`,
  на Mac для ZB10S выбран режим «1280 x 800» HiDPI (2560x1600 пикселей). Mac
  шлёт HEVC 2560x1600, аппаратный декодер тянет около 56-60 к/с, приёмник
  занимает около 8% CPU. Мелкий текст на планшете заметно чище. Откат:
  `/home/<user>/uxplay-run.sh.bak-20261209-hidpi` и режим 1280x800 на Mac.

## 09.12.2026, 22:40: golden и установщик пересобраны

* Архивы снимка (`etc-scripts`, `root-scripts`, `gnome-extension`,
  `system-snapshot`) обновлены на планшете и в golden-build.
* Полный образ eMMC: `full-image-20261209/mmcblk2.img.zst` (3,85 ГБ, zstd на 4
  ядрах планшета, 9 минут по USB; python-gzip на одном ядре давал около 1 МБ/с).
  sha256 диска `bdf45dcd…e219` совпал на планшете и на Mac.
* Установщик (`zb10s-installer`, в git - `installer/`): образы для maskrom
  пересобраны (rootfs.img.gz 3,69 ГБ; idbloader/uboot/boot не изменились),
  payload снят заново (440 файлов, списки юнитов и пакетов, dconf).
  `extract-partitions.py` теперь читает и образ `*.img.zst`.

* **Dock (откат).** Попытки удержать Dock на главном экране из ядра убраны:
  сдвиг курсора от нижнего края экрана планшета не успевал раньше macOS, а
  ведение курсора ядром в нижней полосе мешало управлять мышью. Надёжный
  способ - выключить в macOS «Отдельные пространства на дисплеях».

## 09.12.2026, 19:00: «робот» в звонках - это микрофон планшета

* Голос «роботом» в Telegram: Telegram сам выбрал микрофон планшета
  (UAC2-гаджет, на Mac назывался «Capture Inactive») вместо гарнитуры, хотя
  системный вход был гарнитурой. Журнал `zb-mic`: «Mac забрал микрофон»
  через 12 с после загрузки планшета. Звук с встроенного микрофона далеко от
  рта (вход около -23 dBFS, средний VAD 0.14) проходит RNNoise и гейт по VAD
  на планшете, а потом ещё шумодав Telegram - двойное подавление шума
  «жуёт» голос.
* Устройство переименовано, чтобы его не путали: в модуле
  `/lib/modules/6.1.162/extra/usb_f_uac2b.ko` строки «Capture Inactive» ->
  «ZB10S Tablet Mic», «Capture Active» -> «ZB10S Mic Live» (той же длины,
  подписи модулей в ядре нет). Действует после перезагрузки планшета.
  Исходный модуль: `/root/zb10s-golden/usb_f_uac2b.ko.orig-20261209`,
  исправленный - `mic/usb_f_uac2b.ko`.

## 09.12.2026, вечер: ⌘-сочетания на Linux, звук Mac, медиаклавиши

* **⌘C/⌘V и остальные сочетания как на Mac.** Раньше ⌘ уходил в Linux как
  Super, и ⌘C ничего не копировал. Теперь ядро Mac переводит сочетания само
  (класс `MacKeys` в `zb10s-core.swift`): ⌘C/⌘V/⌘X - Ctrl+Insert/Shift+Insert/
  Shift+Delete (работают и в терминале), ⌘+буква - Ctrl+буква, ⌘←/→ -
  Home/End, ⌘⌫ - удалить до начала строки, ⌥←/→ и ⌥⌫ - по словам, ⌘[ / ⌘] -
  назад/вперёд, ⌃←/→ - соседний стол, ⌃↑ и ⌘Пробел - обзор, ⌘Tab - смена
  приложения, ⌘Q/⌘H/⌘M/⌘⇧3/4/5 - через привязки GNOME. Привязки GNOME
  Ctrl+←/→ и Ctrl+↑ сняты, чтобы приложения получали переход по словам.
  Вернуть старую передачу «как есть» - файл
  `~/Library/Application Support/ZB10S/raw-keys`.
* **Пропадал звук на Mac при включении AirPlay.** macOS сама переводит вывод
  на ZB10S. В ядре v1 был модуль возврата звука, в v2 его не перенесли.
  Вернул (`AudioKeeper`): помнит последний вывод не ZB10S и возвращает его по
  уведомлению CoreAudio. Нужен звук на планшете - файл `ZB10S/airplay-audio`.
* **Медиаклавиши уходили на Mac при вводе на Linux.** Причина не найдена:
  код передачи есть. Ядро теперь пишет в журнал каждое нажатие медиаклавиши
  («медиаклавиша N: -> Linux / -> Mac») и отключения перехвата macOS.

> **Публичная версия.** Виджет метрик рабочего стола (`zb-widget`) и чтение
> лимитов Claude на Mac в репозиторий не входят: в тексте ниже они
> упоминаются только как история. Код расширений, который размещает окно
> виджета, без самого виджета ничего не делает.

## 09.12.2026, день: замечания после ночной работы

* **Артефакты фронталки в Cheese** (виртуальная камера `/dev/video18`):
  `_on_loop_sample` писал кадр в устройство уже ПОСЛЕ `buf.unmap()` - буфер
  возвращался в пул и перезаписывался следующим кадром во время записи.
  Теперь запись идёт до unmap. 30 к/с на loopback. UVC (Mac) этим не страдал.
* **Зарядка от Thunderbolt.** HUSB320 видит от Mac `power_operation_mode=1.5A`,
  USB PD у планшета нет: максимум 5 В x 1,5 А = 7,5 Вт (не 15). Лимит PMIC
  (`zb-input-current`) уже 1,5 А. Под полной нагрузкой CPU + яркость 100%
  батарея держится; при камерах + NPU + перезагрузках уходит ~5%/ч.
  Поднимать лимит выше объявленных Mac 1,5 А не стали (Mac может отключить порт).
* **Перетаскивание** проверено инъекцией событий: мышь через zb-link - ползунки
  громкости/яркости и ярлык в доке - работает. Палец (запись в evdev
  gsl3673): ползунки работают; ярлык GNOME тянется только после удержания
  ~0,2-0,5 с (`DND.makeDraggable(..., {timeoutThreshold: 200})`): сразу
  потянуть = прокрутка, держать дольше ~0,5 с = контекстное меню. Это штатная
  логика GNOME 48.
* **Жесты как на iPad** (по просьбе пользователя, вместо lisgd).
  lisgd удалён (`zb-lisgd` + юнит, бэкап `/root/zb-removed-20261209-lisgd/`);
  он и так не работал с 08.12 (удалённый `zb-keysend`) и падал при входе.
  Расширение `zb-ipad-gestures@zb10s` v2 (`screen-control/`) - по образцу
  iPadOS без Stage Manager, один палец, зона края 24 px:
  - снизу вверх - «Домой»: окна сворачиваются (кроме зеркала uxplay и
    виджета), на пустом столе - сетка приложений; из обзора - на стол;
  - снизу вверх с задержкой 0,25 с - переключатель (обзор окон), в нём
    смахнуть окно вверх (>120 px, <0,7 с) - закрыть;
  - вдоль нижнего края - назад/вперёд по истории приложений (серия 4 с);
  - сверху вниз: правые 40% - пункт управления, левее - уведомления;
  - на пустом столе вниз из середины - поиск (Spotlight);
  - из левого нижнего угла по диагонали - снимок экрана;
  - от левого края вправо - «Назад» (Alt+Left).
  Несколько пальцев (v3): 4-5 щипок - домой (с задержкой - переключатель),
  4-5 вверх - переключатель, вниз - закрыть его, влево/вправо - соседнее
  приложение по ВСЕМ рабочим столам (зеркало AirPlay тоже в списке - так
  переходим между ним и столом Linux); 3 пальца щипок/разведение -
  копировать/вставить, влево/вправо - отменить/повторить (клавиши по
  evdev-кодам, работают в русской раскладке). Жесты GNOME тремя пальцами по
  сенсору (обзор, рабочие столы) расширение снимает; 3 пальца вверх/вниз
  оставлены как переключатель/закрыть (v4). v4 по живым касаниям: щипок
  только если центр пальцев сдвинулся < 120 px (при быстром свайпе пальцы
  сходятся до 0.6-0.8), порог свайпа 60 px, смахивание карточки не закрывает
  виджет и зеркало AirPlay.
  v5: в переключателе 4-5 пальцев влево/вправо листают рабочие столы (вне
  его - соседнее приложение); «задержка» многопальцевого жеста считается от
  последнего сдвига > 8 px (медленный щипок раньше ложно давал задержку).
  window-close-always@zb10s падал при каждом открытии обзора
  (`import * as GLib` -> GLib.timeout_add не функция): исправлено на планшете
  на `import GLib from 'gi://GLib'` + GLib.source_remove (оригинал в
  /root/zb-removed-20261209-lisgd/), в снимок попадёт при make-snapshot.
  Проверено вживую после перезапуска (v5): щипок 5 пальцами - домой, 4 вверх -
  переключатель, 4 влево/вправо в нём - рабочие столы 0<->1, смахивание
  карточки закрыло gedit, виджет не закрывается. Клавиатура в Chromium
  открывается сама по тапу только с флагом --enable-wayland-ime
  --wayland-text-input-version=3 (без него Chromium не шлёт text-input вовсе);
  флаг добавлен в /etc/chromium.d/00-zb-h264, физические клавиши при нём
  печатают (проверено uinput).
  v6/v7 (по просьбе): 3 пальца влево/вправо - рабочие столы (своим кодом:
  штатный горизонтальный жест GNOME на этом сенсоре стол не переключал;
  все жесты GNOME тремя пальцами сняты); копировать/вставить/отменить/
  повторить убраны.
  «Назад» (Alt+Left) - свайп 1 пальцем от левого края вправо или от правого
  влево.
  zb-ws-watch: окно uxplay живёт ровно пока идёт трансляция (-nofreeze), и
  при его появлении расширение само переходит на стол 0 (зеркало), при
  исчезновении - со стола 0 на стол 1; при старте сессии без трансляции -
  на стол 1. Раньше трансляция ложилась на стол 0, а экран оставался на
  Linux. Виджет держится на столе 1 (GNOME ставил его на активный стол 0
  уже после window-created, поэтому проверка - при каждом обновлении).
  На старте сессии статичных столов ещё нет (get_n_workspaces мал), переход
  на стол 1 повторяется каждые 300 мс до 9 с; после него закрывается
  стартовый обзор GNOME (как «Домой» на iPad).
  ГЛАВНАЯ ПРИЧИНА «стол сам возвращается на 0» (найдена журналом стека):
  /usr/share/glib-2.0/schemas/00_org.gnome.shell.gschema.override включает
  для [org.gnome.mutter:GNOME] dynamic-workspaces=true, а gsettings без
  XDG_CURRENT_DESKTOP=GNOME показывал false. GNOME (_checkWorkspaces в
  windowManager.js) удалял пустой стол 0 зеркала, как только с него уходили,
  столы сдвигались, и стол Linux с виджетом становился 0. Исправлено:
  gsettings set org.gnome.mutter dynamic-workspaces false (с
  XDG_CURRENT_DESKTOP=GNOME) - вживую, без перезапуска; в restore.sh тоже.
  Проверено: 3 пальца 0->1->2->1, все 4 стола на месте, виджет на столе 1.

### 09.12.2026, вечер: клавиатура, упор на краю, лимиты Claude
* Клавиатура «тупила»: в GNOME были включены «Повторные нажатия»
  (org.gnome.desktop.a11y.keyboard bouncekeys-enable true, задержка 300 мс):
  из 10 быстрых нажатий одной клавиши доходило 1. Выключено вживую и в
  restore.sh. Линк Mac->планшет ~0.8 мс, CPU планшета в performance - не они.
* Мультимедийные клавиши и колесо громкости: macOS шлёт их системным
  событием NX_SYSDEFINED (тип 14, подтип 8), ядро их не перехватывало.
  Теперь при управлении Linux они уходят в zb-link как KEY_VOLUMEUP/DOWN,
  MUTE, PLAYPAUSE, NEXT/PREVIOUSSONG, BRIGHTNESS, KBDILLUM, EJECT (и не
  меняют громкость Mac). Сторона Linux проверена (UDP K 115 -> громкость
  GNOME +10%); с Mac синтетикой не проверить - нужен живой тест.
* Упор на границе Mac/Linux: курсор останавливается на нижнем краю Mac
  (отвязывается от мыши) и на верхнем краю Linux; переход - если давить
  0.15 с или резко протолкнуть на 120 точек; пауза > 0.3 с - заново.
  Константы EDGE_HOLD_S / EDGE_FLING_PX / EDGE_GAP_S в zb10s-core.swift.
* Лимиты Claude в виджете «нет данных»: кэш claude-usage.json пишет только
  статусная строка Claude Code, а она работает лишь в терминальном CLI; в
  приложении Claude не вызывается. Скрипт исправен (проверен на образце).
  Других источников без OAuth-токена из Keychain нет.
* Лимиты Claude через токен (владелец разрешил 09.12.2026): ядро Mac
  (класс ClaudeUsage) раз в 5 мин читает «Claude Code-credentials» через
  /usr/bin/security, делает GET api.anthropic.com/api/oauth/usage
  (anthropic-beta: oauth-2025-04-20) и пишет claude-usage.json в прежнем
  формате (+ src: oauth). Токен приложения Claude живёт отдельно, поэтому
  токен CLI в Keychain часто просрочен: ядро обновляет его через
  platform.claude.com/v1/oauth/token и пишет обратно в тот же элемент.
  ГРАБЛИ: `security -i` (stdin) обрезает длинную строку - первая запись
  потеряла хвост mcpOAuth (запись восстановлена, вход CLI цел, токены
  части MCP-серверов придётся получить заново). Теперь запись идёт через
  аргументы (-X hex), как у самого Claude Code, со сверкой после записи.
* Уборка рабочих столов (zb-ws-watch, pruneWorkspaces): столы статичные,
  поэтому лишние копились и не удалялись ни жестом, ни мышью. Теперь стол
  0 (AirPlay) и 1 (Linux) остаются всегда, пустые неактивные столы с
  индекса 2 удаляются, в конце всегда один пустой запасной (окно на нём ->
  появляется новый). Проверено: 4 -> 3 после входа; окно на столе 2 -> 4;
  закрыли и ушли -> 3. Бэкап: extension.js.bak-20261209-prune.
* Старт сразу на столе Linux: при входе планшет ~10 с стоял на пустом
  столе 0 (расширение ждало конца запуска GNOME + 1.5 с), и переход мышью
  с Mac в это время сам перекидывал на стол 1. Теперь стол 1 включается,
  как только появился, и удерживается до конца запуска (опрос 100 мс).
* Сочетания клавиш как на Mac (⌘ = Super, ⌥ = Alt; restore.sh): Ctrl+←/→
  столы, Ctrl+↑ и ⌘+пробел обзор, Ctrl+пробел раскладка, ⌘Q закрыть,
  ⌘H/⌘M свернуть, ⌘⇧3 снимок, ⌘⇧4/5 меню снимка, ⌘Tab и ⌘` штатные.
  Проверено: Ctrl+→/← через zb-link переключают столы 1->2->1.
* Камера в Cheese «как 20 к/с»: сенсор ровный (пауз >50 мс 1-3 на 150
  кадров), а после демозаики кадры шли в v4l2loopback пачками (15-19
  пауз на 150, интервалы 6/58 мс при среднем 29 к/с). Ветка loopback теперь
  appsink sync=True + задержка конвейера 90 мс (LOOP_LATENCY_MS): пауз
  >50 мс за 30 с 85 -> 32, 95-й перцентиль 58 -> 48 мс. UVC и сеть не
  тронуты (sync=False). Бэкап: /root/zbcam-stream.py.bak-20261209-sync.
* Прокрутка на Linux без LinearMouse: LinearMouse сглаживает колесо мышей
  UGREEN/BT5.3 (инерция, ускорение), ядро передавало этот хвост. Теперь ядро
  читает колесо мыши напрямую через IOHID (класс RawWheel, «Мониторинг
  ввода» у ядра уже есть): щелчок = 120 в zb-link, сглаженные события
  глушатся 2 с после щелчка; тачпад идёт как раньше. Живьём не проверено.
* YouTube: зелёные полосы и артефакты (17:35). VA-API rockchip/MPP выдавал
  «vaEndPicture failed: internal decoding error», GPU-процесс Chromium
  падал (exit 11), Panfrost - page fault / sched timeout. До 17:30 ошибок
  не было; совпало с нагрузкой (камера, снимок системы). Аппаратное
  декодирование в Chromium откатено (--disable-accelerated-video-decode),
  GPU-композитинг оставлен. Бэкап: /root/zb10s-golden/00-zb-h264.bak-20261209-vaapi.
  Полосы остались и с программным декодером: сбоил сам Mali-G52
  (panfrost page fault / JOB_BUS_FAULT / sched timeout, 26 ошибок за 2 мин;
  до 17:35 за всю загрузку - ни одной; SoC был прогрет тестами камеры до
  63 °C). Потолок GPU 700 -> 600 МГц: ошибок 0 при воспроизведении.
  Закреплено в zb-gpu-minfreq.service (gpu-freq/, max 600 + min 500).
  Аппаратное декодирование можно попробовать вернуть уже на 600 МГц.
  Штатный жест GNOME `osk` (свайп снизу = клавиатура) снимается.
  **Экранная клавиатура.** GNOME 48 показывает её только на ПОВТОРНЫЙ
  `zwp_text_input_v3.enable` (так делает GTK); Chromium шлёт enable один раз
  (проверено WAYLAND_DEBUG) - клавиатура не выходила. Расширение после тапа
  смотрит `Main.inputMethod._currentFocus`: новый фокус - открывает сразу,
  тот же - если через 0,5 с не пропал. Запасной путь - пункт «Экранная
  клавиатура» в меню раскладки на панели. v2 не проверена вживую: GNOME
  перечитывает расширение только при входе в сессию.
  Распознавание - `Clutter.Event.add_filter` (видит касания до захватов дока и
  кнопок панели, ничего не перехватывает). `GestureAction` на сцене не
  годился: свайпы с дока и с кнопки быстрых настроек он не видел.
  Жест `zb-top-shade` из zb-ws-watch расширение снимает.
  Проверено инъекцией касаний (evdev gsl3673): все 8 случаев срабатывают.
  GNOME подхватывает НОВЫЕ каталоги расширений только при входе, поэтому в
  текущей сессии жесты работают из слота `zb-ws-sm@local` (заброшенное
  отладочное расширение); на диске там заглушка, которая после следующего
  входа убирает себя из `enabled-extensions`. Оригинал - в том же бэкапе.
* **Chromium: аппаратное видео включено** (`perf/chromium/00-zb-h264` ->
  `/etc/chromium.d/`). Убраны `--disable-accelerated-video-decode` и
  `--disable-gpu-compositing` (без GPU-композитинга VA-API не включается
  вовсе, а страницы композитит CPU). 1080p H.264 с B-кадрами: CPU 45% против
  71%, потеряно 12 кадров из 1481 против 144, снимки kmsgrab чистые.
  Бэкап прежнего файла: `/root/zb10s-golden/00-zb-h264.bak-20261209`.
  Сеть не узкое место: DNS 10-40 мс, TTFB 150-250 мс.
* **Wi-Fi / AirPlay.** AirPlay объявляется только на `usb0`
  (`/etc/avahi/avahi-daemon.conf: allow-interfaces=usb0`), Mac видит ZB10S
  на en10 -> 192.168.7.2: зеркало идёт по кабелю (RTT 0,76 мс), не по Wi-Fi.
  Wi-Fi: Seekwave `skw_sdio`, 5 ГГц канал 36, 40 МГц, HE-MCS11 (287 Мбит/с),
  -31 дБм, power save off; RTT до роутера 6-11 мс со всплесками до 60-114 мс
  (SDIO-модуль + Mac тоже на Wi-Fi = два радиоперехода).
* **AirPlay по Wi-Fi** - отдельный приёмник «ZB10S WiFi»
  (`wifi-airplay/uxplay-wifi-run.sh`, кабельный на это время остановлен).
  Был 60 к/с без буфера (`-vsync no`, `waylandsink sync=false`) - каждый пик
  RTT Wi-Fi давал рывок. Теперь 30 к/с и показ по меткам времени; задержка
  чуть выше. Не проверено вживую (нужно зеркалирование с Mac по Wi-Fi).
* **USB-хаб и HDMI.** HUSB320 - CC-контроллер без PD: роль порта либо sink
  (заряжается, планшет - устройство), либо source (хост, сам даёт 5 В через
  boost RK817). Зарядка + хост одновременно требует PD (смена ролей) - это
  аппаратное ограничение. Видеовыхода через Type-C нет: у RK3562 нет
  DisplayPort/HDMI, в DRM только DSI-1, у разъёма нет alt mode.

## Mac: ОДИН компонент

`/Applications/ZB10S-Mac-Core.app` (v2, `mac-core/zb10s-core.swift`) + один
LaunchAgent `~/Library/LaunchAgents/local.zb10s.core.plist`. Сборка и выкатка:
`mac-core/build.sh` (подпись «ZB10S Local Dev» — доверие Универсального доступа
сохраняется между сборками).

* Активируется по событию SCDynamicStore (интерфейс 192.168.7.x), пробуждению
  и старту. Без планшета — таймеров нет, перехват ввода снят, CPU ≈ 0.
* Удалены: модуль звука (он каждую секунду возвращал «предпочтённый» вывод —
  это и ломало автопереключение BT-наушников), Dock-модуль, ARP/Wi-Fi-трекинг,
  порт 9779. CoreAudio ядро больше не трогает вообще.
* Меню: статус USB/AirPlay/стол/батарея, режим ввода Авто / Только Mac /
  Linux принудительно, «Перекинуть ввод ⌃⌥⇥», камера Фронт/Тыл, пункт
  «Автокадрирование лица (NPU)» (виден, когда `cs_avail=1`), журнал.
* Раз в 3 с шлёт по USB (UDP 24806, `S {json}`) метрики Mac: RAM, диски,
  сеть, вентиляторы и температуры SMC (без sudo), лимиты Claude.
* Лимиты Claude: строка состояния Claude Code
  (`~/.claude/settings.json` → `mac-core/claude-statusline.sh`) кладёт
  `rate_limits` в `~/Library/Application Support/ZB10S/claude-usage.json`.
  Токен/Keychain не используются (доступ к Keychain запрещён политикой —
  и правильно). Данные обновляются, пока работает Claude Code CLI.
* Удалено с Mac (в Корзине, `~/.Trash/zb10s-cleanup-20261209`):
  `~/.local/bin/zb10s-camera`, `ZBTriangleBridge.app`, `ZB10S Camera.app`,
  `~/Library/Deskflow`, `~/Library/Application Support/zb10s`,
  `~/Library/Application Scripts/com.zb10s.camera`, старые логи, 29 файлов /tmp/zb*.

## Треугольник управления (без Deskflow)

* Планшет: `zb-link.service` (`/usr/local/bin/zb-link.py`, root) — uinput
  «ZB10S Mac Pointer» (абсолютный 0..32767 на весь stage) + «ZB10S Mac
  Keyboard». UDP 24806, принимает ТОЛЬКО пакеты, пришедшие на usb0
  (IP_PKTINFO). Протокол: `A x y`, `B code v`, `K code v`, `W dv dh`, `R`,
  `Q`, `G 0|1` (смена стола: Ctrl+Alt+Left / Ctrl+Alt+2), `S json`.
* Расширение `zb-ws-watch@local` пишет `/run/user/1001/zb-ws-event`
  (`idx x y w h`); zb-link по inotify шлёт `WS …` на Mac (UDP 24805).
* Стол 0 = AirPlay (uxplay, второй дисплей Mac), столы 1+ = Linux.
  В режиме Linux события идут только в uinput (AirPlay-дисплей их не
  получает), курсор Mac скрыт и отвязан; при выходе — `R` (отпустить всё).
  Позиция x,y сохраняется 1:1 при переходах Linux ↔ AirPlay.

## Микрофон (UAC2) и Bluetooth

* `zb-mic.service` (`/usr/local/bin/zb-mic`, C): ждёт событие ALSA
  «Playback Rate» на карте UAC2Gadget. Пока Mac не открыл микрофон — 0 % CPU,
  кодек не трогается. Открыл — ставит усиления (Main Mic, SDIx1, MIC Boost 2,
  ADC PGA 15), RNNoise 0.2 (NEON) + мягкий шумовой затвор, `gain_db=-3`.
  Конфиг `/etc/zb10s/mic.conf`. ~4 % SoC при работе.
* WirePlumber не трогает карту UAC2 (`51-zb-uac2-disable.conf`).
* Старая цепочка (zb-mic-uac2/level/demand/guard, таймер 15 с, pw-cat) —
  `retired/mic-20261209`, `retired/mic-guard-20261209`.
* BT-наушники уходят в HFP только если macOS берёт ИХ микрофон. У Mac mini
  встроенного микрофона нет, поэтому системный вход по умолчанию — микрофон
  планшета; ядро больше ничего не переключает.

## Загрузка, Plymouth, GPU

* Plymouth анимирует до момента, когда GNOME Shell забирает экран:
  `greetd.service` (копия без After=plymouth-quit-wait) +
  `org.gnome.Shell@wayland.service.d/zb-plymouth.conf` (ExecStartPre касается
  `/run/user/1001/zb-shell-starting`) → `zb-plymouth-handoff.path/.service`
  (`plymouth quit --retain-splash`). Страховка: `plymouth-quit.service` ждёт ≤30 с.
* systemd-udev-settle убран из зависимостей (zb-hide-raw-video,
  rk-backlight-setup, rk-virtual-keyboard). DefaultTimeoutStopSec=8s (system
  и user), greetd TimeoutStopSec=8s.
* `rk-power-profile-sync.sh` — по событиям D-Bus (gdbus monitor), а не
  `powerprofilesctl` каждые 2 с.
* До/после: загрузка 38.8 → 34.6–35.6 с; Plymouth гас в 11.9 с → 13.2–14.1 с;
  Mutter берёт KMS 17.0 → 15.5–15.8 с; рабочий стол (Shell@wayland started)
  21.7 → 19.9–20.5 с; «GNOME Shell started» 34.4 → 28.4–32.3 с; выключение ≈4.6 с.
* GPU: gnome-shell — клиент panfrost (Mali-G52, Mesa 25.0.7), llvmpipe нет.
  `GSK_RENDERER=ngl` (старый `gl` в GTK 4.18 удалён; `vulkan` падает в
  lavapipe — 9.5 с запуска Настроек). Кеш шейдеров Mesa по умолчанию
  постоянный (`~/.cache/mesa_shader_cache_db`), лимит 512M.
* VPU: VA-API rockchip (H.264/HEVC/VP8/VP9), mppvideodec/mppjpegdec/
  mpph264enc/mppjpegenc; uxplay декодирует через mppvideodec.
* «Настройки» (gnome-control-center): ≈3.6 с, упирается в CPU (3.3 с CPU),
  рендерер на это не влияет; localsearch/tracker уже замаскированы.

## Виджет (WS2)

`/usr/local/bin/zb-widget.py` (GTK3), автозапуск `~/.config/autostart/zb-widget.desktop`.
Расширение кладёт его на стол 1 в правый верхний угол; ▾ — свернуть,
● — поверх окон. Mac (из `/run/zb10s/mac-stats.json`), Claude Pro, планшет.
≈0.3 % одного ядра, 52 МБ.

## NPU: автокадрирование (Center Stage)

* Драйвер rknpu 0.9.8 (DRM card2/renderD130), рантайм librknnrt 2.5.0
  (официальный, `npu/fetch-rknn.sh`). yolov5s-640 RK3562: 46–55 мс.
* Готовых .rknn лиц для RK3562 Rockchip не публикует, конвертация требует
  rknn-toolkit2 (Python ≤3.12) — поэтому кадрирование по людям (голова = верх рамки).
* `libzbnpu.so` (`npu/zbnpu.c`) + класс CenterStage в `zbcam-stream.py`:
  детекция ~6.6 Гц, окно rkcif 1280×960 двигается по кадру сенсора
  1600×1200 через dynamic crop (S_CROP во время потока; left кратен 16,
  top кратен 8). На CPU ни масштаба, ни копий. UVC 27–29 к/с (без CS — 29).
* Управление: `curl 192.168.7.2:8556/cs/on|off|toggle`, статус
  `uvc=front cs=off cs_avail=1`; пункт в меню ядра. По умолчанию выкл.

## Безопасность

ADB 5555 — только usb0 и lo (`zb-adb-usb-only.service`, iptables-legacy:
ядро без nf_tables). Wi-Fi ADB закрыт.

## Известное

* 1 раз за 4 загрузки GNOME Shell упал (SEGV) через ~10 с после старта и
  перезапустился; после такого GNOME ставит `disable-user-extensions=true` —
  возвращено в `false`. Повторно не воспроизвелось.
* lisgd один раз падает при старте сессии (до готовности Wayland) и
  перезапускается обёрткой — было и раньше.
* rkcif пишет строку в dmesg на каждый сдвиг окна CS (≤10/с, только при движении).

---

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
launchctl bootstrap gui/$UID_N /Users/zbuser/Library/LaunchAgents/local.zb10s.core.plist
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
`/Users/zbuser/Library/Logs/deskflow-server.log` (читается хвост 8 КБ).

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

## 09.12.2026 — камеры доведены: тыльная в UVC, переключение, 27–28 к/с везде

Подробности и все файлы лежат в каталоге `camera/` (README.md там же). Кратко:

- Обе камеры работают через сырой Bayer, без ISP. Плагин `rkbayerfix.so` в новой версии: элементы `rkbayerfix` (LUT: чёрный уровень, AWB, гамма, контраст; DPC; OpenMP), `zbbayer2yuy2` (демозаика и YUY2 за один проход) и `zbyuvrange` (limited -> full перед JPEG).
- Паттерны: GC02M1 — RGGB, OV5695 — BGGR. Тыльная больше не тёмная: AE поднимает экспозицию и усиление до нормальной яркости, примерно 110–125 из 255.
- Тыльная доступна на Mac через ту же UVC-камеру «ZB10S Camera». Переключение: `zb10s-camera front|rear|toggle` на Mac или `zbcam-uvc …` на планшете. Работает на лету, выбор сохраняется в `/var/lib/zbcam/uvc-source`.
- FPS после холодной загрузки:
  - Cheese: фронт ~28.5, тыл ~28;
  - UVC на Mac: фронт 26.9–28.4, тыл 27.6–28.5.
- Найдена ошибка драйвера OV5695: vertical_blanking не сбрасывается при смене режима. В режиме 1296x972 оставался vblank 1152, и сенсор отдавал 28.6 к/с, UVC — 23.6. Теперь демон выставляет vblank и предел экспозиции под каждый режим.
- `uvc-setup.py`: функция UVC теперь называется «ZB10S Camera»; в macOS раньше было «UVC Camera».
- `make-snapshot.sh` теперь сохраняет `/root/gst-rkbayerfix` и `rkbayerfix.so`.
- Двойной тап проверен инжекцией событий в сенсор gsl3673:
  - одиночное касание экран не будит;
  - двойной тап с паузой 0.36 с будит.
- IP планшета по Wi-Fi меняется (DHCP): сегодня были .4, .50, .134. Адрес по USB постоянный — 192.168.7.2.
