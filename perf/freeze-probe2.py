#!/usr/bin/env python3
# ZB10S: зонд микрофризов, проход 2.
# Добавляет к первому зонду: загрузку по ядрам CPU, таймлайн частоты GPU
# (задержка разгона после нажатия), скорость заданий GPU (panfrost-job IRQ),
# признаки программного растеризатора у gnome-shell.
import fcntl, os, re, struct, sys, time

SAMPLE = 0.02
IDLE = 1.5
AFTER = 3.0
GPU = "/sys/class/devfreq/ff320000.gpu"

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502
EV_SYN, EV_KEY = 0x00, 0x01
KEY_LEFTMETA = 125


def find_pid(pattern):
    for d in sorted(os.listdir("/proc")):
        if not d.isdigit():
            continue
        try:
            with open("/proc/%s/cmdline" % d, "rb") as f:
                cmd = f.read().replace(b"\0", b" ").decode("utf-8", "replace")
        except OSError:
            continue
        if pattern in cmd and "python" not in cmd:
            return int(d)
    return None


def read_int(path):
    try:
        with open(path) as f:
            return int(f.read().strip())
    except (OSError, ValueError):
        return None


def cpu_ticks(pid):
    try:
        with open("/proc/%d/stat" % pid) as f:
            parts = f.read().rsplit(")", 1)[1].split()
        return int(parts[11]) + int(parts[12])
    except (OSError, IndexError, ValueError):
        return None


def per_core():
    out = []
    try:
        with open("/proc/stat") as f:
            for line in f:
                if line.startswith("cpu") and line[3].isdigit():
                    p = line.split()
                    vals = [int(x) for x in p[1:]]
                    idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
                    out.append((sum(vals), idle))
    except OSError:
        pass
    return out


def irq(substr):
    try:
        with open("/proc/interrupts") as f:
            for line in f:
                if substr in line:
                    return sum(int(x) for x in line.split()[1:5])
    except OSError:
        pass
    return None


def gpu_freq():
    v = read_int(GPU + "/cur_freq")
    return v // 1000000 if v else None


def gpu_load():
    try:
        with open(GPU + "/load") as f:
            return int(f.read().strip().split("@")[0])
    except (OSError, ValueError):
        return None


def uinput_open():
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_SYN)
    fcntl.ioctl(fd, UI_SET_KEYBIT, KEY_LEFTMETA)
    dev = struct.pack("80sHHHHI", b"zb-probe-keyboard", 0x03, 0x1234, 0x5678, 1, 0)
    dev += b"\0" * 1024
    os.write(fd, dev)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    time.sleep(1.0)
    return fd


def press_super(fd):
    def emit(ev, code, val):
        os.write(fd, struct.pack("llHHi", 0, 0, ev, code, val))
    emit(EV_KEY, KEY_LEFTMETA, 1)
    emit(EV_SYN, 0, 0)
    time.sleep(0.08)
    emit(EV_KEY, KEY_LEFTMETA, 0)
    emit(EV_SYN, 0, 0)


def main():
    spid = find_pid("gnome-shell")
    if not spid:
        print("НЕ НАЙДЕН gnome-shell")
        return 1

    # --- признаки программного растеризатора ---
    libs = set()
    try:
        with open("/proc/%d/maps" % spid) as f:
            for line in f:
                if ".so" in line and any(k in line for k in
                                        ("GL", "EGL", "gallium", "llvmpipe", "swrast", "panfrost", "dri")):
                    libs.add(line.split()[-1])
    except OSError:
        pass
    print("=== GL-библиотеки gnome-shell ===")
    for l in sorted(libs):
        print("  " + l)

    fd = uinput_open()
    t0 = time.time()
    rows = []
    triggered = False
    while True:
        t = time.time() - t0
        if not triggered and t >= IDLE:
            press_super(fd)
            triggered = True
        rows.append({
            "t": t,
            "shell": cpu_ticks(spid),
            "cores": per_core(),
            "job": irq("panfrost-job"),
            "vop": irq("ff400000.vop"),
            "freq": gpu_freq(),
            "load": gpu_load(),
        })
        if t >= IDLE + AFTER:
            break
        time.sleep(SAMPLE)
    try:
        fcntl.ioctl(fd, UI_DEV_DESTROY)
    except OSError:
        pass
    os.close(fd)

    idle = [r for r in rows if r["t"] < IDLE]
    anim = [r for r in rows if r["t"] >= IDLE]

    def delta(rows_, key):
        if len(rows_) < 2:
            return None
        a, b = rows_[0], rows_[-1]
        dt = b["t"] - a["t"]
        if dt <= 0 or a[key] is None or b[key] is None:
            return None
        return (b[key] - a[key]) / dt

    print("\n=== прерывания в секунду ===")
    for key, name in (("vop", "vop (vblank+iommu)"), ("job", "panfrost-job")):
        print("%-18s покой %6.1f | анимация %6.1f" % (
            name, delta(idle, key) or 0, delta(anim, key) or 0))

    print("\n=== загрузка ядер CPU, %% ===")
    def cores_busy(rows_):
        if len(rows_) < 2:
            return []
        a, b = rows_[0]["cores"], rows_[-1]["cores"]
        out = []
        for (ta, ia), (tb, ib) in zip(a, b):
            dt = tb - ta
            out.append(0.0 if dt <= 0 else (1 - (ib - ia) / dt) * 100)
        return out
    print("покой:    " + " ".join("%5.1f" % x for x in cores_busy(idle)))
    print("анимация: " + " ".join("%5.1f" % x for x in cores_busy(anim)))

    print("\n=== главный поток gnome-shell, %% CPU ===")
    print("покой %.1f | анимация %.1f" % (delta(idle, "shell") or 0, delta(anim, "shell") or 0))

    print("\n=== таймлайн частоты GPU (после нажатия Super) ===")
    prev = None
    events = []
    for r in rows:
        if r["freq"] != prev:
            events.append((round(r["t"] - IDLE, 3), r["freq"]))
            prev = r["freq"]
    print("  t относительно нажатия -> МГц:")
    for t, f in events[:40]:
        print("   %+6.2f с  %s" % (t, f))
    loads = [r["load"] for r in anim if r["load"] is not None]
    if loads:
        print("  load в анимации: ср %.0f%%, макс %d%%" % (sum(loads) / len(loads), max(loads)))
    first_hi = next((r["t"] - IDLE for r in anim if r["freq"] and r["freq"] > 300), None)
    print("  первый подъём выше 300 МГц: %s" % (
        "%.2f с" % first_hi if first_hi is not None else "НЕ БЫЛО"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
