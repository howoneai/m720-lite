import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit
import IOKit.hid
import UniformTypeIdentifiers
import WebKit

// MARK: - Logging

private let logFilePath = "/tmp/m720-lite.log"
private let logQueue = DispatchQueue(label: "com.yuyi.m720lite.log")

private func logMsg(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(message)\n"
    logQueue.async {
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logFilePath),
               let handle = FileHandle(forWritingAtPath: logFilePath) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: URL(fileURLWithPath: logFilePath))
            }
        }
    }
}

// MARK: - Configuration Model

struct KeyAction: Codable {
    let type: String // "openApp" | "screenshotRegionClipboard" | "screenshotFullClipboard" | "keystroke" | "lockScreen"
    var path: String?
    var keyCode: UInt16?
    var modifiers: [String]?
    var display: String?

    var summary: String {
        if let d = display, !d.isEmpty { return d }
        switch type {
        case "openApp":
            if let p = path {
                return "打开 " + URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent
            }
            return "打开应用"
        case "screenshotRegionClipboard":
            return "区域截图到剪贴板"
        case "screenshotFullClipboard":
            return "全屏截图到剪贴板"
        case "lockScreen":
            return "锁屏"
        case "keystroke":
            let mods = (modifiers ?? []).joined(separator: "+")
            let kc = keyCode.map { String($0) } ?? "?"
            return mods.isEmpty ? "按键 #\(kc)" : "\(mods)+#\(kc)"
        default:
            return type
        }
    }
}

struct ButtonBinding: Codable {
    let cid: UInt16
    let label: String
    let action: KeyAction
}

struct AppConfig: Codable {
    var vendorId: Int
    var productIds: [Int]
    var pointerSpeed: Double
    var invertScroll: Bool
    var bindings: [ButtonBinding]

    static let configDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/m720-lite", isDirectory: true)
    static let configURL = configDir.appendingPathComponent("config.json")

    static func defaultConfig() -> AppConfig {
        AppConfig(
            vendorId: 0x046D,
            productIds: [0xB015],
            pointerSpeed: 1.55,
            invertScroll: false,
            bindings: [
                ButtonBinding(
                    cid: 83,
                    label: "侧键后退",
                    action: KeyAction(
                        type: "keystroke",
                        keyCode: 54,
                        modifiers: [],
                        display: "右 ⌘（豆包语音）"
                    )
                ),
                ButtonBinding(
                    cid: 86,
                    label: "侧键前进",
                    action: KeyAction(
                        type: "screenshotRegionClipboard",
                        display: "区域截图到剪贴板"
                    )
                ),
                ButtonBinding(
                    cid: 82,
                    label: "中键按下",
                    action: KeyAction(
                        type: "keystroke",
                        keyCode: 49,
                        modifiers: ["ctrl", "cmd"],
                        display: "表情菜单 (⌃⌘Space)"
                    )
                ),
                ButtonBinding(
                    cid: 91,
                    label: "滚轮左倾",
                    action: KeyAction(
                        type: "keystroke",
                        keyCode: 36,
                        modifiers: [],
                        display: "回车 (Return)"
                    )
                ),
                ButtonBinding(
                    cid: 93,
                    label: "滚轮右倾",
                    action: KeyAction(
                        type: "keystroke",
                        keyCode: 48,
                        modifiers: [],
                        display: "Tab"
                    )
                ),
                ButtonBinding(
                    cid: 208,
                    label: "拇指手势键",
                    action: KeyAction(
                        type: "lockScreen",
                        display: "锁屏"
                    )
                ),
            ]
        )
    }

    static func save(_ cfg: AppConfig) {
        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let data = try? enc.encode(cfg) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    static func loadOrCreate() -> AppConfig {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configURL.path) {
            let def = defaultConfig()
            save(def)
            return def
        }
        if let data = try? Data(contentsOf: configURL),
           let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
            return cfg
        }
        logMsg("Warning: Failed to parse \(configURL.path), using defaults")
        return defaultConfig()
    }
}

