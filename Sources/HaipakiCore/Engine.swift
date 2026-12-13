// The key-handling state machine of haipaki.
//
// This file implements the hardened design of spec/Haipaki.tla
// (Hardened = TRUE). The comments name the spec action that each branch
// implements; spec/README.md has the full mapping.
//
// The engine only sees events that the event tap observes. Events that
// happen while the tap is off, during Secure Event Input or while the
// process is not running never reach it; the engine finds out about them
// from the HID system state through `HardwareProbe`.

/// What the engine reads from the HID system state.
///
/// On macOS this is `CGEventSource` with `.hidSystemState`. All times are
/// seconds on one monotonic clock.
public protocol HardwareProbe {
    /// The current time.
    func now() -> Double
    /// Whether F18 (Caps Lock after the hidutil remap) is physically down.
    /// This is `HeldNow` in the spec.
    func isF18Down() -> Bool
    /// Whether any key other than F18 and the modifier keys is down.
    func isOtherKeyDown() -> Bool
    /// The time of the last key-down event, auto-repeat included.
    func lastKeyDownTime() -> Double
    /// The time of the last flagsChanged event.
    func lastFlagsChangedTime() -> Double
    /// A counter that moves by one on every flagsChanged event.
    func flagsChangedCount() -> UInt32
}

/// A key event that the tap observed.
public enum Input: Equatable, Sendable {
    case capsDown
    case capsRepeat
    case capsUp
    case keyDown
    case keyRepeat
    case keyUp
    /// A flagsChanged event of a real modifier key.
    case modifier(Modifier)
}

/// One modifier key that changed.
public struct Modifier: Equatable, Sendable {
    /// The key is Control (left or right).
    public var isControl: Bool
    /// The key went down (false: it went up).
    public var isDown: Bool
    /// Some other modifier key is down, before and after this event.
    public var othersDown: Bool

    public init(isControl: Bool, isDown: Bool, othersDown: Bool) {
        self.isControl = isControl
        self.isDown = isDown
        self.othersDown = othersDown
    }
}

/// An event that the app posts. It is always posted as a key-down and
/// key-up pair, so it can never stay down.
public enum Synthetic: Equatable, Sendable {
    case escape
    case trigger
}

/// What the tap does with the event it is handling.
public struct Decision: Equatable, Sendable {
    /// Deliver the event (false: swallow it).
    public var pass: Bool
    /// Add the Hyper flags to the delivered event.
    public var addHyper: Bool
    /// An event pair to post.
    public var post: Synthetic?

    public init(pass: Bool, addHyper: Bool = false, post: Synthetic? = nil) {
        self.pass = pass
        self.addHyper = addHyper
        self.post = post
    }

    public static let swallow = Decision(pass: false)
    public static func deliver(hyper: Bool, post: Synthetic? = nil) -> Decision {
        Decision(pass: true, addHyper: hyper, post: post)
    }
}

/// Settings that change what the engine does.
public struct EngineSettings: Equatable, Sendable {
    /// Post Escape when Caps Lock is tapped alone.
    public var tapEscape: Bool
    /// A Caps Lock press longer than this is not a tap.
    public var tapWindow: Double
    /// Post the trigger on a Control double tap.
    public var doubleTapControl: Bool
    /// Both Control presses of a double tap fall within this window.
    public var doubleTapWindow: Double

    public init(tapEscape: Bool = true, tapWindow: Double = 0.2,
                doubleTapControl: Bool = false, doubleTapWindow: Double = 0.4) {
        self.tapEscape = tapEscape
        self.tapWindow = tapWindow
        self.doubleTapControl = doubleTapControl
        self.doubleTapWindow = doubleTapWindow
    }
}

/// `hyper` in the spec.
public enum HyperState: Equatable, Sendable {
    case idle
    /// Caps Lock is down and nothing else has happened yet. `since` is when
    /// the app saw F18 go down; it is also the snapshot for `capsDirty`.
    case pending(since: Double, expired: Bool)
    case chord
}

/// What the app records when it sees the first Control press of a double
/// tap: the snapshot for `ctrlDirty`.
public struct ControlSnapshot: Equatable, Sendable {
    public var time: Double
    public var flagsChangedCount: UInt32
}

/// `ctrlDet` in the spec.
public enum ControlState: Equatable, Sendable {
    case idle
    case down1(ControlSnapshot)
    case up1(ControlSnapshot)
    case down2(ControlSnapshot)

    var snapshot: ControlSnapshot? {
        switch self {
        case .idle: nil
        case .down1(let s), .up1(let s), .down2(let s): s
        }
    }
}

public struct Engine: Sendable {
    public var settings: EngineSettings
    public private(set) var hyper: HyperState = .idle
    public private(set) var control: ControlState = .idle

    /// The clocks of the event and of the HID system state are read at
    /// slightly different moments. An input counts as missed only if it is
    /// later than the snapshot by more than this.
    public static let clockSlack = 0.002

    /// On a double tap, the flagsChanged counter moves by exactly three
    /// between the first press and the second release (up, down, up).
    static let doubleTapFlagsDelta: UInt32 = 3

