import Testing
@testable import HaipakiCore

@Suite struct BasicBehaviour {
    @Test func tapPostsEscape() {
        let s = Simulator()
        s.capsDown(); s.capsUp()
        #expect(s.posted == [.escape])
        #expect(s.violations.isEmpty)
        #expect(s.engine.isIdle)
    }

    @Test func longPressPostsNothing() {
        let s = Simulator()
        s.capsDown(); s.wait(0.3); s.capsUp()
        #expect(s.posted.isEmpty)
    }

    @Test func chordAddsHyperAndNoEscape() {
        let s = Simulator()
        s.capsDown(); s.keyDown(1); s.keyUp(1); s.capsUp()
        #expect(s.posted.isEmpty)
        #expect(s.violations.isEmpty)
    }

    @Test func longPressWithRepeatsAddsHyperToTheNextKey() {
        // HyperWheneverCapsHeld, from the F18 events alone: macOS reports a
        // swallowed F18 as down in no key state (issue #4).
        let s = Simulator()
        s.capsDown(); s.capsRepeat(); s.capsRepeat(); s.keyDown(1); s.keyUp(1); s.capsUp()
        #expect(s.violations.isEmpty)
        #expect(s.posted.isEmpty)
        #expect(s.engine.isIdle)
    }

    @Test func keyHeldBeforeCapsStillAllowsEscape() {
        // Releasing a key that was already down is not "pressing something".
        let s = Simulator()
        s.keyDown(1); s.capsDown(); s.keyUp(1); s.capsUp()
        #expect(s.posted == [.escape])
    }

    @Test func tapEscapeCanBeTurnedOff() {
        let s = Simulator(EngineSettings(tapEscape: false))
        s.capsDown(); s.capsUp()
        #expect(s.posted.isEmpty)
    }

    @Test func modifierPressSpoilsTheTap() {
        let s = Simulator()
        s.capsDown(); s.modDown(.shift); s.modUp(.shift); s.capsUp()
        #expect(s.posted.isEmpty)
        #expect(s.violations.isEmpty)
    }
}

/// Events that another process posts, such as the ⌘V of Dupin's paste
/// (spec: Inject, SyntheticUntouched).
@Suite struct PostedEvents {
    @Test func pasteWhileCapsHeldGetsNoHyper() {
        let s = Simulator()
        s.capsDown(); s.keyDown(1); s.inject(countsAsInput: false); s.keyUp(1); s.capsUp()
        #expect(s.violations.isEmpty)
        #expect(s.engine.isIdle)
    }

    @Test func postedEventDoesNotEndAPendingTapByItself() {
        // The app does not count it as a key; only the HID system state may.
        let s = Simulator()
        s.capsDown(); s.inject(countsAsInput: false); s.capsUp()
        #expect(s.posted == [.escape])
        #expect(s.violations.isEmpty)
    }

    @Test func postedEventCountedByTheHIDStateDropsEscape() {
        // The safe side: the app cannot tell it from a missed key.
        let s = Simulator()
        s.capsDown(); s.inject(countsAsInput: true); s.capsUp()
        #expect(s.posted.isEmpty)
        #expect(s.violations.isEmpty)
    }

    @Test func postedEventWithoutCapsPassesUnchanged() {
        let s = Simulator()
        s.inject(countsAsInput: true)
        #expect(s.violations.isEmpty)
        #expect(s.engine.isIdle)
    }
}

/// The counterexamples that TLC found for the naive design
/// (spec/results/naive-*.txt). The hardened engine must get each one right.
@Suite struct NaiveCounterexamples {
    @Test func capsUpMissedDuringSecureInputDoesNotLeaveHyperStuck() {
        // HyperOnlyWhileCapsHeld and ReturnsToIdle.
        let s = Simulator()
        s.capsDown(); s.secureOn(); s.capsUp(); s.secureOff()
        s.keyDown(2)
        #expect(s.violations.isEmpty)
        s.keyUp(2); s.wait(1); s.timer()
        #expect(s.engine.isIdle)
    }

