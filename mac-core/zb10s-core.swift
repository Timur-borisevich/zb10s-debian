// zb10s-core.swift — монолит ZB10S-Mac-Core.app (bundle ID local.zb10s.core)
//
// 07.12.2026: управление мышью и клавиатурой (Deskflow) УДАЛЕНО полностью.
// Монолит теперь отвечает только за:
//   * модуль дисплея (UDP 9777): засыпание/пробуждение экрана планшета вместе
//     с дисплеями Mac;
//   * модуль пробуждения (9778 + hb): сторож USB-гаджета и heartbeat;
//   * модуль звука: возврат вывода на монитор, когда macOS уводит его на ZB10S;
//   * модуль Dock: главный дисплей.
//
// Сборка: swiftc -O -o zb10s-core zb10s-core.swift

import Foundation
import CoreGraphics
import AppKit
import ApplicationServices
import CoreAudio
import Network
import Darwin

// MARK: - настройки

let SCREEN_PORT: UInt16 = 9777        // экранный сторож планшета
let GUARD_PORT: UInt16 = 9778         // сторож USB-гаджета (только Wi-Fi)
let REPLY_PORT: UInt16 = 9779         // ответы планшета (hb <ip>)

let USB_HOST = "192.168.7.2"          // планшет по USB-сети (NCM)
let WIFI_BROADCAST = "192.168.0.255"  // широковещание Wi-Fi: доходит даже
                                      // если IP планшета сменился
let TABLET_WIFI_MAC = "fe:fd:fc:20:26:ea"
let USB_NET_PREFIX = "192.168.7."

let DEFAULT_LOG = "/Users/zbuser/Library/Logs/zb10s-core.log"

/// Размер нижнего AirPlay-дисплея = размер экрана клиента.
let GRID_W: Double = 1280
let GRID_H: Double = 800

var logPath = DEFAULT_LOG
var dryRun = false
/// Не слать ничего на планшет при старте (для тестов).
var noBroadcast = false

// MARK: - журнал

func timestamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f.string(from: Date())
}

final class Log {
    let path: String
    private let q = DispatchQueue(label: "zb10s.log")
    init(_ path: String) { self.path = path }
    /// Пишем только в stdout: launchd перенаправляет его в StandardOutPath.
    /// Собственная запись в файл давала дубликат каждой строки.
    func write(_ msg: String) {
        let line = "\(timestamp()) \(msg)\n"
        q.sync {
            print(line, terminator: "")
            fflush(stdout)
        }
    }
}

var log = Log(DEFAULT_LOG)

/// Таймеры держим глобально: DispatchSource перестаёт срабатывать,
/// если на него не остаётся ссылок.
var hbTimerRef: DispatchSourceTimer?
var audioTimerRef: DispatchSourceTimer?

// MARK: - дисплеи

struct Rect {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var minX: Double { x }
    var minY: Double { y }
    func contains(_ p: CGPoint) -> Bool {
        p.x >= x && p.x <= maxX && p.y >= y && p.y <= maxY
    }
}

func allDisplays() -> [(CGDirectDisplayID, Rect)] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    if count == 0 { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    var out: [(CGDirectDisplayID, Rect)] = []
    for d in ids {
        let b = CGDisplayBounds(d)
        out.append((d, Rect(x: b.origin.x, y: b.origin.y, w: b.width, h: b.height)))
    }
    return out
}

