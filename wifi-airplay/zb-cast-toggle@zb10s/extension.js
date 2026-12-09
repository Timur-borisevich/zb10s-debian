// ZB10S: две кнопки в быстрых настройках (шторке).
//
// «Приёмник Wi-Fi» (CastToggle) - планшет ПРИНИМАЕТ трансляцию по Wi-Fi.
// Включён  -> работает Wi-Fi-приёмник uxplay-wifi.service («ZB10S WiFi»),
//             USB-приёмник остановлен.
// Выключен -> работает USB-приёмник uxplay.service («ZB10S»).
// Переключает ~/.local/bin/zb-airplay-wifi.sh --toggle.  Состояние берём у
// systemd по D-Bus (сигналы, без опроса), поэтому кнопка верна, даже если
// приёмник включили или выключили из терминала.
//
// «Транслятор» (SenderToggle) - планшет ПЕРЕДАЁТ свой экран на телевизор или
// приставку (Miracast, Chromecast) через GNOME Network Displays.  Кнопка
// открывает приложение, включена, пока оно запущено; повторное нажатие его
// закрывает.
import GObject from 'gi://GObject';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {QuickToggle, SystemIndicator} from 'resource:///org/gnome/shell/ui/quickSettings.js';

const UNIT = 'uxplay-wifi.service';
const SD = 'org.freedesktop.systemd1';

const CastToggle = GObject.registerClass(
class CastToggle extends QuickToggle {
    _init() {
        super._init({
            title: 'Приёмник Wi-Fi',
            subtitle: 'по кабелю USB',
            iconName: 'tv-symbolic',
            toggleMode: false,
        });
        this._busy = false;
        this._unit = null;
        this._bus = Gio.DBus.session;
        this.connect('clicked', () => this._toggle());
        this._watch();
    }

    _watch() {
        try {
            this._bus.call(SD, '/org/freedesktop/systemd1', `${SD}.Manager`, 'Subscribe',
                null, null, Gio.DBusCallFlags.NONE, -1, null, null);
            const r = this._bus.call_sync(SD, '/org/freedesktop/systemd1', `${SD}.Manager`,
                'LoadUnit', new GLib.Variant('(s)', [UNIT]), null,
                Gio.DBusCallFlags.NONE, -1, null);
            const [path] = r.deepUnpack();
            this._unit = Gio.DBusProxy.new_sync(this._bus, Gio.DBusProxyFlags.NONE, null,
                SD, path, `${SD}.Unit`, null);
            this._propId = this._unit.connect('g-properties-changed', () => this._sync());
        } catch (e) {
            console.log(`[zb-cast-toggle] systemd: ${e.message}`);
        }
        this._sync();
    }

    _sync() {
        let st = 'inactive';
        try {
            st = this._unit?.get_cached_property('ActiveState')?.unpack() ?? 'inactive';
        } catch (e) { /* ignore */ }
        const on = st === 'active' || st === 'activating' || st === 'reloading';
        this.checked = on;
        if (this._busy)
            return;
        this.subtitle = on ? 'AirPlay «ZB10S WiFi»' : 'по кабелю USB';
    }

    _toggle() {
        if (this._busy)
            return;
        this._busy = true;
        this.subtitle = 'переключаю…';
        const script = GLib.build_filenamev([GLib.get_home_dir(), '.local/bin/zb-airplay-wifi.sh']);
        try {
            const p = Gio.Subprocess.new([script, '--toggle'],
                Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE);
            p.wait_async(null, () => {
                this._busy = false;
                this._sync();
            });
        } catch (e) {
            this._busy = false;
            console.log(`[zb-cast-toggle] запуск: ${e.message}`);
            this._sync();
        }
    }

    destroy() {
        if (this._unit && this._propId)
            this._unit.disconnect(this._propId);
        this._unit = null;
        super.destroy();
    }
});

const SENDER_APP = 'org.gnome.NetworkDisplays.desktop';

const SenderToggle = GObject.registerClass(
class SenderToggle extends QuickToggle {
    _init() {
        super._init({
            title: 'Транслятор',
            subtitle: 'экран планшета на ТВ',
            iconName: 'screen-shared-symbolic',
            toggleMode: false,
        });
        this._sys = Shell.AppSystem.get_default();
        this._stateId = this._sys.connect('app-state-changed', () => this._sync());
        this.connect('clicked', () => this._toggle());
        this._sync();
    }

    _app() {
        return this._sys.lookup_app(SENDER_APP);
    }

    _sync() {
        const app = this._app();
        this.visible = app !== null;
        const on = app !== null && app.state !== Shell.AppState.STOPPED;
        this.checked = on;
        this.subtitle = on ? 'открыт' : 'экран планшета на ТВ';
    }

    _toggle() {
        const app = this._app();
        if (!app)
            return;
        if (app.state === Shell.AppState.STOPPED) {
            app.activate();
            Main.panel.closeQuickSettings();
        } else {
            app.request_quit();
        }
    }

    destroy() {
        if (this._stateId)
            this._sys.disconnect(this._stateId);
        this._stateId = 0;
        super.destroy();
    }
});

const CastIndicator = GObject.registerClass(
class CastIndicator extends SystemIndicator {
    _init() {
        super._init();
        this.quickSettingsItems.push(new CastToggle(), new SenderToggle());
    }

    destroy() {
        this.quickSettingsItems.forEach(i => i.destroy());
        super.destroy();
    }
});

export default class ZbCastToggle extends Extension {
    enable() {
        this._indicator = new CastIndicator();
        Main.panel.statusArea.quickSettings.addExternalIndicator(this._indicator);
    }

    disable() {
        this._indicator?.destroy();
        this._indicator = null;
    }
}
