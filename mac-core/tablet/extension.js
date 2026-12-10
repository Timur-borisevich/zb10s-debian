import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import Meta from 'gi://Meta';
import Clutter from 'gi://Clutter';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {EdgeDragAction} from 'resource:///org/gnome/shell/ui/edgeDragAction.js';

// Определяет, развёрнуто ли окно AirPlay-зеркала (uxplay) на ТЕКУЩЕМ
// активном рабочем столе GNOME, и пишет 1/0 в
// /run/user/1001/zb-uxplay-visible.
//
// GNOME 48: global.get_window_actors() БОЛЬШЕ НЕ СУЩЕСТВУЕТ (метод убран
// из global в 46/47), из-за чего старая версия расширения падала в
// try/catch и писала 0 навсегда - сторож экрана видел "зеркала нет" и
// никогда не ставил KVM на паузе.  Рабочий API - global.display.get_tab_list.
//
// Второй файл - /run/user/1001/zb-active-ws - индекс активного рабочего
// стола.  Раньше по нему сторож экрана сравнивал "рабочий стол зеркала" с
// "текущим рабочим столом"; теперь источник истины - zb-uxplay-visible,
// но индекс пишем по инерции: он полезен для диагностики свайпов.
//
// Третий файл - /run/user/1001/zb-unredirect-state - чем именно и как
// отключён прямой вывод (unredirect) полноэкранного окна на экран.
const STATE_FILE = '/run/user/1001/zb-uxplay-visible';
const WS_FILE = '/run/user/1001/zb-active-ws';
// Файл-индикатор того, что окно зеркала УЖЕ выведено на 1-й рабочий стол
// и развёрнуто на весь экран (для диагностики).
const PLACED_FILE = '/run/user/1001/zb-uxplay-placed';
const UNREDIRECT_FILE = '/run/user/1001/zb-unredirect-state';
// Позиция указателя (диагностика).  Её читает zb-portal-accept: он
// убеждается, что Mutter слушает свежий uinput-указатель.
const POINTER_POS_FILE = '/run/user/1001/zb-pointer-pos';
// Диалог портала "Allow Remote Interaction" (xdg-desktop-portal-gnome):
// расширение находит его, даёт фокус и пишет геометрию, а инжектор
// zb-portal-accept.py жмёт Alt+A (_Allow).
const DIALOG_FILE = '/run/user/1001/zb-portal-dialog';
// Полный дамп окон (заголовок/класс/pid/геометрия) - для диагностики.
const WINDOWS_FILE = '/run/user/1001/zb-windows';

// ------------------------------------------------------------------
// Смена рабочего стола: индекс читаем сами каждые 200 мс
// (get_active_workspace_index), пишем его в /tmp/zb-current-ws для проверки
// живости, а при смене индекса пишем /run/user/1001/zb-ws-event - его ловит
// демон zb-link и передаёт в ZB10S-Mac-Core по USB.
// ------------------------------------------------------------------

// Подписки храним парами [объект, id]: сигналы висят на РАЗНЫХ объектах
// (workspace_manager, display, window_manager, окна), и отключать их надо
// у того же объекта, иначе обработчики утекают и после disable() расширение
// продолжает писать файлы.
let _ids = [];
let _winIds = [];
let _timerId = 0;
let _dialogTimerId = 0;
let _wsPollId = 0;
let _lastWsIdx = -1;
const WS_STATE_FILE = '/tmp/zb-current-ws';
const WS_POLL_MS = 200;
let _enabled = false;
// Трансляция AirPlay (09.12.2026, вечер): окно uxplay живёт ровно пока идёт
// трансляция (-nofreeze закрывает его в конце).  При появлении окна
// переключаемся на стол 0 (зеркало), при исчезновении - со стола 0 на стол 1
// (Linux).  null - ещё не знаем (старт сессии).
let _mirrorPrev = null;
let _mirrorSwitchId = 0;
const LINUX_WS = 1;

// true - на месте или переключили; false - стола ещё нет (старт сессии:
// статичные столы GNOME создаёт позже, чем включаются расширения).
function activateWs(idx, why) {
    try {
        const wm = global.workspace_manager;
        if (idx >= wm.get_n_workspaces())
            return false;
        if (wm.get_active_workspace_index() === idx)
            return true;
        console.log(`[zb-ws-watch] ${why} -> стол ${idx}`);
        wm.get_workspace_by_index(idx).activate(global.get_current_time());
    } catch (e) {
        console.error(`[zb-ws-watch] переход на стол ${idx}: ${e}`);
    }
    return true;
}

function followMirror() {
    let exists = false;
    try {
        exists = allUxplayWindows().length > 0;
    } catch (e) {
        return;
    }
    if (exists === _mirrorPrev)
        return;
    const prev = _mirrorPrev;
    _mirrorPrev = exists;
    if (_mirrorSwitchId)
        GLib.source_remove(_mirrorSwitchId);
    // небольшая пауза: окно успевает переехать на стол 0 и развернуться
    let tries = 0, settled = 0, waited = 0;
    _mirrorSwitchId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, prev === null ? 100 : 300, () => {
        if (!_enabled) {
            _mirrorSwitchId = 0;
            return GLib.SOURCE_REMOVE;
        }
        // Старт сессии: переходим после конца запуска GNOME + 1.5 с.
        // Столы должны быть СТАТИЧНЫМИ (org.gnome.mutter dynamic-workspaces
        // false, ставит restore.sh): при динамических GNOME удаляет пустой
        // стол 0 зеркала, как только с него уходят, и столы сдвигаются.
        // 09.12.2026: раньше ждали конца запуска + 1.5 с, и планшет ~10 с
        // стоял на пустом столе зеркала.  Теперь стол Linux включаем сразу,
        // как только он появился, и держим его до конца запуска (запуск
        // GNOME может вернуть стол 0).
        if (prev === null && ++waited < 400) {
            let starting = false;
            try {
                starting = !!Main.layoutManager._startingUp;
            } catch (e) { /* ignore */ }
            if (!exists && global.workspace_manager.get_active_workspace_index() === 0)
                activateWs(LINUX_WS, 'старт без трансляции');
            if (starting) {
                settled = 0;
                return GLib.SOURCE_CONTINUE;
            }
            if (++settled < 10)
                return GLib.SOURCE_CONTINUE;
        }
        const active = global.workspace_manager.get_active_workspace_index();
        let done = true;
        if (exists)
            done = activateWs(0, prev === null ? 'зеркало уже идёт' : 'началась трансляция');
        else if (active === 0)
            done = activateWs(LINUX_WS, prev === null ? 'старт без трансляции' : 'трансляция закончилась');
        // стола ещё нет - пробуем снова, до 30 раз (9 с)
        if (!done && ++tries < 30)
            return GLib.SOURCE_CONTINUE;
        // старт сессии: GNOME открывает обзор, на iPad после входа - «Домой»
        if (prev === null) {
            try {
                if (Main.overview.visible)
                    Main.overview.hide();
            } catch (e) { /* ignore */ }
        }
        if (!done)
            console.error('[zb-ws-watch] нужного стола так и не появилось');
        _mirrorSwitchId = 0;
        return GLib.SOURCE_REMOVE;
    });
}

