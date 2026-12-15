@testable import HaipakiCore

/// A keyboard, the HID system state and the environment of spec/Haipaki.tla,
/// driving a real `Engine`. Events go to the engine only while the tap
/// observes them, as in the spec. The simulator also keeps the spec's ghost
/// variables and checks the spec's properties after every step.
final class Simulator: HardwareProbe {
    static let keys = [1, 2, 3]
    enum Mod: CaseIterable { case control, shift, command }

    let settings: EngineSettings
    var engine: Engine

    // Physical state and the HID system state.
    var t = 100.0
    var caps = false
    var keys: Set<Int> = []
    var mods: Set<Mod> = []
    var lastKeyDown = 0.0
    var lastFlags = 0.0

    // Environment.
    var running = true
    var tapOn = true
    var secure = false
    var observing: Bool { running && tapOn && !secure }

    // Ghosts (gCapsClean, gCapsSeen, gInjected).
    var capsDownAt = 0.0
    var capsCleanFlag = false
    var capsSeen = false
    var injected = false

    var posted: [Synthetic] = []
    var violations: [String] = []

    init(_ settings: EngineSettings = EngineSettings()) {
        self.settings = settings
        self.engine = Engine(settings: settings)
    }

    // MARK: HardwareProbe

    func now() -> Double { t }
    func lastKeyDownTime() -> Double { lastKeyDown }
    func lastFlagsChangedTime() -> Double { lastFlags }

    // MARK: Time

    func wait(_ dt: Double) { t += dt }

    var capsClean: Bool { capsCleanFlag && t - capsDownAt <= settings.tapWindow }

    func timer() {
        if running { engine.timerFired(secureInput: secure) }
    }

    // MARK: Caps Lock (F18)

    func capsDown() {
        precondition(!caps)
        wait(0.01)
        caps = true
        lastKeyDown = t
        capsDownAt = t
        capsCleanFlag = true
        capsSeen = observing
        injected = false
        deliver(.capsDown, isCaps: true)
    }

    /// Auto-repeat starts only after the key-repeat delay, which is longer
    /// than the tap window.
    func capsRepeat() {
        precondition(caps)
        if t - capsDownAt <= settings.tapWindow { wait(settings.tapWindow) }
        wait(0.01)
        lastKeyDown = t
        deliver(.capsRepeat, isCaps: true)
    }

    func capsUp() {
        precondition(caps)
        wait(0.01)
        let clean = capsClean
        let seen = capsSeen
        caps = false
        let d = deliver(.capsUp, isCaps: true)
        if d?.post == .escape && !clean {
            violations.append("EscapeOnlyOnCleanTap")
        }
        if observing && seen && clean && !injected && settings.tapEscape && d?.post != .escape {
            violations.append("EscapeOnObservedCleanTap")
        }
    }

    // MARK: Ordinary keys

    func keyDown(_ k: Int) {
        precondition(!keys.contains(k))
        wait(0.01)
        keys.insert(k)
        lastKeyDown = t
        capsCleanFlag = false
        deliver(.keyDown)
    }

    func keyRepeat(_ k: Int) {
        precondition(keys.contains(k))
        wait(0.01)
        lastKeyDown = t
        capsCleanFlag = false
        deliver(.keyRepeat)
    }

    func keyUp(_ k: Int) {
        precondition(keys.contains(k))
        wait(0.01)
        keys.remove(k)
        deliver(.keyUp)
    }

    // MARK: Modifiers

    func modDown(_ m: Mod) {
        precondition(!mods.contains(m))
        wait(0.01)
        mods.insert(m)
        capsCleanFlag = false
        lastFlags = t
        deliver(.modifier)
    }

    func modUp(_ m: Mod) {
        precondition(mods.contains(m))
        wait(0.01)
        mods.remove(m)
        capsCleanFlag = false
        lastFlags = t
        deliver(.modifier)
    }

    // MARK: Events posted by other processes

    /// Another process posts a key-down and key-up pair (Inject). Whether
    /// macOS counts it in the HID system state is not known, so the caller
    /// picks.
    func inject(countsAsInput: Bool) {
        wait(0.01)
        injected = true
        if countsAsInput { lastKeyDown = t }
        guard observing else { return }
        for _ in 0..<2 {
            let d = engine.handle(.synthetic, self)
            if d != .deliver(hyper: false) { violations.append("SyntheticUntouched") }
        }
    }

    // MARK: Environment

    func tapTimeout() { if running { tapOn = false; capsSeen = false } }
    func tapReenable() {
        if running && !tapOn { tapOn = true; engine.tapReenabled() }
    }
    /// Secure Event Input disables the tap by user input; the app enables it
    /// again at once, but sees nothing until Secure Event Input ends.
    func secureOn() {
        guard !secure else { return }
        secure = true
        capsSeen = false
        if running { engine.tapReenabled() }
    }
    func secureOff() { secure = false }
    func crash() { running = false; capsSeen = false }
    func restart() {
        if !running {
            running = true
            tapOn = true
            engine = Engine(settings: settings)
        }
    }

    // MARK: Internals

    @discardableResult
    private func deliver(_ input: Input, isCaps: Bool = false) -> Decision? {
        guard observing else { return nil }
        let d = engine.handle(input, self)
        if let p = d.post { posted.append(p) }
        if isCaps {
            if d.pass { violations.append("F18 must be swallowed") }
        } else {
            // FlagsExact: real keys and modifiers are never dropped.
            if !d.pass { violations.append("FlagsExact: event dropped") }
            if d.addHyper && !caps { violations.append("HyperOnlyWhileCapsHeld") }
            if caps && capsSeen && !d.addHyper { violations.append("HyperWheneverCapsHeld") }
        }
        return d
    }
}