// MARK: - Action Runner

final class ActionRunner {
    private let lock = NSLock()
    private var screenshotRunning = false

    func run(_ action: KeyAction, label: String) {
        logMsg("Trigger [\(label)] -> \(action.type) (\(action.summary))")
        switch action.type {
        case "openApp":
            guard let path = action.path else { return }
            openApplication(at: path)
        case "screenshotRegionClipboard":
            runScreenshot(args: ["-i", "-c"])
        case "screenshotFullClipboard":
            runScreenshot(args: ["-c"])
        case "keystroke":
            guard let code = action.keyCode else { return }
            sendKeystroke(keyCode: code, modifiers: action.modifiers ?? [])
        case "lockScreen":
            lockScreen()
        default:
            logMsg("Unknown action type: \(action.type)")
        }
    }

    private func openApplication(at path: String) {
        guard path.hasSuffix(".app") else { return }
        let url = URL(fileURLWithPath: path)
        DispatchQueue.main.async {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
                if let err = err {
                    logMsg("openApplication failed (\(path)): \(err.localizedDescription)")
                }
            }
        }
    }

    private func runScreenshot(args: [String]) {
        lock.lock()
        if screenshotRunning {
            lock.unlock()
            return
        }
        screenshotRunning = true
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                self?.lock.lock()
                self?.screenshotRunning = false
                self?.lock.unlock()
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = args
            do {
                try p.run()
                p.waitUntilExit()
            } catch {
                logMsg("screencapture error: \(error.localizedDescription)")
            }
        }
    }

    private func sendKeystroke(keyCode: UInt16, modifiers: [String]) {
        if !AXIsProcessTrusted() {
            logMsg("Keystroke blocked: Accessibility permission not granted yet")
        }
        let src = CGEventSource(stateID: .hidSystemState)

        // Native bare modifier key support (e.g. Right Command = 54 for Doubao Voice)
        let modifierKeyFlags: [UInt16: UInt64] = [
            54: 0x0010_0110, // Right Command (kCGEventFlagMaskCommand | NX_DEVICERCMDKEYMASK | 0x100)
            55: 0x0010_0108, // Left Command
            56: 0x0002_0102, // Left Shift
            60: 0x0002_0104, // Right Shift
            58: 0x0008_0120, // Left Option
            61: 0x0008_0140, // Right Option
            59: 0x0004_0101, // Left Control
            62: 0x0004_2100, // Right Control
        ]
        if modifiers.isEmpty, let downMask = modifierKeyFlags[keyCode] {
            if let down = CGEvent(source: src), let up = CGEvent(source: src) {
                down.type = .flagsChanged
                down.setIntegerValueField(.keyboardEventKeycode, value: Int64(keyCode))
                down.flags = CGEventFlags(rawValue: downMask)
                down.post(tap: .cghidEventTap)

                usleep(60_000)

                up.type = .flagsChanged
                up.setIntegerValueField(.keyboardEventKeycode, value: Int64(keyCode))
                up.flags = CGEventFlags(rawValue: 0x0000_0100)
                up.post(tap: .cghidEventTap)
            }
            return
        }

        var flags = CGEventFlags(rawValue: 0)
        for m in modifiers {
            switch m.lowercased() {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "ctrl", "control": flags.insert(.maskControl)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            default: break
            }
        }
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
            logMsg("Failed to create CGEvent for keyCode=\(keyCode)")
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(12_000)
        up.post(tap: .cghidEventTap)
    }

    private func lockScreen() {
        typealias LockFunc = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            let fn = unsafeBitCast(sym, to: LockFunc.self)
            fn()
            return
        }
        sendKeystroke(keyCode: 12, modifiers: ["ctrl", "cmd"])
    }
}

// MARK: - HID++ 2.0 M720 Controller

