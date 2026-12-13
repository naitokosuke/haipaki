#if canImport(CoreGraphics)
import ApplicationServices
import CoreGraphics
import Foundation
import HaipakiCore
import IOKit

/// kVK_F18. hidutil maps Caps Lock to this key.
let f18KeyCode: Int64 = 79
let escapeKeyCode: CGKeyCode = 53

/// Marks the events that haipaki posts, so that it never handles its own.
let syntheticMarker: Int64 = 0x6861_6970 // "haip"

/// Modifier key codes and the device-dependent flag bit of each
/// (NX_DEVICE*KEYMASK in IOLLEvent.h).
let modifierBits: [Int64: UInt64] = [
    59: 0x0000_0001, // left control
    62: 0x0000_2000, // right control
    56: 0x0000_0002, // left shift
    60: 0x0000_0004, // right shift
    55: 0x0000_0008, // left command
    54: 0x0000_0010, // right command
    58: 0x0000_0020, // left option
    61: 0x0000_0040, // right option
]
let controlKeyCodes: Set<Int64> = [59, 62]
/// Fn and Caps Lock change device-independent flags only.
let otherModifierFlags: [Int64: CGEventFlags] = [
    63: .maskSecondaryFn,
    57: .maskAlphaShift,
]

func cgFlags(_ names: [Config.ModifierName]) -> CGEventFlags {
    var flags: CGEventFlags = []
    for name in names {
        switch name {
        case .control: flags.insert(.maskControl)
        case .option: flags.insert(.maskAlternate)
        case .command: flags.insert(.maskCommand)
        case .shift: flags.insert(.maskShift)
        }
    }
    return flags
}

/// The HID system state, read with CGEventSource. `now()` is read before the
/// "seconds since" value, so a computed event time is never later than the
/// real one.
struct HIDProbe: HardwareProbe {
    static let ignoredForOtherKeys: Set<Int64> =
        Set(modifierBits.keys).union(otherModifierFlags.keys).union([f18KeyCode])

    func now() -> Double { ProcessInfo.processInfo.systemUptime }

    func isF18Down() -> Bool {
        CGEventSource.keyState(.hidSystemState, key: CGKeyCode(f18KeyCode))
    }

    func isOtherKeyDown() -> Bool {
        (0..<128).contains { code in
            !Self.ignoredForOtherKeys.contains(Int64(code))
                && CGEventSource.keyState(.hidSystemState, key: CGKeyCode(code))
        }
    }

    func lastKeyDownTime() -> Double {
        let t = now()
        return t - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    }

    func lastFlagsChangedTime() -> Double {
        let t = now()
        return t - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .flagsChanged)
    }

    func flagsChangedCount() -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .flagsChanged)
    }
}

/// Applies and removes the Caps Lock -> F18 mapping with hidutil.
enum HIDUtil {
    static let mapping = #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":0x70000006D}]}"#
    static let empty = #"{"UserKeyMapping":[]}"#

    static func apply() { run(mapping) }
    static func remove() { run(empty) }

    private static func run(_ json: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--set", json]
        p.standardOutput = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 { logMessage("hidutil exited with \(p.terminationStatus)") }
        } catch {
            logMessage("could not run hidutil: \(error)")
        }
    }
}

final class HaipakiApp {
    let config: Config
    let hyperFlags: CGEventFlags
    let triggerFlags: CGEventFlags
    var engine: Engine
    let probe = HIDProbe()

    var tap: CFMachPort?
    var tapSource: CFRunLoopSource?
    var notifyPort: IONotificationPortRef?
    var keyboardIterator: io_iterator_t = 0
    var signalSources: [DispatchSourceSignal] = []
    var reapplyPending = false

    init(config: Config) {
        self.config = config
        self.hyperFlags = cgFlags(config.hyperModifiers)
        self.triggerFlags = cgFlags(config.doubleTapControl.modifiers)
        self.engine = Engine(settings: config.engineSettings)
    }

    func run() -> Never {
        HIDUtil.apply()
        watchKeyboards()
        handleSignals()

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            logMessage("waiting for Accessibility permission")
        }
        updateTap()

