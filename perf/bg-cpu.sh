#!/bin/bash
# ZB10S: сколько CPU набирают фоновые процессы за интервал.
# Помогает найти периодические "подвисания" интерфейса.
DUR=${1:-20}

declare -A T0 T1 NAME
PIDS=$(pgrep -f "zb-mic-uac2.sh|zb-usb-guard.py|zb-screen-guard.py|zbcam-stream.py|zb-usb-role-watch.sh|pw-loopback|pw-dump|gnome-shell|pipewire|wireplumber|ibus-daemon" 2>/dev/null)

for p in $PIDS; do
    [ -r "/proc/$p/stat" ] || continue
    T0[$p]=$(awk '{print $14+$15}' /proc/$p/stat 2>/dev/null)
    NAME[$p]=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | cut -c1-60)
done

sleep "$DUR"

clk=$(getconf CLK_TCK)
echo "за $DUR с:"
for p in "${!T0[@]}"; do
    [ -r "/proc/$p/stat" ] || { echo "  (завершился) ${NAME[$p]}"; continue; }
    T1=$(awk '{print $14+$15}' /proc/$p/stat 2>/dev/null)
    ms=$(( (T1 - ${T0[$p]}) * 1000 / clk ))
    [ "$ms" -gt 0 ] && echo "  ${ms} мс  pid=$p  ${NAME[$p]}"
done | sort -rn
echo "--- температура и частота:"
for z in /sys/class/thermal/thermal_zone*/temp; do
    v=$(cat "$z" 2>/dev/null)
    [ -n "$v" ] && echo "  $(basename $(dirname $z)): $(( v / 1000 )) °C"
done | head -8
echo "  CPU: $(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq 2>/dev/null) кГц из $(cat /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq 2>/dev/null)"