final class M720HIDController {
    private let swId: UInt8 = 0x0A
    private let allInspectableCIDs: [UInt16] = [82, 83, 86, 91, 93, 208]

    private var manager: IOHIDManager?
    private var activeDevice: IOHIDDevice?
    private let reportBufferCapacity = 64
    private let reportBufferPtr: UnsafeMutablePointer<UInt8>

    private(set) var config: AppConfig
    private var bindingsByCID: [UInt16: ButtonBinding] = [:]
    private let runner = ActionRunner()

    private var pendingReply: [UInt8]?
    private var waitingFeatureIdx: UInt8 = 0
    private var waitingFuncId: UInt8 = 0
    private var isConfiguring = false

    private var reprogIdx: UInt8 = 0       // 0x1B04
    private var pointerSpeedIdx: UInt8 = 0 // 0x2205
    private var hiResWheelIdx: UInt8 = 0   // 0x2121
    private var batteryIdx: UInt8 = 0      // 0x1000
    private var wirelessIdx: UInt8 = 0     // 0x1D4B

    private var divertedCIDs: Set<UInt16> = []
    private var pressedCIDs: Set<UInt16> = []

    private(set) var isConnected = false
    private(set) var lastOpenError: IOReturn = kIOReturnSuccess
    private(set) var deviceName = "M720 Triathlon"
    private(set) var batteryPercent: Int? = nil
    private var batteryTimer: Timer?

    var inspectMode: Bool = false {
        didSet {
            if oldValue != inspectMode, let dev = activeDevice, reprogIdx != 0 {
                applyDiversions(dev: dev)
            }
        }
    }

    var onStatusChanged: (() -> Void)?
    var onPhysicalButtonPressed: ((UInt16) -> Void)?