/// Объединение всех дисплеев.
func unionRect() -> Rect {
    let ds = allDisplays()
    guard !ds.isEmpty else { return Rect(x: 0, y: 0, w: 2560, h: 1440) }
    var minX = Double.greatestFiniteMagnitude, minY = Double.greatestFiniteMagnitude
    var maxX = -Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
    for (_, r) in ds {
        minX = min(minX, r.minX); minY = min(minY, r.minY)
        maxX = max(maxX, r.maxX); maxY = max(maxY, r.maxY)
    }
    return Rect(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
}

/// Нижний AirPlay-дисплей (1280x800): ищем не основной дисплей такого размера.
func airplayRect() -> Rect {
    let main = CGMainDisplayID()
    for (id, r) in allDisplays() where id != main && r.w == GRID_W && r.h == GRID_H {
        return r
    }
    for (id, r) in allDisplays() where id != main {
        return r
    }
    return Rect(x: 599, y: 1440, w: GRID_W, h: GRID_H)
}

/// ID дисплея-планшета ZB10S (AirPlay 1280x800, не встроенный и не главный).
func airplayDisplayID() -> CGDirectDisplayID? {
    let main = CGMainDisplayID()
    for (id, r) in allDisplays()
    where id != main && CGDisplayIsBuiltin(id) == 0 && r.w == GRID_W && r.h == GRID_H {
        return id
    }
    return nil
}

/// Спят ли СОБСТВЕННЫЕ дисплеи Mac.  Дисплей-планшет (AirPlay) не
/// учитывается: пока идёт трансляция, он не спит, и прежняя проверка
/// "спят все дисплеи" никогда не отправляла "off" - экран планшета
/// не гас вместе с Mac.  Теперь гаснет синхронно.
func ownDisplaysAsleep() -> Bool {
    let air = airplayDisplayID()
    let own = allDisplays().map { $0.0 }.filter { $0 != air }
    if own.isEmpty {
        // Спящий дисплей НЕ попадает в активный список.  Если список пуст -
        // спят все дисплеи Mac (и AirPlay-планшет тоже).  Раньше здесь
        // возвращалось false, и сигнал "off" не уходил никогда.
        return true
    }
    return own.allSatisfy { CGDisplayIsAsleep($0) != 0 }
}

/// Секунды с последнего события ввода в системе (мышь, клавиатура, тач).
func systemIdleSeconds() -> TimeInterval {
    return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .null)
}

/// Усыпить дисплей Mac принудительно.  macOS этого не делает, пока
/// подключён AirPlay-экран: AirPlayUIAgent держит PreventUserIdleDisplaySleep
/// ("disable user idle display sleep for AirPlay screen"), поэтому свой
/// дисплей горит вечно, а вместе с ним и планшет.
func requestDisplaySleep() {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    task.arguments = ["displaysleepnow"]
    do {
        try task.run()
    } catch {
        log.write("не удалось усыпить дисплей: \(error)")
    }
}

// MARK: - модули дисплея и пробуждения

/// IP планшета в Wi-Fi сети: планшет сообщает его в ответ на heartbeat.
var tabletWiFiIP: String?
let ipLock = NSLock()

func setTabletWiFiIP(_ ip: String) {
    ipLock.lock()
    let changed = tabletWiFiIP != ip
    tabletWiFiIP = ip
    ipLock.unlock()
    if changed { log.write("планшет доступен по Wi-Fi: \(ip)") }
}

func currentTabletWiFiIP() -> String? {
    ipLock.lock()
    defer { ipLock.unlock() }
    return tabletWiFiIP
}

func send(_ msg: String, host: String, port: UInt16) {
    guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
    let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
    conn.start(queue: .global(qos: .utility))
    let payload = Data(msg.utf8)
    conn.send(content: payload, completion: .contentProcessed { err in
        if let err = err {
            log.write("не отправил '\(msg)' на \(host):\(port) - \(err)")
        }
        conn.cancel()
    })
}

