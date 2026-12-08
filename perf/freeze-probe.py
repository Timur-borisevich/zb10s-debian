#!/usr/bin/env python3
# ZB10S: зонд микрофризов оболочки.
# Запускается от root. Ничего не меняет в системе, кроме временного
# виртуального устройства клавиатуры в /dev/uinput (нужно, чтобы открыть
# обзор Activities без доступа к экрану).
#
# Что меряем (точных счётчиков дропов нет: CRC драйвером не поддерживается,
# perf не установлен):
#   vblank  - частота прерываний vop (должна быть ~60/с на панели 60 Гц)
#   shell   - загрузка главного потока gnome-shell
#   atspi   - загрузка at-spi2-registryd + at-spi-bus-launcher
#   gpu     - частота и load из devfreq
#   flips   - смена fb активной плоскости (примерная частота кадров композитора)
import fcntl, os, re, struct, sys, time

SAMPLE = 0.05          # шаг опроса, с
IDLE = 1.5             # сколько ждать до нажатия
AFTER = 3.5            # сколько писать после нажатия
GPU = "/sys/class/devfreq/ff320000.gpu"
STATE = "/sys/kernel/debug/dri/1/state"

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502
EV_SYN, EV_KEY = 0x00, 0x01
SYN_REPORT = 0
KEY_LEFTMETA = 125


def find_pid(pattern):
    out = []
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            with open("/proc/%s/cmdline" % d, "rb") as f:
                cmd = f.read().replace(b"\0", b" ").decode("utf-8", "replace")
        except OSError:
            continue
        if pattern in cmd:
            out.append(int(d))
    return out


def cpu_ticks(pid):
    try:
        with open("/proc/%d/stat" % pid) as f:
            parts = f.read().rsplit(")", 1)[1].split()
        # поля после comm: state(0) ... utime=11, stime=12 (относительно task)
        return int(parts[11]) + int(parts[12])
    except (OSError, IndexError, ValueError):
        return None


def vop_irqs():
    try:
        with open("/proc/interrupts") as f:
            for line in f:
                if "ff400000.vop" in line:
                    return sum(int(x) for x in line.split()[1:5])
    except OSError:
        pass
    return None


def gpu_sample():
    freq = load = None
    try:
        with open(GPU + "/cur_freq") as f:
            freq = int(f.read().strip()) // 1000000
    except (OSError, ValueError):
        pass
    try:
        with open(GPU + "/load") as f:
            load = int(f.read().strip().split("@")[0])
    except (OSError, ValueError):
        pass
    return freq, load


def active_fb():
    try:
        with open(STATE) as f:
            txt = f.read()
    except OSError:
        return None
    m = re.search(r"plane\[\d+\]: Esmart0-win0.*?fb=(\d+)", txt, re.S)
    return int(m.group(1)) if m else None


def uinput_open():
    """Создать виртуальную клавиатуру (без нажатий)."""
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_SYN)
    fcntl.ioctl(fd, UI_SET_KEYBIT, KEY_LEFTMETA)
    dev = struct.pack("80sHHHHI", b"zb-probe-keyboard", 0x03, 0x1234, 0x5678, 1, 0)
    dev += b"\0" * 1024
    os.write(fd, dev)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    time.sleep(1.0)  # дать libinput/udev подхватить устройство
    return fd


def press_super(fd):
    """Нажать и отпустить Super - оболочка открывает обзор Activities."""
    def emit(ev, code, val):
        os.write(fd, struct.pack("llHHi", 0, 0, ev, code, val))

    emit(EV_KEY, KEY_LEFTMETA, 1)
    emit(EV_SYN, SYN_REPORT, 0)
    time.sleep(0.08)
    emit(EV_KEY, KEY_LEFTMETA, 0)
    emit(EV_SYN, SYN_REPORT, 0)


def close_uinput(fd):
    try:
        fcntl.ioctl(fd, UI_DEV_DESTROY)
    except OSError:
        pass
    os.close(fd)


