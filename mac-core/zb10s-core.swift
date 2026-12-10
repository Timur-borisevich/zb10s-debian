// zb10s-core.swift — ZB10S-Mac-Core.app (bundle ID local.zb10s.core), версия 2 (09.12.2026)
//
// ЕДИНСТВЕННЫЙ компонент ZB10S на Mac (+ LaunchAgent local.zb10s.core).
//
// Принцип: ядро активно ТОЛЬКО пока есть USB-линк с планшетом (на Mac есть
// адрес 192.168.7.x, планшет 192.168.7.2).  Линк отслеживается событиями
// SystemConfiguration (без опроса).  Без планшета ядро ничего не опрашивает,
// не держит перехват ввода и никуда ничего не шлёт - только ждёт события.
//
// Звук: при подключении AirPlay macOS сама переводит вывод на ZB10S, и звук
// Mac пропадает.  Ядро возвращает вывод на последнее устройство, которое
// было до ZB10S (модуль звука ниже).  Dock, другие мониторы, Bluetooth и
// камеры ядро не трогает.
//
// Модули (работают только при активном линке):
//   * треугольник управления: главный экран Mac / стол №1 планшета (AirPlay,
//     второй дисплей Mac) / столы №2+ (Linux через uinput демона zb-link);
//   * синхронизация сна дисплеев (UDP 9777 "on"/"off") и heartbeat сторожу
//     USB-гаджета (UDP 9778 "hb");
//   * метрики Mac для планшета (раз в 3 с): память, диски, сеть,
//     вентилятор и температуры (SMC, без sudo);
//   * пульт в строке меню: режим ввода, камера фронт/тыл, статусы.
//
// Сборка:  swiftc -O -o zb10s-core zb10s-core.swift

import AppKit
import CoreAudio
import AudioToolbox
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import SystemConfiguration

// MARK: - настройки

let TABLET = "192.168.7.2"
let USB_PREFIX = "192.168.7."
let LINK_PORT: UInt16 = 24806      // zb-link на планшете (ввод, метрики)
let EVENT_PORT: UInt16 = 24805     // события планшета -> Mac (WS, T, HELLO)
let SCREEN_PORT: UInt16 = 9777     // экранный сторож планшета
let GUARD_PORT: UInt16 = 9778      // сторож USB-гаджета
let CAMERA_API = "http://192.168.7.2:8556"
let WIFI_BROADCAST = "192.168.0.255"
let AIRPLAY_W: Double = 1280, AIRPLAY_H: Double = 800

/// Экран планшета на Mac - AirPlay-дисплей «ZB10S» (USB) или «ZB10S WiFi».
/// Узнаём по имени, а не по размеру: в режимах HiDPI («выглядит как
/// 1152x720» и т.п.) размер в точках другой, и ядро считало, что AirPlay не
/// подключён, и при движении мыши вниз уводило планшет на стол Linux.
/// NSScreen читаем только на главном потоке (старт и смена конфигурации
/// дисплеев), перехват ввода берёт готовое значение.
private var zbDisplayCache: CGDirectDisplayID? = nil
private let zbDisplayLock = NSLock()
func refreshZBDisplay() {
    var found: CGDirectDisplayID? = nil
    var wifi = false
    for scr in NSScreen.screens where scr.localizedName.hasPrefix("ZB10S") {
        if let num = scr.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            found = CGDirectDisplayID(num.uint32Value)
            wifi = scr.localizedName.contains("WiFi")
        }
    }
    awdlFlag.set(wifi)
    zbDisplayLock.lock(); let old = zbDisplayCache; zbDisplayCache = found; zbDisplayLock.unlock()
    if old != found {
        log.write(found.map { "экран планшета: дисплей \($0), \(Int(CGDisplayBounds($0).width))x\(Int(CGDisplayBounds($0).height)) точек" }
                  ?? "экран планшета: AirPlay не подключён")
        if let d = found, !wifi { ensureZBHiDPI(d) }
    }
}
/// 10.12.2026: по кабелю экран планшета - «1280 x 800» HiDPI (2560x1600
/// пикселей, uxplay -h265 -s 2560x1600).  macOS запоминает режим по имени
/// экрана и может сбросить его на 2304x1440 1x (всё мелкое) - тогда при
/// подключении возвращаем HiDPI.  Только при подключении: если выбрать
/// другой режим вручную, ядро его не перебивает до переподключения.
func ensureZBHiDPI(_ d: CGDirectDisplayID) {
    guard let cur = CGDisplayCopyDisplayMode(d) else { return }
    if cur.width == 1280 && cur.height == 800 && cur.pixelWidth == 2560 { return }
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    guard let modes = CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode],
          let m = modes.first(where: { $0.width == 1280 && $0.height == 800 && $0.pixelWidth == 2560 && $0.isUsableForDesktopGUI() })
    else { log.write("экран планшета: режима 1280x800 HiDPI нет, оставляю \(cur.width)x\(cur.height)"); return }
    var cfg: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&cfg) == .success else { return }
    CGConfigureDisplayWithDisplayMode(cfg, d, m, nil)
    let r = CGCompleteDisplayConfiguration(cfg, .permanently)
    log.write("экран планшета: был \(cur.width)x\(cur.height) (\(cur.pixelWidth) пикс.) -> 1280x800 HiDPI, код \(r.rawValue)")
}
/// Флаг для службы com.zb10s.awdl (mac-core/awdl): пока подключён экран
/// «ZB10S WiFi», файл существует и обновляется раз в 5 с, служба держит
/// awdl0 выключенным (AWDL каждые несколько секунд уводит Wi-Fi Mac с канала
/// роутера, видео подвисает).  Экран отключили или ядро умерло - файл
/// удалён или устарел, служба поднимает awdl0 обратно.  Без службы файл
/// ни на что не влияет.
final class AwdlFlag {
    private let path = "/Users/Shared/ZB10S/awdl-off"
    private var on = false
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "zb10s.awdl")
    func set(_ v: Bool) {
        q.async {
            guard v != self.on else { return }
            self.on = v
            if v {
                let t = DispatchSource.makeTimerSource(queue: self.q)
                t.schedule(deadline: .now(), repeating: 5)
                t.setEventHandler { [weak self] in self?.touch() }
                t.resume(); self.timer = t
                log.write("AWDL: экран «ZB10S WiFi» подключён - прошу выключить awdl0")
            } else {
                self.timer?.cancel(); self.timer = nil
                try? FileManager.default.removeItem(atPath: self.path)
                log.write("AWDL: Wi-Fi-трансляции нет - awdl0 можно включать")
            }
        }
    }
    private func touch() {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
        } else if fm.fileExists(atPath: (path as NSString).deletingLastPathComponent) {
            fm.createFile(atPath: path, contents: nil)
        }
    }
}
let awdlFlag = AwdlFlag()

func zbDisplayID() -> CGDirectDisplayID? {
    zbDisplayLock.lock(); defer { zbDisplayLock.unlock() }
    guard let d = zbDisplayCache, CGDisplayIsActive(d) != 0 else { return nil }
    return d
}
let HOME = NSHomeDirectory()
let SUPPORT_DIR = HOME + "/Library/Application Support/ZB10S"

// MARK: - журнал

// MARK: - сырое колесо мыши
// LinearMouse сглаживает прокрутку (инерция, ускорение) - на маленьком
// экране Linux это неудобно.  Колесо читаем напрямую с мышей через IOHID
// (нужно разрешение «Мониторинг ввода»; без него - прежняя прокрутка).
let RAW_WHEEL_HOLD_S = 2.0   // сколько после щелчка глушим сглаженный хвост

final class RawWheel {
    private var mgr: IOHIDManager?
    private(set) var active = false

    func start() {
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            log.write("колесо: нет разрешения «Мониторинг ввода» - запрашиваю, пока прокрутка через LinearMouse")
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                                          kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse] as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(m, { _, _, _, value in
            let el = IOHIDValueGetElement(value)
            let page = IOHIDElementGetUsagePage(el), usage = IOHIDElementGetUsage(el)
            let n = IOHIDValueGetIntegerValue(value)
            guard n != 0 else { return }
            if page == UInt32(kHIDPage_GenericDesktop) && usage == UInt32(kHIDUsage_GD_Wheel) {
                triangle.rawWheel(v: n, h: 0)
            } else if page == UInt32(kHIDPage_Consumer) && usage == UInt32(kHIDUsage_Csmr_ACPan) {
                triangle.rawWheel(v: 0, h: n)
            }
        }, nil)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        mgr = m
        active = r == kIOReturnSuccess
        log.write(active ? "колесо: сырые щелчки мыши для Linux (мимо LinearMouse)"
                         : String(format: "колесо: IOHID не открылся (0x%x) - прокрутка как раньше", r))
        if !active { retry() }
    }

    /// Разрешение могут выдать позже - пробуем открыть раз в 10 с.
    private func retry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, let m = self.mgr, !self.active else { return }
            if IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
                self.active = true
                log.write("колесо: разрешение получено - сырые щелчки мыши для Linux")
            } else { self.retry() }
        }
    }
}

/// Громкость и mute с клавиатуры прямо из HID (страница Consumer), 10.12.2026.
/// Колесо громкости M96BT1 не порождает событий, видимых перехвату ядра:
/// macOS обрабатывает его в HID-системе.  Слушаем (без захвата устройства)
/// и в режиме Linux шлём KEY_VOLUMEUP/DOWN/MUTE.
final class MediaHID {
    private var mgr: IOHIDManager?
    func start() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(m, [
            [kIOHIDDeviceUsagePageKey: kHIDPage_Consumer, kIOHIDDeviceUsageKey: kHIDUsage_Csmr_ConsumerControl],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
        ] as CFArray)
        IOHIDManagerRegisterInputValueCallback(m, { _, _, _, value in
            let el = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(el) == UInt32(kHIDPage_Consumer) else { return }
            let usage = Int(IOHIDElementGetUsage(el))
            let n = IOHIDValueGetIntegerValue(value)
            switch usage {
            case 0xE9 where n > 0: triangle.hidMedia(115, presses: 1)       // Volume Increment
            case 0xEA where n > 0: triangle.hidMedia(114, presses: 1)       // Volume Decrement
            case 0xE2 where n > 0: triangle.hidMedia(113, presses: 1)       // Mute
            case 0xE0 where n != 0:                                         // Volume (относительный)
                triangle.hidMedia(n > 0 ? 115 : 114, presses: min(abs(n), 6))
            default:
                if n != 0 && usage != 0 && usage != 0xFFFFFFFF { log.write("диагн.: HID consumer 0x\(String(usage, radix: 16)) = \(n)") }
            }
        }, nil)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        mgr = m
        log.write(r == kIOReturnSuccess ? "медиаклавиши: HID клавиатуры слушается (громкость -> Linux в режиме Linux)"
                                        : String(format: "медиаклавиши: IOHID не открылся (0x%x)", r))
    }
}
let mediaHID = MediaHID()