        // Every second: follow the Accessibility permission, and run the
        // engine's timer (Resync and the double-tap window).
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.updateTap()
            self.engine.timerFired(self.probe)
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.run()
        exit(0)
    }

    // MARK: Event tap

    /// Creates the tap once Accessibility is granted, and removes it as soon
    /// as the permission is gone: a tap that loses the permission can freeze
    /// keyboard input.
    func updateTap() {
        let trusted = AXIsProcessTrusted()
        if trusted && tap == nil {
            createTap()
        } else if !trusted && tap != nil {
            logMessage("Accessibility permission was removed, stopping the event tap")
            removeTap()
        }
    }

    func createTap() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: tapCallback, userInfo: me) else {
            logMessage("could not create the event tap")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        tapSource = source
        logMessage("event tap started")
    }

    func removeTap() {
        if let port = tap {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source = tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        tapSource = nil
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // TapReenable.
            if let port = tap { CGEvent.tapEnable(tap: port, enable: true) }
            engine.tapReenabled()
            return Unmanaged.passUnretained(event)
        case .keyDown, .keyUp, .flagsChanged:
            break
        default:
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == syntheticMarker {
            return Unmanaged.passUnretained(event)
        }
        guard let input = classify(type: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }

        let decision = engine.handle(input, probe)
        if let post = decision.post { postPair(post) }
        guard decision.pass else { return nil }
        if decision.addHyper {
            event.flags = event.flags.union(hyperFlags)
        }
        return Unmanaged.passUnretained(event)
    }

    func classify(type: CGEventType, event: CGEvent) -> Input? {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        switch type {
        case .keyDown where code == f18KeyCode: return isRepeat ? .capsRepeat : .capsDown
        case .keyUp where code == f18KeyCode: return .capsUp
        case .keyDown: return isRepeat ? .keyRepeat : .keyDown
        case .keyUp: return .keyUp
        case .flagsChanged: return modifier(code: code, flags: event.flags)
        default: return nil
        }
    }

    func modifier(code: Int64, flags: CGEventFlags) -> Input? {
        let raw = flags.rawValue
        var down: [Int64: Bool] = [:]
        for (key, bit) in modifierBits { down[key] = raw & bit != 0 }
        for (key, flag) in otherModifierFlags { down[key] = flags.contains(flag) }
        guard let isDown = down[code] else { return nil }
        let othersDown = down.contains { key, value in key != code && value }
        return .modifier(Modifier(isControl: controlKeyCodes.contains(code),
                                  isDown: isDown, othersDown: othersDown))
    }

    /// Posts a key-down and key-up pair after the current callback returns,
    /// so it reaches apps after the event being handled. The pair is posted
    /// together, so nothing synthesized can stay down.
    func postPair(_ synthetic: Synthetic) {
        let key: CGKeyCode
        let flags: CGEventFlags
        switch synthetic {
        case .escape:
            key = escapeKeyCode
            flags = []
        case .trigger:
            key = CGKeyCode(config.doubleTapControl.keyCode)
            flags = triggerFlags
        }
        DispatchQueue.main.async {
            let source = CGEventSource(stateID: .privateState)
            for isDown in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else {
                    continue
                }
                e.flags = flags
                e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
                e.post(tap: .cgSessionEventTap)
            }
        }
    }

    // MARK: Keyboards

    /// The hidutil mapping is lost when the last keyboard goes away, so it is
    /// applied again whenever a keyboard appears.
    func watchKeyboards() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(),
                           IONotificationPortGetRunLoopSource(port).takeUnretainedValue(),
                           .defaultMode)
        let matching = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        matching["PrimaryUsagePage"] = 0x01 // Generic Desktop
        matching["PrimaryUsage"] = 0x06     // Keyboard
        let me = Unmanaged.passUnretained(self).toOpaque()
        let result = IOServiceAddMatchingNotification(
            port, kIOFirstMatchNotification, matching as CFDictionary, keyboardCallback, me, &keyboardIterator)
        if result != KERN_SUCCESS {
            logMessage("could not watch for keyboards (\(result))")
            return
        }
        drainKeyboards(keyboardIterator)
    }

    func drainKeyboards(_ iterator: io_iterator_t) {
        var found = false
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
            found = true
        }
        guard found, !reapplyPending else { return }
        reapplyPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.reapplyPending = false
            HIDUtil.apply()
        }
    }

    // MARK: Exit

    func handleSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.removeTap()
                HIDUtil.remove()
                logMessage("stopped")
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                         refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let app = Unmanaged<HaipakiApp>.fromOpaque(refcon).takeUnretainedValue()
    return app.handle(type: type, event: event)
}

private func keyboardCallback(refcon: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    guard let refcon else { return }
    let app = Unmanaged<HaipakiApp>.fromOpaque(refcon).takeUnretainedValue()
    app.drainKeyboards(iterator)
}
#endif
