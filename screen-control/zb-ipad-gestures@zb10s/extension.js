// ZB10S: управление жестами по образцу iPadOS (без Stage Manager), один палец.
//
//  * снизу вверх                     -> «Домой»: окна сворачиваются, виден стол
//                                       с доком и виджетом; на пустом столе -
//                                       библиотека приложений (сетка);
//  * снизу вверх и задержать палец   -> переключатель приложений (обзор окон);
//  * в переключателе смахнуть окно вверх -> закрыть приложение;
//  * вдоль нижнего края вправо/влево -> предыдущее / следующее приложение;
//  * сверху вниз, правый угол        -> Пункт управления;
//  * сверху вниз, левее              -> Центр уведомлений;
//  * на пустом столе вниз из середины -> поиск (как Spotlight);
//  * из левого нижнего угла по диагонали -> снимок экрана;
//  * от левого края вправо или от правого влево -> «Назад» (Alt+Left).
//
// Несколько пальцев (как в iPadOS):
//  * 4-5 пальцев щипок               -> «Домой» (с задержкой - переключатель);
//  * 4-5 пальцев вверх               -> переключатель приложений;
//  * 4-5 пальцев вниз в переключателе -> закрыть его;
//  * 4-5 пальцев влево/вправо в переключателе -> соседний рабочий стол
//    (там же работает и штатное листание одним пальцем);
//  * 4-5 пальцев влево/вправо        -> соседнее приложение (по всем рабочим
//                                       столам, зеркало AirPlay - тоже
//                                       «приложение»: так между ним и
//                                       столом Linux и переключаемся);
//  * 3 пальца влево / вправо         -> соседний рабочий стол.  Штатные
//    жесты GNOME тремя пальцами по сенсору снимаются: горизонтальный на
//    этом сенсоре стол не переключал (проверено), вертикальный - обзор.
// Смахивание карточки не закрывает окна из KEEP_CLASSES (виджет, зеркало).
//
// Экранная клавиатура: как на iPad - сама при тапе в поле ввода.  GNOME
// показывает её только на ПОВТОРНЫЙ enable от text-input-v3 (так делает
// GTK); Chromium шлёт enable один раз, и клавиатура не выходила.  Поэтому:
// если сразу после тапа у приложения появился фокус ввода - открываем
// клавиатуру сами.  Запасной способ - пункт «Экранная клавиатура» в меню
// раскладки на панели.  Штатный жест GNOME «свайп снизу = клавиатура»
// снимается: на iPad этот свайп - «Домой».
//
// Распознавание - через фильтр событий Clutter: он видит касания до захватов
// дока и кнопок панели и ничего не перехватывает (EVENT_PROPAGATE).
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Mtk from 'gi://Mtk';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {EdgeDragAction} from 'resource:///org/gnome/shell/ui/edgeDragAction.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const EDGE = 24;            // зона края, px (логические)
const CORNER = 70;          // зона угла для снимка экрана
const MIN_DIST = 60;        // минимальная длина свайпа
const HOLD_MS = 250;        // пауза пальца перед отпусканием = «задержать»
const TAP_MOVE = 15;        // сдвиг, до которого касание считается тапом
const CLOSE_DIST = 120;     // смахнуть окно в переключателе
const CLOSE_MS = 700;
const SWITCH_SESSION_MS = 4000;
const NAME = 'zb-ipad-gestures';
const TOP_SHADE = 'zb-top-shade';
const OSK_ACTION = 'osk';
const MT_SWIPE = 60;        // сдвиг центра пальцев для многопальцевого свайпа
const PINCH_IN = 0.62;      // во сколько раз сжалось расстояние до центра
// при быстром свайпе пальцы сами сходятся (масштаб 0.6-0.8), поэтому щипок
// засчитываем, только если центр почти не сдвинулся
const PINCH_MAX_SHIFT = 120;
// evdev-коды: клавиши шлём по коду, а не по символу - так сочетания
// работают и в русской раскладке
const KEY = {ALT: 56, LEFT: 105};
// окна, которые «Домой» не сворачивает: зеркало AirPlay и виджет на столе
const KEEP_CLASSES = ['uxplay', 'zb-widget'];