// Виджет всегда на столе Linux.  Окно при создании GNOME ставит на активный
// стол уже ПОСЛЕ window-created, поэтому проверяем и при каждом обновлении.
// Уборка рабочих столов (09.12.2026, ночь).  Столы статичные (иначе GNOME
// удаляет пустой стол 0 трансляции), поэтому лишние копились, а убрать их
// жестом или мышью нельзя.  Правило как у динамических столов GNOME, но
// стол 0 (AirPlay) и стол 1 (Linux) не трогаем никогда: пустые
// неактивные столы с индекса 2 удаляются, в конце всегда остаётся ровно
// один пустой запасной (на него можно перетащить окно - появится новый).
const KEEP_WS = 2;
function wsBusy(ws) {
    return ws.list_windows().some(w => !w.is_on_all_workspaces() &&
        !w.skip_taskbar && w.get_window_type() !== Meta.WindowType.DESKTOP);
}
function pruneWorkspaces() {
    try {
        if (Main.layoutManager._startingUp)
            return;
        const wm = global.workspace_manager;
        const active = wm.get_active_workspace_index();
        const now = global.get_current_time();
        for (let i = wm.get_n_workspaces() - 2; i >= KEEP_WS; i--) {
            const ws = wm.get_workspace_by_index(i);
            if (i !== active && !wsBusy(ws)) {
                console.log(`[zb-ws-watch] пустой стол ${i} удалён`);
                wm.remove_workspace(ws, now);
            }
        }
        const n = wm.get_n_workspaces();
        if (n < KEEP_WS + 1 || wsBusy(wm.get_workspace_by_index(n - 1)))
            wm.append_new_workspace(false, now);
    } catch (e) {
        console.error(`[zb-ws-watch] уборка столов: ${e}`);
    }
}

function keepWidgetOnLinux() {
    try {
        const wm = global.workspace_manager;
        if (wm.get_n_workspaces() <= LINUX_WS)
            return;
        for (const w of global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)) {
            if (!isZbWidget(w) || w.is_on_all_workspaces())
                continue;
            const ws = w.get_workspace();
            if (ws && ws.index() !== LINUX_WS) {
                w.change_workspace_by_index(LINUX_WS, false);
                console.log(`[zb-ws-watch] виджет: стол ${ws.index()} -> ${LINUX_WS}`);
            }
        }
    } catch (e) {
        console.error(`[zb-ws-watch] виджет на стол Linux: ${e}`);
    }
}

function connectSafe(obj, signal, cb) {
    if (!obj) {
        console.error(`[zb-ws-watch] объект для сигнала ${signal} отсутствует`);
        return 0;
    }
    try {
        const id = obj.connect(signal, cb);
        _ids.push([obj, id]);
        return id;
    } catch (e) {
        // Сигнала может не быть в этой версии Mutter - расширение обязано
        // продолжать работать, просто без этого события.
        console.error(`[zb-ws-watch] сигнал ${signal} недоступен: ${e}`);
        return 0;
    }
}

// Кэш последних записанных значений: файлы пишем ТОЛЬКО при изменении,
// чтобы не дёргать файловую систему и Mutter каждую секунду.
let _lastState = -1;
let _lastWs = -1;
let _lastPlaced = '';
let _lastPanelState = '';

function procIsUxplay(pid) {
    try {
        const [ok, bytes] = GLib.file_get_contents(`/proc/${pid}/cmdline`);
        if (!ok)
            return false;
        const s = new TextDecoder('utf-8').decode(bytes).toLowerCase();
        // 10.12.2026: окно видео AirShow (Miracast с Android, Google Cast,
        // DLNA) - такое же зеркало, как uxplay: waylandsink-поверхность
        // процесса airshow (окно Qt у него скрыто, --hidden).
        return s.includes('uxplay') || s.includes('/airshow');
    } catch (e) {
        return false;
    }
}

function windowIsUxplay(w) {
    try {
        const title = (w.get_title() || '').toLowerCase();
        const cls = (w.get_wm_class() || '').toLowerCase();
        if (title.includes('uxplay') || cls.includes('uxplay') || cls === 'airshow')
            return true;
    } catch (e) {
        /* ignore */
    }
    try {
        const pid = w.get_pid();
        if (pid && procIsUxplay(pid))
            return true;
    } catch (e) {
        /* ignore */
    }
    return false;
}

function allUxplayWindows() {
    const out = [];
    // Окно uxplay - это waylandsink-поверхность, и в GNOME 48 оно может
    // числиться НЕ в Meta.TabList.NORMAL (обычные окна), а в другом
    // списке (utility/dock).  Поэтому обходим ВСЕ списки.
    const lists = [];
    try {
        for (const name of Object.keys(Meta.TabList))
            lists.push(Meta.TabList[name]);
    } catch (e) {
        /* ignore */
    }
    if (lists.length === 0)
        lists.push(Meta.TabList.NORMAL);
    const seen = new Set();
    for (const tl of lists) {
        let windows = [];
        try {
            windows = global.display.get_tab_list(tl, null);
        } catch (e) {
            continue;
        }
        for (const w of windows) {
            try {
                if (seen.has(w))
                    continue;
                seen.add(w);
                if (windowIsUxplay(w))
                    out.push(w);
            } catch (e) {
                /* ignore */
            }
        }
    }
    return out;
}

