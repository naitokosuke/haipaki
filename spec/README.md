# Formal spec

`Haipaki.tla` is a TLA+ model of haipaki's key handling. TLC checks it
exhaustively, before and alongside the Swift code in `Sources/HaipakiCore`.

## Why TLA+ and TLC

- The hard part is concurrency with the environment, not arithmetic: the tap
  can be disabled, Secure Event Input hides events, and the process can die
  in the middle of a press. TLA+ describes exactly that kind of system.
- TLC explores every interleaving of a small model and checks liveness under
  fairness, so "the app always returns to idle" is checked, not tested.
- `tlaplus` is in nixpkgs, so `nix flake check` runs the checker.

## What is modelled

One step is one physical event plus everything the tap does with it.

| Part | Variables |
| --- | --- |
| Keyboard | Caps Lock (F18), ordinary keys, real modifiers (`phys`) |
| Environment | process running, tap enabled, Secure Event Input (`env`); other processes posting key events (`Inject`) |
| App | Hyper state (`hyper`) |
| HID system state the app can read | missed input since the F18 press (`capsDirty`) |
| Output | what the tap delivered or posted (`out`), keys the OS thinks are down (`osKeys`) |
| Ghosts | the truth the properties compare against (`gCapsClean`, `gCapsSeen`, `gInjected`) |

`Hardened = FALSE` is the first, naive design: the app trusts its own state
and treats every event it sees as one from the keyboard. `Hardened = TRUE`
is the design that the Swift code implements.

`Inject` is another process posting a key-down and key-up pair, for example
Dupin pasting a snippet: Dupin posts ⌘V with
`CGEventPost(kCGHIDEventTap, …)` (`crates/dupin-mac/src/paste.rs`), so the
event passes through haipaki's HID-level tap. If Caps Lock is still held at
that moment, adding ⌃⌥⌘ would turn the paste into ⌃⌥⌘V. The hardened design
tells such events apart by their source process and passes them unchanged.
macOS does not document whether a posted event moves the HID system state's
last-event times, so the model lets `capsDirty` either change or not.

## Properties

| Property | Kind | Meaning |
| --- | --- | --- |
| `OSKeysMatchPhysical` | invariant | No ordinary key is stuck down or dropped. |
| `HyperOnlyWhileCapsHeld` | invariant | Hyper flags only while Caps Lock is physically held (no stuck Hyper). |
| `HyperWheneverCapsHeld` | invariant | Every keyboard event the tap sees while Caps Lock is held gets Hyper. |
| `FlagsExact` | invariant | Real modifiers are never dropped; only the Hyper flags are added. |
| `SyntheticUntouched` | invariant | An event another process posted reaches the OS exactly as posted. |
| `EscapeOnlyOnCleanTap` | invariant | Escape only for Caps Lock tapped alone, within the window. |
| `PostsOnlyPairs` | invariant | The app posts only down/up pairs, never modifier events, so nothing synthesized stays down. |
| `EscapeOnObservedCleanTap` | action property | A clean tap that the tap saw from start to end, with no event posted by another process in between, always gives Escape. |
| `ReturnsToIdle` | liveness | Once every key is up, the app returns to idle. |

## Results

`./check.sh` (or `nix run .#check-spec` from the repository root) runs every
check and compares it with the expected result. Outputs are in `results/`.

| Check | Expected | Result |
| --- | --- | --- |
| `hardened` (2 keys, Control + Shift) | pass | no error, 339,973 states (31,656 distinct), depth 15 |
| `hardened-large` (3 keys, Control + Shift + Command) | pass | no error, 1,705,749 states (128,696 distinct), depth 16 |
| `sanity-Never{Escape,Hyper,SyntheticWhileHeld}` | violated | all three are reachable, so the properties are not vacuous |
| `naive-*` (6 properties) | violated | see below |

### What TLC found in the naive design

| Property | Counterexample (shortest) |
| --- | --- |
| `HyperOnlyWhileCapsHeld` | Caps down, Secure Input on, Caps up is missed, Secure Input off: the next key gets ⌃⌥⌘ with Caps Lock up. |
| `HyperWheneverCapsHeld` | The tap is disabled and re-enabled while Caps Lock is held; the reset state gives the next key no Hyper. |
| `EscapeOnlyOnCleanTap` | A key pressed during Secure Input is missed, so releasing Caps Lock sends Escape. |
| `SyntheticUntouched` | Caps down, then another process posts ⌘V: it reaches the OS as ⌃⌥⌘V. |
| `EscapeOnObservedCleanTap` | A tap re-enable in the middle of a press drops the Escape. |
| `ReturnsToIdle` | Caps up is missed during Secure Input; the app stays "pending" forever. |

