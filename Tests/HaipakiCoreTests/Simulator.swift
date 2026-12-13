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
    var flagsCount: UInt32 = 0

    // Environment.
    var running = true
    var tapOn = true
    var secure = false
    var observing: Bool { running && tapOn && !secure }

    // Ghosts (gCapsClean, gCtrlTaps, gCapsSeen).
    var capsDownAt = 0.0
    var capsCleanFlag = false
    var capsSeen = false
    /// Times of the clean Control presses since the last other input.
    var ctrlPresses: [Double] = []

    var posted: [Synthetic] = []
    var violations: [String] = []

    init(_ settings: EngineSettings = EngineSettings(doubleTapControl: true)) {
        self.settings = settings
        self.engine = Engine(settings: settings)
    }

    // MARK: HardwareProbe

    func now() -> Double { t }
    func isF18Down() -> Bool { caps }
    func isOtherKeyDown() -> Bool { !keys.isEmpty }
    func lastKeyDownTime() -> Double { lastKeyDown }
    func lastFlagsChangedTime() -> Double { lastFlags }
    func flagsChangedCount() -> UInt32 { flagsCount }

    // MARK: Time

    func wait(_ dt: Double) { t += dt }

    var capsClean: Bool { capsCleanFlag && t - capsDownAt <= settings.tapWindow }

    func timer() {
        if running { engine.timerFired(self) }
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
        resetCtrlTaps()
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
        resetCtrlTaps()
        let d = deliver(.capsUp, isCaps: true)
        if d?.post == .escape && !clean {
            violations.append("EscapeOnlyOnCleanTap")
        }
        if observing && seen && clean && settings.tapEscape && d?.post != .escape {
            violations.append("EscapeOnObservedCleanTap")
        }
    }

    // MARK: Ordinary keys

    func keyDown(_ k: Int) {
        precondition(!keys.contains(k))
        wait(0.01)
        keys.insert(k)
        lastKeyDown = t
        otherInput()
        deliver(.keyDown)
    }

    func keyRepeat(_ k: Int) {
        precondition(keys.contains(k))
        wait(0.01)
        lastKeyDown = t
        otherInput()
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
        let others = !mods.isEmpty
        if m == .control {
            let clean = mods.isEmpty && keys.isEmpty && !caps
            capsCleanFlag = false
            if clean {
                ctrlPresses.append(t)
            } else {
                ctrlPresses = []
            }
        } else {
            otherInput()
        }
        mods.insert(m)
        flagsChanged()
        deliver(.modifier(Modifier(isControl: m == .control, isDown: true, othersDown: others)))
    }

    func modUp(_ m: Mod) {
        precondition(mods.contains(m))
        wait(0.01)
        mods.remove(m)
        if m == .control {
            capsCleanFlag = false
        } else {
            otherInput()
        }
        flagsChanged()
        // gCtrlTaps: clean presses within the window that ends now.
        let taps = ctrlPresses.filter { t - $0 <= settings.doubleTapWindow }.count
        let d = deliver(.modifier(Modifier(isControl: m == .control, isDown: false,
                                           othersDown: !mods.isEmpty)))
        if d?.post == .trigger && !(taps >= 2 && !mods.contains(.control)) {
            violations.append("TriggerOnlyOnDoubleTap")
        }
    }

    // MARK: Environment

    func tapTimeout() { if running { tapOn = false } }
    func tapReenable() {
        if running && !tapOn { tapOn = true; engine.tapReenabled() }
    }
    func secureOn() { secure = true }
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

    private func otherInput() {
        capsCleanFlag = false
        ctrlPresses = []
    }

    private func resetCtrlTaps() { ctrlPresses = [] }

    private func flagsChanged() {
        lastFlags = t
        flagsCount &+= 1
    }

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
            // HyperOnlyWhileCapsHeld and HyperWheneverCapsHeld.
            if d.addHyper != caps {
                violations.append(caps ? "HyperWheneverCapsHeld" : "HyperOnlyWhileCapsHeld")
            }
        }
        return d
    }
}