function uxplayOnActiveWorkspace() {
    const activeWs = global.workspace_manager.get_active_workspace();
    // Обходим ВСЕ списки окон, а не только NORMAL: окно зеркала uxplay - это
    // waylandsink-поверхность, и в GNOME 48 она может числиться не в
    // NORMAL (allUxplayWindows() это уже учитывает, а здесь - нет).
    // Из-за этого флаг zb-uxplay-visible мог остаться 0, хотя зеркало
    // на экране было: курсор Linux не прятался, роутер не переключал линк.
    const lists = [];
    try {
        for (const name of Object.keys(Meta.TabList))
            lists.push(Meta.TabList[name]);
    } catch (e) {
        /* ignore */
    }
    if (lists.length === 0)
        lists.push(Meta.TabList.NORMAL);
    const seen = new Set();
    // Активный рабочий стол: сравниваем ИНДЕКСЫ, а не located_on_workspace().
    // Для окна waylandsink (поверхность uxplay) located_on_workspace() в
    // GNOME 48 может возвращать true для ЛЮБОГО стола - из-за этого флаг
    // zb-uxplay-visible оставался 1, хотя окно зеркала лежало на 1-м столе,
    // а пользователь работал на 2-м (нативный Linux).  Расширение тогда
    // прятало системный курсор Linux и уводило его в угол - на 2-м столе
    // (Linux) мышь пропадала.
    let activeIdx = -1;
    try {
        activeIdx = global.workspace_manager.get_active_workspace_index();
    } catch (e) {
        activeIdx = -1;
    }
    for (const tl of lists) {
        let windows = [];
        try {
            windows = global.display.get_tab_list(tl, null);
        } catch (e) {
            continue;
        }
        for (const w of windows) {
            try {
                if (seen.has(w))
                    continue;
                seen.add(w);
                if (activeIdx >= 0) {
                    let wIdx = -1;
                    try {
                        wIdx = w.get_workspace() ? w.get_workspace().index() : -1;
                    } catch (e) {
                        wIdx = -1;
                    }
                    if (wIdx >= 0) {
                        if (wIdx !== activeIdx)
                            continue;
                    } else if (!w.located_on_workspace(activeWs)) {
                        continue;
                    }
                } else if (!w.located_on_workspace(activeWs)) {
                    continue;
                }
                if (windowIsUxplay(w))
                    return true;
            } catch (e) {
                /* ignore */
            }
        }
    }
    return false;
}

// Прямой вывод (unredirect / direct scanout) полноэкранного окна uxplay
// обходит композитор: из-за этого анимации свайпов между рабочими столами
// режутся, пока на 1-м столе идёт трансляция.  Пока зеркало на активном
// столе - unredirect выключаем, иначе возвращаем.
//
// В GNOME 48 (Mutter 16) API Meta.disable_unredirect_for_display(display)
// БОЛЬШЕ НЕТ: он переехал на Meta.Compositor
// (disable_unredirect()/enable_unredirect()), а сам композитор берётся
// через global.display.get_compositor().  Сначала пробуем старый вариант
// (вдруг расширение запустят на более старой оболочке), потом новый.
let _unredirectDisabled = null;

function setUnredirectDisabled(disabled) {
    if (disabled === _unredirectDisabled)
        return;
    let how = 'unavailable';
    try {
        if (typeof Meta.disable_unredirect_for_display === 'function' &&
            typeof Meta.enable_unredirect_for_display === 'function') {
            if (disabled)
                Meta.disable_unredirect_for_display(global.display);
            else
                Meta.enable_unredirect_for_display(global.display);
            how = 'Meta.display';
        } else {
            const comp = global.display.get_compositor();
            if (disabled)
                comp.disable_unredirect();
            else
                comp.enable_unredirect();
            how = 'Meta.Compositor';
        }
        _unredirectDisabled = disabled;
    } catch (e) {
        how = `err:${e}`;
        console.error(`[zb-ws-watch] unredirect: ${e}`);
    }
    try {
        GLib.file_set_contents(UNREDIRECT_FILE,
            `disabled=${disabled} via=${how}\n`);
    } catch (e) {
        /* ignore */
    }
}

// Позиция указателя (диагностика: куда именно попал курсор в Linux после
// перехода с Mac).  Пишем только при изменении, чтобы не дёргать tmpfs.
let _lastPointer = '';

function writePointerPos() {
    try {
        const p = global.get_pointer();
        const line = `${Math.round(p[0])},${Math.round(p[1])}\n`;
        if (line === _lastPointer)
            return;
        _lastPointer = line;
        GLib.file_set_contents(POINTER_POS_FILE, line);
    } catch (e) {
        /* ignore */
    }
}

// Полный дамп окон: заголовок, класс, pid, геометрия, рабочий стол.
// Нужен, чтобы видеть окна, которых нет в NORMAL-списке (диалоги портала).
let _lastWindows = '';

function writeWindowsDump() {
    try {
        const out = [];
        const seen = new Set();
        const lists = [];
        try {
            for (const name of Object.keys(Meta.TabList))
                lists.push([name, Meta.TabList[name]]);
        } catch (e) {
            lists.push(['NORMAL', Meta.TabList.NORMAL]);
        }
        for (const [name, tl] of lists) {
            let windows = [];
            try {
                windows = global.display.get_tab_list(tl, null);
            } catch (e) {
                continue;
            }
            for (const w of windows) {
                try {
                    if (seen.has(w))
                        continue;
                    seen.add(w);
                    let t = '', c = '', pid = 0, r = null, ws = -1;
                    try { t = w.get_title() || ''; } catch (e) {}
                    try { c = w.get_wm_class() || ''; } catch (e) {}
                    try { pid = w.get_pid(); } catch (e) {}
                    try { r = w.get_frame_rect(); } catch (e) {}
                    try { ws = w.get_workspace() ? w.get_workspace().index() : -1; } catch (e) {}
                    const geo = r ? `${r.x},${r.y},${r.width},${r.height}` : 'n/a';
                    out.push(`${name}|${t}|${c}|${pid}|${geo}|ws=${ws}`);
                } catch (e) {
                    /* ignore */
                }
            }
        }
        const text = out.join('\n') + '\n';
        if (text === _lastWindows)
            return;
        _lastWindows = text;
        GLib.file_set_contents(WINDOWS_FILE, text);
    } catch (e) {
        /* ignore */
    }
}

// Диалог портала RemoteDesktop: "Allow Remote Interaction".
// Бэкенд xdg-desktop-portal-gnome 48 НЕ хранит разрешение в PermissionStore
// (вызовов Lookup/SetPermission нет вообще), поэтому диалог появляется при
// каждом новом сеансе портала.  Чтобы он не висел, расширение находит окно,
// активирует его (фокус для клавиатуры) и пишет геометрию в
// /run/user/1001/zb-portal-dialog; инжектор zb-portal-accept.py жмёт Alt+A.
let _dialogHandled = null;
// Диалог портала RemoteDesktop сейчас открыт.  Флаг нужен для
// диагностики: пока диалог не подтверждён, у клиента нет EI-устройств и
// мышь в Linux не работает (zb-portal-accept жмёт кнопку через uinput).
let _portalDialogOpen = false;
let _dialogWindow = null;