/// Широковещание: Network.framework не ставит SO_BROADCAST, поэтому шлём
/// через обычный BSD-сокет.
func sendBroadcast(_ msg: String, host: String, port: UInt16) {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    if fd < 0 { return }
    defer { close(fd) }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    var ipv4 = in_addr()
    if inet_pton(AF_INET, host, &ipv4) == 1 {
        addr.sin_addr = ipv4
        let payload = Array(msg.utf8)
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                sendto(fd, payload, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

/// Есть ли на Mac поднятый интерфейс USB-сети (en10 / 192.168.7.x).
func usbNetworkUp() -> Bool {
    var addrs: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addrs) == 0, let first = addrs else { return false }
    defer { freeifaddrs(addrs) }
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let cur = ptr {
        if let sa = cur.pointee.ifa_addr {
            var addr = sa.pointee
            if addr.sa_family == UInt8(AF_INET) {
                var sin = sockaddr_in()
                withUnsafeMutablePointer(to: &addr) { p in
                    withUnsafeMutablePointer(to: &sin) { sp in
                        UnsafeMutableRawPointer(sp).copyMemory(
                            from: UnsafeRawPointer(p),
                            byteCount: MemoryLayout<sockaddr_in>.size)
                    }
                }
                let ip = String(UInt32(bigEndian: sin.sin_addr.s_addr))
                if ip.hasPrefix(USB_NET_PREFIX) { return true }
            }
        }
        ptr = cur.pointee.ifa_next
    }
    return false
}

/// Wi-Fi адрес планшета по его MAC (в таблице ARP): не зависит от DHCP.
func tabletWifiAddress() -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
    p.arguments = ["-an"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    for line in text.split(separator: "\n") {
        if line.lowercased().contains(TABLET_WIFI_MAC) {
            if let open = line.firstIndex(of: "("), let close = line[open...].firstIndex(of: ")") {
                let ip = String(line[line.index(after: open)..<close])
                if ip.contains(".") { return ip }
            }
        }
    }
    return nil
}

func tabletIP() -> String? {
    currentTabletWiFiIP() ?? tabletWifiAddress()
}

/// Сигнал «дисплей проснулся / уснул» по всем путям: USB-сеть, Wi-Fi
/// широковещание и прямой IP планшета; на экранный сторож (9777) и на
/// сторож USB-гаджета (9778).
func broadcast(_ msg: String) {
    send(msg, host: USB_HOST, port: SCREEN_PORT)
    send(msg, host: USB_HOST, port: GUARD_PORT)
    sendBroadcast(msg, host: WIFI_BROADCAST, port: SCREEN_PORT)
    sendBroadcast(msg, host: WIFI_BROADCAST, port: GUARD_PORT)
    if let ip = tabletIP() {
        send(msg, host: ip, port: SCREEN_PORT)
        send(msg, host: ip, port: GUARD_PORT)
    }
    log.write("отправлено '\(msg)' на \(USB_HOST) и Wi-Fi (\(tabletIP() ?? "broadcast"))")
}

/// После пробуждения даём хосту время на перечисление и проверяем, поднялся
/// ли USB-интерфейс.  Одной проверки через 8 с мало: macOS после сна
/// переподключает USB-устройство не мгновенно, и лишняя просьба перепривязать
/// гаджет каждый раз дёргала планшет.  Проверяем трижды с шагом 8 с и только
/// после третьей неудачи просим перепривязку.
func checkUsbAfterWake() {
    DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
        for attempt in 1...3 {
            if usbNetworkUp() {
                log.write("USB-сеть на месте (проверка \(attempt)) - перепривязка не нужна")
                return
            }
            if attempt < 3 { Thread.sleep(forTimeInterval: 8) }
        }
        log.write("USB-сеть не поднялась после сна (3 проверки) - прошу планшет перепривязать гаджет")
        sendBroadcast("force", host: WIFI_BROADCAST, port: GUARD_PORT)
        send("force", host: USB_HOST, port: GUARD_PORT)
        if let ip = tabletIP() {
            send("force", host: ip, port: GUARD_PORT)
        }
    }
}

/// Heartbeat: Mac жив и доступен по Wi-Fi, даже когда USB-гаджет повис.
func heartbeat() {
    send("hb", host: USB_HOST, port: GUARD_PORT)
    sendBroadcast("hb", host: WIFI_BROADCAST, port: GUARD_PORT)
    if let ip = tabletIP() {
        send("hb", host: ip, port: GUARD_PORT)
    }
    // Страховка экрана: если сигнал "on" потерялся, сторож планшета
    // восстановит синхронизацию по этому heartbeat.  "off" не дублируем:
    // погасший по таймеру простоя экран не должен зажигаться обратно.
    if !ownDisplaysAsleep() {
        send("hb on", host: USB_HOST, port: SCREEN_PORT)
        sendBroadcast("hb on", host: WIFI_BROADCAST, port: SCREEN_PORT)
        if let ip = tabletIP() {
            send("hb on", host: ip, port: SCREEN_PORT)
        }
    }
}

func startReplyListener() {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    if fd < 0 { return }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = REPLY_PORT.bigEndian
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_addr.s_addr = INADDR_ANY
    let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0 else {
        log.write("ОШИБКА: порт \(REPLY_PORT) занят")
        close(fd)
        return
    }
    log.write("слушаю ответы планшета на UDP \(REPLY_PORT)")
    DispatchQueue.global(qos: .utility).async {
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { continue }
            let text = String(decoding: buf[0..<n], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("hb "), let ip = text.split(separator: " ").last {
                setTabletWiFiIP(String(ip))
            }
        }
    }
}

func startDisplayAndWake() {
    let nc = NSWorkspace.shared.notificationCenter
    nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil,
                   queue: .main) { _ in
        log.write("дисплей проснулся -> on")
        broadcast("on")
        checkUsbAfterWake()
    }
    nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil,
                   queue: .main) { _ in
        log.write("дисплей уснул -> off")
        broadcast("off")
    }
    let hbTimer = DispatchSource.makeTimerSource(queue: .global())
    hbTimer.schedule(deadline: .now() + 15, repeating: 15)
    hbTimer.setEventHandler { heartbeat() }
    hbTimer.resume()
    // Таймер обязательно держать в глобальной переменной: локальная
    // освобождается после выхода из функции, и события перестают приходить.
    hbTimerRef = hbTimer
}