// MARK: - звук: вывод не уходит на ZB10S
//
// При подключении AirPlay macOS сама делает ZB10S устройством вывода по
// умолчанию, и звук Mac пропадает (уходит на планшет, где его не играют).
// Запоминаем последний вывод, который не ZB10S, и возвращаем его, как только
// вывод перешёл на ZB10S или текущее устройство исчезло.  Работает по
// уведомлениям CoreAudio, без опроса.  Если нужен звук на планшете -
// файл ZB10S/airplay-audio в Application Support.
/// Громкость Mac не меняется, пока ввод у Linux (10.12.2026).  Колесо и
/// клавиши громкости сторонних клавиатур macOS обрабатывает в HID-системе,
/// до перехвата событий; в Linux их шлёт MediaHID.  Здесь - только возврат
/// громкости и mute вывода Mac (если устройство их вообще поддерживает).
final class VolumeMirror {
    private let q = DispatchQueue(label: "zb10s.volume")
    private var timer: DispatchSourceTimer?
    private var dev: AudioDeviceID = 0
    private var base: Float32 = -1
    private var baseMute: UInt32 = 0

    private func addr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }
    private func defaultOutput() -> AudioDeviceID {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr ? id : 0
    }
    private func volume() -> Float32? {
        var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var v: Float32 = 0; var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    private func setVolume(_ v: Float32) {
        var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var x = v
        AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &x)
    }
    private func mute() -> UInt32? {
        var a = addr(kAudioDevicePropertyMute)
        var m: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &m) == noErr ? m : nil
    }
    private func setMute(_ m: UInt32) {
        var a = addr(kAudioDevicePropertyMute)
        var x = m
        AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &x)
    }

    func start() {
        q.async {
            guard self.timer == nil else { return }
            self.dev = self.defaultOutput()
            self.base = self.volume() ?? -1
            self.baseMute = self.mute() ?? 0
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now() + 0.04, repeating: 0.04)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    func stop() {
        q.async { self.timer?.cancel(); self.timer = nil }
    }

    private func tick() {
        if defaultOutput() != dev {          // сменился вывод - новая точка отсчёта
            dev = defaultOutput(); base = volume() ?? -1; baseMute = mute() ?? 0
            return
        }
        if base >= 0, let v = volume(), abs(v - base) > 0.004 {
            // в Linux громкость уже ушла из HID (MediaHID) - тут только
            // возвращаем громкость Mac
            setVolume(base)
        }
        if let m = mute(), m != baseMute {
            setMute(baseMute)
        }
    }
}
let volumeMirror = VolumeMirror()

final class AudioKeeper {
    private let stateFile = HOME + "/Library/Logs/zb10s-core.audio"
    private let q = DispatchQueue(label: "zb10s.audio")

