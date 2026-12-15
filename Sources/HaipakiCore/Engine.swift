// The key-handling state machine of haipaki.
//
// This file implements the hardened design of spec/Haipaki.tla
// (Hardened = TRUE). The comments name the spec action that each branch
// implements; spec/README.md has the full mapping.
//
// The engine only sees events that the event tap observes. Events that
// happen while the tap is off, during Secure Event Input or while the
// process is not running never reach it. Whether Caps Lock is held comes
// from the F18 events it saw (`HeldNow` in the spec): macOS reports an F18
// that the tap swallows as down in no key state. The engine goes back to
// idle whenever it may have missed the F18 key-up, and finds out about other
// missed input from the HID system state through `HardwareProbe`.

/// What the engine reads from the HID system state.
///
/// On macOS this is `CGEventSource` with `.hidSystemState`. All times are
/// seconds on one monotonic clock.
public protocol HardwareProbe {
    /// The current time.
    func now() -> Double
    /// The time of the last key-down event, auto-repeat included.
    func lastKeyDownTime() -> Double
    /// The time of the last flagsChanged event.
    func lastFlagsChangedTime() -> Double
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
    case modifier
    /// A key or flagsChanged event that another process posted, for example
    /// the ⌘V of Dupin's paste. `Inject` in the spec.
    case synthetic
}

/// An event that the app posts. It is always posted as a key-down and
/// key-up pair, so it can never stay down.
public enum Synthetic: Equatable, Sendable {
    case escape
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
    public static func deliver(hyper: Bool) -> Decision {
        Decision(pass: true, addHyper: hyper)
    }
}

/// Settings that change what the engine does.
public struct EngineSettings: Equatable, Sendable {
    /// Post Escape when Caps Lock is tapped alone.
    public var tapEscape: Bool
    /// A Caps Lock press longer than this is not a tap.
    public var tapWindow: Double

    public init(tapEscape: Bool = true, tapWindow: Double = 0.2) {
        self.tapEscape = tapEscape
        self.tapWindow = tapWindow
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

public struct Engine: Sendable {
    public var settings: EngineSettings
    public private(set) var hyper: HyperState = .idle

    /// The clocks of the event and of the HID system state are read at
    /// slightly different moments. An input counts as missed only if it is
    /// later than the snapshot by more than this.
    public static let clockSlack = 0.002

    public init(settings: EngineSettings = EngineSettings()) {
        self.settings = settings
    }

    /// The state machine is at rest. `ReturnsToIdle` in the spec says the
    /// engine always gets here once every key is up.
    public var isIdle: Bool { hyper == .idle }

    /// Whether Caps Lock is held, from the F18 events the tap saw (`HeldNow`).
    var held: Bool { hyper != .idle }

    /// Handles one event that the tap observed.
    public mutating func handle(_ input: Input, _ probe: HardwareProbe) -> Decision {
        switch input {
        case .capsDown:
            // CapsDown, observed branch.
            hyper = .pending(since: probe.now(), expired: false)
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
               probe.now() - since <= settings.tapWindow,
               !Self.missedInput(since: since, probe) {
                post = .escape
            }
            hyper = .idle
            return Decision(pass: false, post: post)

        case .keyDown, .keyRepeat, .modifier:
            // KeyDown / KeyRepeat / ModDown / ModUp: Pass, which spoils a tap.
            let hyper = held
            spoilTap()
            return .deliver(hyper: hyper)

        case .keyUp:
            // KeyUp: PassS(..., FALSE). A key-up spoils nothing.
            return .deliver(hyper: held)

        case .synthetic:
            // Inject, hardened: deliver exactly as posted and leave the
            // state alone.
            return .deliver(hyper: false)
        }
    }

    /// The app's 1 s timer.
    /// Resync: Hyper goes back to idle while Secure Event Input is on, in
    /// case the tap-disabled event that announces it was missed.
    public mutating func timerFired(secureInput: Bool) {
        if secureInput { hyper = .idle }
    }

    /// The tap was disabled, by a timeout (TapReenable) or by Secure Event
    /// Input (SecureOn), and is enabled again. The F18 key-up may come or
    /// have come while the tap cannot see it, so Hyper goes back to idle.
    public mutating func tapReenabled() {
        hyper = .idle
    }

    // MARK: - Helpers

    /// Pending -> Chord (the `spoils` branch of PassS).
    private mutating func spoilTap() {
        if case .pending = hyper { hyper = .chord }
    }

    /// capsDirty: some key-down or flagsChanged event happened after the
    /// snapshot that the app did not handle itself. Key-ups are not counted;
    /// see KeyUp in the spec.
    static func missedInput(since: Double, _ probe: HardwareProbe) -> Bool {
        probe.lastKeyDownTime() > since + clockSlack
            || probe.lastFlagsChangedTime() > since + clockSlack
    }
}