/// Опрос состояния дисплеев: сигналы на планшет уходят по факту сна/пробуждения.
///
/// NSWorkspace.screensDidSleepNotification и screensDidWakeNotification у этого
/// LSUIElement-приложения не срабатывают (проверено: два цикла сна/пробуждения,
/// ноль записей в журнале), поэтому состояние читаем сами раз в секунду через
/// CGDisplayIsAsleep.  Учитываются только собственные дисплеи Mac:
/// дисплей-планшет (AirPlay) исключён, иначе во время трансляции
/// сигнал "off" не уходил бы никогда.
var displaysAsleep = false
/// Гасить дисплей Mac по простоу через столько секунд без ввода
/// (столько же, сколько pmset displaysleep 5).
/// ZB_IDLE_SLEEP=0 - принудительное гашение ВЫКЛЮЧЕНО: тогда экран
/// планшета гаснет по своему таймеру, а Mac и поток AirPlay живы.
let IDLE_SLEEP = Int(ProcessInfo.processInfo.environment["ZB_IDLE_SLEEP"] ?? "") ?? 300

func startDisplaySleepWatcher() {
    DispatchQueue.global(qos: .utility).async {
        var sleepRequested = false
        while true {
            let asleep = ownDisplaysAsleep()
            let idle = systemIdleSeconds()

            // Пока подключён AirPlay-экран, macOS не гасит свой дисплей по
            // простою.  Гасим сами - тогда Mac и планшет засыпают вместе.
            let forceSleep = ProcessInfo.processInfo.environment["ZB_FORCE_SLEEP"] == "1"
            if IDLE_SLEEP > 0 && !asleep && !sleepRequested && idle >= Double(IDLE_SLEEP)
                && (forceSleep || airplayDisplayID() != nil) {
                log.write("простой \(Int(idle)) с - гашу дисплей Mac (AirPlay не даёт macOS сделать это самому)")
                requestDisplaySleep()
                sleepRequested = true
            }
            if idle < 60 { sleepRequested = false }

            if asleep != displaysAsleep {
                displaysAsleep = asleep
                if asleep {
                    log.write("дисплеи Mac уснули -> off")
                    broadcast("off")
                } else {
                    log.write("дисплеи Mac проснулись -> on")
                    broadcast("on")
                    checkUsbAfterWake()
                }
            }
            usleep(1_000_000)
        }
    }
}