    private func addr(_ sel: AudioObjectPropertySelector,
                      _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private func defaultOutput() -> AudioDeviceID {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr ? id : 0
    }
    private func devices() -> [AudioDeviceID] {
        var a = addr(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
    private func name(_ id: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyName)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard id != 0, AudioObjectGetPropertyData(AudioObjectID(id), &a, 0, nil, &size, &cf) == noErr,
              let v = cf?.takeRetainedValue() else { return "" }
        return v as String
    }
    private func maker(_ id: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyManufacturer)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard id != 0, AudioObjectGetPropertyData(AudioObjectID(id), &a, 0, nil, &size, &cf) == noErr,
              let v = cf?.takeRetainedValue() else { return "" }
        return v as String
    }
    /// Устройство планшета: AirPlay-вывод «ZB10S» или USB-микрофон гаджета
    /// (производитель ZB10S, имя «Capture Inactive/Active»).
    private func isTablet(_ id: AudioDeviceID) -> Bool {
        name(id).contains("ZB10S") || maker(id) == "ZB10S"
    }
    private func hasInput(_ id: AudioDeviceID) -> Bool {
        var a = addr(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(id), &a, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(AudioObjectID(id), &a, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }
    private var lastIn = "", lastOut = ""
    private let inFile = HOME + "/Library/Logs/zb10s-core.audio-in"
    /// Микрофон: macOS может сама сделать входом по умолчанию микрофон
    /// планшета (например, когда USB-гаджет переподключился).  Возвращаем
    /// последний вход, который не планшет.  Файл ZB10S/tablet-mic - не мешать.
    private func tickInput() {
        var a = addr(kAudioHardwarePropertyDefaultInputDevice)
        var cur: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &cur) == noErr else { return }
        let n = name(cur)
        if n != lastIn { log.write("звук: вход по умолчанию '\(n)'"); lastIn = n }
        if !isTablet(cur) {
            if !n.isEmpty && (try? String(contentsOfFile: inFile, encoding: .utf8)) != n {
                try? n.write(toFile: inFile, atomically: true, encoding: .utf8)
            }
            return
        }
        if FileManager.default.fileExists(atPath: SUPPORT_DIR + "/tablet-mic") { return }
        let pref = try? String(contentsOfFile: inFile, encoding: .utf8)
        let ins = devices().filter { hasInput($0) && alive($0) && !isTablet($0) }
        guard let t = ins.first(where: { name($0) == pref }) ?? ins.first else { return }
        var v = t
        let ok = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil,
                                            UInt32(MemoryLayout<AudioDeviceID>.size), &v) == noErr
        log.write(ok ? "звук: вход возвращён на '\(name(t))' (macOS выбрала микрофон планшета '\(n)')"
                     : "звук: не удалось вернуть вход на '\(name(t))'")
    }

    private func alive(_ id: AudioDeviceID) -> Bool {
        var a = addr(kAudioDevicePropertyDeviceIsAlive)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return id != 0 && AudioObjectGetPropertyData(AudioObjectID(id), &a, 0, nil, &size, &v) == noErr && v != 0
    }
    private func hasOutput(_ id: AudioDeviceID) -> Bool {
        var a = addr(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(id), &a, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(AudioObjectID(id), &a, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }
    private func setDefault(_ id: AudioDeviceID) -> Bool {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        var v = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &v) == noErr
    }

    func tick() {
        tickInput()
        let def = defaultOutput()
        let defName = name(def)
        if defName != lastOut { log.write("звук: вывод по умолчанию '\(defName)'"); lastOut = defName }
        if FileManager.default.fileExists(atPath: SUPPORT_DIR + "/airplay-audio") { return }
        let isZB = defName.contains("ZB10S")
        if !defName.isEmpty && !isZB && alive(def) {
            let saved = (try? String(contentsOfFile: stateFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if saved != defName {
                try? defName.write(toFile: stateFile, atomically: true, encoding: .utf8)
                log.write("звук: запомнил вывод '\(defName)'")
            }
            return
        }
        guard isZB || !alive(def) else { return }
        let outs = devices().filter { hasOutput($0) && alive($0) && !name($0).contains("ZB10S") }
        let pref = (try? String(contentsOfFile: stateFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let t = outs.first(where: { name($0) == pref }) ?? outs.first else {
            log.write("звук: вывод '\(defName)', замены нет"); return
        }
        log.write(setDefault(t) ? "звук: вывод возвращён на '\(name(t))' (был '\(defName)')"
                                : "звук: не удалось вернуть вывод на '\(name(t))'")
    }

    func start() {
        for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                    kAudioHardwarePropertyDevices] {
            var a = addr(sel)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, q) { [weak self] _, _ in
                // macOS переключает вывод на ZB10S чуть позже появления устройства
                self?.tick()
                self?.q.asyncAfter(deadline: .now() + 1.5) { self?.tick() }
            }
        }
        q.async { self.tick() }
    }
}

final class Log {
    private let q = DispatchQueue(label: "zb10s.log")
    private let f: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    func write(_ msg: String) {
        q.sync {
            print("\(f.string(from: Date())) \(msg)")
            fflush(stdout)
        }
    }
}
let log = Log()

// MARK: - UDP

/// Сокет к zb-link: send() по уже «подключённому» UDP-сокету - дёшево.
final class UDPOut {
    private var fd: Int32 = -1
    private let host: String, port: UInt16
    init(_ host: String, _ port: UInt16) { self.host = host; self.port = port }
    func send(_ msg: String) {
        if fd < 0 { open() }
        guard fd >= 0 else { return }
        let bytes = Array(msg.utf8)
        if Darwin.send(fd, bytes, bytes.count, 0) < 0 {
            Darwin.close(fd); fd = -1
        }
    }
    private func open() {
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        // датаграммы до 64 КБ (буфер обмена); по умолчанию macOS режет на 9 КБ
        var sz: Int32 = 65535
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sz, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        inet_pton(AF_INET, host, &a.sin_addr)
        let rc = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 { Darwin.close(fd); fd = -1 }
    }
}

let linkOut = UDPOut(TABLET, LINK_PORT)
let screenOut = UDPOut(TABLET, SCREEN_PORT)
let guardOut = UDPOut(TABLET, GUARD_PORT)

func sendBroadcast(_ msg: String, port: UInt16) {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    if fd < 0 { return }
    defer { close(fd) }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
    var a = sockaddr_in()
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    inet_pton(AF_INET, WIFI_BROADCAST, &a.sin_addr)
    let p = Array(msg.utf8)
    _ = withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            sendto(fd, p, p.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
}

// MARK: - USB-линк

/// Есть ли на Mac адрес 192.168.7.x (USB-NCM планшета).
func usbLinkUp() -> Bool {
    var addrs: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addrs) == 0, let first = addrs else { return false }
    defer { freeifaddrs(addrs) }
    var p: UnsafeMutablePointer<ifaddrs>? = first
    while let cur = p {
        if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                var a = sin.pointee.sin_addr
                inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
            }
            if String(cString: buf).hasPrefix(USB_PREFIX) { return true }
        }
        p = cur.pointee.ifa_next
    }
    return false
}

// MARK: - состояние планшета

final class TabletState {
    let lock = NSLock()
    var active = false            // USB-линк есть
    var lastReply = Date.distantPast
    var ws = 0                    // 0 - AirPlay, 1+ - Linux
    var ptrX = 640.0, ptrY = 400.0
    var screenW = 1280.0, screenH = 800.0
    var battery = -1
    var batteryStatus = ""
    var camera = "?"
}
let tablet = TabletState()

// MARK: - курсор: прятать в фоне (как Deskflow)

typealias CGSConnectionID = Int32
typealias FnDefaultConnection = @convention(c) () -> CGSConnectionID
typealias FnSetConnProp = @convention(c) (CGSConnectionID, CGSConnectionID, CFString, CFTypeRef) -> Int32

func allowBackgroundCursorHide() {
    let rtld = UnsafeMutableRawPointer(bitPattern: -2)
    guard let s1 = dlsym(rtld, "_CGSDefaultConnection"),
          let s2 = dlsym(rtld, "CGSSetConnectionProperty") else { return }
    let conn = unsafeBitCast(s1, to: FnDefaultConnection.self)()
    _ = unsafeBitCast(s2, to: FnSetConnProp.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
}

// MARK: - треугольник управления

enum InputMode: String { case auto, macOnly, forceLinux }

/// Коды клавиш macOS (kVK_*) -> коды evdev Linux.
let keymap: [Int64: Int] = [
    0: 30, 1: 31, 2: 32, 3: 33, 4: 35, 5: 34, 6: 44, 7: 45, 8: 46, 9: 47, 10: 86, 11: 48,
    12: 16, 13: 17, 14: 18, 15: 19, 16: 21, 17: 20, 18: 2, 19: 3, 20: 4, 21: 5, 22: 7, 23: 6,
    24: 13, 25: 10, 26: 8, 27: 12, 28: 9, 29: 11, 30: 27, 31: 24, 32: 22, 33: 26, 34: 23, 35: 25,
    36: 28, 37: 38, 38: 36, 39: 40, 40: 37, 41: 39, 42: 43, 43: 51, 44: 53, 45: 49, 46: 50, 47: 52,
    48: 15, 49: 57, 50: 41, 51: 14, 52: 96, 53: 1,
    54: 126, 55: 125, 56: 42, 57: 58, 58: 56, 59: 29, 60: 54, 61: 100, 62: 97,
    64: 187, 65: 83, 67: 55, 69: 78, 71: 69, 72: 115, 73: 114, 74: 113, 75: 98, 76: 96, 78: 74,
    79: 188, 80: 189, 81: 117, 82: 82, 83: 79, 84: 80, 85: 81, 86: 75, 87: 76, 88: 77, 89: 71,
    90: 190, 91: 72, 92: 73, 93: 124, 94: 89, 95: 121,
    96: 63, 97: 64, 98: 65, 99: 61, 100: 66, 101: 67, 103: 87, 105: 183, 106: 186, 107: 184,
    109: 68, 110: 127, 111: 88, 113: 185, 114: 110, 115: 102, 116: 104, 117: 111, 118: 62,
    119: 107, 120: 60, 121: 109, 122: 59, 123: 105, 124: 106, 125: 108, 126: 103,
    // 10.12.2026: верхний ряд новых клавиатур приходит обычными keyDown, а
    // не NX_SYSDEFINED: яркость, Mission Control, Launchpad, Spotlight
    144: 225, 145: 224,       // яркость +/- -> KEY_BRIGHTNESSUP/DOWN
    160: 125, 131: 125,       // Mission Control, Launchpad -> Super (обзор GNOME)
    177: 125,                 // Spotlight -> Super (поиск GNOME)
]
/// Мультимедийные клавиши (громкость, воспроизведение, яркость) приходят не
/// как keyDown, а как системное событие NX_SYSDEFINED (тип 14, подтип 8):
/// NX_KEYTYPE_* -> код evdev.
let mediaMap: [Int: Int] = [
    0: 115,   // SOUND_UP -> KEY_VOLUMEUP
    1: 114,   // SOUND_DOWN -> KEY_VOLUMEDOWN
    7: 113,   // MUTE -> KEY_MUTE
    2: 225,   // BRIGHTNESS_UP -> KEY_BRIGHTNESSUP
    3: 224,   // BRIGHTNESS_DOWN -> KEY_BRIGHTNESSDOWN
    14: 161,  // EJECT -> KEY_EJECTCD
    16: 164,  // PLAY -> KEY_PLAYPAUSE
    17: 163,  // NEXT -> KEY_NEXTSONG
    18: 165,  // PREVIOUS -> KEY_PREVIOUSSONG
    19: 163,  // FAST -> KEY_NEXTSONG
    20: 165,  // REWIND -> KEY_PREVIOUSSONG
    21: 230,  // ILLUMINATION_UP -> KEY_KBDILLUMUP
    22: 229,  // ILLUMINATION_DOWN -> KEY_KBDILLUMDOWN
    23: 228,  // ILLUMINATION_TOGGLE -> KEY_KBDILLUMTOGGLE
]
let NX_SYSDEFINED = CGEventType(rawValue: 14)!

/// «Упор» на границе Mac / Linux: курсор останавливается на краю, и переход
/// происходит, только если продолжать давить EDGE_HOLD_S секунд или резко
/// протолкнуть на EDGE_FLING_PX точек.  Пауза дольше EDGE_GAP_S - отсчёт заново.
let EDGE_HOLD_S = 0.15
let EDGE_FLING_PX = 120.0
let EDGE_GAP_S = 0.3

/// Модификаторы: код клавиши -> бит NX_DEVICE*KEYMASK в флагах события.
let modMask: [Int64: UInt64] = [59: 0x1, 56: 0x2, 60: 0x4, 55: 0x8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000]

/// Сочетания клавиш как на Mac, но для приложений Linux (09.12.2026).
/// ⌘ на Linux - это Ctrl в приложениях и Super в оболочке, ⌥ - Alt, а
/// перемещение по тексту устроено иначе.  Поэтому ⌘/⌥/⌃ не передаются в Linux
/// как есть: Ctrl/Alt/Super нажимаются только вместе со следующей клавишей,
/// по таблице ниже.  Shift передаётся как есть.
///   ⌘C/⌘V/⌘X      -> Ctrl+Insert / Shift+Insert / Shift+Delete (и в терминале)
///   ⌘ + буква      -> Ctrl + буква (⌘S, ⌘Z, ⌘⇧Z, ⌘W, ⌘T, ⌘F, ⌘A ...)
///   ⌘Q ⌘H ⌘M ⌘Tab ⌘` ⌘Пробел ⌘⇧3/4/5 -> Super + то же (оболочка GNOME)
///   ⌘←/→ -> Home/End, ⌘↑/↓ -> Ctrl+Home/End, ⌘⌫ -> удалить до начала строки
///   ⌘[ / ⌘] -> Alt+←/→ (назад/вперёд в браузере)
///   ⌥←/→/↑/↓, ⌥⌫, ⌥⌦ -> Ctrl + то же (по словам)
///   ⌃←/→ -> Super+PageUp/PageDown (соседний стол), ⌃↑ -> обзор (Super+Пробел)
///   ⌃Пробел -> Ctrl+Пробел (на планшете это смена раскладки EN/RU, как на Mac)
/// Файл ZB10S/raw-keys в Application Support - передавать клавиши как есть.
final class MacKeys {
    // META - правый Super (126): у левого в раскладке планшета стоит
    // compose:lwin, и как модификатор (Super+Пробел, Super+PageUp) он не
    // работает; одиночное нажатие левого Super обзор GNOME открывает.
    static let CTRL = 29, ALT = 56, META = 126, SHIFT = 42
    private(set) var cmd = false, opt = false, ctrl = false
    var shift = false
    private var held = Set<Int>()            // Ctrl/Alt/Super, нажатые сейчас в Linux
    private var release: [Int64: [Int]] = [:]
    private let send: (String) -> Void
    init(send: @escaping (String) -> Void) { self.send = send }

    func reset(flags: CGEventFlags) {
        held.removeAll(); release.removeAll()
        cmd = flags.contains(.maskCommand); opt = flags.contains(.maskAlternate)
        ctrl = flags.contains(.maskControl); shift = flags.contains(.maskShift)
    }

    private func sync(_ want: Set<Int>) {
        for m in held.subtracting(want).sorted() { send("K \(m) 0") }
        for m in want.subtracting(held).sorted() { send("K \(m) 1") }
        held = want
    }

    private var plain: Set<Int> {
        var s = Set<Int>()
        if cmd || ctrl { s.insert(MacKeys.CTRL) }
        if opt { s.insert(MacKeys.ALT) }
        return s
    }

    /// Перед кнопкой мыши и колесом: ⌘-клик = Ctrl-клик, ⌘-колесо = масштаб.
    func forPointer() { sync(plain) }

    /// Отпущен модификатор Mac - отпускаем то, что он держал в Linux.
    func flags(cmd c: Bool, opt o: Bool, ctrl k: Bool) {
        cmd = c; opt = o; ctrl = k
        var keep = Set<Int>()
        if held.contains(MacKeys.META) && cmd { keep.insert(MacKeys.META) }
        if held.contains(MacKeys.CTRL) && (cmd || ctrl || opt) { keep.insert(MacKeys.CTRL) }
        if held.contains(MacKeys.ALT) && (opt || cmd) { keep.insert(MacKeys.ALT) }
        sync(keep)
    }

    func key(_ kc: Int64, code: Int, down: Bool) {
        if !down {
            for c in (release.removeValue(forKey: kc) ?? [code]).reversed() { send("K \(c) 0") }
            return
        }
        let CTRL = MacKeys.CTRL, ALT = MacKeys.ALT, META = MacKeys.META, SHIFT = MacKeys.SHIFT
        var mods = plain
        var keys = [code]
        var pre: [Int] = []                 // отдельное нажатие перед основным
        let arrows: Set<Int64> = [123, 124, 125, 126]
        if cmd && !opt && !ctrl {
            mods = [CTRL]
            switch kc {
            // ⌘C/⌘V/⌘X -> Ctrl+C/V/X (10.12.2026: Ctrl+Insert/Shift+Insert
            // понимают не все программы; в терминале GNOME - Ctrl+Shift+C/V)
            case 123: mods = []; keys = [102]                         // ⌘← Home
            case 124: mods = []; keys = [107]                         // ⌘→ End
            case 126: keys = [102]                                    // ⌘↑ Ctrl+Home
            case 125: keys = [107]                                    // ⌘↓ Ctrl+End
            case 51: mods = []; pre = [102]                           // ⌘⌫
            case 33: mods = [ALT]; keys = [105]                       // ⌘[
            case 30: mods = [ALT]; keys = [106]                       // ⌘]
            case 12, 4, 46, 48, 50, 49: mods = [META]                 // ⌘Q ⌘H ⌘M ⌘Tab ⌘` ⌘Пробел
            case 20, 21, 23 where shift: mods = [META]                // ⌘⇧3/4/5
            default: break
            }
        } else if opt && !cmd && !ctrl && (arrows.contains(kc) || kc == 51 || kc == 117) {
            mods = [CTRL]                                             // ⌥ по словам
        } else if ctrl && !cmd && !opt {
            switch kc {
            case 123: mods = [META]; keys = [104]                     // ⌃← стол влево
            case 124: mods = [META]; keys = [109]                     // ⌃→ стол вправо
            case 126: mods = [META]; keys = [57]                      // ⌃↑ обзор
            default: break
            }
        }
        if cmd || ctrl || opt { log.write("диагн.: -> Linux мод. \(mods.sorted()) клавиши \(pre + keys)") }
        sync(mods)
        if !pre.isEmpty {
            // ⌘⌫: выделить до начала строки (Shift+Home) и удалить
            if !shift { send("K \(SHIFT) 1") }
            for c in pre { send("K \(c) 1"); send("K \(c) 0") }
            if !shift { send("K \(SHIFT) 0") }
        }
        for c in keys { send("K \(c) 1") }
        release[kc] = keys
    }
}
let rawKeys = FileManager.default.fileExists(atPath: HOME + "/Library/Application Support/ZB10S/raw-keys")

final class Triangle {
    let lock = NSLock()
    var mode: InputMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "inputMode") }
    }
    private(set) var captured = false
    private lazy var macKeys = MacKeys(send: { linkOut.send($0) })
    private var vx = 640.0, vy = 400.0     // позиция указателя в Linux (логические px)
    private var parkPoint = CGPoint.zero
    private var cursorHidden = false
    // упор на краю: курсор Mac у нижнего края (edge*) и указатель Linux у
    // верхнего края (top*)
    private var edgeHold = false
    private var edgeStart = 0.0, edgeLast = 0.0, edgeAccum = 0.0
    private var topStart = 0.0, topLast = 0.0, topAccum = 0.0
    private var lastSend = 0.0
    private var pendingMove = false
    private var flushTimer: DispatchSourceTimer?
    private let flushQ = DispatchQueue(label: "zb10s.flush")
    private var tap: CFMachPort?
    private var tapLoop: CFRunLoop?
    var onChange: (() -> Void)?