    init(config: AppConfig) {
        self.config = config
        self.reportBufferPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: reportBufferCapacity)
        self.reportBufferPtr.initialize(repeating: 0, count: reportBufferCapacity)
        rebuildBindingMap()
    }

    deinit {
        reportBufferPtr.deinitialize(count: reportBufferCapacity)
        reportBufferPtr.deallocate()
    }

    private func rebuildBindingMap() {
        bindingsByCID = Dictionary(uniqueKeysWithValues: config.bindings.map { ($0.cid, $0) })
    }

    func updateConfig(_ newConfig: AppConfig) {
        self.config = newConfig
        rebuildBindingMap()
        if let dev = activeDevice {
            configureDevice(dev: dev, attempt: 1)
        }
        onStatusChanged?()
    }

    func start() {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = mgr

        let matches: [[String: Any]] = config.productIds.map { pid in
            [
                kIOHIDVendorIDKey as String: config.vendorId,
                kIOHIDProductIDKey as String: pid,
            ]
        }
        IOHIDManagerSetDeviceMatchingMultiple(mgr, matches as CFArray)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, device in
            guard let context = context else { return }
            let me = Unmanaged<M720HIDController>.fromOpaque(context).takeUnretainedValue()
            me.handleDeviceMatched(device)
        }, ctx)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context = context else { return }
            let me = Unmanaged<M720HIDController>.fromOpaque(context).takeUnretainedValue()
            me.handleDeviceRemoved(device)
        }, ctx)

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let ret = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        lastOpenError = ret
        logMsg("IOHIDManagerOpen ret=0x\(String(ret, radix: 16))")

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            logMsg("System woke from sleep -> scheduling M720 re-apply")
            self?.scheduleReapply(delay: 1.5)
            self?.scheduleReapply(delay: 3.5)
        }

        batteryTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            self?.refreshBattery()
        }
    }

    func reapplyNow() {
        if let dev = activeDevice {
            configureDevice(dev: dev, attempt: 1)
        } else if let mgr = manager {
            let ret = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            lastOpenError = ret
            if let set = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, let dev = set.first {
                handleDeviceMatched(dev)
            }
        }
    }

    func refreshBattery() {
        guard let dev = activeDevice, batteryIdx != 0, !isConfiguring else { return }
        if let b = callHIDPP(dev: dev, featIdx: batteryIdx, funcId: 0, params: []) {
            let pct = Int(b[4])
            if pct > 0 && pct <= 100 {
                batteryPercent = pct
                onStatusChanged?()
            }
        }
    }

    func shutdownRestoreDefaults() {
        guard let dev = activeDevice, reprogIdx != 0 else { return }
        logMsg("Shutting down: restoring \(divertedCIDs.count) diverted button(s)")
        for cid in divertedCIDs {
            setDivert(dev: dev, cid: cid, divert: false)
        }
        divertedCIDs.removeAll()
        IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        activeDevice = nil
    }

    private func scheduleReapply(delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, let dev = self.activeDevice else { return }
            self.configureDevice(dev: dev, attempt: 1)
        }
    }

    private func handleDeviceMatched(_ dev: IOHIDDevice) {
        if let existing = activeDevice, CFEqual(existing, dev) {
            return
        }
        if let prod = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String {
            deviceName = prod
        }
        let openRet = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        lastOpenError = openRet
        logMsg("Matched \(deviceName), IOHIDDeviceOpen=0x\(String(openRet, radix: 16))")
        guard openRet == kIOReturnSuccess else { return }

        activeDevice = dev
        pressedCIDs.removeAll()

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(
            dev,
            reportBufferPtr,
            reportBufferCapacity,
            { context, _, _, _, reportID, report, reportLength in
                guard let context = context else { return }
                let me = Unmanaged<M720HIDController>.fromOpaque(context).takeUnretainedValue()
                let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                me.handleInputReport(reportID: reportID, bytes: bytes)
            },
            ctx
        )
        IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self, let cur = self.activeDevice, CFEqual(cur, dev) else { return }
            self.configureDevice(dev: dev, attempt: 1)
        }
    }

    private func handleDeviceRemoved(_ dev: IOHIDDevice) {
        guard let existing = activeDevice, CFEqual(existing, dev) else { return }
        logMsg("Device removed: \(deviceName)")
        activeDevice = nil
        isConnected = false
        pressedCIDs.removeAll()
        divertedCIDs.removeAll()
        onStatusChanged?()
    }

    private func applyDiversions(dev: IOHIDDevice) {
        guard reprogIdx != 0 else { return }
        let desired = inspectMode
            ? Set(allInspectableCIDs)
            : Set(config.bindings.map { $0.cid })

        for cid in allInspectableCIDs {
            let shouldDivert = desired.contains(cid)
            if shouldDivert {
                if setDivert(dev: dev, cid: cid, divert: true) {
                    divertedCIDs.insert(cid)
                }
            } else {
                setDivert(dev: dev, cid: cid, divert: false)
                divertedCIDs.remove(cid)
            }
        }
        logMsg("Diverted \(divertedCIDs.count) CIDs (inspectMode=\(inspectMode)): \(divertedCIDs.sorted())")
    }

    private func configureDevice(dev: IOHIDDevice, attempt: Int) {
        guard !isConfiguring else { return }
        isConfiguring = true
        defer { isConfiguring = false }

        guard let ping = callHIDPP(dev: dev, featIdx: 0x00, funcId: 0x01, params: [0x00, 0x00, 0x5A]) else {
            logMsg("HID++ ping failed (attempt \(attempt))")
            if attempt < 4 {
                let delay = attempt == 1 ? 0.8 : 2.0
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, let cur = self.activeDevice, CFEqual(cur, dev) else { return }
                    self.configureDevice(dev: dev, attempt: attempt + 1)
                }
            }
            return
        }
        logMsg("HID++ ping OK: protocol \(ping[4]).\(ping[5])")

        reprogIdx = queryFeatureIndex(dev: dev, featureId: 0x1B04)
        pointerSpeedIdx = queryFeatureIndex(dev: dev, featureId: 0x2205)
        hiResWheelIdx = queryFeatureIndex(dev: dev, featureId: 0x2121)
        batteryIdx = queryFeatureIndex(dev: dev, featureId: 0x1000)
        wirelessIdx = queryFeatureIndex(dev: dev, featureId: 0x1D4B)
        logMsg("Features: 0x1B04=\(reprogIdx) 0x2205=\(pointerSpeedIdx) 0x2121=\(hiResWheelIdx) 0x1000=\(batteryIdx) 0x1D4B=\(wirelessIdx)")

        if hiResWheelIdx != 0 {
            let mode: UInt8 = config.invertScroll ? 0x04 : 0x00
            _ = callHIDPP(dev: dev, featIdx: hiResWheelIdx, funcId: 0x02, params: [mode])
            logMsg("Set HiResWheel(0x2121) mode=0x\(String(mode, radix: 16)) (native macOS scroll)")
        }

        if pointerSpeedIdx != 0 {
            let clamped = max(0.2, min(1.99, config.pointerSpeed))
            let raw = UInt16((clamped * 256.0).rounded())
            _ = callHIDPP(dev: dev, featIdx: pointerSpeedIdx, funcId: 0x01, params: [UInt8(raw >> 8), UInt8(raw & 0xFF)])
            logMsg(String(format: "Set PointerSpeed(0x2205) raw=0x%04X (%.2fx)", raw, clamped))
        }

        if batteryIdx != 0, let b = callHIDPP(dev: dev, featIdx: batteryIdx, funcId: 0x00, params: []) {
            let pct = Int(b[4])
            if pct > 0 && pct <= 100 {
                batteryPercent = pct
            }
            logMsg("Battery: \(pct)%")
        }

        applyDiversions(dev: dev)

        isConnected = true
        onStatusChanged?()
    }

    private func queryFeatureIndex(dev: IOHIDDevice, featureId: UInt16) -> UInt8 {
        if let res = callHIDPP(dev: dev, featIdx: 0x00, funcId: 0x00, params: [UInt8(featureId >> 8), UInt8(featureId & 0xFF), 0x00]) {
            return res[4]
        }
        return 0
    }

    @discardableResult
    private func setDivert(dev: IOHIDDevice, cid: UInt16, divert: Bool) -> Bool {
        let flags: UInt8 = divert ? 0x03 : 0x02
        let res = callHIDPP(
            dev: dev,
            featIdx: reprogIdx,
            funcId: 0x03,
            params: [UInt8(cid >> 8), UInt8(cid & 0xFF), flags, 0x00, 0x00]
        )
        return res != nil
    }

    private func callHIDPP(dev: IOHIDDevice, featIdx: UInt8, funcId: UInt8, params: [UInt8]) -> [UInt8]? {
        var pkt = [UInt8](repeating: 0, count: 20)
        pkt[0] = 0x11
        pkt[1] = 0xFF
        pkt[2] = featIdx
        pkt[3] = (funcId << 4) | swId
        for (i, b) in params.prefix(16).enumerated() {
            pkt[4 + i] = b
        }

        pendingReply = nil
        waitingFeatureIdx = featIdx
        waitingFuncId = funcId

        let ret = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(0x11), pkt, pkt.count)
        if ret != kIOReturnSuccess {
            logMsg("SetReport failed feat=\(featIdx) func=\(funcId) err=0x\(String(ret, radix: 16))")
            return nil
        }

        let deadline = Date().addingTimeInterval(0.6)
        while pendingReply == nil && Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.005, true)
        }
        return pendingReply
    }

    private func handleInputReport(reportID: UInt32, bytes: [UInt8]) {
        guard reportID == 0x11 || bytes.first == 0x11 else { return }
        let msg = (bytes.count == 19 && reportID == 0x11) ? ([0x11] + bytes) : bytes
        guard msg.count >= 12 else { return }

        let feat = msg[2]
        let fn = msg[3] >> 4
        let sw = msg[3] & 0x0F

        if feat == 0xFF && msg[4] == waitingFeatureIdx && (msg[5] & 0x0F) == swId {
            logMsg("HID++ error code 0x\(String(msg[6], radix: 16)) for feat=\(waitingFeatureIdx) func=\(waitingFuncId)")
            pendingReply = nil
            return
        }

        if sw == swId && feat == waitingFeatureIdx && fn == waitingFuncId {
            pendingReply = msg
            return
        }

        if reprogIdx != 0 && feat == reprogIdx && fn == 0 {
            var current = Set<UInt16>()
            for i in 0..<4 {
                let hi = UInt16(msg[4 + i * 2])
                let lo = UInt16(msg[5 + i * 2])
                let cid = (hi << 8) | lo
                if cid != 0 {
                    current.insert(cid)
                }
            }
            let newlyPressed = current.subtracting(pressedCIDs)
            pressedCIDs = current
            for cid in newlyPressed {
                DispatchQueue.main.async { [weak self] in
                    self?.onPhysicalButtonPressed?(cid)
                }
                if !inspectMode, let binding = bindingsByCID[cid] {
                    runner.run(binding.action, label: binding.label)
                }
            }
            return
        }

        if wirelessIdx != 0 && feat == wirelessIdx && fn == 0 && msg[4] == 1 {
            logMsg("Wireless device reconnected (0x1D4B) -> re-applying M720 settings")
            scheduleReapply(delay: 0.25)
        }
    }
}