    @Test func tapReenableMidPressDropsHyperUntilTheNextPress() {
        // HyperOnlyWhileCapsHeld: the F18 key-up may have been missed.
        let s = Simulator()
        s.capsDown(); s.tapTimeout(); s.tapReenable()
        #expect(s.engine.isIdle)
        s.keyDown(2)
        #expect(s.violations.isEmpty)
    }

    @Test func missedKeyDuringSecureInputSuppressesEscape() {
        // EscapeOnlyOnCleanTap.
        let s = Simulator()
        s.capsDown(); s.secureOn(); s.keyDown(2); s.secureOff(); s.capsUp()
        #expect(s.posted.isEmpty)
        #expect(s.violations.isEmpty)
    }

    @Test func tapReenableMidPressSendsNoEscape() {
        // EscapeOnlyOnCleanTap: the tap may have missed a key in between.
        let s = Simulator()
        s.capsDown(); s.tapTimeout(); s.tapReenable(); s.capsUp()
        #expect(s.posted.isEmpty)
        #expect(s.violations.isEmpty)
    }

    @Test func secureInputMidPressDropsHyper() {
        // HyperOnlyWhileCapsHeld: Caps Lock is released during Secure Input.
        let s = Simulator()
        s.capsDown(); s.secureOn()
        #expect(s.engine.isIdle)
        s.capsUp(); s.secureOff(); s.keyDown(1)
        #expect(s.violations.isEmpty)
    }

    @Test func pasteWhileCapsHeldIsNotAHyperChord() {
        // SyntheticUntouched.
        let s = Simulator()
        s.capsDown(); s.inject(countsAsInput: true)
        #expect(s.violations.isEmpty)
    }

    @Test func crashMidPressRecovers() {
        let s = Simulator()
        s.capsDown(); s.crash(); s.restart(); s.keyDown(1)
        #expect(s.violations.isEmpty)
        s.keyUp(1); s.capsUp()
        #expect(s.posted.isEmpty)
        #expect(s.engine.isIdle)
    }
}

/// Random traces over every action of the spec. The simulator checks the
/// safety properties after each step; at the end every key is released and
/// the engine must return to idle (ReturnsToIdle).
@Suite struct RandomTraces {
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func step(_ s: Simulator, _ rng: inout SplitMix) {
        switch Int.random(in: 0..<21, using: &rng) {
        case 0, 1: s.caps ? s.capsUp() : s.capsDown()
        case 2: if s.caps { s.capsRepeat() }
        case 3, 4, 5:
            let k = Simulator.keys.randomElement(using: &rng)!
            s.keys.contains(k) ? s.keyUp(k) : s.keyDown(k)
        case 6:
            if let k = s.keys.randomElement(using: &rng) { s.keyRepeat(k) }
        case 7, 8, 9, 10:
            let m = Simulator.Mod.allCases.randomElement(using: &rng)!
            s.mods.contains(m) ? s.modUp(m) : s.modDown(m)
        case 11: s.wait(0.05)
        case 12: s.wait(0.5)
        case 13: s.timer()
        case 14: s.tapTimeout()
        case 15: s.tapReenable()
        case 16: s.secure ? s.secureOff() : s.secureOn()
        case 17: s.crash()
        case 18: s.restart()
        case 19: s.inject(countsAsInput: Bool.random(using: &rng))
        default: s.tapOn ? s.tapTimeout() : s.tapReenable()
        }
    }

    @Test(arguments: 0..<2000)
    func propertiesHold(seed: Int) {
        var rng = SplitMix(state: UInt64(seed))
        let s = Simulator()
        for _ in 0..<(seed % 2 == 0 ? 12 : 300) {
            Self.step(s, &rng)
            if !s.violations.isEmpty { break }
        }
        #expect(s.violations.isEmpty, "seed \(seed): \(s.violations)")

        // Release everything. The environment may stay hostile while keys
        // go up; the launchd restart, the tap re-enable and the timers are
        // fair (as in Spec).
        if s.caps { s.capsUp() }
        for k in s.keys { s.keyUp(k) }
        for m in s.mods { s.modUp(m) }
        s.restart()
        s.tapReenable()
        s.wait(1)
        s.timer()
        #expect(s.engine.isIdle, "seed \(seed): \(s.engine.hyper)")
        #expect(s.violations.isEmpty, "seed \(seed): \(s.violations)")
    }
}
