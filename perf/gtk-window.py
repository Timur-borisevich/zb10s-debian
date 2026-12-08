import sys
import time

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk  # noqa: E402

t0 = time.time()
Gtk.init()
win = Gtk.Window()
win.set_default_size(400, 300)


def on_map(*_args):
    print(f"окно появилось через {time.time() - t0:.2f} с", flush=True)
    GLib.idle_add(Gtk.main_quit)


win.connect("map", on_map)
win.present()
GLib.timeout_add(20000, Gtk.main_quit)
Gtk.main()
