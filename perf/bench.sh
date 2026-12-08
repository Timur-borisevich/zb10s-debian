#!/bin/bash
# ZB10S: микрозамеры - сколько стоит старт процесса, импорт GTK и окно.
t() {
    local s e
    s=$(date +%s%N)
    "$@" >/dev/null 2>&1
    e=$(date +%s%N)
    echo "$(( (e - s) / 1000000 )) мс: ${*:1:3}"
}

echo "--- версия программы (без GUI)"
t /usr/bin/gnome-control-center --version
t /usr/bin/gnome-control-center --version

echo "--- импорт GTK4 (без окна)"
t python3 -c "import gi; gi.require_version('Gtk','4.0'); from gi.repository import Gtk"
t python3 -c "import gi; gi.require_version('Gtk','4.0'); from gi.repository import Gtk"

echo "--- пустое окно GTK4 на Wayland (до появления)"
t python3 /tmp/gtk-window.py
t python3 /tmp/gtk-window.py
echo "--- готово"
