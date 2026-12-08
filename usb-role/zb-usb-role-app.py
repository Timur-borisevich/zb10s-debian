#!/usr/bin/env python3
# ZB10S: выбор роли USB-порта Type-C - приложение на GTK4 + libadwaita.
#
# Два режима одного и того же интерфейса:
#   * без аргументов  - полное окно (пункт меню приложений);
#   * --popup         - диалог, который всплывает при подключении кабеля.
# Оба режима рисуют одни и те же строки (build_role_rows), поэтому
# всплывающее окно выглядит точно так же, как приложение.
#
# Роль применяется юнитом zb-usb-role@<роль>.service; право на запуск
# даёт /etc/polkit-1/rules.d/50-zb-usb-role.rules.
#
# Диалоги - на Adw.AlertDialog (libadwaita >= 1.5); Adw.MessageDialog
# в 1.7 объявлен устаревшим.

import atexit
import os
import signal
import subprocess
import sys

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, Gio, Gtk  # noqa: E402

OTG_MODE = "/sys/devices/platform/ff740000.usb2-phy/otg_mode"
UDC_DIR = "/sys/class/udc"
LOCK = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/run/user/1001"),
                    "zb-usb-role-dialog.lock")

ROLES = [
    ("peripheral", "Устройство",
     "Планшет как USB-устройство для Mac: сеть, звук, камера, AirPlay."),
    ("host", "Хост",
     "Планшет читает подключённые к нему устройства. Гаджет при этом "
     "отключается."),
    ("otg", "Авто",
     "Порт сам выбирает роль по кабелю. После перезагрузки Mac может "
     "стать хостом."),
]

STATE_LABELS = {
    "configured": "подключён",
    "attached": "подключён",
    "addressed": "подключён",
    "not attached": "не подключён",
    "suspended": "приостановлен",
}


def read_file(path, default="—"):
    try:
        with open(path) as f:
            return f.read().strip() or default
    except OSError:
        return default


def udc_state():
    try:
        udcs = sorted(os.listdir(UDC_DIR))
    except OSError:
        return "нет"
    if not udcs:
        return "нет"
    return read_file(os.path.join(UDC_DIR, udcs[0], "state"), "нет")


def usb_address():
    try:
        out = subprocess.run(["ip", "-4", "-o", "addr", "show", "usb0"],
                             capture_output=True, text=True, timeout=3).stdout
    except (OSError, subprocess.SubprocessError):
        return "нет"
    for part in out.split():
        if "/" in part and part.count(".") == 3:
            return part.split("/")[0]
    return "нет"


def current_state():
    udc = udc_state()
    return {
        "role": read_file(OTG_MODE, "неизвестно"),
        "gadget": STATE_LABELS.get(udc, udc),
        "addr": usb_address(),
    }


def apply_role(role):
    try:
        r = subprocess.run(["systemctl", "start", f"zb-usb-role@{role}.service"],
                           capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError) as e:
        return False, str(e)
    if r.returncode == 0:
        return True, ""
    return False, (r.stderr or r.stdout).strip() or f"код {r.returncode}"


def build_role_rows(state):
    """Строки выбора роли. Возвращает (группа, {роль: Gtk.CheckButton})."""
    group = Adw.PreferencesGroup()
    group.set_title("Режим порта")
    checks = {}
    first = None
    for role, title, subtitle in ROLES:
        row = Adw.ActionRow(title=title, subtitle=subtitle)
        check = Gtk.CheckButton()
        check.set_valign(Gtk.Align.CENTER)
        if first is None:
            first = check
        else:
            check.set_group(first)
        check.set_active(state["role"] == role)
        row.add_prefix(check)
        row.set_activatable_widget(check)
        group.add(row)
        checks[role] = check
    return group, checks


def selected_role(checks):
    for role, check in checks.items():
        if check.get_active():
            return role
    return None


def value_label():
    label = Gtk.Label()
    label.add_css_class("dim-label")
    return label


def alert(heading, body, parent=None, ok_label="Закрыть"):
    dlg = Adw.AlertDialog.new(heading, body)
    dlg.add_response("ok", ok_label)
    dlg.set_default_response("ok")
    dlg.set_close_response("ok")
    dlg.present(parent)
    return dlg


