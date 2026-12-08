#!/usr/bin/env python3
# ZB10S: замер времени открытия приложения через дерево доступности AT-SPI.
#
#   measure-app-start.py dump                  - показать, что сейчас в дереве
#   measure-app-start.py <команда> [N] [шаблон] - запустить N раз и напечатать
#                                                 время до появления окна
#
# Приложение считается открытым, когда в дереве доступности появляется новое
# приложение, чьё имя или заголовок окна содержит шаблон (по умолчанию -
# последний компонент команды).

import subprocess
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402


def apps():
    desktop = Atspi.get_desktop(0)
    out = []
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app is None:
            continue
        titles = []
        try:
            for j in range(app.get_child_count()):
                win = app.get_child_at_index(j)
                if win is not None:
                    titles.append(win.get_name() or "")
        except Exception:
            pass
        out.append((app.get_name() or "", titles))
    return out


def dump():
    for name, titles in apps():
        print(f"{name!r} окна={titles}")


def measure(cmd, pattern, timeout=45.0):
    before = {name for name, _ in apps()}
    t0 = time.time()
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    try:
        while time.time() - t0 < timeout:
            for name, titles in apps():
                if name in before:
                    continue
                haystack = " ".join([name] + titles).lower()
                if pattern in haystack:
                    return time.time() - t0
            time.sleep(0.05)
        return None
    finally:
        proc.terminate()
        try:
            proc.wait(3)
        except subprocess.TimeoutExpired:
            proc.kill()


def main():
    if len(sys.argv) < 2 or sys.argv[1] == "dump":
        dump()
        return 0
    cmd = sys.argv[1]
    runs = int(sys.argv[2]) if len(sys.argv) > 2 else 3
    pattern = (sys.argv[3] if len(sys.argv) > 3
               else cmd.rstrip("/").split("/")[-1]).lower()
    results = []
    for i in range(runs):
        elapsed = measure(cmd, pattern)
        results.append(elapsed)
        print(f"запуск {i + 1}: "
              + (f"{elapsed:.2f} с" if elapsed else "не дождался окна"),
              flush=True)
        time.sleep(1.5)
    ok = [r for r in results if r]
    if ok:
        print(f"среднее: {sum(ok) / len(ok):.2f} с, "
              f"лучшее: {min(ok):.2f} с, худшее: {max(ok):.2f} с")
    return 0


if __name__ == "__main__":
    sys.exit(main())