// MARK: - модуль Dock: назначение главного дисплея
//
// Задача: главным дисплеем должен быть Mac, чтобы Dock рисовался на нём.
// Никакого автоскрытия и никакого скрытия хрома: пользователю нужен рабочий
// Dock на Mac.
//
// Порядок: найти целевой дисплей (встроенный по CGDisplayIsBuiltin, иначе
// самый крупный не-AirPlay), назначить его главным через приватный
// CGSSetMainDisplay (dlsym), при неудаче - через displayplacer, и после
// успешного назначения перезапустить Dock.

var lastDockFix = Date.distantPast
let dockLock = NSLock()
var dockEnabled = true

func runTool(_ path: String, _ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    try? p.run()
    p.waitUntilExit()
}

// Окна Dock (layer 20): массив (origin.x, origin.y, w, h).
func dockWindows() -> [(x: Double, y: Double, w: Double, h: Double)] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    var out: [(x: Double, y: Double, w: Double, h: Double)] = []
    for w in list {
        guard let owner = w[kCGWindowOwnerName as String] as? String, owner == "Dock",
              let layer = w[kCGWindowLayer as String] as? Int, layer == 20,
              let b = w[kCGWindowBounds as String] as? [String: Any],
              let x = b["X"] as? Double, let y = b["Y"] as? Double,
              let width = b["Width"] as? Double, let height = b["Height"] as? Double else { continue }
        out.append((x: x, y: y, w: width, h: height))
    }
    return out
}

func dockDescribe() -> String {
    let ws = dockWindows()
    if ws.isEmpty { return "окно Dock не найдено" }
    return ws.map { "(\(Int($0.x)),\(Int($0.y)) \(Int($0.w))x\(Int($0.h)))" }.joined(separator: " ")
}

/// Целевой главный дисплей: встроенный (MacBook), иначе самый крупный
/// дисплей, который не является AirPlay-планшетом.
func mainDisplayTarget() -> CGDirectDisplayID? {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    guard count > 0 else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    for id in ids where CGDisplayIsBuiltin(id) != 0 { return id }
    let air = airplayRect()
    var best: CGDirectDisplayID? = nil
    var bestArea: Double = 0
    for id in ids {
        let b = CGDisplayBounds(id)
        if abs(b.origin.x - air.minX) < 2 && abs(b.origin.y - air.minY) < 2 { continue }
        let area = b.width * b.height
        if area > bestArea { bestArea = area; best = id }
    }
    return best
}

typealias FnSetMainDisplay = @convention(c) (CGDirectDisplayID) -> Int32

/// Назначить дисплей главным.  Возвращает описание результата.
func setMainDisplay(_ id: CGDirectDisplayID) -> (ok: Bool, how: String) {
    let rtld = UnsafeMutableRawPointer(bitPattern: -2)
    if let sym = rtld.flatMap({ dlsym($0, "CGSSetMainDisplay") }) {
        let fn = unsafeBitCast(sym, to: FnSetMainDisplay.self)
        let rc = fn(id)
        return (true, "CGSSetMainDisplay rc=\(rc)")
    }
    for path in ["/opt/homebrew/bin/displayplacer", "/usr/local/bin/displayplacer"] {
        if FileManager.default.isExecutableFile(atPath: path) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = ["id:\(id) main:true"]
            try? p.run()
            p.waitUntilExit()
            return (p.terminationStatus == 0, "displayplacer rc=\(p.terminationStatus)")
        }
    }
    return (false, "нечем назначить главный дисплей: символ CGSSetMainDisplay отсутствует, displayplacer не установлен")
}

func applyDockFix(reason: String) {
    guard dockEnabled else { return }
    dockLock.lock()
    if Date().timeIntervalSince(lastDockFix) < 3 {
        dockLock.unlock()
        return
    }
    lastDockFix = Date()
    dockLock.unlock()

    runTool("/usr/bin/defaults", ["write", "com.apple.dock", "orientation", "-string", "bottom"])

    guard let target = mainDisplayTarget() else {
        log.write("Dock: \(reason) - целевой дисплей не найден")
        return
    }
    let current = CGMainDisplayID()
    if target == current {
        log.write("Dock: \(reason) - главный дисплей уже \(target) (встроенный=\(CGDisplayIsBuiltin(target) != 0)), назначать не нужно; окна Dock: \(dockDescribe())")
        return
    }
    let res = setMainDisplay(target)
    log.write("Dock: \(reason) - назначаю главным дисплей \(target) (был \(current)): \(res.how)")
    if res.ok {
        runTool("/usr/bin/killall", ["Dock"])
        log.write("Dock: перезапущен после смены главного дисплея; окна: \(dockDescribe())")
    }
}