function handlePortalDialog() {
    let found = null;
    try {
        const lists = [];
        try {
            for (const name of Object.keys(Meta.TabList))
                lists.push(Meta.TabList[name]);
        } catch (e) {
            lists.push(Meta.TabList.NORMAL);
        }
        const seen = new Set();
        for (const tl of lists) {
            let windows = [];
            try {
                windows = global.display.get_tab_list(tl, null);
            } catch (e) {
                continue;
            }
            for (const w of windows) {
                if (seen.has(w))
                    continue;
                seen.add(w);
                let t = '', c = '';
                try { t = (w.get_title() || '').toLowerCase(); } catch (e) {}
                try { c = (w.get_wm_class() || '').toLowerCase(); } catch (e) {}
                const isDialog =
                    c.includes('portal') ||
                    t.startsWith('allow') ||
                    t.includes('remote interaction') ||
                    t.includes('remote input');
                if (isDialog && !windowIsUxplay(w)) {
                    found = w;
                    break;
                }
            }
            if (found)
                break;
        }
    } catch (e) {
        /* ignore */
    }

    if (!found) {
        _portalDialogOpen = false;
        if (_dialogHandled !== null) {
            _dialogHandled = null;
            _dialogWindow = null;
            try {
                GLib.file_set_contents(DIALOG_FILE, 'none\n');
            } catch (e) { /* ignore */ }
        }
        return;
    }

    let key = '';
    let geo = 'n/a';
    let title = '', cls = '';
    try {
        title = found.get_title() || '';
        cls = found.get_wm_class() || '';
        const r = found.get_frame_rect();
        geo = `${r.x},${r.y},${r.width},${r.height}`;
        key = `${title}|${cls}|${geo}`;
    } catch (e) {
        key = `err:${e}`;
    }

    _portalDialogOpen = true;

    if (key === _dialogHandled)
        return;
    _dialogHandled = key;

    // Активируем окно ОДИН раз на каждое новое окно диалога.  Раньше ключ
    // включал геометрию, и при анимации окна activate() вызывался на каждом
    // проходе (10 раз в секунду) - оболочка постоянно перехватывала фокус.
    let activated = 'no';
    if (found !== _dialogWindow) {
        try {
            found.activate(global.get_current_time());
            activated = 'yes';
        } catch (e) {
            activated = `err:${e}`;
        }
        _dialogWindow = found;
    } else {
        activated = 'already';
    }
    try {
        GLib.file_set_contents(DIALOG_FILE,
            `found title=${title} cls=${cls} geo=${geo} activated=${activated}\n`);
    } catch (e) { /* ignore */ }
    console.log(`[zb-ws-watch] диалог портала: ${key} activated=${activated}`);
}

// Окно зеркала всегда должно быть на ПЕРВОМ рабочем столе и занимать
// весь экран: окно uxplay - это waylandsink-поверхность, сама она
// появляется на текущем столе и в окне размером с рабочую область.
// Поэтому мы принудительно переносим её на рабочий стол 0 и растягиваем
// по геометрии экрана через move_resize_frame.
//
// ВАЖНО: Meta.Window.make_fullscreen() на этом окне роняет Mutter
// (GNOME 48) - экран чернеет, gnome-shell падает/рестартует.  Fullscreen
// не используем НИКОГДА.
//
// API Meta.Window в GNOME 48 менялся: change_workspace_by_index имеет
// разные сигнатуры, а часть методов могла отсутствовать. Поэтому всё
// делаем через try/catch и пишем причину в /run/user/1001/zb-uxplay-placed.
function extOpts() {
    // Файл переключателей операций (см. placeUxplayWindow).
    // ВАЖНО: /run/user/1001 - tmpfs, файл пропадает при каждой загрузке,
    // поэтому при ОТСУТСТВИИ файла берём рабочую комбинацию "ws panel"
    // (проверено 06.12.2026).  Пустой файл = все операции выключены
    // (аварийный режим: расширение только пишет диагностику).
    const def = {ws: true, move: false, panel: true};
    try {
        const [ok, bytes] = GLib.file_get_contents('/run/user/1001/zb-ext-opts');
        if (!ok)
            return def;
        const s = new TextDecoder('utf-8').decode(bytes).trim();
        if (s === '')
            return {ws: false, move: false, panel: false};
        return {
            ws: s.includes('ws'),
            move: s.includes('move'),
            panel: s.includes('panel'),
        };
    } catch (e) {
        return def;
    }
}

function primaryGeometry() {
    try {
        const mon = global.display.get_primary_monitor();
        const g = global.display.get_monitor_geometry(mon);
        return {x: g.x, y: g.y, w: g.width, h: g.height};
    } catch (e) {
        return {x: 0, y: 0, w: 0, h: 0};
    }
}

function placeUxplayWindow(errors) {
    const wins = allUxplayWindows();
    if (wins.length === 0)
        return false;

    // Переключатели операций: файл /run/user/1001/zb-ext-opts, одна
    // буква на операцию в строке:
    //   ws    - переносить окно на 1-й рабочий стол
    //   move  - растягивать окно по геометрии экрана
    //   panel - прятать/показывать верхнюю панель GNOME
    // Нужны, потому что ОПЕРАЦИИ НАД ОКНОМ waylandsink в GNOME 48 могут
    // ронять Mutter (чёрный экран, рестарт gnome-shell).  Пустой файл =
    // все операции выключены (расширение только пишет диагностику).
    const o = extOpts();

    let placed = false;
    for (const w of wins) {
        try {
            // 1) перенос на 1-й рабочий стол (индекс 0)
            if (o.ws) {
                let onFirst = false;
                try {
                    const first = global.workspace_manager.get_workspace_by_index(0);
                    onFirst = !!first && w.located_on_workspace(first);
                } catch (e) {
                    errors.push(`ws-check: ${e}`);
                }
                if (!onFirst) {
                    try {
                        w.change_workspace_by_index(0, false);
                    } catch (e) {
                        errors.push(`change_workspace_by_index: ${e}`);
                        try {
                            const first = global.workspace_manager.get_workspace_by_index(0);
                            if (first)
                                w.change_workspace(first);
                        } catch (e2) {
                            errors.push(`change_workspace: ${e2}`);
                        }
                    }
                }
            }
            // 2) растянуть окно на весь экран.
            //    ВАЖНО: Meta.Window.make_fullscreen() на окне waylandsink
            //    роняет Mutter в GNOME 48 (экран чернеет, gnome-shell
            //    падает/рестартует).  Поэтому fullscreen НЕ используем -
            //    вместо него двигаем и растягиваем окно по геометрии экрана
            //    (move_resize_frame).  Размер потока uxplay (1280x800)
            //    совпадает с размером экрана, так что окно и так в экран.
            if (o.move) {
                try {
                    const g = primaryGeometry();
                    if (g.w > 0 && g.h > 0) {
                        const frame = w.get_frame_rect();
                        if (frame.x !== g.x || frame.y !== g.y ||
                            frame.width !== g.w || frame.height !== g.h)
                            w.move_resize_frame(true, g.x, g.y, g.w, g.h);
                    }
                } catch (e) {
                    errors.push(`move_resize_frame: ${e}`);
                }
            }
            placed = true;
        } catch (e) {
            errors.push(`window: ${e}`);
        }
    }
    // Панель GNOME прячем только когда окно зеркала открыто И активен
    // 1-й рабочий стол.  На 2-м столе (свайп) панель возвращается.
    try {
        const onFirst = global.workspace_manager.get_active_workspace_index() === 0;
        // У окна waylandsink свойства visible нет (всегда undefined), поэтому
        // "зеркало открыто" определяем по рабочему столу, а не по visible.
        let mirrorOpen = uxplayOnActiveWorkspace();
        // Панель прячем только пока НЕ открыто меню (шторка) и нет
        // модального окна: иначе панель пряталась под открытым меню,
        // картинка замирала, а шторку нельзя было закрыть (07.12.2026).
        // Диагностика панели: что решаем и что реально видно в оболочке.
        // Пишем только при изменении строки.
        let pv = 'n/a', po = 'n/a';
        try {
            if (Main.panel) {
                pv = String(Main.panel.visible);
                po = String(Main.panel.opacity);
            }
        } catch (e) { /* ignore */ }
        const stateLine =
            `opts=[${o.ws ? 'ws' : ''}${o.move ? ' move' : ''}${o.panel ? ' panel' : ''}] ` +
            `onFirst=${onFirst} mirrorOpen=${mirrorOpen} ` +
            `panel.visible=${pv} panel.opacity=${po}\n`;
        if (stateLine !== _lastPanelState) {
            _lastPanelState = stateLine;
            try {
                GLib.file_set_contents('/run/user/1001/zb-panel-state', stateLine);
            } catch (e) { /* ignore */ }
        }
    } catch (e) { /* ignore */ }
    return placed;
}