def main():
    shell = find_pid("gnome-shell")
    shell = [p for p in shell if "gnome-shell" in open("/proc/%d/cmdline" % p, "rb").read().decode("utf-8", "replace")]
    if not shell:
        print("НЕ НАЙДЕН gnome-shell")
        return 1
    spid = shell[0]
    atspi = find_pid("at-spi2-registryd") + find_pid("at-spi-bus-launcher")

    print("gnome-shell pid=%d, at-spi pid=%s" % (spid, atspi))

    rows = []
    fd = uinput_open()
    t0 = time.time()
    triggered = False
    last_fb = active_fb()
    flips = 0
    flip_marks = []

    while True:
        t = time.time() - t0
        if not triggered and t >= IDLE:
            press_super(fd)
            triggered = True
        v = vop_irqs()
        s = cpu_ticks(spid)
        a = [cpu_ticks(p) for p in atspi]
        g = gpu_sample()
        fb = active_fb()
        if fb is not None and last_fb is not None and fb != last_fb:
            flips += 1
            flip_marks.append(round(t, 3))
        if fb is not None:
            last_fb = fb
        rows.append((t, v, s, a, g, fb))
        if t >= IDLE + AFTER:
            break
        time.sleep(SAMPLE)

    close_uinput(fd)

    # --- разбор ---
    def seg(lo, hi):
        return [r for r in rows if lo <= r[0] <= hi]

    idle = seg(0, IDLE)
    anim = seg(IDLE, IDLE + AFTER)

    def rate(rows_, idx, sub):
        if len(rows_) < 2:
            return None
        a_, b_ = rows_[0], rows_[-1]
        dt = b_[0] - a_[0]
        if dt <= 0:
            return None
        if idx == 3:
            return [(b_[3][i] - a_[3][i]) / 100.0 / dt * 100 for i in range(len(a_[3]))]
        return (b_[idx] - a_[idx]) / dt

    print("\n=== vblank (прерывания vop в секунду) ===")
    print("покой:  %s" % (rate(idle, 1, 0)))
    print("анимация: %s" % (rate(anim, 1, 0)))

    print("\n=== главный поток gnome-shell, %% CPU ===")
    print("покой:  %.1f" % rate(idle, 2, 0))
    print("анимация: %.1f" % rate(anim, 2, 0))

    print("\n=== AT-SPI, %% CPU (registryd, bus-launcher) ===")
    print("покой:  %s" % ["%.1f" % x for x in (rate(idle, 3, 0) or [])])
    print("анимация: %s" % ["%.1f" % x for x in (rate(anim, 3, 0) or [])])

    print("\n=== GPU ===")
    for name, part in (("покой", idle), ("анимация", anim)):
        freqs = [r[4][0] for r in part if r[4][0]]
        loads = [r[4][1] for r in part if r[4][1] is not None]
        if freqs:
            hist = {}
            for f in freqs:
                hist[f] = hist.get(f, 0) + 1
            print("%s: частоты %s, load ср. %.0f%%, макс %d%%" % (
                name, dict(sorted(hist.items())),
                sum(loads) / len(loads) if loads else -1, max(loads) if loads else -1))

    print("\n=== переключения буфера (fb) ===")
    print("всего: %d за %.1f с" % (flips, rows[-1][0]))
    print("в покое: %d, в анимации: %d" % (
        sum(1 for m in flip_marks if m < IDLE),
        sum(1 for m in flip_marks if m >= IDLE)))
    if flip_marks:
        gaps = [round(b - a, 3) for a, b in zip(flip_marks, flip_marks[1:])]
        big = [g for g in gaps if g > 0.05]
        print("макс. пауза между кадрами: %.3f с" % (max(gaps) if gaps else 0))
        print("пауз >50 мс: %d" % len(big))
    return 0


if __name__ == "__main__":
    sys.exit(main())