    public init(settings: EngineSettings = EngineSettings()) {
        self.settings = settings
    }

    /// Both state machines are at rest. `ReturnsToIdle` in the spec says the
    /// engine always gets here once every key is up.
    public var isIdle: Bool { hyper == .idle && control == .idle }

    /// Handles one event that the tap observed.
    public mutating func handle(_ input: Input, _ probe: HardwareProbe) -> Decision {
        let now = probe.now()
        expireControl(now)

        switch input {
        case .capsDown:
            // CapsDown, observed branch.
            hyper = .pending(since: now, expired: false)
            control = .idle
            return .swallow

        case .capsRepeat:
            // CapsRepeat. The spec leaves the state alone. Here an F18
            // auto-repeat also ends the tap window: the key-repeat delay is
            // longer than the tap window, and a repeat is itself a key-down,
            // so the missed-input check could not tell it from another key.
            // This can only remove an Escape, never add one.
            if case .pending(let since, _) = hyper {
                hyper = .pending(since: since, expired: true)
            }
            return .swallow

        case .capsUp:
            // CapsUp, observed branch: Escape iff Pending, the window has
            // not passed (TickCaps), and nothing was missed (capsDirty).
            var post: Synthetic? = nil
            if case .pending(let since, let expired) = hyper,
               settings.tapEscape,
               !expired,
               now - since <= settings.tapWindow,
               !Self.missedInput(since: since, probe) {
                post = .escape
            }
            hyper = .idle
            return Decision(pass: false, post: post)

        case .keyDown, .keyRepeat:
            // KeyDown / KeyRepeat: Pass with spoils, and reset the detector.
            let held = probe.isF18Down()
            spoilTap()
            control = .idle
            return .deliver(hyper: held)

        case .keyUp:
            // KeyUp: PassS(..., FALSE). A key-up spoils nothing.
            return .deliver(hyper: probe.isF18Down())

        case .modifier(let m) where !m.isControl:
            // ModDown / ModUp for a modifier other than Control.
            let held = probe.isF18Down()
            spoilTap()
            control = .idle
            return .deliver(hyper: held)

        case .modifier(let m) where m.isDown:
            // ModDown(Ctrl).
            let held = probe.isF18Down()
            spoilTap()
            guard settings.doubleTapControl else { return .deliver(hyper: held) }
            let appClean = !m.othersDown && !probe.isOtherKeyDown() && !held
            if !appClean {
                control = .idle
            } else if case .up1(let s) = control {
                control = .down2(s)
            } else {
                control = .down1(ControlSnapshot(
                    time: now, flagsChangedCount: probe.flagsChangedCount()))
            }
            return .deliver(hyper: held)

        case .modifier(let m):
            // ModUp(Ctrl): trigger iff Down2, no modifier left down, and
            // nothing was missed (ctrlDirty).
            let held = probe.isF18Down()
            spoilTap()
            guard settings.doubleTapControl else { return .deliver(hyper: held) }
            var post: Synthetic? = nil
            if case .down2(let s) = control, !m.othersDown,
               !Self.missedInput(since: s, probe) {
                post = .trigger
            }
            if case .down1(let s) = control, !m.othersDown {
                control = .up1(s)
            } else {
                control = .idle
            }
            return .deliver(hyper: held, post: post)
        }
    }

    /// The app's 1 s timer.
    /// Resync: Hyper goes back to idle when F18 is physically up.
    /// TickCtrl: the double-tap window passes.
    public mutating func timerFired(_ probe: HardwareProbe) {
        let now = probe.now()
        expireControl(now)
        if hyper != .idle && !probe.isF18Down() {
            hyper = .idle
        }
    }

    /// The tap was disabled and is enabled again (TapReenable). The hardened
    /// design keeps its state on purpose: a reset would drop the Escape of a
    /// tap in progress, and the probe already covers what the tap missed.
    public mutating func tapReenabled() {}

    // MARK: - Helpers

    /// Pending -> Chord (the `spoils` branch of PassS).
    private mutating func spoilTap() {
        if case .pending = hyper { hyper = .chord }
    }

    /// TickCtrl, applied when the app next looks at the detector.
    private mutating func expireControl(_ now: Double) {
        if let s = control.snapshot, now - s.time > settings.doubleTapWindow {
            control = .idle
        }
    }

    /// capsDirty: some key-down or flagsChanged event happened after the
    /// snapshot that the app did not handle itself. Key-ups are not counted;
    /// see KeyUp in the spec.
    static func missedInput(since: Double, _ probe: HardwareProbe) -> Bool {
        probe.lastKeyDownTime() > since + clockSlack
            || probe.lastFlagsChangedTime() > since + clockSlack
    }

    /// ctrlDirty: some key-down happened after the first Control press, or
    /// some flagsChanged event other than the three of the double tap.
    static func missedInput(since s: ControlSnapshot, _ probe: HardwareProbe) -> Bool {
        probe.lastKeyDownTime() > s.time + clockSlack
            || probe.flagsChangedCount() &- s.flagsChangedCount != doubleTapFlagsDelta
    }
}