function monitorAt(x, y) {
    const r = new Mtk.Rectangle({x: x - 1, y: y - 1, width: 1, height: 1});
    return global.display.get_monitor_geometry(
        global.display.get_monitor_index_for_rect(r));
}

function zoneAt(x, y) {
    const m = monitorAt(x, y);
    const bottom = y > m.y + m.height - EDGE;
    if (x < m.x + CORNER && y > m.y + m.height - CORNER)
        return [m, 'corner'];
    if (bottom)
        return [m, 'bottom'];
    if (y < m.y + EDGE)
        return [m, 'top'];
    if (x < m.x + EDGE)
        return [m, 'left'];
    if (x > m.x + m.width - EDGE)
        return [m, 'right'];
    return [m, null];
}

function keepWindow(w) {
    const cls = (w.get_wm_class() || '').toLowerCase();
    const title = (w.get_title() || '').toLowerCase();
    return KEEP_CLASSES.some(k => cls.startsWith(k)) || title.includes('uxplay');
}

// окно под пальцем в обзоре (WindowPreview хранит metaWindow)
function previewWindowAt(x, y) {
    let a = global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, x, y);
    for (let i = 0; a && i < 12; i++, a = a.get_parent()) {
        if (a.metaWindow instanceof Meta.Window)
            return a.metaWindow;
    }
    return null;
}

function onBackground(x, y) {
    let a = global.stage.get_actor_at_pos(Clutter.PickMode.ALL, x, y);
    const bg = Main.layoutManager._backgroundGroup;
    for (let i = 0; a && i < 8; i++, a = a.get_parent()) {
        if (a === bg || a instanceof Meta.BackgroundActor)
            return true;
        if (a instanceof Meta.WindowActor)
            return false;
    }
    return false;
}

export default class ZbIpadGestures extends Extension {
    enable() {
        this._vk = Clutter.get_default_backend().get_default_seat()
            .create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
        this._switch = null;
        this._tr = null;
        this._mt = null;
        this._gnomeSwipes = [];
        this._hadTopShade = false;
        this._oskAction = null;
        this._dropTopShade();
        this._dropOskSwipe();
        this._dropGnomeSwipes();
        this._filterId = Clutter.Event.add_filter(null, ev => this._onEvent(ev));
        this._addKeyboardItem();
        console.log(`[${NAME}] включено`);
    }

    disable() {
        if (this._filterId) {
            Clutter.Event.remove_filter(this._filterId);
            this._filterId = 0;
        }
        for (const id of [this._oskTimer1, this._oskTimer2]) {
            if (id)
                GLib.source_remove(id);
        }
        this._oskTimer1 = this._oskTimer2 = 0;
        this._tr = null;
        this._mt = null;
        for (const a of this._gnomeSwipes) {
            try {
                global.stage.add_action_full('swipe', Clutter.EventPhase.CAPTURE, a);
            } catch (e) { /* ignore */ }
        }
        this._gnomeSwipes = [];
        this._kbItem?.destroy();
        this._kbItem = null;
        if (this._oskAction) {
            try {
                global.stage.add_action_full(OSK_ACTION, Clutter.EventPhase.CAPTURE,
                    this._oskAction);
            } catch (e) { /* ignore */ }
            this._oskAction = null;
        }
        if (this._hadTopShade) {
            try {
                const a = new EdgeDragAction(St.Side.TOP, Shell.ActionMode.NORMAL);
                a.connect('activated', () => this._openMenu('quickSettings'));
                global.stage.add_action_full(TOP_SHADE, Clutter.EventPhase.CAPTURE, a);
            } catch (e) { /* ignore */ }
        }
        this._vk = null;
        this._switch = null;
    }

    _log(msg) {
        console.log(`[${NAME}] ${msg}`);
    }