func startDockWatcher() {
    // Событие приходит и на начало, и на конец реконфигурации - повторы
    // гасит debounce в applyDockFix.
    CGDisplayRegisterReconfigurationCallback({ _, _, _ in
        applyDockFix(reason: "реконфигурация дисплеев")
    }, nil)
    applyDockFix(reason: "старт монолита")
}

// MARK: - модуль звука (CoreAudio)
//
// macOS при подключении ZB10S переключает вывод на него, а при отключении
// звук пропадает.  Запоминаем устройство вывода ДО подключения ZB10S и
// возвращаем его, когда ZB10S отключился или завис (isAlive = false).

let AUDIO_STATE = "/Users/zbuser/Library/Logs/zb10s-core.audio"
var audioEnabled = true

func audioAddr(_ selector: AudioObjectPropertySelector,
               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
               _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

func defaultOutputDevice() -> AudioDeviceID {
    var addr = audioAddr(kAudioHardwarePropertyDefaultOutputDevice)
    var id: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else {
        return 0
    }
    return id
}

func allAudioDevices() -> [AudioDeviceID] {
    var addr = audioAddr(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
          size > 0 else { return [] }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
        return []
    }
    return ids
}

func audioDeviceName(_ id: AudioDeviceID) -> String {
    var addr = audioAddr(kAudioObjectPropertyName)
    var size = UInt32(MemoryLayout<CFString>.size)
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(AudioObjectID(id), &addr, 0, nil, &size, raw) == noErr else {
        return ""
    }
    let cf = raw.assumingMemoryBound(to: CFString.self).pointee
    return cf as String
}

func audioDeviceAlive(_ id: AudioDeviceID) -> Bool {
    var addr = audioAddr(kAudioDevicePropertyDeviceIsAlive)
    var alive: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(id), &addr, 0, nil, &size, &alive) == noErr else { return false }
    return alive != 0
}

func audioDeviceHasOutput(_ id: AudioDeviceID) -> Bool {
    var addr = audioAddr(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeOutput)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(id), &addr, 0, nil, &size) == noErr, size > 0 else {
        return false
    }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 4)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(AudioObjectID(id), &addr, 0, nil, &size, raw) == noErr else { return false }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    var channels = 0
    for i in 0..<list.count { channels += Int(list[i].mNumberChannels) }
    return channels > 0
}

func setDefaultOutput(_ id: AudioDeviceID) -> Bool {
    var addr = audioAddr(kAudioHardwarePropertyDefaultOutputDevice)
    var v = id
    let size = UInt32(MemoryLayout<AudioDeviceID>.size)
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &v) == noErr
}

func loadPreferredAudio() -> String? {
    guard let s = try? String(contentsOfFile: AUDIO_STATE, encoding: .utf8) else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
}

func savePreferredAudio(_ name: String) {
    try? name.write(toFile: AUDIO_STATE, atomically: true, encoding: .utf8)
}