// --- Панель и шторка ПОВЕРХ полноэкранного окна uxplay (07.12.2026) ---
//
// В GNOME 48 свайп от верхнего края экрана - штатный жест "unfullscreen"
// (js/ui/windowManager.js: EdgeDragAction St.Side.TOP).  Он снимал фуллскрин
// с окна uxplay, окно менялось, waylandsink писал
// "GStreamer error: waylandsink_h264 Output window was closed", конвейер
// рвался, картинка замирала, а обратно фуллскрин не ставился
// (gst_wl_window_ensure_fullscreen: assertion 'self' failed) - поэтому
// шторку и верхний бар больше нельзя было убрать.
//
// Решение: штатный жест убираем, ставим свой - он окно НЕ трогает, а
// показывает панель поверх полноэкранного окна и открывает шторку.  Пока
// меню открыто, панель держим видимой; после закрытия меню прячем обратно.
let _panelForced = null;
let _menuBusyAt = 0;
let _topAction = null;
let _removedUnfullscreen = null;

// Открыто ли меню верхней панели (шторка, календарь, быстрые настройки)
// или модальное окно.
function menuOrModalOpen() {
    try {
        const sa = Main.panel && Main.panel.statusArea;
        if (sa) {
            for (const k of Object.keys(sa)) {
                const ind = sa[k];
                try {
                    if (ind && ind.menu && ind.menu.isOpen)
                        return true;
                } catch (e) { /* ignore */ }
            }
        }
    } catch (e) { /* ignore */ }
    try {
        if ((Main.modalCount || 0) > 0)
            return true;
    } catch (e) { /* ignore */ }
    return false;
}

// Зеркало uxplay сейчас полноэкранное на активном рабочем столе.
function mirrorFullscreenOnActive() {
    try {
        if (!uxplayOnActiveWorkspace())
            return false;
        for (const w of allUxplayWindows()) {
            try {
                if (w.is_fullscreen())
                    return true;
            } catch (e) { /* ignore */ }
        }
    } catch (e) { /* ignore */ }
    return false;
}

// Принудительно показываем/прячем панель ПОВЕРХ окна uxplay.  Окно при этом
// остаётся полноэкранным - Mutter не переконфигурирует его, поэтому
// waylandsink не рвёт конвейер.
function setPanelForced(visible) {
    if (visible === _panelForced)
        return;
    const info = [];
    try {
        const box = Main.layoutManager.panelBox;
        const p = Main.panel;
        if (visible) {
            box.show();
            p.show();
            p.opacity = 255;
        } else {
            box.hide();
        }
        info.push(`box=${box.visible} panel=${p.visible} opacity=${p.opacity}`);
        _panelForced = visible;
    } catch (e) {
        info.push('err=' + e);
        console.error(`[zb-ws-watch] панель поверх зеркала: ${e}`);
    }
    try {
        GLib.file_set_contents('/run/user/1001/zb-panel-op',
            `forced=${visible} ${info.join(' ')}\n`);
    } catch (e) { /* ignore */ }
}

// Быстрая реакция (таймер 100 мс): меню открыто - панель держим видимой;
// меню закрылось - через секунду прячем обратно.
function tickPanel() {
    try {
        const o = extOpts();
        if (!o.panel) {
            _panelForced = null;
            return;
        }
        const now = GLib.get_monotonic_time();
        if (menuOrModalOpen()) {
            _menuBusyAt = now;
            setPanelForced(true);
            return;
        }
        const since = _menuBusyAt ? (now - _menuBusyAt) / 1000000 : 999;
        const hide = since >= 1.0 && mirrorFullscreenOnActive();
        setPanelForced(!hide);
    } catch (e) { /* ignore */ }
}

// Свой жест от верхнего края: открыть шторку, НЕ снимая фуллскрин.
// Какие методы действий есть у global.stage (для диагностики).
function _stageActionApi() {
    const out = [];
    try {
        const proto = Object.getPrototypeOf(global.stage);
        for (const n of Object.getOwnPropertyNames(proto)) {
            if (n.toLowerCase().includes('action'))
                out.push(n);
        }
    } catch (e) {
        out.push('err=' + e);
    }
    try {
        GLib.file_set_contents('/run/user/1001/zb-stage-api.txt',
            out.join(' ') + '\n');
    } catch (e) { /* ignore */ }
    return out;
}