    // zb-ws-watch ставит свой жест шторки при включении; снимаем и при
    // старте, и на каждом касании у верхнего края.
    _dropTopShade() {
        try {
            if (global.stage.get_action(TOP_SHADE)) {
                global.stage.remove_action_by_name(TOP_SHADE);
                this._hadTopShade = true;
            }
        } catch (e) {
            console.error(`[${NAME}] снятие ${TOP_SHADE}: ${e}`);
        }
    }

    _dropOskSwipe() {
        try {
            const a = global.stage.get_action(OSK_ACTION);
            if (a) {
                global.stage.remove_action_by_name(OSK_ACTION);
                this._oskAction = a;
            }
        } catch (e) {
            console.error(`[${NAME}] снятие ${OSK_ACTION}: ${e}`);
        }
    }

    // Жесты GNOME тремя пальцами по сенсору (TouchSwipeGesture 'swipe' на
    // сцене).  Тачпадные жесты не трогаем.
    _dropGnomeSwipes() {
        try {
            for (const a of global.stage.get_actions()) {
                if (a.get_name?.() === 'swipe' && a.get_n_touch_points?.() >= 3) {
                    global.stage.remove_action(a);
                    this._gnomeSwipes.push(a);
                }
            }
            this._log(`сняты жесты GNOME тремя пальцами: ${this._gnomeSwipes.length}`);
        } catch (e) {
            console.error(`[${NAME}] снятие жестов GNOME: ${e}`);
        }
    }