    init() {
        mode = InputMode(rawValue: UserDefaults.standard.string(forKey: "inputMode") ?? "") ?? .auto
    }

    // --- геометрия

    func mainRect() -> CGRect { CGDisplayBounds(CGMainDisplayID()) }

    /// AirPlay-дисплей планшета: не главный, 1280x800.
    func airplayRect() -> CGRect? {
        var n: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &n)
        guard n > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetActiveDisplayList(n, &ids, &n)
        if let d = zbDisplayID(), d != CGMainDisplayID() { return CGDisplayBounds(d) }
        let main = CGMainDisplayID()
        for d in ids where d != main && CGDisplayIsBuiltin(d) == 0 {
            let b = CGDisplayBounds(d)
            if b.width == AIRPLAY_W && b.height == AIRPLAY_H { return b }
        }
        return nil
    }

    private func tabletSize() -> (Double, Double) {
        tablet.lock.lock(); defer { tablet.lock.unlock() }
        return (tablet.screenW, tablet.screenH)
    }

    /// X левого края планшета в координатах Mac (под главным экраном).
    private func anchorX(_ tw: Double) -> Double {
        if let a = airplayRect() { return a.minX }
        let m = mainRect()
        return m.midX - tw / 2
    }

    // --- отправка на планшет

    private func sendPos() {
        let (tw, th) = tabletSize()
        let x = Int((vx / max(tw - 1, 1)) * 32767)
        let y = Int((vy / max(th - 1, 1)) * 32767)
        linkOut.send("A \(x) \(y)")
        lastSend = CACurrentMediaTime()
        pendingMove = false
    }

    private func sendPosCoalesced() {
        // не чаще ~250 раз в секунду; остаток досылает таймер
        if CACurrentMediaTime() - lastSend >= 0.004 { sendPos() } else { pendingMove = true }
    }

    // --- захват / отпуск

    /// Управление уходит в Linux.  Вызывать под lock.
    private func enterLinux(x: Double, y: Double, park: CGPoint, reason: String) {
        guard !captured else { return }
        let (tw, th) = tabletSize()
        vx = min(max(x, 0), tw - 1)
        vy = min(max(y, 0), th - 1)
        captured = true
        volumeMirror.start()
        macKeys.reset(flags: CGEventSource.flagsState(.combinedSessionState))
        parkPoint = park
        CGWarpMouseCursorPosition(park)
        CGAssociateMouseAndMouseCursorPosition(0)
        if !cursorHidden { CGDisplayHideCursor(CGMainDisplayID()); cursorHidden = true }
        sendPos()
        let t = DispatchSource.makeTimerSource(queue: flushQ)
        t.schedule(deadline: .now() + 0.008, repeating: 0.008)
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            if self.captured && self.pendingMove { self.sendPos() }
            self.lock.unlock()
        }
        t.resume()
        flushTimer = t
        log.write("ввод -> Linux (\(reason)), позиция \(Int(vx)),\(Int(vy))")
        DispatchQueue.main.async { self.onChange?() }
    }

    /// Управление возвращается на Mac в точку `to`.  Вызывать под lock.
    private func exitToMac(_ to: CGPoint, reason: String) {
        guard captured else { return }
        captured = false
        volumeMirror.stop()
        flushTimer?.cancel(); flushTimer = nil
        linkOut.send("R")
        macKeys.reset(flags: [])
        CGAssociateMouseAndMouseCursorPosition(1)
        CGWarpMouseCursorPosition(to)
        if cursorHidden { CGDisplayShowCursor(CGMainDisplayID()); cursorHidden = false }
        // событие движения, чтобы приложения под курсором обновили наведение
        if let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: to, mouseButton: .left) {
            ev.post(tap: .cghidEventTap)
        }
        log.write("ввод -> Mac (\(reason)), курсор \(Int(to.x)),\(Int(to.y))")
        DispatchQueue.main.async { self.onChange?() }
    }

    /// Точка на главном экране над планшетом для заданного X Linux.
    private func mainExitPoint() -> CGPoint {
        let (tw, _) = tabletSize()
        let m = mainRect()
        let scale = (airplayRect().map { Double($0.width) } ?? tw) / tw
        let x = min(max(anchorX(tw) + vx * scale, m.minX + 1), m.maxX - 2)
        return CGPoint(x: x, y: m.maxY - 3)
    }

    // --- события с планшета

    /// Смена стола на планшете (свайп).  x, y - где сейчас указатель Linux.
    func tabletWorkspace(_ ws: Int, x: Double, y: Double) {
        lock.lock(); defer { lock.unlock() }
        guard tap != nil else { return }
        switch mode {
        case .macOnly:
            return
        case .forceLinux:
            return  // ввод остаётся в Linux, стол не важен
        case .auto:
            if ws >= 1 {
                // AirPlay -> Linux: если курсор Mac был на втором дисплее -
                // Linux получает ту же экранную точку.
                guard !captured, let air = airplayRect() else { return }
                let loc = CGEvent(source: nil)?.location ?? .zero
                guard air.contains(loc) else { return }
                let (tw, th) = tabletSize()
                enterLinux(x: (loc.x - air.minX) * tw / air.width,
                           y: (loc.y - air.minY) * th / air.height,
                           park: loc, reason: "свайп на стол Linux")
            } else if captured {
                // Linux -> AirPlay: курсор Mac встаёт на второй дисплей в ту
                // же точку, где был указатель Linux.
                if let air = airplayRect() {
                    let (tw, th) = tabletSize()
                    vx = x; vy = y
                    let p = CGPoint(x: air.minX + min(max(x, 0), tw - 1) * air.width / tw,
                                    y: air.minY + min(max(y, 0), th - 1) * air.height / th)
                    exitToMac(p, reason: "свайп на стол AirPlay")
                } else {
                    exitToMac(mainExitPoint(), reason: "свайп на стол AirPlay (AirPlay не подключён)")
                }
            }
        }
    }

    /// Горячая клавиша Ctrl+Option+Tab и пункт меню: перекинуть ввод.
    func toggle(reason: String) {
        lock.lock(); defer { lock.unlock() }
        if captured {
            exitToMac(mainExitPoint(), reason: reason)
        } else if mode != .macOnly, tap != nil {
            tablet.lock.lock(); let ws = tablet.ws; tablet.lock.unlock()
            if ws == 0 { linkOut.send("G 1") }
            let m = mainRect()
            enterLinux(x: vx, y: vy, park: CGPoint(x: m.midX, y: m.maxY - 3), reason: reason)
        }
    }

    func releaseIfCaptured(reason: String) {
        lock.lock(); defer { lock.unlock() }
        if captured { exitToMac(mainExitPoint(), reason: reason) }
    }

    /// Сырой щелчок колеса мыши (IOHID, до LinearMouse).  Только когда ввод
    /// у Linux: один щелчок = 120 (как обычное колесо Linux).
    private var rawWheelAt: CFTimeInterval = 0
    func rawWheel(v: Int, h: Int) {
        lock.lock(); defer { lock.unlock() }
        guard captured else { return }
        rawWheelAt = CACurrentMediaTime()
        let natural = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.swipescrolldirection"] as? Bool ?? false
        let sgn = natural ? -1 : 1
        let dv = v * 120 * sgn, dh = h * 120 * sgn
        if !rawKeys { macKeys.forPointer() }
        if dv != 0 || dh != 0 { linkOut.send("W \(dv) \(dh)") }
    }

    // --- перехват событий (нужен «Универсальный доступ»)

    func handle(_ type: CGEventType, _ ev: CGEvent) -> Bool {
        // true - событие съедено (не доходит до macOS)
        lock.lock(); defer { lock.unlock() }
        let flags = ev.flags
        if type == .keyDown && ev.getIntegerValueField(.keyboardEventKeycode) == 48
            && flags.contains(.maskControl) && flags.contains(.maskAlternate) {
            if ev.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
            lock.unlock()
            toggle(reason: "Ctrl+Option+Tab")
            lock.lock()
            return true
        }
        if debugInput && type == .mouseMoved {
            log.write("dbg: \(type.rawValue) loc=\(ev.location) dy=\(ev.getDoubleValueField(.mouseEventDeltaY)) cap=\(captured)")
        }
        if type == NX_SYSDEFINED {
            if captured, let ns = NSEvent(cgEvent: ev), ns.subtype.rawValue != 8 || (ns.data1 & 0xFF00) >> 8 == 0x0A {
                log.write("диагн.: системное событие subtype=\(ns.subtype.rawValue) data1=\(String(ns.data1, radix: 16))")
            }
            if debugInput { log.write("dbg: sysdefined ns=\(NSEvent(cgEvent: ev).map { "\($0.subtype.rawValue)/\(String($0.data1, radix: 16))" } ?? "nil") cap=\(captured)") }
            let eaten = captured && mediaKey(ev)
            if let ns = NSEvent(cgEvent: ev), ns.subtype.rawValue == 8,
               (ns.data1 & 0xFF00) >> 8 == 0x0A, (ns.data1 & 0x1) == 0 {
                log.write("медиаклавиша \((ns.data1 & 0xFFFF0000) >> 16): \(eaten ? "-> Linux" : "-> Mac (ввод на Mac)")")
            }
            return eaten
        }
        if !captured { return watchEdge(type, ev) }

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = ev.getDoubleValueField(.mouseEventDeltaX)
            let dy = ev.getDoubleValueField(.mouseEventDeltaY)
            let (tw, th) = tabletSize()
            vx = min(max(vx + dx, 0), tw - 1)
            vy += dy
            if vy < 0 {
                vy = 0
                if mode != .forceLinux && !anyButtonDown() && topGate(dy) {
                    topLast = 0
                    exitToMac(mainExitPoint(), reason: "верхний край планшета")
                    return true
                }
            }
            vy = min(vy, th - 1)
            sendPosCoalesced()
            CGWarpMouseCursorPosition(parkPoint)
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            if pendingMove { sendPos() }
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            var code = 272
            if type == .rightMouseDown || type == .rightMouseUp { code = 273 }
            if type == .otherMouseDown || type == .otherMouseUp {
                switch ev.getIntegerValueField(.mouseEventButtonNumber) {
                case 3: code = 275
                case 4: code = 276
                default: code = 274
                }
            }
            buttons[code] = down
            if down && !rawKeys { macKeys.forPointer() }
            linkOut.send("B \(code) \(down ? 1 : 0)")
        case .scrollWheel:
            // Колесо мыши уже пришло «сырым» из HID (rawWheel) - сглаженную
            // LinearMouse прокрутку с инерцией на Linux не пускаем.  Тачпад
            // (без сырых щелчков рядом по времени) идёт как раньше.
            if CACurrentMediaTime() - rawWheelAt < RAW_WHEEL_HOLD_S { return true }
            if !rawKeys { macKeys.forPointer() }
            let v = ev.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let h = ev.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let dv = Int((v * 120).rounded()), dh = Int((-h * 120).rounded())
            if dv != 0 || dh != 0 { linkOut.send("W \(dv) \(dh)") }
        case .keyDown, .keyUp:
            if ev.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
            let kc = ev.getIntegerValueField(.keyboardEventKeycode)
            let typing: Set<Int64> = Set(0...50).union([82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 65, 67, 69, 75, 78, 81])
            if type == .keyDown && (!typing.contains(kc) || flags.contains(.maskCommand) || flags.contains(.maskControl)
                                    || flags.contains(.maskAlternate)) {
                log.write("диагн.: клавиша \(kc) \(flags.contains(.maskCommand) ? "⌘" : "")\(flags.contains(.maskControl) ? "⌃" : "")\(flags.contains(.maskAlternate) ? "⌥" : "")\(flags.contains(.maskShift) ? "⇧" : "")\(flags.contains(.maskSecondaryFn) ? "fn" : "") -> \(keymap[kc].map { String($0) } ?? "нет пары")\(rawKeys ? " (raw)" : "")")
            }
            if keymap[kc] == nil && type == .keyDown && !loggedUnknown.contains(kc) {
                loggedUnknown.insert(kc)
                log.write("клавиша Mac \(kc) без пары в Linux - не передаю")
            }
            if let code = keymap[kc] {
                if rawKeys { linkOut.send("K \(code) \(type == .keyDown ? 1 : 0)") }
                else { macKeys.key(kc, code: code, down: type == .keyDown) }
            }
        case .flagsChanged:
            let kc = ev.getIntegerValueField(.keyboardEventKeycode)
            if kc == 57 {  // Caps Lock: на каждое переключение - нажатие и отпускание
                linkOut.send("K 58 1"); linkOut.send("K 58 0")
            } else if !rawKeys && [55, 54, 58, 61, 59, 62].contains(kc) {
                macKeys.flags(cmd: flags.contains(.maskCommand), opt: flags.contains(.maskAlternate),
                              ctrl: flags.contains(.maskControl))
            } else if let m = modMask[kc], let code = keymap[kc] {
                if kc == 56 || kc == 60 { macKeys.shift = flags.contains(.maskShift) }
                let down = (flags.rawValue & m) != 0
                linkOut.send("K \(code) \(down ? 1 : 0)")
            }
        default:
            return false
        }
        return true
    }

    /// Мультимедийная клавиша -> Linux.  true - событие съедено.
    private func mediaKey(_ ev: CGEvent) -> Bool {
        guard let ns = NSEvent(cgEvent: ev), ns.subtype.rawValue == 8 else { return false }
        let d1 = ns.data1
        let key = (d1 & 0xFFFF0000) >> 16
        let state = (d1 & 0xFF00) >> 8          // 0x0A - нажата, 0x0B - отпущена
        let repeating = (d1 & 0x1) != 0
        guard let code = mediaMap[key] else { return false }
        if [113, 114, 115].contains(code) && CACurrentMediaTime() - (lastHidMedia[code] ?? 0) < 0.3 {
            return true                      // уже пришло из HID (MediaHID)
        }
        if state == 0x0A { lastTapMedia[code] = CACurrentMediaTime() }
        if state == 0x0A {
            if repeating {
                // автоповтор (держат громкость) - отдельное нажатие на шаг
                linkOut.send("K \(code) 1"); linkOut.send("K \(code) 0")
            } else {
                linkOut.send("K \(code) 1")
            }
        } else if state == 0x0B {
            linkOut.send("K \(code) 0")
        }
        return true
    }

    private var loggedUnknown = Set<Int64>()
    private var lastHidMedia: [Int: Double] = [:]
    private var lastTapMedia: [Int: Double] = [:]

    /// Громкость/mute прямо из HID клавиатуры (MediaHID): колесо громкости
    /// M96BT1 macOS обрабатывает до перехвата событий.  Только в режиме Linux.
    func hidMedia(_ code: Int, presses: Int) {
        lock.lock(); defer { lock.unlock() }
        guard captured else { return }
        let now = CACurrentMediaTime()
        if now - (lastTapMedia[code] ?? 0) < 0.3 { return }   // уже ушло через перехват
        lastHidMedia[code] = now
        for _ in 0..<presses { linkOut.send("K \(code) 1"); linkOut.send("K \(code) 0") }
    }
    private var buttons: [Int: Bool] = [:]
    private func anyButtonDown() -> Bool { buttons.values.contains(true) }

    /// Упор у нижнего края Mac: курсор держим на краю (отвязываем от мыши), пока
    /// не продавят.  true - пора переходить в Linux.
    private func edgeGate(_ dy: Double) -> Bool {
        let now = CACurrentMediaTime()
        if !edgeHold {
            edgeHold = true
            CGAssociateMouseAndMouseCursorPosition(0)
        }
        // отсчёт заново только после паузы: короткий сход с края (повели
        // вбок) упор не сбрасывает
        if now - edgeLast > EDGE_GAP_S { edgeStart = now; edgeAccum = 0 }
        edgeLast = now
        edgeAccum += max(dy, 0)
        return now - edgeStart >= EDGE_HOLD_S || edgeAccum >= EDGE_FLING_PX
    }

    /// Снять упор (курсор снова ходит за мышью).  relink=false - когда сразу
    /// уходим в Linux (enterLinux сам держит курсор отвязанным).
    private func edgeRelease(relink: Bool = true) {
        guard edgeHold else { return }
        edgeHold = false
        if relink { CGAssociateMouseAndMouseCursorPosition(1) }
    }

    /// Упор у верхнего края Linux.  true - пора возвращаться на Mac.
    private func topGate(_ dy: Double) -> Bool {
        let now = CACurrentMediaTime()
        if now - topLast > EDGE_GAP_S { topStart = now; topAccum = 0 }
        topLast = now
        topAccum += max(-dy, 0)
        return now - topStart >= EDGE_HOLD_S || topAccum >= EDGE_FLING_PX
    }

    /// Курсор на Mac: следим за переходом через нижний край главного экрана.
    private func watchEdge(_ type: CGEventType, _ ev: CGEvent) -> Bool {
        guard mode != .macOnly else { edgeRelease(); return false }
        guard type == .mouseMoved || type == .leftMouseDragged else { return false }
        let m = mainRect()
        tablet.lock.lock(); let ws = tablet.ws; tablet.lock.unlock()
        let wantLinux = mode == .forceLinux || ws >= 1
        let dy = ev.getDoubleValueField(.mouseEventDeltaY)
        let air = airplayRect()

        // Курсор уже стоит в упоре (отвязан от мыши): решаем, пускать ли дальше.
        if edgeHold {
            // не давят вниз (повели вбок или вверх) - отпускаем курсор
            guard wantLinux, type == .mouseMoved, dy > 0 else { edgeRelease(); return false }
            guard edgeGate(dy) else { return true }
            edgeRelease(relink: false)
            let loc = CGEvent(source: nil)?.location ?? ev.location
            return crossToLinux(x: loc.x, m: m, air: air, ws: ws)
        }

        let loc = ev.location
        if let air = air {
            // Курсор перешёл на второй дисплей (AirPlay) - возвращаем его на
            // нижний край Mac и включаем упор.
            guard air.contains(loc), wantLinux, type == .mouseMoved else { return false }
            let x = min(max(loc.x, m.minX + 1), m.maxX - 2)
            CGWarpMouseCursorPosition(CGPoint(x: x, y: m.maxY - 1))
            if edgeGate(max(dy, 1)) {
                edgeRelease(relink: false)
                return crossToLinux(x: x, m: m, air: air, ws: ws)
            }
            return true
        }
        // AirPlay-дисплея нет: «продавливание» нижнего края главного экрана.
        guard type == .mouseMoved, loc.y >= m.maxY - 1.5, dy > 0 else { return false }
        guard edgeGate(dy) else { return true }
        edgeRelease(relink: false)
        return crossToLinux(x: loc.x, m: m, air: nil, ws: ws)
    }

    /// Переход Mac -> Linux у нижнего края в точке x (координаты Mac).
    private func crossToLinux(x: Double, m: CGRect, air: CGRect?, ws: Int) -> Bool {
        let (tw, _) = tabletSize()
        if ws == 0 { linkOut.send("G 1") }  // показываем стол Linux
        let park = CGPoint(x: min(max(x, m.minX + 1), m.maxX - 2), y: m.maxY - 3)
        let lx: Double
        if let air = air {
            lx = (min(max(x, air.minX), air.maxX - 1) - air.minX) * tw / air.width
        } else {
            lx = x - anchorX(tw)
        }
        enterLinux(x: lx, y: 0, park: park, reason: "нижний край экрана Mac")
        return true
    }

    // --- установка / снятие перехвата

    var tapInstalled: Bool { lock.lock(); defer { lock.unlock() }; return tap != nil }

    func installTap() {
        lock.lock()
        if tap != nil { lock.unlock(); return }
        lock.unlock()
        guard AXIsProcessTrusted() else { return }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
                                    .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
                                    NX_SYSDEFINED]
        var mask: CGEventMask = 0
        for t in types { mask |= CGEventMask(1) << CGEventMask(t.rawValue) }
        let cb: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                log.write("перехват ввода: macOS отключила перехват (\(type == .tapDisabledByTimeout ? "таймаут" : "ввод")), включаю снова")
                if let t = triangle.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return triangle.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: cb, userInfo: nil) else {
            log.write("перехват ввода: tapCreate не удался")
            return
        }
        lock.lock(); tap = port; lock.unlock()
        let ready = DispatchSemaphore(value: 0)
        let th = Thread {
            let src = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            self.tapLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
        }
        th.name = "zb10s.tap"
        th.qualityOfService = .userInteractive
        th.start()
        ready.wait()
        log.write("перехват ввода включён (режим \(mode.rawValue))")
    }

    func removeTap() {
        releaseIfCaptured(reason: "линк пропал / режим")
        lock.lock()
        edgeRelease()
        guard let port = tap else { lock.unlock(); return }
        tap = nil
        lock.unlock()
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let l = tapLoop { CFRunLoopStop(l) }
        tapLoop = nil
        log.write("перехват ввода снят")
    }
}