// Снимаем штатный жест "unfullscreen" (свайп от верхнего края), который
// снимал фуллскрин с окна uxplay и рвал поток waylandsink.
function removeUnfullscreenGesture() {
    const info = _stageActionApi();
    let done = false;

    // 1) удаление по имени
    try {
        if (typeof global.stage.remove_action_by_name === 'function') {
            global.stage.remove_action_by_name('unfullscreen');
            done = true;
            info.push('remove_action_by_name=ok');
        } else {
            info.push('remove_action_by_name=нет');
        }
    } catch (e) {
        info.push('remove_action_by_name=' + e);
    }

    // 2) перебор списка действий
    if (!done) {
        try {
            if (typeof global.stage.get_actions === 'function') {
                const acts = global.stage.get_actions();
                info.push(`get_actions=${acts ? acts.length : 'null'}`);
                for (const a of (acts || [])) {
                    let n = '';
                    try { n = a.name || ''; } catch (e) { /* ignore */ }
                    if (!n) {
                        try { n = a.get_name(); } catch (e) { /* ignore */ }
                    }
                    if (n === 'unfullscreen') {
                        try {
                            global.stage.remove_action(a);
                            info.push('remove_action=ok');
                            _removedUnfullscreen = a;
                        } catch (e) {
                            info.push('remove_action=' + e);
                            try {
                                a.enabled = false;
                                info.push('enabled=false');
                            } catch (e2) {
                                info.push('enabled=' + e2);
                            }
                        }
                        done = true;
                    }
                }
            } else {
                info.push('get_actions=нет');
            }
        } catch (e) {
            info.push('get_actions=' + e);
        }
    }

    try {
        GLib.file_set_contents('/run/user/1001/zb-gesture-removed.txt',
            `done=${done} ${info.join(' | ')}\n`);
    } catch (e) { /* ignore */ }
    console.log(`[zb-ws-watch] жест unfullscreen снят: ${done} ${info.join(' | ')}`);
    return done;
}

function installTopDrag() {
    removeUnfullscreenGesture();
    try {
        _topAction = new EdgeDragAction(St.Side.TOP, Shell.ActionMode.NORMAL);
        _topAction.connect('activated', () => {
            try {
                setPanelForced(true);
                const sa = Main.panel.statusArea;
                if (sa && sa.quickSettings && sa.quickSettings.menu)
                    sa.quickSettings.menu.open(true);
            } catch (e) {
                console.error(`[zb-ws-watch] открытие шторки: ${e}`);
            }
        });
        global.stage.add_action_full('zb-top-shade', Clutter.EventPhase.CAPTURE,
                                     _topAction);
        console.log('[zb-ws-watch] жест шторки поверх зеркала установлен');
    } catch (e) {
        console.error(`[zb-ws-watch] установка жеста шторки: ${e}`);
    }
}

function removeTopDrag() {
    try {
        if (_topAction) {
            global.stage.remove_action_by_name('zb-top-shade');
            _topAction = null;
        }
    } catch (e) { /* ignore */ }
    try {
        if (_removedUnfullscreen) {
            global.stage.add_action_full('unfullscreen', Clutter.EventPhase.CAPTURE,
                                         _removedUnfullscreen);
            _removedUnfullscreen = null;
        }
    } catch (e) { /* ignore */ }
    _panelForced = null;
}

// withDump = true пишет полный дамп окон (/run/user/1001/zb-uxplay-windows).
// Дамп тяжёлый, поэтому по таймеру он не пишется - только по событиям
// появления окна.
function writeState(withDump = false) {
    let v = 0;
    try {
        v = uxplayOnActiveWorkspace() ? 1 : 0;
    } catch (e) {
        v = 0;
        console.error(`[zb-ws-watch] ошибка определения окна uxplay: ${e}`);
    }
    // Прямой вывод полноэкранного окна на экран выключаем, пока на
    // активном столе идёт трансляция - иначе режутся анимации свайпов.
    setUnredirectDisabled(v === 1);
    // Указатель Linux не трогаем: ни парковки, ни скрытия.  Управление
    // указателем перешло к клиенту Deskflow штатно, без посредников.
    writePointerPos();
    writeWindowsDump();
    handlePortalDialog();

    // Флаг пишем КАЖДЫЙ раз: файл крошечный, зато сторож Deskflow
    // (zb-deskflow-guard.sh) всегда видит актуальное значение, даже если
    // файл кто-то исправил вручную.
    _lastState = v;
    try {
        GLib.file_set_contents(STATE_FILE, `${v}\n`);
    } catch (e) {
        console.error(`[zb-ws-watch] ошибка записи ${STATE_FILE}: ${e}`);
    }
    // Индекс активного рабочего стола (для диагностики свайпов).
    try {
        const idx = global.workspace_manager.get_active_workspace_index();
        if (idx !== _lastWs) {
            _lastWs = idx;
            GLib.file_set_contents(WS_FILE, `${idx}\n`);
        }
    } catch (e) {
        console.error(`[zb-ws-watch] ошибка записи ${WS_FILE}: ${e}`);
    }
    // Диагностика: список всех окон (заголовок / класс / pid) - помогает
    // понять, почему окно uxplay не находится.
    if (withDump) {
        try {
            const all = [];
            all.push(`TabList=${typeof Meta.TabList}`);
            if (Meta.TabList)
                all.push(`keys=${Object.keys(Meta.TabList).join('/')}`);
            for (const name of (Meta.TabList ? Object.keys(Meta.TabList) : [])) {
                try {
                    all.push(`${name}=${global.display.get_tab_list(Meta.TabList[name], null).length}`);
                } catch (e) {
                    all.push(`${name}=ERR`);
                }
            }
            const dbg0 = all.join(' ');
            const dbg = global.display.get_tab_list(Meta.TabList.NORMAL, null).map(w => {
                let t = '', c = '', pid = 0;
                try { t = w.get_title() || ''; } catch (e) {}
                try { c = w.get_wm_class() || ''; } catch (e) {}
                try { pid = w.get_pid(); } catch (e) {}
                return `${t}|${c}|${pid}`;
            });
            GLib.file_set_contents('/run/user/1001/zb-uxplay-windows', dbg0 + '\n' + dbg.join('\n') + '\n');
        } catch (e) {
            try {
                GLib.file_set_contents('/run/user/1001/zb-uxplay-windows', `ERR ${e}\n`);
            } catch (e2) { /* ignore */ }
        }
    }
    // Выведено ли окно зеркала на 1-й стол + fullscreen.
    try {
        const errors = [];
        const placed = placeUxplayWindow(errors) ? 1 : 0;
        const placedLine = `${placed} ${errors.join(' | ')}\n`;
        if (placedLine !== _lastPlaced) {
            _lastPlaced = placedLine;
            GLib.file_set_contents(PLACED_FILE, placedLine);
        }
        if (errors.length)
            console.error(`[zb-ws-watch] размещение окна: ${errors.join(' | ')}`);
    } catch (e) {
        console.error(`[zb-ws-watch] ошибка размещения окна uxplay: ${e}`);
    }
    keepWidgetOnLinux();
    followMirror();
    pruneWorkspaces();
}

