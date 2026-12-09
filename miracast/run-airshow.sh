#!/bin/sh
pkill -x airshow 2>/dev/null
cd /opt/src/AirShow/build
export XDG_RUNTIME_DIR=/run/user/1001 WAYLAND_DISPLAY=wayland-0 QT_QPA_PLATFORM=wayland \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus AIRSHOW_NO_AIRPLAY=1 AIRSHOW_WAYLANDSINK=1
exec ./airshow --no-beacon > /tmp/airshow.log 2>&1