class RoleWindow(Adw.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app)
        self.set_title("Роль USB-порта")
        self.set_default_size(560, 620)

        self.state = current_state()
        self.checks = {}

        toolbar = Adw.ToolbarView()
        header = Adw.HeaderBar()

        refresh = Gtk.Button.new_from_icon_name("view-refresh-symbolic")
        refresh.set_tooltip_text("Обновить состояние")
        refresh.connect("clicked", lambda _b: self.refresh())
        header.pack_start(refresh)

        apply_btn = Gtk.Button(label="Применить")
        apply_btn.add_css_class("suggested-action")
        apply_btn.connect("clicked", lambda _b: self.on_apply())
        header.pack_end(apply_btn)
        toolbar.add_top_bar(header)

        page = Adw.PreferencesPage()

        status = Adw.PreferencesGroup()
        status.set_title("Состояние")

        self.role_label = value_label()
        row = Adw.ActionRow(title="Порт Type-C")
        row.add_suffix(self.role_label)
        status.add(row)

        self.gadget_label = value_label()
        row = Adw.ActionRow(title="Гаджет: сеть, звук, камера")
        row.add_suffix(self.gadget_label)
        status.add(row)

        self.addr_label = value_label()
        row = Adw.ActionRow(title="Адрес USB-линка")
        row.add_suffix(self.addr_label)
        status.add(row)

        page.add(status)

        role_group, self.checks = build_role_rows(self.state)
        page.add(role_group)

        toolbar.set_content(page)
        self.set_content(toolbar)
        self.update_labels()

    def update_labels(self):
        self.role_label.set_text(self.state["role"])
        self.gadget_label.set_text(self.state["gadget"])
        self.addr_label.set_text(self.state["addr"])

    def refresh(self):
        self.state = current_state()
        for role, check in self.checks.items():
            check.set_active(self.state["role"] == role)
        self.update_labels()

    def on_apply(self):
        role = selected_role(self.checks)
        if role is None:
            return
        ok, err = apply_role(role)
        self.refresh()
        if ok:
            alert("Режим применён",
                  f"Порт Type-C: {self.state['role']}\n"
                  f"Гаджет: {self.state['gadget']}\n"
                  f"Адрес USB-линка: {self.state['addr']}",
                  parent=self)
        else:
            alert("Не удалось применить режим",
                  f"Режим {role} не применился.\n\n{err}\n\n"
                  "Проверьте правило polkit и юнит zb-usb-role@.service.",
                  parent=self)


def show_popup(app):
    state = current_state()
    flags = {"result": False}

    dlg = Adw.AlertDialog.new(
        "Роль USB-порта",
        "Кабель подключён. Выберите режим порта Type-C.")
    group, checks = build_role_rows(state)
    dlg.set_extra_child(group)
    dlg.add_response("cancel", "Отмена")
    dlg.add_response("apply", "Применить")
    dlg.set_response_appearance("apply", Adw.ResponseAppearance.SUGGESTED)
    dlg.set_default_response("apply")
    dlg.set_close_response("cancel")

    def on_response(_d, response):
        if response != "apply":
            app.quit()
            return
        role = selected_role(checks)
        if role is None:
            app.quit()
            return
        ok, err = apply_role(role)
        new = current_state()
        flags["result"] = True
        res = Adw.AlertDialog.new(
            "Режим применён" if ok else "Не удалось применить режим",
            (f"Порт Type-C: {new['role']}\n"
             f"Гаджет: {new['gadget']}\n"
             f"Адрес USB-линка: {new['addr']}")
            if ok else
            (f"Режим {role} не применился.\n\n{err}\n\n"
             "Проверьте правило polkit и юнит zb-usb-role@.service."))
        res.add_response("ok", "Закрыть")
        res.set_default_response("ok")
        res.set_close_response("ok")
        res.connect("response", lambda _d, _r: app.quit())
        res.connect("closed", lambda _d: app.quit())
        res.present(None)

    dlg.connect("response", on_response)
    dlg.connect("closed", lambda _d: app.quit() if not flags["result"] else None)
    dlg.present(None)


def acquire_lock():
    """Не даёт открыть второй диалог.

    Проверяем не просто "жив ли PID" (зомби-процесс тоже отвечает на
    kill(pid, 0)), а что в /proc/<pid>/cmdline действительно наш скрипт.
    """
    if os.path.exists(LOCK):
        try:
            with open(LOCK) as f:
                pid = int(f.read().strip())
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                cmdline = f.read().decode("utf-8", "replace")
            if "zb-usb-role-app.py" in cmdline:
                return False
        except (OSError, ValueError):
            pass
    try:
        with open(LOCK, "w") as f:
            f.write(str(os.getpid()))
    except OSError:
        pass
    return True


def release_lock():
    try:
        with open(LOCK) as f:
            if int(f.read().strip()) == os.getpid():
                os.unlink(LOCK)
    except (OSError, ValueError):
        pass


class RoleApp(Adw.Application):
    def __init__(self, popup):
        super().__init__(application_id="com.zb10s.usbrole",
                         flags=Gio.ApplicationFlags.NON_UNIQUE)
        self.popup = popup

    def do_activate(self):
        if self.popup:
            # У диалога нет своего GtkWindow, поэтому приложение без окон
            # завершилось бы сразу после активации - удерживаем его.
            self.hold()
            show_popup(self)
        else:
            RoleWindow(self).present()


def main():
    popup = "--popup" in sys.argv
    if popup:
        if not acquire_lock():
            return 0
        atexit.register(release_lock)
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, lambda *_: (release_lock(), sys.exit(0)))
    return RoleApp(popup).run([sys.argv[0]])


if __name__ == "__main__":
    sys.exit(main())