// Мгновенная реакция на события: изменения раскладываются в idle-задачу
// (задержка 0 мс - один проход на кадр), поэтому флаг zb-uxplay-visible
// пишется в тот же момент, когда свайп сменил рабочий стол.
let _updateIdleId = 0;
let _pendingDump = false;

function scheduleUpdate(withDump = false) {
    if (!_enabled)
        return;
    _pendingDump = _pendingDump || withDump;
    if (_updateIdleId)
        return;
    _updateIdleId = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
        _updateIdleId = 0;
        const dump = _pendingDump;
        _pendingDump = false;
        try {
            writeState(dump);
        } catch (e) {
            console.error(`[zb-ws-watch] scheduleUpdate: ${e}`);
        }
        return GLib.SOURCE_REMOVE;
    });
}

// Следим за окнами: заголовок окна зеркала меняется, окно может переехать
// на другой рабочий стол или стать fullscreen - на это тоже нужен отклик.
function watchWindow(w) {
    if (!w)
        return;
    const signals = ['notify::title', 'notify::fullscreen', 'notify::wm-class',
                    'unmanaged'];
    for (const sig of signals) {
        try {
            const id = w.connect(sig, () => scheduleUpdate());
            _winIds.push([w, id]);
        } catch (e) { /* ignore */ }
    }
}

// Прячем/показываем курсор Linux.  На 1-м столе идёт зеркало AirPlay, и
// курсор Linux не должен висеть поверх него.  Координаты НЕ трогаем:
// никакой парковки и никакого warp.
function setLinuxCursorVisible(visible) {
    // 07.12.2026: на GNOME Shell 48.7 вызов Meta.CursorTracker.get_for_display
    // падает с "is not a function" - курсор Linux не скрывался и не
    // показывался.  Перебираем известные варианты API и пишем в журнал, какой
    // сработал.
    const variants = [
        () => Meta.CursorTracker.get_for_display(global.display),
        () => global.get_cursor_tracker(),
        () => global.display.get_cursor_tracker(),
    ];
    for (let i = 0; i < variants.length; i++) {
        try {
            const tracker = variants[i]();
            if (tracker && typeof tracker.set_pointer_visible === 'function') {
                tracker.set_pointer_visible(visible);
                if (!setLinuxCursorVisible.logged) {
                    setLinuxCursorVisible.logged = true;
                    console.log(`[zb-ws-watch] курсор Linux: рабочий API вариант ${i}`);
                }
                return;
            }
        } catch (e) { /* пробуем следующий */ }
    }
    console.error('[zb-ws-watch] видимость курсора Linux: ни один вариант API не сработал');
}

// Применяем состояние рабочего стола (09.12.2026): видимость курсора Linux
// и событие для демона zb-link (он передаёт его в ZB10S-Mac-Core по USB).
// Стол 0 - зеркало AirPlay (второй дисплей Mac), столы 1, 2, ... - Linux.
// Файл пишется только при смене стола: zb-link ловит его через inotify,
// процесс-помощник на каждый свайп больше не запускается.
const WS_EVENT_FILE = '/run/user/1001/zb-ws-event';

function applyWorkspace(idx) {
    setLinuxCursorVisible(idx !== 0);
    try {
        const p = global.get_pointer();
        const line = `${idx} ${Math.round(p[0])} ${Math.round(p[1])} ` +
            `${Math.round(global.stage.width)} ${Math.round(global.stage.height)}\n`;
        GLib.file_set_contents(WS_EVENT_FILE, line);
    } catch (e) {
        console.error(`[zb-ws-watch] событие стола ${idx}: ${e}`);
    }
}

// State Machine: читаем индекс рабочего стола каждые 200 мс.
function pollWorkspace() {
    let idx = -1;
    try {
        idx = global.workspace_manager.get_active_workspace_index();
    } catch (e) {
        return GLib.SOURCE_CONTINUE;
    }
    if (idx < 0)
        return GLib.SOURCE_CONTINUE;

    // Живость опроса: индекс пишем в файл при каждом тике.
    try {
        GLib.file_set_contents(WS_STATE_FILE, `${idx}\n`);
    } catch (e) { /* ignore */ }

    // Пакет моста - только при смене индекса.
    if (idx === _lastWsIdx)
        return GLib.SOURCE_CONTINUE;

    const prev = _lastWsIdx;
    _lastWsIdx = idx;
    console.log(`[zb-ws-watch] поллинг: стол ${prev} -> ${idx}`);
    applyWorkspace(idx);
    return GLib.SOURCE_CONTINUE;
}

export function startWatcher() {
    if (_ids.length)
        return;
    _enabled = true;
    installTopDrag();
    try {
        writeState(true);
    } catch (e) {
        console.error(`[zb-ws-watch] стартовый writeState: ${e}`);
    }
    // Стартовая синхронизация видимости курсора (без пакета моста).
    try {
        const idx = global.workspace_manager.get_active_workspace_index();
        setLinuxCursorVisible(idx !== 0);
    } catch (e) { /* ignore */ }

    // 1) Рабочие столы: главный источник свайпа.
    const ws = global.workspace_manager;
    connectSafe(ws, 'active-workspace-changed', () => scheduleUpdate());
    // Подписка на workspace-switched удалена: состояние читает поллинг.
    connectSafe(ws, 'workspace-added', () => scheduleUpdate());
    connectSafe(ws, 'workspace-removed', () => scheduleUpdate());
    connectSafe(ws, 'notify::active-workspace', () => scheduleUpdate());

    // 2) Окна: появление/исчезновение окна зеркала.
    const disp = global.display;
    connectSafe(disp, 'window-created', (_d, win) => {
        watchWindow(win);
        maybeWidget(win);
        scheduleUpdate(true);
    });
    connectSafe(global.window_manager, 'switch-workspace', () => scheduleUpdate());
    connectSafe(global.window_manager, 'notify::focus-window', () => scheduleUpdate());

    // Уже существующие окна тоже берём под наблюдение.
    try {
        for (const w of disp.get_tab_list(Meta.TabList.NORMAL, null)) {
            watchWindow(w);
            maybeWidget(w);
        }
    } catch (e) { /* ignore */ }

    // 3) Быстрый таймер (100 мс): только дешёвые проверки - диалог портала
    //    и позиция указателя.  Тяжёлый
    //    writeState() (дампы, размещение окна uxplay) - по событиям и раз
    //    в 5 с как подстраховка.
    _timerId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 5, () => {
        scheduleUpdate();
        return GLib.SOURCE_CONTINUE;
    });
    _dialogTimerId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 100, () => {
        try {
            tickPanel();
        } catch (e) { /* ignore */ }
        try {
            handlePortalDialog();
            writePointerPos();
        } catch (e) { /* ignore */ }
        return GLib.SOURCE_CONTINUE;
    });

    // 4) State Machine: поллинг рабочего стола каждые 200 мс.  Первый тик
    //    считается сменой (индекс был -1), поэтому Mac сразу узнаёт текущее
    //    состояние WORKSPACE.
    _lastWsIdx = -1;
    _wsPollId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, WS_POLL_MS, () => pollWorkspace());

    console.log('[zb-ws-watch] наблюдатель запущен (поллинг рабочего стола 200 мс)');
}

