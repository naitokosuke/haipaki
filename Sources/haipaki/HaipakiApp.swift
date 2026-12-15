#if canImport(CoreGraphics)
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import HaipakiCore
import IOKit

/// kVK_F18. hidutil maps Caps Lock to this key.
let f18KeyCode: Int64 = 79
let escapeKeyCode: CGKeyCode = 53
/// kVK_ANSI_V, named in diagnostics because launchers paste with ⌘V.
let vKeyCode: Int64 = 9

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
    func now() -> Double { ProcessInfo.processInfo.systemUptime }

    func lastKeyDownTime() -> Double {
        let t = now()
        return t - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    }

    func lastFlagsChangedTime() -> Double {
        let t = now()
        return t - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .flagsChanged)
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
        // engine's timer (Resync).
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.updateTap()
            self.engine.timerFired(secureInput: IsSecureEventInputEnabled())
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
            // TapReenable, and SecureOn for .tapDisabledByUserInput.
            if let port = tap { CGEvent.tapEnable(tap: port, enable: true) }
            engine.tapReenabled()
            if config.diagnostics {
                logMessage(type == .tapDisabledByTimeout
                    ? "event tap disabled by timeout, enabled again"
                    : "event tap disabled by user input, enabled again")
            }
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
        if config.diagnostics { logEvent(type: type, event: event, input: input, decision: decision) }
        if decision.post == .escape { postEscape() }
        guard decision.pass else { return nil }
        if decision.addHyper {
            event.flags = event.flags.union(hyperFlags)
        }
        return Unmanaged.passUnretained(event)
    }

    /// Events from the keyboard come from the HID system, whose source
    /// process ID is 0. Anything else was posted by a process, for example
    /// the ⌘V of Dupin's paste (CGEventPost at kCGHIDEventTap), and is
    /// passed on exactly as posted (`Inject` in the spec).
    static func isPosted(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUnixProcessID) != 0
    }

    func classify(type: CGEventType, event: CGEvent) -> Input? {
        if Self.isPosted(event) { return .synthetic }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        switch type {
        case .keyDown where code == f18KeyCode: return isRepeat ? .capsRepeat : .capsDown
        case .keyUp where code == f18KeyCode: return .capsUp
        case .keyDown: return isRepeat ? .keyRepeat : .keyDown
        case .keyUp: return .keyUp
        case .flagsChanged:
            let isModifier = modifierBits[code] != nil || otherModifierFlags[code] != nil
            return isModifier ? .modifier : nil
        default: return nil
        }
    }

    /// One line per event for checking haipaki on a real Mac. It never
    /// names the key, only whether it is F18, Escape, V or a modifier, so
    /// the log holds nothing that was typed.
    func logEvent(type: CGEventType, event: CGEvent, input: Input, decision: Decision) {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let key: String
        switch code {
        case f18KeyCode: key = "f18"
        case Int64(escapeKeyCode): key = "escape"
        case vKeyCode: key = "v"
        case _ where modifierBits[code] != nil || otherModifierFlags[code] != nil: key = "modifier"
        default: key = "other"
        }
        let kind: String
        switch type {
        case .keyDown: kind = "keyDown"
        case .keyUp: kind = "keyUp"
        default: kind = "flagsChanged"
        }
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        let state = event.getIntegerValueField(.eventSourceStateID)
        let flags = String(event.flags.rawValue, radix: 16)
        let action = decision.pass ? (decision.addHyper ? "hyper" : "pass") : "swallow"
        let post = decision.post == .escape ? " post=escape" : ""
        logMessage("event \(kind) key=\(key) input=\(input) pid=\(pid) state=\(state) "
            + "flags=0x\(flags) held=\(!engine.isIdle) ->\(action)\(post)")
    }

    /// Posts an Escape key-down and key-up pair after the current callback
    /// returns, so it reaches apps after the event being handled. The pair
    /// is posted together, so nothing synthesized can stay down, and it
    /// carries no modifier flags, so Dupin and other apps read it as a plain
    /// Escape.
    func postEscape() {
        DispatchQueue.main.async {
            let source = CGEventSource(stateID: .privateState)
            for isDown in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: escapeKeyCode,
                                      keyDown: isDown) else {
                    continue
                }
                e.flags = []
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
