#!/bin/bash
# ZB10S: микрофон по требованию.
#
# Задача: микрофонный мост (zb-mic-uac2.service + pw-loopback) гоняет звук
# постоянно: PipeWire, WirePlumber и loopback берут ~700 мс CPU за 20 с, и
# микрофон планшета при этом пишется непрерывно.  Включать мост нужно
# только когда Mac реально забирает звук.
#
# Признак "Mac забирает звук": в /proc/asound/UAC2Gadget/pcm0p/sub0/status
# поле tstamp растёт ТОЛЬКО пока хост читает endpoint.  Проверено: при
# работающем мосте и молчащем Mac tstamp не меняется минутами.
#
# Как устроено:
#   * когда мост не нужен - вместо него открыт дешёвый "сторожевой" поток:
#     pw-cat проигрывает тишину (WAV) в тот же узел UAC2.  Микрофон при
#     этом НЕ захватывается, CPU почти не тратится (~70 мс за 20 с против
#     ~700 мс у моста), но по tstamp видно, начал ли Mac захват;
#   * tstamp пошёл -> останавливаем сторожевой поток и поднимаем мост;
#   * tstamp стоит 30 с подряд -> мост гасим, возвращаем сторожевой поток.
#
# Мост стартует не мгновенно (ждёт узлы PipeWire и выставляет уровни),
# поэтому первые 2-3 секунды захвата на Mac будут тишиной.

set -u
export XDG_RUNTIME_DIR=/run/user/1001
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus

SINK=alsa_output.platform-fe500000.usb.mono-fallback
STATUS=/proc/asound/UAC2Gadget/pcm0p/sub0/status
BRIDGE=zb-mic-uac2.service
SILENCE=/tmp/zb-silence.wav
FEEDER_PID="$XDG_RUNTIME_DIR/zb-mic-feeder.pid"

IDLE_LIMIT=30       # секунд без потребления, после которых мост гасится
NOSTREAM_LIMIT=20   # сколько ждать потока от моста, прежде чем считать его зависшим
GAP_LIMIT=15        # сколько ждать потока от сторожа, прежде чем перезапустить его
FEEDER_LIMIT=30     # сколько раз пытаться поднять сторож, прежде чем откатиться

gadget_ok() {
    ip link show usb0 >/dev/null 2>&1 || return 1
    pactl list short sinks 2>/dev/null | awk -v s="$SINK" '$2==s {f=1} END {exit !f}'
}

bridge_active() { systemctl --user is-active --quiet "$BRIDGE"; }

feeder_running() {
    [ -f "$FEEDER_PID" ] || return 1
    pgrep -x pw-cat >/dev/null 2>&1
}

gen_silence() {
    [ -s "$SILENCE" ] && return 0
    python3 - "$SILENCE" <<'PY'
import sys
import wave

path = sys.argv[1]
w = wave.open(path, "wb")
w.setnchannels(1)
w.setsampwidth(2)
w.setframerate(48000)
w.writeframes(b"\x00\x00" * (48000 * 300))
w.close()
PY
}

start_feeder() {
    feeder_running && return 0
    gen_silence || return 1
    (
        while true; do
            pw-cat -p --target "$SINK" "$SILENCE" >/dev/null 2>&1
            sleep 0.2
        done
    ) &
    echo $! > "$FEEDER_PID"
}

stop_feeder() {
    if [ -f "$FEEDER_PID" ]; then
        kill "$(cat "$FEEDER_PID")" 2>/dev/null
    fi
    pkill -x pw-cat 2>/dev/null
    rm -f "$FEEDER_PID"
}

stop_bridge() {
    systemctl --user stop "$BRIDGE" >/dev/null 2>&1 || true
    pkill -x pw-loopback 2>/dev/null || true
}

start_bridge() {
    systemctl --user start "$BRIDGE" >/dev/null 2>&1 || true
}

tstamp() {
    awk '/^tstamp/ {print $3; exit}' "$STATUS" 2>/dev/null
}

last_ts=""
idle=0
nostream=0
gap=0
no_feeder=0
feeder_broken=0

while true; do
    if ! gadget_ok; then
        stop_bridge
        stop_feeder
        last_ts=""
        idle=0
        nostream=0
        gap=0
        no_feeder=0
        sleep 2
        continue
    fi

    ts=$(tstamp)

    if [ -z "$ts" ]; then
        # Потока нет: либо мост ещё поднимается, либо нужен сторожевой поток.
        if bridge_active; then
            nostream=$((nostream + 1))
            if [ "$nostream" -ge "$NOSTREAM_LIMIT" ]; then
                stop_bridge
                nostream=0
                [ "$feeder_broken" = 0 ] && start_feeder
            fi
        elif feeder_running; then
            # Сторож работает, но поток в процессе перезапуска.
            gap=$((gap + 1))
            if [ "$gap" -ge "$GAP_LIMIT" ]; then
                stop_feeder
                start_feeder
                gap=0
            fi
        elif [ "$feeder_broken" = 0 ]; then
            start_feeder
            no_feeder=$((no_feeder + 1))
            if [ "$no_feeder" -ge "$FEEDER_LIMIT" ]; then
                # Сторож не поднимается - не оставляем Mac без микрофона.
                echo "сторожевой поток не запустился, включаю мост постоянно"
                stop_feeder
                feeder_broken=1
                start_bridge
            fi
        fi
        last_ts=""
        idle=0
        sleep 1
        continue
    fi

    nostream=0
    gap=0
    no_feeder=0

    if [ -n "$last_ts" ] && [ "$ts" != "$last_ts" ]; then
        # Mac забирает звук.
        idle=0
        if ! bridge_active; then
            stop_feeder
            start_bridge
        fi
    else
        idle=$((idle + 1))
        if bridge_active && [ "$idle" -ge "$IDLE_LIMIT" ]; then
            stop_bridge
            [ "$feeder_broken" = 0 ] && start_feeder
            idle=0
        fi
    fi

    last_ts="$ts"
    sleep 1
done