func audioTick() {
    guard audioEnabled else { return }
    let outputs = allAudioDevices().filter { audioDeviceHasOutput($0) }
    let def = defaultOutputDevice()
    let defName = audioDeviceName(def)
    let zb = outputs.first { audioDeviceName($0).contains("ZB10S") }

    // ЗАПОМИНАЕМ «настоящее» устройство: последний вывод, который не ZB10S.
    // Опрос идёт раз в 2 секунды, поэтому к моменту, когда macOS сама
    // переключит вывод на ZB10S, у нас уже есть то, что было до него -
    // наушники, колонки, монитор, что угодно.
    if !defName.isEmpty && !defName.contains("ZB10S") && audioDeviceAlive(def) {
        if loadPreferredAudio() != defName {
            savePreferredAudio(defName)
            log.write("звук: запомнил предпочтительный вывод '\(defName)'")
        }
    }

    // ВОЗВРАЩАЕМ, когда вывод ушёл на ZB10S (подключился гаджет или
    // появился AirPlay) либо когда текущее устройство умерло/пропало.
    let onZB = defName.contains("ZB10S")
    let broken = !audioDeviceAlive(def)
    guard onZB || broken else { return }

    var target: AudioDeviceID? = nil
    var targetName = ""

    if let pref = loadPreferredAudio(),
       let dev = outputs.first(where: { audioDeviceName($0) == pref && $0 != zb }) {
        target = dev
        targetName = pref
    } else if let dev = outputs.first(where: { !audioDeviceName($0).contains("ZB10S") }) {
        // Предпочтительное устройство не сохранилось или исчезло -
        // берём первое попавшееся не-ZB10S, чтобы звук не пропал совсем.
        target = dev
        targetName = audioDeviceName(dev)
        log.write("звук: предпочтительное устройство недоступно, беру '\(targetName)'")
    }

    guard let t = target else {
        log.write("звук: вывод '\(defName)' недоступен, подходящей замены нет")
        return
    }
    if setDefaultOutput(t) {
        log.write("звук: вывод возвращён на '\(targetName)' (был '\(defName)')")
    } else {
        log.write("звук: не удалось вернуть вывод на '\(targetName)'")
    }
}

func startAudioWatcher() {
    // Мгновенная реакция на смену устройства вывода: при подключении AirPlay
    // macOS сама переключает вывод на ZB10S, и звук уходит на планшет
    // (короткий писк на его динамике).  Опрос раз в 2 секунды давал окно до
    // 25 секунд - теперь вывод возвращается сразу по уведомлению.
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    let status = AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.global()) { _, _ in
        audioTick()
    }
    log.write("звук: слушатель смены вывода \(status == noErr ? "подключён" : "не подключён (\(status))")")

    let t = DispatchSource.makeTimerSource(queue: .global())
    t.schedule(deadline: .now() + 1, repeating: 1)
    t.setEventHandler { audioTick() }
    t.resume()
    // Держим в глобальной переменной - иначе таймер освобождается и
    // опрос звука молча прекращается (проверено 07.12.2026).
    audioTimerRef = t
    audioTick()
}

// MARK: - main

let args = CommandLine.arguments
var i = 1
while i < args.count {
    switch args[i] {
    case "--log": logPath = args[i + 1]; i += 2
    case "--dry-run": dryRun = true; i += 1
    case "--no-broadcast": noBroadcast = true; i += 1
    case "--no-dock": dockEnabled = false; i += 1
    case "--no-audio": audioEnabled = false; i += 1
    case "--check-trust":
        // 0 - доверие Accessibility есть, 1 - нет
        exit(AXIsProcessTrusted() ? 0 : 1)
    default: i += 1
    }
}
log = Log(logPath)

let union = unionRect()
let air = airplayRect()
let trusted = AXIsProcessTrusted()
log.write("старт ZB10S-Mac-Core")
log.write("объединение дисплеев = \(Int(union.minX)),\(Int(union.minY)) \(Int(union.w))x\(Int(union.h))")
log.write("нижний AirPlay-дисплей = \(Int(air.minX)),\(Int(air.minY)) \(Int(air.w))x\(Int(air.h))")
log.write("доверие Accessibility = \(trusted ? "есть" : "НЕТ - курсор двигать нельзя")")
if dryRun { log.write("РЕЖИМ dry-run: события ввода не постятся") }

startReplyListener()
startDisplayAndWake()
startDisplaySleepWatcher()
startDockWatcher()
startAudioWatcher()

if noBroadcast {
    log.write("РЕЖИМ --no-broadcast: на планшет ничего не отправляется")
} else {
    broadcast(ownDisplaysAsleep() ? "off" : "on")
    heartbeat()
}

let run = RunLoop.main
while true {
    run.run(mode: .default, before: Date().addingTimeInterval(5))
}