let triangle = Triangle()
let debugInput = FileManager.default.fileExists(atPath: SUPPORT_DIR + "/debug-input")

// MARK: - SMC (вентилятор и температуры, без sudo)

final class SMC {
    private var conn: io_connect_t = 0
    private var tempKeys: [(String, UInt32)] = []   // ключ и его размер
    private var fanKeys: [String] = []
    private var scanned = false

    init?() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
    private static func str(_ v: UInt32) -> String {
        String(bytes: [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)],
               encoding: .ascii) ?? "????"
    }

    /// Вызов SMC: структура SMCKeyData_t (80 байт).
    private func call(_ input: [UInt8]) -> [UInt8]? {
        var inp = input
        var out = [UInt8](repeating: 0, count: 80)
        var outSize = 80
        let kr = IOConnectCallStructMethod(conn, 2, &inp, 80, &out, &outSize)
        return kr == KERN_SUCCESS && out[40] == 0 ? out : nil
    }
    private func put32(_ b: inout [UInt8], _ off: Int, _ v: UInt32) {
        withUnsafeBytes(of: v) { for i in 0..<4 { b[off + i] = $0[i] } }
    }
    private func get32(_ b: [UInt8], _ off: Int) -> UInt32 {
        var v: UInt32 = 0
        withUnsafeMutableBytes(of: &v) { for i in 0..<4 { $0[i] = b[off + i] } }
        return v
    }

    private func keyInfo(_ key: UInt32) -> (size: UInt32, type: UInt32)? {
        var b = [UInt8](repeating: 0, count: 80)
        put32(&b, 0, key); b[42] = 9
        guard let o = call(b) else { return nil }
        return (get32(o, 28), get32(o, 32))
    }

    private func readBytes(_ key: UInt32, size: UInt32) -> [UInt8]? {
        var b = [UInt8](repeating: 0, count: 80)
        put32(&b, 0, key); put32(&b, 28, size); b[42] = 5
        guard let o = call(b) else { return nil }
        return Array(o[48..<(48 + Int(min(size, 32)))])
    }

    private func readFloat(_ key: String) -> Double? {
        let k = SMC.fourCC(key)
        guard let info = keyInfo(k), let bytes = readBytes(k, size: info.size) else { return nil }
        if SMC.str(info.type) == "flt " && bytes.count >= 4 {
            var f: Float = 0
            withUnsafeMutableBytes(of: &f) { for i in 0..<4 { $0[i] = bytes[i] } }
            return Double(f)
        }
        if SMC.str(info.type) == "fpe2" && bytes.count >= 2 {
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 4
        }
        if SMC.str(info.type) == "ui8 " && bytes.count >= 1 { return Double(bytes[0]) }
        return nil
    }

    /// Один раз перебираем все ключи и запоминаем температурные датчики.
    private func scan() {
        scanned = true
        guard let cnt = readBytes(SMC.fourCC("#KEY"), size: 4) else { return }
        let total = Int(cnt[0]) << 24 | Int(cnt[1]) << 16 | Int(cnt[2]) << 8 | Int(cnt[3])
        for i in 0..<total {
            var b = [UInt8](repeating: 0, count: 80)
            put32(&b, 44, UInt32(i)); b[42] = 8
            guard let o = call(b) else { continue }
            let name = SMC.str(get32(o, 0))
            if name.hasPrefix("Tp") || name.hasPrefix("Te") || name.hasPrefix("Tg") || name.hasPrefix("Tm") {
                if let info = keyInfo(get32(o, 0)), SMC.str(info.type) == "flt " {
                    tempKeys.append((name, info.size))
                }
            }
            if name.count == 4 && name.hasPrefix("F") && name.hasSuffix("Ac") { fanKeys.append(name) }
        }
        log.write("SMC: датчиков температуры \(tempKeys.count), вентиляторов \(fanKeys.count)")
    }

    func sample() -> (fans: [Int], cpu: Double?, gpu: Double?, mem: Double?) {
        if !scanned { scan() }
        var groups: [String: [Double]] = ["cpu": [], "gpu": [], "mem": []]
        for (k, _) in tempKeys {
            guard let v = readFloat(k), v > 15, v < 125 else { continue }   // <15°C — неживые/опорные ключи
            let g = k.hasPrefix("Tg") ? "gpu" : k.hasPrefix("Tm") ? "mem" : "cpu"
            groups[g]!.append(v)
        }
        func avg(_ a: [Double]) -> Double? { a.isEmpty ? nil : (a.reduce(0, +) / Double(a.count) * 10).rounded() / 10 }
        let fans = fanKeys.compactMap { readFloat($0) }.map { Int($0.rounded()) }
        return (fans, avg(groups["cpu"]!), avg(groups["gpu"]!), avg(groups["mem"]!))
    }
}