// MARK: - LaunchAgent Helper

enum LoginItemHelper {
    static let label = "com.yuyi.m720lite"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enable: Bool) {
        let fm = FileManager.default
        if enable {
            let execPath = Bundle.main.executablePath ?? "/Applications/M720Lite.app/Contents/MacOS/M720Lite"
            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive",
            ]
            try? fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: plistURL)
            }
        } else {
            try? fm.removeItem(at: plistURL)
        }
    }
}

// MARK: - Native Configurator Window (WKWebView)

final class DragBarView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct UIBridgeState: Codable {
    let config: AppConfig
    let isConnected: Bool
    let deviceName: String
    let batteryPercent: Int?
    let hidGranted: Bool
    let axGranted: Bool
    let loginEnabled: Bool
    let inspectMode: Bool
}

final class ConfigWindowController: NSObject, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private weak var controller: M720HIDController?
    private var onConfigUpdated: (AppConfig) -> Void
    private var window: NSWindow?
    private var webView: WKWebView?

    init(controller: M720HIDController, onConfigUpdated: @escaping (AppConfig) -> Void) {
        self.controller = controller
        self.onConfigUpdated = onConfigUpdated
        super.init()
    }

    var isOpen: Bool { window != nil }

    func show() {
        if let win = window {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            pushState()
            return
        }

        let contentRect = NSRect(x: 0, y: 0, width: 960, height: 640)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        let win = NSWindow(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
        win.title = "M720Lite"
        win.isReleasedWhenClosed = false
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isMovable = true
        win.backgroundColor = NSColor(red: 0.957, green: 0.953, blue: 0.933, alpha: 1.0)
        win.center()
        win.delegate = self

        let userContent = WKUserContentController()
        userContent.add(self, name: "m720")

        let wkCfg = WKWebViewConfiguration()
        wkCfg.userContentController = userContent

        let container = NSView(frame: contentRect)
        container.autoresizingMask = [.width, .height]

        let wv = WKWebView(frame: contentRect, configuration: wkCfg)
        wv.autoresizingMask = [.width, .height]
        wv.navigationDelegate = self
        wv.setValue(false, forKey: "drawsBackground")

        // Native draggable strip over the 52px topbar (between traffic lights on left and action buttons on right)
        let dragBar = DragBarView(frame: NSRect(x: 74, y: contentRect.height - 52, width: contentRect.width - 74 - 205, height: 52))
        dragBar.autoresizingMask = [.width, .minYMargin]

        let externalUI = AppConfig.configDir.appendingPathComponent("ui/index.html")
        if FileManager.default.fileExists(atPath: externalUI.path) {
            wv.loadFileURL(externalUI, allowingReadAccessTo: externalUI.deletingLastPathComponent())
        } else if let htmlURL = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "ui") {
            wv.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        } else {
            wv.loadHTMLString("<html><body style='font-family:-apple-system;padding:32px'>找不到界面资源文件 ui/index.html</body></html>", baseURL: nil)
        }

        container.addSubview(wv)
        container.addSubview(dragBar)
        win.contentView = container
        self.window = win
        self.webView = wv

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func pushState() {
        guard let wv = webView, let ctrl = controller else { return }
        let payload = UIBridgeState(
            config: ctrl.config,
            isConnected: ctrl.isConnected,
            deviceName: ctrl.deviceName,
            batteryPercent: ctrl.batteryPercent,
            hidGranted: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted,
            axGranted: AXIsProcessTrusted(),
            loginEnabled: LoginItemHelper.isEnabled,
            inspectMode: ctrl.inspectMode
        )
        if let data = try? JSONEncoder().encode(payload),
           let json = String(data: data, encoding: .utf8) {
            wv.evaluateJavaScript("window.m720ApplyState && window.m720ApplyState(\(json));", completionHandler: nil)
        }
    }

    func notifyPhysicalPress(cid: UInt16) {
        guard let wv = webView else { return }
        wv.evaluateJavaScript("window.m720OnPhysicalPress && window.m720OnPhysicalPress(\(cid));", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pushState()
    }

    func windowWillClose(_ notification: Notification) {
        controller?.inspectMode = false
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "m720")
        window?.delegate = nil
        webView = nil
        window = nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let cmd = body["cmd"] as? String else { return }

        switch cmd {
        case "getState":
            controller?.refreshBattery()
            pushState()

        case "saveConfig":
            if let cfgObj = body["config"],
               let data = try? JSONSerialization.data(withJSONObject: cfgObj),
               let parsed = try? JSONDecoder().decode(AppConfig.self, from: data) {
                AppConfig.save(parsed)
                onConfigUpdated(parsed)
                pushState()
            }

        case "setInspectMode":
            let enabled = (body["enabled"] as? Bool) ?? false
            controller?.inspectMode = enabled
            pushState()

        case "pickApp":
            let cid = (body["cid"] as? Int) ?? 0
            openAppPicker(forCID: cid)

        case "setLoginItem":
            let enabled = (body["enabled"] as? Bool) ?? false
            LoginItemHelper.setEnabled(enabled)
            pushState()

        case "openExternal":
            if let urlStr = body["url"] as? String,
               (urlStr.hasPrefix("https://logiweb.pages.dev") || urlStr.hasPrefix("x-apple.systempreferences:")),
               let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
            }

        case "resetDefaults":
            let def = AppConfig.defaultConfig()
            AppConfig.save(def)
            onConfigUpdated(def)
            pushState()

        case "reapply":
            controller?.reapplyNow()
            pushState()

        case "relaunch":
            let url = Bundle.main.bundleURL
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.createsNewApplicationInstance = true
            cfg.arguments = ["--open-ui"]
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }

        default:
            break
        }
    }

    private func openAppPicker(forCID cid: Int) {
        guard let win = window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要打开的应用"
        panel.prompt = "选择应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        panel.beginSheetModal(for: win) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            let escaped = (try? JSONEncoder().encode(url.path)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
            self?.webView?.evaluateJavaScript("window.m720OnAppPicked && window.m720OnAppPicked(\(cid), \(escaped));", completionHandler: nil)
        }
    }
}

