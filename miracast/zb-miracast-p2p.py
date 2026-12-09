#!/usr/bin/python3
# ZB10S: приём Miracast через Wi-Fi Direct (Android: Honor «Беспроводная
# проекция», Samsung Smart View, Xiaomi и т.п.).
#
# Служба только устанавливает прямое Wi-Fi-соединение с телефоном.  Само
# видео принимает AirShow (его MiracastHandler: RTSP M1-M7, mppvideodec ->
# waylandsink): служба передаёт ему адрес телефона через 127.0.0.1:7252.
#
#   1. Через wpa_supplicant (p2p-dev-wlan0) объявляем планшет Miracast-экраном
#      «ZB10S» (WFD-подэлемент 0: основной приёмник, сессия доступна, RTSP 7236)
#      и слушаем поиск.  Обычный Wi-Fi (wlan0) не трогаем.
#   2. Телефон подключается кнопкой (PBC) - принимаем, телефон становится
#      владельцем группы (go_intent=0), планшет получает адрес по DHCP.
#   3. Адрес телефона = шлюз группы, порт RTSP - из WFD-данных телефона.
#      Говорим AirShow «P2P <ip> <port> <имя>»; он отвечает END, когда сессия
#      кончилась - разбираем группу и снова ждём.
import os, re, signal, socket, subprocess, sys, threading, time

IFACE = "p2p-dev-wlan0"
NAME = os.environ.get("ZB_MIRACAST_NAME", "ZB10S")
CTL = ("127.0.0.1", 7252)
RUN = "/run/zb-miracast"
# подэлемент 0 (Device Information): тип 0x0011 = основной приёмник +
# сессия доступна; RTSP-порт 0x1c44 = 7236; пропускная способность 50 Мбит/с
WFD_DEVINFO = "000600111c440032"

def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)

def wpa(*args, iface=IFACE):
    r = subprocess.run(["wpa_cli", "-i", iface, *args], capture_output=True, text=True)
    out = r.stdout.strip()
    if out not in ("OK", "") and not args[0].startswith(("p2p_peer", "status", "get")):
        log("wpa_cli", *args, "->", out[:80])
    return out

# NetworkManager 1.52 при появлении P2P-группы, которую создал не он, сразу
# снимает её интерфейс (D-Bus RemoveInterface в wpa_supplicant) - даже если
# P2P-интерфейсы у него в unmanaged-devices.  Пока служба работает, запрещаем
# вызов RemoveInterface по D-Bus (нам он не нужен: группами управляем через
# сокет wpa_supplicant).  На остановке запрет снимается.
DBUS_DENY = "/etc/dbus-1/system.d/zz-zb-miracast-deny.conf"

def dbus_reload():
    subprocess.run(["dbus-send", "--system", "--type=method_call",
                    "--dest=org.freedesktop.DBus", "/org/freedesktop/DBus",
                    "org.freedesktop.DBus.ReloadConfig"])

def nm_guard(on):
    if on:
        with open(DBUS_DENY, "w") as f:
            f.write('<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"\n'
                    ' "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">\n'
                    '<!-- ZB10S zb-miracast-p2p: временно, пока работает приём Miracast -->\n'
                    '<busconfig>\n  <policy context="mandatory">\n'
                    '    <deny send_destination="fi.w1.wpa_supplicant1"\n'
                    '          send_interface="fi.w1.wpa_supplicant1" send_member="RemoveInterface"/>\n'
                    '  </policy>\n</busconfig>\n')
    else:
        try: os.remove(DBUS_DENY)
        except OSError: return
    dbus_reload()

def setup():
    nm_guard(True)
    wpa("set", "device_name", NAME)
    wpa("set", "device_type", "7-0050F204-1")      # Display / Television
    wpa("set", "config_methods", "virtual_push_button physical_display keypad")
    wpa("set", "wifi_display", "1")
    # телефон повторно зовёт в уже знакомую (persistent) группу - соглашаться
    wpa("set", "persistent_reconnect", "1")
    wpa("wfd_subelem_set", "0", WFD_DEVINFO)
    listen()