// MARK: - метрики Mac

final class Stats {
    private var smc = SMC()
    private var lastNet: (rx: UInt64, tx: UInt64, t: Double)?

    private func memory() -> (used: UInt64, total: UInt64) {
        var total: UInt64 = 0
        var sz = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &total, &sz, nil, 0)
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, total) }
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(info.internal_page_count) - UInt64(info.purgeable_count)
        let used = (app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * page
        return (min(used, total), total)
    }

    private func disks() -> [[String: Any]] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                                      .volumeIsLocalKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                          options: [.skipHiddenVolumes]) ?? []
        var out: [[String: Any]] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(keys)),
                  v.volumeIsLocal == true, v.volumeIsBrowsable == true,
                  let total = v.volumeTotalCapacity, total > 8_000_000_000 else { continue }
            let free = v.volumeAvailableCapacityForImportantUsage.map { Int64($0) }
                ?? Int64(v.volumeAvailableCapacity ?? 0)
            out.append(["n": v.volumeName ?? u.lastPathComponent, "free": free, "total": total])
            if out.count >= 3 { break }
        }
        return out
    }

    private func primaryInterface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "zb10s-stats" as CFString, nil, nil),
              let d = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return d["PrimaryInterface"] as? String
    }

    /// 64-битные счётчики байт интерфейса (NET_RT_IFLIST2).
    private func ifBytes(_ name: String) -> (UInt64, UInt64)? {
        let idx = if_nametoindex(name)
        guard idx > 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(idx)]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return nil }
        var off = 0
        while off + MemoryLayout<if_msghdr>.size <= len {
            let hdr = buf.withUnsafeBytes { $0.load(fromByteOffset: off, as: if_msghdr.self) }
            if Int32(hdr.ifm_type) == RTM_IFINFO2 {
                let m2 = buf.withUnsafeBytes { raw -> if_msghdr2 in
                    var m = if_msghdr2()
                    withUnsafeMutableBytes(of: &m) { dst in
                        dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[off..<min(off + MemoryLayout<if_msghdr2>.size, len)]))
                    }
                    return m
                }
                return (m2.ifm_data.ifi_ibytes, m2.ifm_data.ifi_obytes)
            }
            off += Int(hdr.ifm_msglen)
            if hdr.ifm_msglen == 0 { break }
        }
        return nil
    }

    private func net() -> [String: Any] {
        guard let ifn = primaryInterface(), let (rx, tx) = ifBytes(ifn) else { return [:] }
        let now = CACurrentMediaTime()
        defer { lastNet = (rx, tx, now) }
        guard let l = lastNet, now > l.t, rx >= l.rx, tx >= l.tx else { return ["if": ifn, "rx": 0, "tx": 0] }
        let dt = now - l.t
        return ["if": ifn, "rx": Int(Double(rx - l.rx) / dt), "tx": Int(Double(tx - l.tx) / dt)]
    }

    func snapshot() -> String {
        let mem = memory()
        var d: [String: Any] = [
            "t": Int(Date().timeIntervalSince1970),
            "host": (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac",
            "mem": ["used": mem.used, "total": mem.total],
            "disks": disks(),
            "net": net(),
        ]
        if let s = smc?.sample() {
            d["fans"] = s.fans
            var t: [String: Double] = [:]
            if let v = s.cpu { t["cpu"] = v }
            if let v = s.gpu { t["gpu"] = v }
            if let v = s.mem { t["mem"] = v }
            d["temp"] = t
        }
        guard let data = try? JSONSerialization.data(withJSONObject: d),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}

// MARK: - ядро: активация по линку

final class Core {
    private var timers: [DispatchSourceTimer] = []
    private let stats = Stats()
    private let q = DispatchQueue(label: "zb10s.core")
    private var displaysAsleep = false
    private var wifiHbUntil = Date.distantPast
    private var wifiTimer: DispatchSourceTimer?
    var onChange: (() -> Void)?

    var isActive: Bool { tablet.lock.lock(); defer { tablet.lock.unlock() }; return tablet.active }

    func evaluateLink(_ why: String) {
        let up = usbLinkUp()
        tablet.lock.lock()
        let was = tablet.active
        tablet.active = up
        tablet.lock.unlock()
        if up && !was { activate(why) }
        if !up && was { deactivate(why) }
        DispatchQueue.main.async { self.onChange?() }
    }

    private func every(_ sec: Double, _ first: Double = 0.2, _ f: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + first, repeating: sec, leeway: .milliseconds(200))
        t.setEventHandler(handler: f)
        t.resume()
        timers.append(t)
    }

    private func activate(_ why: String) {
        log.write("ПЛАНШЕТ ПОДКЛЮЧЁН (\(why)) - ядро активно")
        wifiTimer?.cancel(); wifiTimer = nil
        displaysAsleep = false
        screenOut.send(ownDisplaysAsleep() ? "off" : "on")
        guardOut.send("hb")
        linkOut.send("Q")
        every(15, 15) { guardOut.send("hb") }
        // 10.12.2026: heartbeat экранному сторожу - пока Mac на связи, экран
        // планшета гаснет только вместе с дисплеями Mac (и в режиме KVM, и
        // при трансляции), а не по своему таймеру простоя.
        every(5, 5) { screenOut.send(self.displaysAsleep ? "hb off" : "hb on") }
        every(1) { self.displayTick() }
        every(15, 15) { self.idleSleepTick() }
        every(3, 0.5) { linkOut.send("S " + self.stats.snapshot()) }
        triangleSetup()
    }

    private func deactivate(_ why: String) {
        log.write("планшет отключён (\(why)) - ядро замирает")
        for t in timers { t.cancel() }
        timers.removeAll()
        DispatchQueue.main.async { triangle.removeTap() }
        // Сторожу гаджета на планшете нужен heartbeat, чтобы отличить
        // «Mac спит» от «гаджет завис».  Шлём его по Wi-Fi ещё 3 минуты,
        // потом полностью замираем (кабель, скорее всего, вынут).
        startWifiHeartbeatWindow()
    }

    private func startWifiHeartbeatWindow() {
        wifiHbUntil = Date().addingTimeInterval(180)
        wifiTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 5, repeating: 15)
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            if Date() > self.wifiHbUntil || self.isActive {
                self.wifiTimer?.cancel(); self.wifiTimer = nil
                return
            }
            sendBroadcast("hb", port: GUARD_PORT)
        }
        t.resume()
        wifiTimer = t
    }

    func triangleSetup() {
        DispatchQueue.main.async {
            guard self.isActive else { return }
            if triangle.mode == .macOnly {
                triangle.removeTap()
            } else if AXIsProcessTrusted() {
                triangle.installTap()
            }
            self.onChange?()
        }
    }

    /// Собственные дисплеи Mac (без AirPlay-планшета) спят?
    private func ownDisplaysAsleep() -> Bool {
        var n: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &n)
        if n == 0 { return true }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetActiveDisplayList(n, &ids, &n)
        let zb = zbDisplayID()
        let own = ids.filter {
            if $0 == zb { return false }
            let b = CGDisplayBounds($0)
            return !(b.width == AIRPLAY_W && b.height == AIRPLAY_H && CGDisplayIsMain($0) == 0)
        }
        if own.isEmpty { return true }
        return own.allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }

    private func displayTick() {
        let asleep = ownDisplaysAsleep()
        guard asleep != displaysAsleep else { return }
        displaysAsleep = asleep
        log.write(asleep ? "дисплеи Mac уснули -> off" : "дисплеи Mac проснулись -> on")
        screenOut.send(asleep ? "off" : "on")
        if asleep { triangle.releaseIfCaptured(reason: "сон дисплеев") }
    }

    // --- сон дисплеев при подключённом AirPlay (10.12.2026)
    //
    // Пока идёт повтор экрана, AirPlayUIAgent держит утверждение
    // PreventUserIdleDisplaySleep «com.apple.airplay.disableUserIdleDisplaySleep»,
    // и дисплеи Mac не засыпают по таймеру - а вслед за ними и планшет.
    // Снять чужое утверждение нельзя, поэтому ядро само считает простой
    // (HIDIdleTime) и по истечении «Выключать дисплей через» (pmset
    // displaysleep) усыпляет дисплеи (pmset displaysleepnow).  Если сон держит
    // кто-то ещё (видео, презентация, звук на мониторе) - не вмешиваемся.
    private var idleSleptAt = 0.0
    private var lastOtherBlockers = ""

    private func hidIdleSeconds() -> Double? {
        let srv = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard srv != 0 else { return nil }
        defer { IOObjectRelease(srv) }
        guard let v = IORegistryEntryCreateCFProperty(srv, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber else { return nil }
        return v.doubleValue / 1_000_000_000
    }

    private func displaySleepMinutes() -> Double? {
        let p = Process(); let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["-g"]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count >= 2, f[0] == "displaysleep", let m = Double(f[1]) { return m }
        }
        return nil
    }

    /// Кто держит PreventUserIdleDisplaySleep: (только AirPlay?, есть ли вообще)
    private func displaySleepBlockers() -> (onlyAirPlay: Bool, any: Bool) {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess,
              let d = dict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return (false, false) }
        // coreaudiod держит такие же утверждения, пока открыт звуковой поток
        // на устройство-дисплей (ZB10S по AirPlay) - даже в тишине, часами.
        // Видеоплееры и браузер с видео держат свои - их уважаем.
        var air = false, other: [String] = []
        for (pid, list) in d {
            for a in list where (a["AssertType"] as? String) == "PreventUserIdleDisplaySleep" {
                let name = a["AssertName"] as? String ?? "?"
                if name == "com.apple.airplay.disableUserIdleDisplaySleep" { air = true }
                else if name.hasPrefix("com.apple.audio.") && name.hasSuffix("preventuseridledisplaysleep") { air = true }
                else { other.append("\(pid):\(name)") }
            }
        }
        if !other.isEmpty { lastOtherBlockers = other.joined(separator: ", ") }
        return (air && other.isEmpty, air || !other.isEmpty)
    }

    private func idleSleepTick() {
        guard !displaysAsleep, zbDisplayID() != nil,
              let idle = hidIdleSeconds(), let mins = displaySleepMinutes(), mins > 0 else { return }
        if idle < 60 { idleSleptAt = 0; return }
        guard idle >= mins * 60, idleSleptAt == 0 else { return }
        let b = displaySleepBlockers()
        guard b.onlyAirPlay else {
            if b.any { log.write("простой \(Int(idle)) с: сон дисплеев держит не только AirPlay (\(self.lastOtherBlockers)) - не трогаю") }
            idleSleptAt = CACurrentMediaTime()   // не повторять до нового ввода
            return
        }
        idleSleptAt = CACurrentMediaTime()
        log.write("простой \(Int(idle)) с (лимит \(Int(mins)) мин), сон держит только AirPlay - усыпляю дисплеи")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]
        try? p.run()
    }

    /// Mac проснулся: если USB-линк не вернулся - даём сторожу гаджета
    /// heartbeat по Wi-Fi (окно 3 минуты) и однажды просим перепривязку.
    func didWake() {
        q.asyncAfter(deadline: .now() + 24) {
            if usbLinkUp() { return }
            log.write("после сна USB-линка нет 24 с - прошу планшет перепривязать гаджет (Wi-Fi)")
            sendBroadcast("force", port: GUARD_PORT)
            self.startWifiHeartbeatWindow()
        }
    }

    // --- события планшета (UDP 24805)

    func startEventListener() {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = EVENT_PORT.bigEndian
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_addr.s_addr = INADDR_ANY
        let ok = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard ok == 0 else { log.write("ОШИБКА: порт \(EVENT_PORT) занят"); close(fd); return }
        Thread {
            var buf = [UInt8](repeating: 0, count: 65536)   // буфер обмена до 40 КБ
            var from = sockaddr_in()
            var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
            while true {
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buf, buf.count, 0, $0, &flen)
                    }
                }
                guard n > 0 else { continue }
                // только с планшета по USB
                var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &from.sin_addr, &ip, socklen_t(INET_ADDRSTRLEN))
                let src = String(cString: ip)
                let text = String(decoding: buf[0..<n], as: UTF8.self)
                if text.hasPrefix("PT ") {
                    // тач планшета: по USB или по Wi-Fi от приёмника AirPlay
                    if src == TABLET || touchBridge.trusted(src) { touchBridge.handle(text) }
                    continue
                }
                guard src == TABLET else { continue }
                self.handleEvent(text)
            }
        }.start()
    }

    private func handleEvent(_ text: String) {
        let p = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard let cmd = p.first else { return }
        tablet.lock.lock()
        tablet.lastReply = Date()
        tablet.lock.unlock()
        switch cmd {
        case "HELLO":
            log.write("zb-link на планшете перезапущен")
            linkOut.send("Q")
        case "WS":
            let v = text.split(separator: " ").dropFirst().compactMap { Double($0) }
            guard v.count == 5 else { return }
            tablet.lock.lock()
            let changed = tablet.ws != Int(v[0])
            tablet.ws = Int(v[0]); tablet.ptrX = v[1]; tablet.ptrY = v[2]
            if v[3] > 0 && v[4] > 0 { tablet.screenW = v[3]; tablet.screenH = v[4] }
            tablet.lock.unlock()
            if changed { log.write("планшет: стол \(Int(v[0]) == 0 ? "AirPlay" : "Linux") (\(Int(v[0]) + 1)), указатель \(Int(v[1])),\(Int(v[2]))") }
            triangle.tabletWorkspace(Int(v[0]), x: v[1], y: v[2])
            DispatchQueue.main.async { self.onChange?() }
        case "C":
            if p.count == 2 { clipboardSync.fromTablet(p[1]) }
        case "T":
            guard p.count == 2, let d = p[1].data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            tablet.lock.lock()
            tablet.battery = j["bat"] as? Int ?? -1
            tablet.batteryStatus = j["status"] as? String ?? ""
            if let ws = j["ws"] as? Int { tablet.ws = ws }
            tablet.lock.unlock()
        default:
            break
        }
    }
}