// ------------------------------------------------------------------
// Виджет метрик (zb-widget, GTK3): Wayland не даёт клиенту выбирать
// позицию и стол, поэтому размещаем его здесь: рабочий стол 1 (первый
// Linux-стол, WS2 в терминах проекта), правый верхний угол.  "Закрепить"
// в виджете меняет заголовок на "... pinned" -> make_above().
// ------------------------------------------------------------------
function isZbWidget(win) {
    try {
        const c = (win && win.get_wm_class()) || '';
        return c.toLowerCase().startsWith('zb-widget');
    } catch (e) { return false; }
}

function applyWidgetPin(win) {
    try {
        const pinned = (win.get_title() || '').includes('pinned');
        if (pinned && !win.is_above()) win.make_above();
        else if (!pinned && win.is_above()) win.unmake_above();
    } catch (e) { /* ignore */ }
}

function placeWidget(win) {
    if (!isZbWidget(win) || win._zbPlaced) return;
    win._zbPlaced = true;
    try {
        const wm = global.workspace_manager;
        if (wm.get_n_workspaces() > 1) win.change_workspace_by_index(1, false);
        const wa = win.get_work_area_current_monitor();
        const r = win.get_frame_rect();
        win.move_frame(true, wa.x + wa.width - r.width - 16, wa.y + 16);
        console.log(`[zb-ws-watch] виджет размещён: стол ${win.get_workspace()?.index()}`);
    } catch (e) {
        console.error(`[zb-ws-watch] виджет: ${e}`);
    }
    try {
        const id = win.connect('notify::title', () => applyWidgetPin(win));
        _winIds.push([win, id]);
    } catch (e) { /* ignore */ }
    applyWidgetPin(win);
}

function maybeWidget(win) {
    if (!win) return;
    if (isZbWidget(win)) { placeWidget(win); return; }
    // app_id приходит с первым коммитом - проверим, когда окно покажется.
    try {
        const id = win.connect('shown', () => { if (isZbWidget(win)) placeWidget(win); });
        _winIds.push([win, id]);
    } catch (e) { /* ignore */ }
}

export function stopWatcher() {
    _enabled = false;
    for (const [obj, id] of _ids) {
        try {
            obj.disconnect(id);
        } catch (e) {
            /* ignore */
        }
    }
    _ids = [];
    for (const [obj, id] of _winIds) {
        try {
            obj.disconnect(id);
        } catch (e) {
            /* ignore */
        }
    }
    _winIds = [];
    if (_updateIdleId) {
        try {
            GLib.source_remove(_updateIdleId);
        } catch (e) { /* ignore */ }
        _updateIdleId = 0;
    }
    if (_timerId) {
        GLib.source_remove(_timerId);
        _timerId = 0;
    }
    if (_dialogTimerId) {
        GLib.source_remove(_dialogTimerId);
        _dialogTimerId = 0;
    }
    if (_wsPollId) {
        GLib.source_remove(_wsPollId);
        _wsPollId = 0;
    }
    _lastWsIdx = -1;
    _mirrorPrev = null;
    if (_mirrorSwitchId) {
        GLib.source_remove(_mirrorSwitchId);
        _mirrorSwitchId = 0;
    }
    removeTopDrag();
    // Возвращаем прямой вывод - расширение выключено, пусть Mutter решает сам.
    setUnredirectDisabled(false);
}

// ------------------------------------------------------------------
// Общий буфер обмена Mac <-> Linux (10.12.2026).  Только текст.
// Linux -> Mac: смена владельца CLIPBOARD -> текст в zb-clip-out (атомарно),
// zb-link ловит файл inotify и шлёт на Mac.  Mac -> Linux: zb-link пишет
// zb-clip-in, расширение кладёт текст в CLIPBOARD.  Эхо гасим сравнением с
// последним текстом, пришедшим с Mac.
// ------------------------------------------------------------------
const CLIP_OUT = '/run/user/1001/zb-clip-out';
const CLIP_IN = '/run/user/1001/zb-clip-in';
const CLIP_MAX = 40000;
let _clipSelId = 0;
let _clipMon = null;
let _clipMonId = 0;
let _clipFromMac = null;

function clipOwnerChanged(_sel, type) {
    if (type !== Meta.SelectionType.SELECTION_CLIPBOARD)
        return;
    St.Clipboard.get_default().get_text(St.ClipboardType.CLIPBOARD, (_c, text) => {
        if (!text || text === _clipFromMac || text.length > CLIP_MAX)
            return;
        try {
            GLib.file_set_contents(CLIP_OUT, text);
        } catch (e) {
            log(`zb-ws-watch: clip-out ${e}`);
        }
    });
}

function clipInChanged() {
    try {
        const [ok, bytes] = GLib.file_get_contents(CLIP_IN);
        if (!ok)
            return;
        const text = new TextDecoder().decode(bytes);
        if (!text)
            return;
        _clipFromMac = text;
        St.Clipboard.get_default().set_text(St.ClipboardType.CLIPBOARD, text);
    } catch (e) {
        log(`zb-ws-watch: clip-in ${e}`);
    }
}

function startClipboard() {
    const sel = global.display.get_selection();
    _clipSelId = sel.connect('owner-changed', clipOwnerChanged);
    _clipMon = Gio.File.new_for_path(CLIP_IN).monitor_file(Gio.FileMonitorFlags.WATCH_MOVES, null);
    _clipMonId = _clipMon.connect('changed', (_m, _f, _o, ev) => {
        if (ev === Gio.FileMonitorEvent.CHANGES_DONE_HINT || ev === Gio.FileMonitorEvent.CREATED
            || ev === Gio.FileMonitorEvent.MOVED_IN || ev === Gio.FileMonitorEvent.RENAMED)
            clipInChanged();
    });
}

function stopClipboard() {
    if (_clipSelId) {
        global.display.get_selection().disconnect(_clipSelId);
        _clipSelId = 0;
    }
    if (_clipMon) {
        if (_clipMonId)
            _clipMon.disconnect(_clipMonId);
        _clipMon.cancel();
        _clipMon = null;
        _clipMonId = 0;
    }
}

export default class ZbWsWatchExtension extends Extension {
    enable() {
        startWatcher();
        startClipboard();
    }

    disable() {
        stopClipboard();
        stopWatcher();
    }
}