// MARK: - App Delegate (Menu Bar + Window Host)

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var config: AppConfig!
    private var controller: M720HIDController!
    private var windowController: ConfigWindowController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleId = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            if running.count > 1 {
                logMsg("Another instance is already running, exiting.")
                NSApp.terminate(nil)
                return
            }
        }

        logMsg("=== M720Lite starting ===")
        config = AppConfig.loadOrCreate()

        let hidAccess = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        if hidAccess != kIOHIDAccessTypeGranted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            logMsg("Requested Input Monitoring permission (status=\(hidAccess.rawValue))")
        }

        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            logMsg("Requested Accessibility permission prompt")
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateIcon(connected: false)

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        controller = M720HIDController(config: config)
        windowController = ConfigWindowController(controller: controller) { [weak self] newCfg in
            guard let self = self else { return }
            self.config = newCfg
            self.controller.updateConfig(newCfg)
        }

        controller.onStatusChanged = { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.updateIcon(connected: self.controller.isConnected)
                if self.windowController.isOpen {
                    self.windowController.pushState()
                }
            }
        }

        controller.onPhysicalButtonPressed = { [weak self] cid in
            self?.windowController?.notifyPhysicalPress(cid: cid)
        }

        controller.start()

        if CommandLine.arguments.contains("--open-ui") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.windowController.show()
            }
        }

        signal(SIGTERM) { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        signal(SIGINT) { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdownRestoreDefaults()
        logMsg("=== M720Lite terminated cleanly ===")
    }

    private func updateIcon(connected: Bool) {
        guard let btn = statusItem.button else { return }
        let symbolName = connected ? "computermouse.fill" : "computermouse"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "M720Lite") {
            img.isTemplate = true
            btn.image = img
        } else {
            btn.title = "M720"
        }
        btn.appearsDisabled = !connected
    }

    func menuWillOpen(_ menu: NSMenu) {
        controller.refreshBattery()
        menu.removeAllItems()

        let statusText: String
        if controller.isConnected {
            if let bat = controller.batteryPercent {
                statusText = "\(controller.deviceName) · 已连接 · 电量 \(bat)%"
            } else {
                statusText = "\(controller.deviceName) · 已连接"
            }
        } else {
            statusText = "M720 未连接（等待蓝牙连接）"
        }
        let statusMenuItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        let hidGranted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        let axGranted = AXIsProcessTrusted()

        if !hidGranted {
            let hidItem = NSMenuItem(
                title: "需要「输入监控」权限（点此打开）",
                action: #selector(openInputMonitoringSettings),
                keyEquivalent: ""
            )
            hidItem.target = self
            menu.addItem(hidItem)
        }

        if !axGranted {
            let permItem = NSMenuItem(
                title: "需要「设备控制和数据访问」权限（点此打开）",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        let uiItem = NSMenuItem(title: "打开按键配置面板…", action: #selector(openConfigurator), keyEquivalent: ",")
        uiItem.target = self
        menu.addItem(uiItem)

        menu.addItem(.separator())

        for b in config.bindings {
            let item = NSMenuItem(title: "\(b.label)  →  \(b.action.summary)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let reloadItem = NSMenuItem(title: "重新接管鼠标按键", action: #selector(reloadConfig), keyEquivalent: "r")
        reloadItem.target = self
        menu.addItem(reloadItem)

        let webItem = NSMenuItem(title: "打开 LogiWeb 调滚轮/DPI", action: #selector(openLogiWeb), keyEquivalent: "")
        webItem.target = self
        menu.addItem(webItem)

        let loginItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = LoginItemHelper.isEnabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 M720Lite", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func openConfigurator() {
        windowController.show()
    }

    @objc private func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func reloadConfig() {
        config = AppConfig.loadOrCreate()
        controller.updateConfig(config)
        controller.reapplyNow()
    }

    @objc private func openLogiWeb() {
        if let url = URL(string: "https://logiweb.pages.dev") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLoginItem() {
        LoginItemHelper.setEnabled(!LoginItemHelper.isEnabled)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