let core = Core()

// MARK: - общий буфер обмена Mac <-> Linux (10.12.2026)
//
// Только текст, до 40 КБ, по USB-линку.  Mac -> Linux: раз в 0,5 с сверяем
// changeCount NSPasteboard и шлём «C <base64>» в zb-link (тот передаёт
// расширению GNOME).  Linux -> Mac: «C <base64>» на порт событий.  Эхо гасим:
// своё же changeCount не отправляем, пришедший с планшета текст не шлём назад.
final class ClipboardSync {
    private var lastCount = NSPasteboard.general.changeCount
    private var lastText: String? = nil
    private var timer: Timer?

    func start() {
        DispatchQueue.main.async {
            guard self.timer == nil else { return }
            self.lastCount = NSPasteboard.general.changeCount
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        }
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        guard core.isActive, let text = pb.string(forType: .string), text != lastText else { return }
        let data = Data(text.utf8)
        guard !data.isEmpty, data.count <= 40000 else { return }
        lastText = text
        linkOut.send("C " + data.base64EncodedString())
    }

    func fromTablet(_ b64: String) {
        guard let d = Data(base64Encoded: b64), let text = String(data: d, encoding: .utf8), !text.isEmpty else { return }
        DispatchQueue.main.async {
            guard text != self.lastText else { return }
            self.lastText = text
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            self.lastCount = pb.changeCount
        }
    }
}
let clipboardSync = ClipboardSync()

// MARK: - тач планшета -> macOS (10.12.2026)
//
// zb-touch-mac.py на планшете распознаёт жесты на AirPlay-столе и шлёт
// «PT m|d|u|c|r x y» (0..1 по экрану планшета) и «PT s dx dy» (прокрутка в
// пикселях).  Ядро переводит их в события мыши на AirPlay-дисплее.
// По Wi-Fi принимаем только от адреса, с которым у Mac установлено
// соединение AirPlay (порт 7000 приёмника).
final class TouchBridge {
    private let q = DispatchQueue(label: "zb10s.touch")
    private var leftDown = false
    private var lastClick = (t: 0.0, p: CGPoint.zero, n: 0)
    private var trustCache: [String: Double] = [:]
    private var lastLog = 0.0

    func trusted(_ ip: String) -> Bool {
        let now = CACurrentMediaTime()
        if let t = trustCache[ip], now - t < 30 { return true }
        let p = Process(); let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat"); p.arguments = ["-anp", "tcp"]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        let ok = out.split(separator: "\n").contains { $0.contains("\(ip).7000") && $0.contains("ESTABLISHED") }
        if ok { trustCache[ip] = now }
        return ok
    }

