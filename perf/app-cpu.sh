#!/bin/bash
# ZB10S: сколько CPU съедает приложение за первые секунды запуска.
# Показывает, ждёт оно чего-то (мало CPU) или считает (много CPU).
APP=${1:-/usr/bin/gnome-control-center}
WAIT=${2:-5}

clk=$(getconf CLK_TCK)

cpu_of() {
    local pid=$1
    awk '{print $14+$15}' /proc/$pid/stat 2>/dev/null
}

$APP >/tmp/zb-app.log 2>&1 &
PID=$!
sleep "$WAIT"

if [ -d "/proc/$PID" ]; then
    app_ticks=$(cpu_of $PID)
    shell_pid=$(pgrep -x gnome-shell | head -1)
    shell_ticks=$(cpu_of "$shell_pid")
    echo "приложение: $APP (pid $PID)"
    echo "  CPU за ${WAIT} с: $(( app_ticks * 1000 / clk )) мс"
    echo "  потоков: $(ls /proc/$PID/task | wc -l)"
    echo "gnome-shell (pid $shell_pid) CPU всего: $(( shell_ticks * 1000 / clk )) мс"
    echo "--- состояние главного потока:"
    head -1 /proc/$PID/status 2>/dev/null
    cat /proc/$PID/wchan 2>/dev/null; echo
    kill $PID 2>/dev/null
else
    echo "приложение завершилось раньше ${WAIT} с"
    tail -5 /tmp/zb-app.log
fi