    _addKeyboardItem() {
        try {
            const ind = Main.panel.statusArea.keyboard;
            if (!ind || !ind.menu)
                return;
            this._kbItem = new PopupMenu.PopupMenuItem('Экранная клавиатура');
            this._kbItem.connect('activate', () => {
                // открыть после закрытия меню, иначе фокус меню закроет её
                GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, () => {
                    this._openKeyboard('меню');
                    return GLib.SOURCE_REMOVE;
                });
            });
            ind.menu.addMenuItem(this._kbItem, 0);
        } catch (e) {
            console.error(`[${NAME}] пункт клавиатуры: ${e}`);
        }
    }

    _openKeyboard(why) {
        const kb = Main.keyboard;
        if (!kb || !kb.keyboardActor || kb.visible)
            return;
        this._log(`клавиатура (${why})`);
        kb.open(Main.layoutManager.focusIndex);
    }

    _onEvent(ev) {
        const t = ev.type();
        const T = Clutter.EventType;
        if (t !== T.TOUCH_BEGIN && t !== T.TOUCH_UPDATE &&
            t !== T.TOUCH_END && t !== T.TOUCH_CANCEL)
            return Clutter.EVENT_PROPAGATE;
        try {
            this._track(ev, t, T);
        } catch (e) {
            console.error(`[${NAME}] фильтр: ${e}`);
            this._tr = null;
            this._mt = null;
        }
        return Clutter.EVENT_PROPAGATE;
    }

    _track(ev, t, T) {
        const [x, y] = ev.get_coords();
        const now = GLib.get_monotonic_time();
        const n = this._trackFingers(ev, t, T, x, y, now);
        if (n > 1) {
            this._tr = null;          // уже не жест одним пальцем
            return;
        }
        if (t === T.TOUCH_BEGIN) {
            const mode = Main.actionMode;
            const normal = !!(mode & Shell.ActionMode.NORMAL);
            const overview = !!(mode & Shell.ActionMode.OVERVIEW);
            const [m, zone] = zoneAt(x, y);
            if (zone === 'top')
                this._dropTopShade();
            if (zone === 'bottom' || zone === 'corner')
                this._dropOskSwipe();
            const tr = {zone, m, sx: x, sy: y, lx: x, ly: y, last: now, t0: now,
                normal, overview, focus0: Main.inputMethod?._currentFocus ?? null};
            if (!zone && overview)
                tr.win = previewWindowAt(x, y);
            if (!zone && normal && !Main.overview.visible)
                tr.bg = onBackground(x, y);
            this._tr = tr;
            return;
        }
        const tr = this._tr;
        if (!tr)
            return;
        if (t === T.TOUCH_UPDATE) {
            if (Math.abs(x - tr.lx) > 8 || Math.abs(y - tr.ly) > 8) {
                tr.last = now;
                tr.lx = x;
                tr.ly = y;
            }
            return;
        }
        this._tr = null;
        if (t === T.TOUCH_CANCEL)
            return;
        const dx = x - tr.sx, dy = y - tr.sy;
        const held = (now - tr.last) / 1000 > HOLD_MS;
        const ms = (now - tr.t0) / 1000;
        if (Math.abs(dx) < TAP_MOVE && Math.abs(dy) < TAP_MOVE) {
            if (tr.normal)
                this._afterTap(tr.focus0);
            return;
        }
        // действие - после того, как конец касания дойдёт до виджетов
        GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
            try {
                this._onSwipe(tr, dx, dy, held, ms);
            } catch (e) {
                console.error(`[${NAME}] ${tr.zone}: ${e}`);
            }
            return GLib.SOURCE_REMOVE;
        });
    }

    // Учёт всех пальцев касания.  Возвращает, сколько пальцев было
    // максимум в текущем касании.  Когда подняты все - разбор жеста.
    _trackFingers(ev, t, T, x, y, now) {
        let slot = 0;
        try {
            slot = ev.get_event_sequence()?.get_slot() ?? 0;
        } catch (e) { /* ignore */ }
        if (t === T.TOUCH_BEGIN) {
            // старое состояние без отпускания (потерянное событие) - сброс
            if (this._mt && (now - this._mt.t0) / 1000000 > 10)
                this._mt = null;
            if (!this._mt)
                this._mt = {pts: new Map(), maxN: 0, last: now, t0: now, cancel: false};
            const mt = this._mt;
            mt.pts.set(slot, {sx: x, sy: y, x, y, lx: x, ly: y, up: false});
            const active = [...mt.pts.values()].filter(p => !p.up).length;
            if (active > mt.maxN) {
                // новый палец: отсчёт заново, от момента, когда легли все
                mt.maxN = active;
                for (const p of mt.pts.values()) {
                    p.sx = p.x;
                    p.sy = p.y;
                }
                mt.last = now;
            }
            return mt.maxN;
        }
        const mt = this._mt;
        if (!mt)
            return 0;
        const p = mt.pts.get(slot);
        if (p) {
            if (t === T.TOUCH_UPDATE) {
                // «задержка» - палец стоял: сравниваем с точкой последнего
                // заметного сдвига, а не с прошлым событием (медленное
                // движение идёт шагами по 2-4 px)
                if (Math.abs(x - p.lx) > 8 || Math.abs(y - p.ly) > 8) {
                    mt.last = now;
                    p.lx = x;
                    p.ly = y;
                }
                p.x = x;
                p.y = y;
            } else {
                p.up = true;
                if (t === T.TOUCH_CANCEL)
                    mt.cancel = true;
            }
        }
        const n = mt.maxN;
        if ([...mt.pts.values()].every(q => q.up)) {
            this._mt = null;
            if (n >= 3 && !mt.cancel) {
                GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
                    try {
                        this._onMulti(mt, now);
                    } catch (e) {
                        console.error(`[${NAME}] ${n} пальцев: ${e}`);
                    }
                    return GLib.SOURCE_REMOVE;
                });
            }
        }
        return n;
    }

    _onMulti(mt, now) {
        const pts = [...mt.pts.values()];
        const n = mt.maxN;
        const k = pts.length;
        const c0x = pts.reduce((a, p) => a + p.sx, 0) / k;
        const c0y = pts.reduce((a, p) => a + p.sy, 0) / k;
        const c1x = pts.reduce((a, p) => a + p.x, 0) / k;
        const c1y = pts.reduce((a, p) => a + p.y, 0) / k;
        const s0 = pts.reduce((a, p) => a + Math.hypot(p.sx - c0x, p.sy - c0y), 0) / k;
        const s1 = pts.reduce((a, p) => a + Math.hypot(p.x - c1x, p.y - c1y), 0) / k;
        const scale = s1 / Math.max(1, s0);
        const dx = c1x - c0x, dy = c1y - c0y;
        const vertical = Math.abs(dy) >= Math.abs(dx);
        const shift = Math.max(Math.abs(dx), Math.abs(dy));
        const pinchIn = scale < PINCH_IN && shift < PINCH_MAX_SHIFT;
        const held = (now - mt.last) / 1000 > HOLD_MS;
        const what = `${n} пальцев: dx=${dx.toFixed(0)} dy=${dy.toFixed(0)} ` +
            `масштаб=${scale.toFixed(2)}${held ? ' задержка' : ''}`;
        if (n >= 4) {
            if (pinchIn) {
                this._log(`${what} -> щипок, ${held ? 'переключатель' : 'домой'}`);
                if (held)
                    Main.overview.show();
                else
                    this._goHome();
            } else if (vertical && dy < -MT_SWIPE) {
                this._log(`${what} -> переключатель`);
                Main.overview.show();
            } else if (vertical && dy > MT_SWIPE && Main.overview.visible) {
                this._log(`${what} -> закрыть переключатель`);
                Main.overview.hide();
            } else if (!vertical && Math.abs(dx) > MT_SWIPE && Main.overview.visible) {
                // в переключателе - листаем рабочие столы (пальцы тянут стол:
                // влево - следующий справа)
                this._log(`${what} -> рабочий стол`);
                this._switchWorkspace(dx < 0 ? 1 : -1);
            } else if (!vertical && Math.abs(dx) > MT_SWIPE) {
                this._log(`${what} -> соседнее приложение`);
                this._switchApp(dx > 0 ? 1 : -1);
            } else {
                this._log(`${what} -> не распознан`);
            }
        } else if (n === 3 && !vertical && Math.abs(dx) > MT_SWIPE) {
            // пальцы тянут стол: влево - следующий справа
            this._log(`${what} -> рабочий стол`);
            this._switchWorkspace(dx < 0 ? 1 : -1);
        }
    }

    // Тап, после которого у приложения есть фокус ввода -> клавиатура.
    // Новый фокус - сразу; тот же самый (повторный тап в поле, клавиатуру
    // до этого закрыли) - только если через 0,5 с он не пропал: тап мимо
    // поля в Chromium снимает фокус, и клавиатура тогда не выскакивает.
    _afterTap(focus0) {
        const check = late => {
            const f = Main.inputMethod?._currentFocus ?? null;
            if (f && (f !== focus0 || late))
                this._openKeyboard(f !== focus0 ? 'тап в поле' : 'повторный тап');
        };
        for (const id of [this._oskTimer1, this._oskTimer2]) {
            if (id)
                GLib.source_remove(id);
        }
        this._oskTimer1 = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 150, () => {
            this._oskTimer1 = 0;
            check(false);
            return GLib.SOURCE_REMOVE;
        });
        this._oskTimer2 = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, () => {
            this._oskTimer2 = 0;
            check(true);
            return GLib.SOURCE_REMOVE;
        });
    }

    _onSwipe(tr, dx, dy, held, ms) {
        const adx = Math.abs(dx), ady = Math.abs(dy);
        const vertical = ady >= adx;
        switch (tr.zone) {
        case 'corner':
            if (dx > MIN_DIST && dy < -MIN_DIST) {
                this._log('угол -> снимок экрана');
                Main.screenshotUI.open();
            } else if (vertical && dy < -MIN_DIST) {
                this._bottomUp(held);
            }
            break;
        case 'bottom':
            if (vertical && dy < -MIN_DIST)
                this._bottomUp(held);
            else if (!vertical && adx > MIN_DIST && !Main.overview.visible)
                this._switchApp(dx > 0 ? 1 : -1);
            break;
        case 'top':
            if (vertical && dy > MIN_DIST) {
                const frac = (tr.sx - tr.m.x) / Math.max(1, tr.m.width);
                const which = frac > 0.6 ? 'quickSettings' : 'dateMenu';
                this._log(`сверху -> ${which}`);
                if (Main.overview.visible)
                    Main.overview.hide();
                this._openMenu(which);
            }
            break;
        case 'left':
        case 'right':
            if (!vertical && (tr.zone === 'left' ? dx > MIN_DIST : dx < -MIN_DIST) &&
                !Main.overview.visible) {
                this._log(`${tr.zone === 'left' ? 'слева' : 'справа'} -> назад (Alt+Left)`);
                this._keyCodes([KEY.ALT, KEY.LEFT]);
            }
            break;
        default:
            if (tr.win && !keepWindow(tr.win) && Main.overview.visible && vertical &&
                dy < -CLOSE_DIST && ms < CLOSE_MS) {
                this._log(`смахнули окно -> закрыть ${tr.win.get_wm_class()}`);
                tr.win.delete(global.get_current_time());
            } else if (tr.bg && vertical && dy > MIN_DIST * 1.5) {
                this._log('стол, вниз -> поиск');
                Main.overview.focusSearch();
            }
        }
    }

    _bottomUp(held) {
        if (held) {
            this._log('снизу + задержка -> переключатель приложений');
            Main.overview.show();
            return;
        }
        this._goHome();
    }

    _goHome() {
        if (Main.overview.visible) {
            this._log('домой: выход из обзора');
            Main.overview.hide();
            return;
        }
        const ws = global.workspace_manager.get_active_workspace();
        const wins = global.display.get_tab_list(Meta.TabList.NORMAL, ws)
            .filter(w => !w.minimized && !keepWindow(w));
        if (wins.length) {
            this._log(`домой: свернуть ${wins.length}`);
            for (const w of wins)
                w.minimize();
        } else {
            this._log('домой на пустом столе -> библиотека приложений');
            Main.overview.showApps();
        }
    }

    _switchWorkspace(dir) {
        const wm = global.workspace_manager;
        const i = wm.get_active_workspace_index() + dir;
        if (i < 0 || i >= wm.get_n_workspaces())
            return;
        wm.get_workspace_by_index(i).activate(global.get_current_time());
    }

    _openMenu(which) {
        // панель могла быть спрятана над полноэкранным окном (зеркало AirPlay):
        // показываем её, zb-ws-watch спрячет обратно, когда меню закроется
        try {
            Main.layoutManager.panelBox.show();
        } catch (e) { /* ignore */ }
        const item = Main.panel.statusArea[which];
        if (item && item.menu)
            item.menu.open(true);
    }

    _keyCodes(codes) {
        if (!this._vk)
            return;
        let t = GLib.get_monotonic_time();
        for (const k of codes)
            this._vk.notify_key(t++, k, Clutter.KeyState.PRESSED);
        for (const k of [...codes].reverse())
            this._vk.notify_key(t++, k, Clutter.KeyState.RELEASED);
    }

    // Вправо - назад по истории приложений, влево - обратно.  Порядок
    // фиксируется на время серии свайпов (4 с), иначе MRU сразу переставит
    // окна и второй свайп вернёт в исходное приложение.  Окна всех рабочих
    // столов, зеркало AirPlay - тоже (без виджета на столе).
    _switchApp(dir) {
        const now = GLib.get_monotonic_time();
        if (!this._switch || now - this._switch.at > SWITCH_SESSION_MS * 1000) {
            const list = global.display.get_tab_list(Meta.TabList.NORMAL, null)
                .filter(w => !(w.get_wm_class() || '').toLowerCase().startsWith('zb-widget'));
            this._switch = {list, idx: 0, at: now};
        }
        const s = this._switch;
        s.list = s.list.filter(w => w.get_compositor_private());
        if (s.list.length < 2)
            return;
        s.idx = Math.max(0, Math.min(s.list.length - 1, s.idx + dir));
        s.at = now;
        const w = s.list[s.idx];
        this._log(`вдоль низа -> ${w.get_wm_class()} (${s.idx}/${s.list.length})`);
        Main.activateWindow(w);
    }
}