    func handle(_ text: String) {
        let f = text.split(separator: " ")
        guard f.count == 4, let a = Double(f[2]), let b = Double(f[3]) else { return }
        let cmd = String(f[1])
        q.async { self.apply(cmd, a, b) }
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint? {
        guard let d = zbDisplayID() else { return nil }
        let r = CGDisplayBounds(d)
        return CGPoint(x: r.minX + min(max(x, 0), 0.9999) * r.width, y: r.minY + min(max(y, 0), 0.9999) * r.height)
    }

    private func post(_ type: CGEventType, _ p: CGPoint, _ btn: CGMouseButton = .left, clicks: Int64 = 1) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: btn) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clicks)
        e.post(tap: .cghidEventTap)
    }

    private func apply(_ cmd: String, _ a: Double, _ b: Double) {
        if cmd == "s" {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(b), wheel2: Int32(a), wheel3: 0) else { return }
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.post(tap: .cghidEventTap)
            return
        }
        guard let p = point(a, b) else { return }
        let now = CACurrentMediaTime()
        if now - lastLog > 30 { lastLog = now; log.write("тач планшета -> Mac (\(cmd) \(Int(p.x)),\(Int(p.y)))") }
        switch cmd {
        case "m":
            post(leftDown ? .leftMouseDragged : .mouseMoved, p)
        case "d":
            leftDown = true
            post(.leftMouseDown, p)
        case "u":
            if leftDown { post(.leftMouseUp, p) }
            leftDown = false
        case "c":
            let near = hypot(p.x - lastClick.p.x, p.y - lastClick.p.y) < 12
            let n = (near && now - lastClick.t < NSEvent.doubleClickInterval) ? lastClick.n + 1 : 1
            lastClick = (now, p, n)
            post(.mouseMoved, p)
            post(.leftMouseDown, p, clicks: Int64(n))
            usleep(15000)
            post(.leftMouseUp, p, clicks: Int64(n))
        case "r":
            post(.mouseMoved, p)
            post(.rightMouseDown, p, .right)
            usleep(15000)
            post(.rightMouseUp, p, .right)
        default:
            break
        }
    }
}
let touchBridge = TouchBridge()

// MARK: - камера (HTTP API zbcam-stream на планшете)

func cameraRequest(_ path: String, done: @escaping (String?) -> Void) {
    guard let url = URL(string: "\(CAMERA_API)/\(path)") else { return done(nil) }
    var req = URLRequest(url: url)
    req.timeoutInterval = 3
    URLSession.shared.dataTask(with: req) { data, _, _ in
        done(data.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines))
    }.resume()
}

// MARK: - строка меню

final class MenuController: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    private var info: [NSMenuItem] = []
    private var modeItems: [InputMode: NSMenuItem] = [:]
    private var camItems: [String: NSMenuItem] = [:]
    private var csItem = NSMenuItem()
    private var axItem = NSMenuItem()
    private var toggleItem = NSMenuItem()

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        for _ in 0..<5 {
            let i = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            i.isEnabled = false
            info.append(i); menu.addItem(i)
        }
        axItem = NSMenuItem(title: "⚠︎ Разрешить «Универсальный доступ»…", action: #selector(openAX), keyEquivalent: "")
        axItem.target = self
        menu.addItem(axItem)
        menu.addItem(.separator())

        let head = NSMenuItem(title: "Ввод (клавиатура и мышь)", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        for (m, t) in [(InputMode.auto, "Авто — по столу планшета"), (.macOnly, "Только Mac"), (.forceLinux, "Принудительно Linux")] {
            let i = NSMenuItem(title: t, action: #selector(setMode(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = m.rawValue; i.indentationLevel = 1
            modeItems[m] = i; menu.addItem(i)
        }
        toggleItem = NSMenuItem(title: "Перекинуть ввод   ⌃⌥⇥", action: #selector(toggleInput), keyEquivalent: "")
        toggleItem.target = self; toggleItem.indentationLevel = 1
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        let cam = NSMenuItem(title: "USB-камера «ZB10S Camera»", action: nil, keyEquivalent: "")
        cam.isEnabled = false
        menu.addItem(cam)
        for (k, t) in [("front", "Фронтальная"), ("rear", "Тыльная")] {
            let i = NSMenuItem(title: t, action: #selector(setCamera(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = k; i.indentationLevel = 1
            camItems[k] = i; menu.addItem(i)
        }
        csItem = NSMenuItem(title: "Автокадрирование лица (NPU)", action: #selector(toggleCenterStage), keyEquivalent: "")
        csItem.target = self; csItem.indentationLevel = 1; csItem.isHidden = true
        menu.addItem(csItem)
        menu.addItem(.separator())
        let logItem = NSMenuItem(title: "Открыть журнал", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
        item.menu = menu
        refresh()
    }

    func refresh() {
        let active = core.isActive
        tablet.lock.lock()
        let ws = tablet.ws, bat = tablet.battery, batSt = tablet.batteryStatus, cam = tablet.camera
        let fresh = Date().timeIntervalSince(tablet.lastReply) < 10
        tablet.lock.unlock()
        let air = triangle.airplayRect() != nil
        let trusted = AXIsProcessTrusted()

        if let b = item.button {
            b.image = NSImage(systemSymbolName: triangle.captured ? "ipad.landscape.badge.play" : "ipad.landscape",
                              accessibilityDescription: "ZB10S")
            b.appearsDisabled = !active
            if b.image == nil { b.title = "ZB" }
        }
        info[0].title = active ? (fresh ? "USB: подключён (192.168.7.2)" : "USB: линк есть, планшет не отвечает")
                               : "USB: планшет не подключён — ядро спит"
        info[1].title = "AirPlay-дисплей: " + (air ? "подключён" : "нет")
        info[2].title = "Стол планшета: " + (active ? (ws == 0 ? "№1 — AirPlay" : "№\(ws + 1) — Linux") : "—")
        let charging = batSt == "Charging" ? " · заряжается" : batSt == "Full" ? " · полный" : ""
        info[3].title = "Батарея планшета: " + (active && bat >= 0 ? "\(bat)%\(charging)" : "—")
        info[4].title = "Ввод сейчас: " + (triangle.captured ? "Linux (планшет)" : "Mac")
        axItem.isHidden = trusted
        for (m, i) in modeItems { i.state = triangle.mode == m ? .on : .off; i.isEnabled = trusted }
        toggleItem.isEnabled = active && trusted && triangle.mode != .macOnly
        for (k, i) in camItems { i.state = cam == k ? .on : .off; i.isEnabled = active }
    }

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
        guard core.isActive else { return }
        cameraRequest("status") { s in
            guard let s = s else { return }
            // "uvc=front" или "uvc=rear cs=on cs_avail=1"
            var kv: [String: String] = [:]
            for part in s.split(separator: " ") {
                let a = part.split(separator: "=", maxSplits: 1).map(String.init)
                if a.count == 2 { kv[a[0]] = a[1] }
            }
            tablet.lock.lock(); tablet.camera = kv["uvc"] ?? "?"; tablet.lock.unlock()
            DispatchQueue.main.async {
                self.csItem.isHidden = kv["cs_avail"] != "1"
                self.csItem.state = kv["cs"] == "on" ? .on : .off
                self.refresh()
            }
        }
    }

    @objc func setMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = InputMode(rawValue: raw) else { return }
        if m == .macOnly { triangle.releaseIfCaptured(reason: "режим «Только Mac»") }
        triangle.lock.lock(); triangle.mode = m; triangle.lock.unlock()
        log.write("режим ввода: \(m.rawValue)")
        core.triangleSetup()
        refresh()
    }
    @objc func toggleInput() { triangle.toggle(reason: "пункт меню") }
    @objc func setCamera(_ sender: NSMenuItem) {
        guard let k = sender.representedObject as? String else { return }
        cameraRequest(k) { s in
            log.write("камера: \(k) -> \(s ?? "нет ответа")")
            tablet.lock.lock(); if s != nil { tablet.camera = k }; tablet.lock.unlock()
            DispatchQueue.main.async { self.refresh() }
        }
    }
    @objc func toggleCenterStage() {
        cameraRequest(csItem.state == .on ? "cs/off" : "cs/on") { s in
            log.write("автокадрирование: \(s ?? "нет ответа")")
        }
    }
    @objc func openAX() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: HOME + "/Library/Logs/zb10s-core.log"))
    }
}

// MARK: - main

if CommandLine.arguments.contains("--check-trust") { exit(AXIsProcessTrusted() ? 0 : 1) }
if CommandLine.arguments.contains("--selftest") {
    // Синтетические движения мыши для проверки треугольника (запускать через
    // launchd, чтобы было доверие «Универсального доступа»; ядро должно работать).
    let m = CGDisplayBounds(CGMainDisplayID())
    func move(_ dx: Double, _ dy: Double) {
        let cur = CGEvent(source: nil)?.location ?? .zero
        let to = CGPoint(x: cur.x + dx, y: min(cur.y + dy, m.maxY - 1))
        guard let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: to, mouseButton: .left) else { return }
        e.setDoubleValueField(.mouseEventDeltaX, value: dx)
        e.setDoubleValueField(.mouseEventDeltaY, value: dy)
        e.post(tap: .cghidEventTap)
        usleep(15_000)
        print("move \(dx),\(dy) -> \(CGEvent(source: nil)?.location ?? .zero)")
    }
    print("trusted=\(AXIsProcessTrusted())")
    CGWarpMouseCursorPosition(CGPoint(x: m.midX - 300, y: m.maxY - 40)); usleep(200_000)
    for _ in 0..<12 { move(0, 5) }          // к нижнему краю и за него
    usleep(500_000)
    for _ in 0..<20 { move(10, 10) }        // ходим по Linux
    usleep(300_000)
    for _ in 0..<12 { move(0, -60) }        // вверх - выход на Mac
    usleep(300_000)
    print("cursor=\(CGEvent(source: nil)?.location ?? .zero)")
    exit(0)
}
if CommandLine.arguments.contains("--stats") { let s = Stats(); _ = s.snapshot(); sleep(1); print(s.snapshot()); exit(0) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
log.write("старт ZB10S-Mac-Core 2 (Универсальный доступ: \(AXIsProcessTrusted() ? "есть" : "НЕТ - треугольник ждёт разрешения"))")
allowBackgroundCursorHide()

let menuCtl = MenuController()
core.onChange = { menuCtl.refresh() }
triangle.onChange = { menuCtl.refresh() }
core.startEventListener()

// USB-линк: события SystemConfiguration (смена IPv4 на любом интерфейсе).
var scCtx = SCDynamicStoreContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
if let store = SCDynamicStoreCreate(nil, "zb10s-core" as CFString, { _, _, _ in
    core.evaluateLink("событие сети")
}, &scCtx) {
    SCDynamicStoreSetNotificationKeys(store, nil, ["State:/Network/Interface/[^/]+/IPv4"] as CFArray)
    if let src = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
    }
}
// Разрешение «Универсальный доступ» выдали/забрали - без опроса.
DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.accessibility.api"),
                                                    object: nil, queue: .main) { _ in
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        log.write("Универсальный доступ: \(AXIsProcessTrusted() ? "есть" : "нет")")
        if !AXIsProcessTrusted() { triangle.removeTap() }
        core.triangleSetup()
    }
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
    log.write("Mac проснулся")
    core.evaluateLink("пробуждение")
    core.didWake()
}
// Конфигурация дисплеев (подключили/сняли AirPlay) - только обновить меню.
CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
    if flags.contains(.beginConfigurationFlag) { return }
    DispatchQueue.main.async { refreshZBDisplay(); menuCtl.refresh() }
}, nil)
refreshZBDisplay()

clipboardSync.start()
mediaHID.start()
let rawWheel = RawWheel()
rawWheel.start()
let audioKeeper = AudioKeeper()
audioKeeper.start()
core.evaluateLink("старт")
if !AXIsProcessTrusted() && core.isActive {
    // Один раз показываем системный запрос; дальше - пункт в меню.
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(opts)
}
app.run()