def drop_stale():
    # Драйвер skw допускает только одну P2P-группу (#{P2P-client,GO} <= 1).
    # Если группу разорвали снаружи (NetworkManager), её интерфейс остаётся
    # в ядре и занимает слот - следующая группа не может даже пройти
    # 802.11-аутентификацию.  Удаляем такие хвосты, когда группы нет.
    active = wpa("interface", iface=IFACE)
    for i in groups():
        if i not in active:
            subprocess.run(["iw", "dev", i, "del"])
            log("удалён зависший интерфейс", i)

def listen():
    drop_stale()
    wpa("p2p_listen")

def cleanup(*_):
    log("останов: снимаю объявление Miracast")
    for g in groups():
        wpa("p2p_group_remove", g)
    wpa("p2p_stop_find")
    wpa("wfd_subelem_set", "0", "")
    wpa("set", "wifi_display", "0")
    nm_guard(False)
    sys.exit(0)

def groups():
    try:
        return [i for i in os.listdir("/sys/class/net") if i.startswith("p2p-wlan")]
    except OSError:
        return []

def peer_rtsp_port(addr):
    info = wpa("p2p_peer", addr)
    m = re.search(r"^wfd_subelems=([0-9a-fA-F]+)", info, re.M)
    name = re.search(r"^device_name=(.*)$", info, re.M)
    port = 7236
    if m:
        h = m.group(1)
        # подэлемент 0: id(1) len(2) devinfo(2) port(2) ...
        if h[:2] == "00" and len(h) >= 14:
            port = int(h[10:14], 16) or 7236
    return port, (name.group(1).strip() if name else "Android")

def dhcp(ifname):
    os.makedirs(RUN, exist_ok=True)
    script = f"{RUN}/udhcpc.sh"
    with open(script, "w") as f:
        f.write('#!/bin/sh\ncase "$1" in bound|renew)\n'
                '  ip addr flush dev "$interface"\n'
                '  ip addr add "$ip/${mask:-24}" dev "$interface"\n'
                f'  echo "$router" > {RUN}/router ;;\nesac\n')
    os.chmod(script, 0o755)
    try: os.remove(f"{RUN}/router")
    except OSError: pass
    r = subprocess.run(["busybox", "udhcpc", "-i", ifname, "-n", "-q", "-f",
                        "-t", "8", "-T", "2", "-s", script],
                       capture_output=True, text=True, timeout=40)
    try:
        return open(f"{RUN}/router").read().split()[0]
    except (OSError, IndexError):
        log("DHCP не дал адрес шлюза:", r.stdout[-200:], r.stderr[-200:])
        return None

session = {"peer": None, "port": 7236, "name": "Android", "ctl": None}

def start_session(ifname, role, go_addr):
    if role != "client":
        log("планшет стал владельцем группы - не поддерживается, разбираю группу")
        wpa("p2p_group_remove", ifname); listen(); return
    ip = dhcp(ifname)
    if not ip:
        wpa("p2p_group_remove", ifname); listen(); return
    port, name = session["port"], session["name"]
    log(f"группа {ifname}: телефон {ip}:{port} «{name}», передаю AirShow")
    try:
        s = socket.create_connection(CTL, timeout=5)
        s.sendall(f"P2P {ip} {port} {name}\n".encode())
        s.settimeout(None)
        session["ctl"] = s
        ans = s.recv(64).decode().strip()
        if ans != "OK":
            log("AirShow ответил:", ans or "ничего")
            s.close(); session["ctl"] = None
            wpa("p2p_group_remove", ifname); listen(); return
        threading.Thread(target=wait_end, args=(s, ifname), daemon=True).start()
    except OSError as e:
        log("AirShow не отвечает на 7252:", e)
        wpa("p2p_group_remove", ifname); listen()

def wait_end(s, ifname):
    try:
        while True:
            d = s.recv(64)
            if not d or b"END" in d:
                break
    except OSError:
        pass
    log("сессия закончилась - разбираю группу", ifname)
    if session["ctl"] is s:
        session["ctl"] = None
    try: s.close()
    except OSError: pass
    if ifname in groups():
        wpa("p2p_group_remove", ifname)
    listen()