### What TLC found while hardening

1. The first `EscapeOnObservedCleanTap` was too strong: a press that went
   down during Secure Input while the app was still "pending" from an earlier
   press. Not sending Escape there is right, so the property now requires the
   tap to have seen the press go down (`gCapsSeen`).
2. Resetting on tap re-enable dropped the Escape of a clean tap in progress.
   The hardened design keeps its state on re-enable and relies on the
   hardware state instead; a missed F18 down marks the snapshot dirty.
3. A crash and restart in the middle of a press loses that press's Escape.
   That is unavoidable, so `gCapsSeen` is reset when the process dies.
4. Key-ups cannot be detected as missed input (the F18 key-up being handled
   always looks recent), so the spec treats a key-up as not spoiling a tap.
   This matches ordinary use: releasing a key that was already down is not
   pressing something else.
5. An event posted by another process may count as input in the HID system
   state, which the app cannot tell from a missed key. Escape is then left
   out, which is the safe side, so `EscapeOnObservedCleanTap` excludes
   presses during which another process posted an event (`gInjected`).

## History

The first version also detected a Control double tap and posted a shortcut.
Dupin, the launcher haipaki is built for, takes `"hotkey": "double-ctrl"`
itself since its double-press hotkeys, with the same rules (no other key or
modifier in between), so haipaki dropped the feature rather than have both
fire. Holding Caps Lock adds ⌃⌥⌘ to Control's flagsChanged events, which
Dupin reads as "another modifier is held", so a Hyper chord never counts as
a Control double press there.

## Spec actions and the Swift code

| Spec | Swift (`Sources/HaipakiCore/Engine.swift` unless noted) |
| --- | --- |
| `HeldNow` (hardened) | `probe.isF18Down()` = `CGEventSourceKeyState(.hidSystemState, kVK_F18)` (`HIDProbe`) |
| `capsDirty` | `Engine.missedInput(since:)`: last key-down or flagsChanged time is after the snapshot |
| `CapsDown` | `handle(.capsDown)` |
| `CapsRepeat` | `handle(.capsRepeat)` (see deviations) |
| `CapsUp` | `handle(.capsUp)` |
| `TickCaps` | `now - since > tapWindow` in `handle(.capsUp)` |
| `KeyDown`, `KeyRepeat` | `handle(.keyDown)`, `handle(.keyRepeat)` |
| `KeyUp` | `handle(.keyUp)` |
| `ModDown(m)`, `ModUp(m)` | `handle(.modifier)` |
| `Inject` | `handle(.synthetic)`; `HaipakiApp.classify` returns `.synthetic` when `kCGEventSourceUnixProcessID` is not 0 |
| `PassS` / `Pass` | `Decision.deliver(hyper:)` plus `spoilTap()` |
| `Resync` | `timerFired` (every second) |
| `TapTimeout`, `TapReenable` | `HaipakiApp.handle` on `.tapDisabledByTimeout` / `.tapDisabledByUserInput`, then `Engine.tapReenabled()` (keeps state) |
| `SecureOn`, `SecureOff` | nothing: the tap simply sees no events |
| `Crash`, `Restart` | launchd `KeepAlive` starts a new process with a fresh `Engine` |
| `out.post` | `Decision.post`, posted as one down/up pair by `HaipakiApp.postEscape` |

`Tests/HaipakiCoreTests/Simulator.swift` replays the spec's actions against
the real `Engine`, keeps the same ghost variables and checks the same
properties. The tests cover every naive counterexample above and 2,000 random
traces that end with `ReturnsToIdle`. Removing any one of the hardening
measures (the missed-input check, Resync, keeping state on re-enable,
passing posted events unchanged) makes the tests fail.

## Deviations and assumptions

- An F18 auto-repeat ends the tap window early. The key-repeat delay is
  longer than the tap window, and a repeat is itself a key-down, so it could
  not be told apart from another key. This can only remove an Escape.
- A posted pair is sent right after the callback returns, so that it reaches
  apps after the event being handled. The spec treats it as part of the step.
- Times read from the HID system state may lag the event by a little;
  `Engine.clockSlack` (2 ms) absorbs it.
- To check on a real Mac (`"diagnostics": true` in the config logs what is
  needed, see the top-level README):
  - that `CGEventSourceKeyState` sees the remapped F18;
  - that events from the keyboard carry source process 0, and Dupin's
    pasted ⌘V does not;
  - that the HID-level last-event times and counters behave as assumed
    during Secure Input;
  - that Dupin's Carbon hotkeys see the added flags.