def on_event(line):
    m = re.search(r"<\d>(\S+)(.*)", line)
    if not m: return
    ev, rest = m.group(1), m.group(2)
    if ev == "P2P-INVITATION-RECEIVED":
        # повторное подключение знакомого телефона: вернуться в его
        # persistent-группу, а не начинать новые переговоры (иначе телефон-GO
        # ждёт старый ключ, и аутентификация не проходит)
        sa = re.search(r"sa=(\S+)", rest)
        pid = re.search(r"persistent=(\d+)", rest)
        addr = sa.group(1) if sa else ""
        if session["ctl"] is not None:
            log(ev, addr, "- занято другой сессией"); return
        session["port"], session["name"] = peer_rtsp_port(addr)
        if pid:
            log(f"приглашение от {addr} «{session['name']}» в группу {pid.group(1)} -> возвращаюсь в неё")
            wpa("p2p_group_add", f"persistent={pid.group(1)}")
        else:
            log(f"приглашение от {addr} без persistent -> подключаюсь заново")
            wpa("p2p_connect", addr, "pbc", "go_intent=0")
        return
    if ev in ("P2P-PROV-DISC-PBC-REQ", "P2P-GO-NEG-REQUEST"):
        addr = rest.split()[0] if rest.split() else ""
        if session["ctl"] is not None:
            log(ev, addr, "- занято другой сессией"); return
        session["port"], session["name"] = peer_rtsp_port(addr)
        log(f"{ev} от {addr} «{session['name']}» -> принимаю")
        out = wpa("p2p_connect", addr, "pbc", "go_intent=0")
        if out not in ("OK", ""):
            wpa("p2p_connect", addr, "pbc")
    elif ev == "P2P-GROUP-STARTED":
        parts = rest.split()
        ifname, role = parts[0], parts[1]
        go = re.search(r"go_dev_addr=(\S+)", rest)
        threading.Thread(target=start_session, args=(ifname, role, go and go.group(1)), daemon=True).start()
    elif ev == "P2P-GROUP-REMOVED":
        log("группа удалена:", rest.strip()[:60])
        s = session["ctl"]
        if s:
            try: s.close()
            except OSError: pass
            session["ctl"] = None
        listen()
    elif ev in ("P2P-GO-NEG-FAILURE", "P2P-GROUP-FORMATION-FAILURE"):
        log(ev, rest.strip()[:80]); listen()

def main():
    signal.signal(signal.SIGTERM, cleanup)
    signal.signal(signal.SIGINT, cleanup)
    for _ in range(30):
        if os.path.exists(f"/run/wpa_supplicant/{IFACE}"): break
        time.sleep(2)
    setup()
    log(f"Miracast-экран «{NAME}» объявлен через {IFACE}, жду телефон")
    # События - напрямую с управляющего сокета wpa_supplicant (ATTACH).
    # Интерактивный wpa_cli через канал wpa_supplicant отключал как
    # «монитор, который не принимает сообщения», и события терялись.
    path = f"/tmp/zb-miracast-ev-{os.getpid()}"
    try: os.remove(path)
    except OSError: pass
    ev = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    ev.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
    ev.bind(path)
    ev.connect(f"/run/wpa_supplicant/{IFACE}")
    ev.send(b"ATTACH")
    def keep():
        while True:
            time.sleep(120)
            if session["ctl"] is None and not groups():
                listen()   # wpa_supplicant мог прекратить прослушивание
    threading.Thread(target=keep, daemon=True).start()
    ev.settimeout(30)
    while True:
        try:
            msg = ev.recv(4096).decode(errors="replace")
        except socket.timeout:
            try: ev.send(b"PING")
            except OSError: log("сокет wpa_supplicant закрыт"); sys.exit(1)
            continue
        if "P2P-" in msg:
            try: on_event(msg.strip())
            except Exception as e: log("ошибка обработки события:", e, msg[:80])

if __name__ == "__main__":
    main()
