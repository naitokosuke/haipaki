------------------------------ MODULE Haipaki ------------------------------
(***************************************************************************)
(* Key handling of haipaki.                                                *)
(*                                                                         *)
(* hidutil remaps Caps Lock to F18 at the HID level. A CGEventTap then:    *)
(*   - swallows every F18 event,                                           *)
(*   - adds HyperFlags to key and flagsChanged events while F18 is held,   *)
(*   - posts Escape when F18 is tapped alone,                              *)
(*   - posts a configured shortcut when Control is double-tapped.          *)
(*                                                                         *)
(* The environment can disable the tap (timeout), turn Secure Event Input  *)
(* on (the tap then sees no key events at all), and kill and restart the   *)
(* process. Hardened = FALSE models the first, naive design; it is         *)
(* expected to violate the properties. Hardened = TRUE is the design that  *)
(* the Swift code implements.                                              *)
(*                                                                         *)
(* One step of the model is one physical event plus everything the tap     *)
(* does with it. A posted event (Escape, the shortcut) is a key-down and   *)
(* key-up pair sent in the same callback, so it is modelled as one output. *)
(* Time is modelled by Tick actions that close a timing window for both    *)
(* the user and the app, which reads time from event timestamps.           *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS
    Keys,        \* ordinary keys, e.g. {"j", "k"}
    Ctrl,        \* the Control modifier
    OtherMods,   \* other real modifiers, e.g. {"shift"}
    HyperFlags,  \* flags added while Hyper is held, e.g. {"ctrl", "opt", "cmd"}
    Hardened     \* which design to check

ASSUME Ctrl \notin OtherMods /\ Hardened \in BOOLEAN

Mods == {Ctrl} \cup OtherMods
Flags == Mods \cup HyperFlags

VARIABLES
    phys,        \* physical keyboard: [caps, keys, mods]
    env,         \* [running, tapOn, secure]
    hyper,       \* app: "Idle" | "Pending" (caps down, nothing else yet) | "Chord"
    ctrlDet,     \* app: Control double-tap detector
    capsExpired, \* physical: the current Caps press is longer than the tap window
    capsDirty,   \* readable by the app from the HID system state: some other
                 \* key-down or flagsChanged happened since the app saw F18 go
                 \* down (CGEventSourceSecondsSinceLastEventType)
    ctrlDirty,   \* same, since the app saw the first Control press of a double
                 \* tap (last key-down time and the flagsChanged counter)
    osKeys,      \* ordinary keys the OS believes are down
    out,         \* what the tap delivered to the OS in the last step
    gCapsClean,  \* ghost: no other key or modifier went down or changed since
                 \* Caps Lock went down, and the tap window has not passed
    gCtrlTaps,   \* ghost: clean Control presses in the current window (max 3)
    gCapsSeen    \* ghost: the tap saw the current Caps press go down

vars == <<phys, env, hyper, ctrlDet, capsExpired, capsDirty, ctrlDirty,
          osKeys, out, gCapsClean, gCtrlTaps, gCapsSeen>>

Min(a, b) == IF a < b THEN a ELSE b

NoOut == [pass |-> "none", flags |-> {}, hyper |-> FALSE,
          observed |-> FALSE, post |-> "none"]

Out(pass, flags, hyp, obs, post) ==
    [pass |-> pass, flags |-> flags, hyper |-> hyp, observed |-> obs, post |-> post]

Observing == env.running /\ env.tapOn /\ ~env.secure

\* Whether the app treats Hyper as held when it sees an event.
\* Naive: its own state. Hardened: the hardware key state of F18,
\* read with CGEventSourceKeyState(.hidSystemState, kVK_F18).
HeldNow == IF Hardened THEN phys.caps ELSE hyper /= "Idle"

TypeOK ==
    /\ phys \in [caps : BOOLEAN, keys : SUBSET Keys, mods : SUBSET Mods]
    /\ env \in [running : BOOLEAN, tapOn : BOOLEAN, secure : BOOLEAN]
    /\ hyper \in {"Idle", "Pending", "Chord"}
    /\ ctrlDet \in {"Idle", "Down1", "Up1", "Down2"}
    /\ capsExpired \in BOOLEAN /\ capsDirty \in BOOLEAN /\ ctrlDirty \in BOOLEAN
    /\ osKeys \in SUBSET Keys
    /\ out \in [pass : {"none", "f18", "key", "mod"}, flags : SUBSET Flags,
                hyper : BOOLEAN, observed : BOOLEAN,
                post : {"none", "esc", "trigger"}]
    /\ gCapsClean \in BOOLEAN
    /\ gCtrlTaps \in 0..3
    /\ gCapsSeen \in BOOLEAN

Init ==
    /\ phys = [caps |-> FALSE, keys |-> {}, mods |-> {}]
    /\ env = [running |-> TRUE, tapOn |-> TRUE, secure |-> FALSE]
    /\ hyper = "Idle"
    /\ ctrlDet = "Idle"
    /\ capsExpired = FALSE /\ capsDirty = FALSE /\ ctrlDirty = FALSE
    /\ osKeys = {}
    /\ out = NoOut
    /\ gCapsClean = FALSE
    /\ gCtrlTaps = 0
    /\ gCapsSeen = FALSE

\* An input that is neither F18 nor Control: it spoils both a Caps tap and a
\* Control double tap.
OtherInput ==
    /\ gCapsClean' = FALSE
    /\ capsDirty' = TRUE
    /\ ctrlDirty' = TRUE
    /\ gCtrlTaps' = 0

\* Deliver a key or flagsChanged event that the tap does not swallow.
\* A key-up does not spoil a Caps tap (spoils = FALSE): releasing a key that
\* was already down is not "pressing something else".
PassS(kind, newMods, spoils) ==
    IF Observing
    THEN /\ out' = Out(kind, newMods \cup (IF HeldNow THEN HyperFlags ELSE {}),
                       HeldNow, TRUE, "none")
         /\ hyper' = IF hyper = "Pending" /\ spoils THEN "Chord" ELSE hyper
    ELSE /\ out' = Out(kind, newMods, FALSE, FALSE, "none")
         /\ UNCHANGED hyper

Pass(kind, newMods) == PassS(kind, newMods, TRUE)

-----------------------------------------------------------------------------
(* Caps Lock, seen by the tap as F18 *)

CapsDown ==
    /\ ~phys.caps
    /\ phys' = [phys EXCEPT !.caps = TRUE]
    /\ gCapsClean' = TRUE
    /\ capsExpired' = FALSE
    /\ ctrlDirty' = TRUE
    /\ gCtrlTaps' = 0
    /\ IF Observing
       THEN /\ hyper' = "Pending"
            /\ capsDirty' = FALSE
            /\ ctrlDet' = "Idle"
            /\ out' = Out("none", {}, FALSE, TRUE, "none")
       ELSE \* An F18 key-down the app did not see spoils an older snapshot.
            /\ out' = Out("f18", phys.mods, FALSE, FALSE, "none")
            /\ capsDirty' = TRUE
            /\ UNCHANGED <<hyper, ctrlDet>>
    /\ UNCHANGED <<env, osKeys>>

\* Auto-repeat of F18 is swallowed and changes nothing.
CapsRepeat ==
    /\ phys.caps
    /\ out' = IF Observing THEN Out("none", {}, FALSE, TRUE, "none")
                           ELSE Out("f18", phys.mods, FALSE, FALSE, "none")
    /\ UNCHANGED <<phys, env, hyper, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   osKeys, gCapsClean, gCtrlTaps>>

CapsUp ==
    /\ phys.caps
    /\ phys' = [phys EXCEPT !.caps = FALSE]
    /\ ctrlDirty' = TRUE
    /\ gCtrlTaps' = 0
    /\ IF Observing
       THEN LET esc == /\ hyper = "Pending"
                       /\ ~capsExpired
                       /\ (Hardened => ~capsDirty)
            IN /\ out' = Out("none", {}, FALSE, TRUE, IF esc THEN "esc" ELSE "none")
               /\ hyper' = "Idle"
       ELSE /\ out' = Out("f18", phys.mods, FALSE, FALSE, "none")
            /\ UNCHANGED hyper
    /\ UNCHANGED <<env, ctrlDet, capsExpired, capsDirty, osKeys, gCapsClean>>

\* The tap window passes while Caps Lock is held.
TickCaps ==
    /\ phys.caps /\ ~capsExpired
    /\ capsExpired' = TRUE
    /\ gCapsClean' = FALSE
    /\ out' = NoOut
    /\ UNCHANGED <<phys, env, hyper, ctrlDet, capsDirty, ctrlDirty, osKeys, gCtrlTaps>>

-----------------------------------------------------------------------------
(* Ordinary keys *)

KeyDown(k) ==
    /\ k \notin phys.keys
    /\ phys' = [phys EXCEPT !.keys = @ \cup {k}]
    /\ osKeys' = osKeys \cup {k}
    /\ OtherInput
    /\ Pass("key", phys.mods)
    /\ ctrlDet' = IF Observing THEN "Idle" ELSE ctrlDet
    /\ UNCHANGED <<env, capsExpired>>

KeyRepeat(k) ==
    /\ k \in phys.keys
    /\ OtherInput
    /\ Pass("key", phys.mods)
    /\ ctrlDet' = IF Observing THEN "Idle" ELSE ctrlDet
    /\ UNCHANGED <<phys, env, capsExpired, osKeys>>

\* Key-ups are not counted as "other input": the app detects missed input
\* from the times of the last key-down and flagsChanged events, and the
\* F18 key-up it is handling would always look like a recent key-up.
KeyUp(k) ==
    /\ k \in phys.keys
    /\ phys' = [phys EXCEPT !.keys = @ \ {k}]
    /\ osKeys' = osKeys \ {k}
    /\ PassS("key", phys.mods, FALSE)
    /\ UNCHANGED <<env, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   gCapsClean, gCtrlTaps>>

-----------------------------------------------------------------------------
(* Real modifiers. They reach the tap as flagsChanged events. *)

ModDown(m) ==
    /\ m \notin phys.mods
    /\ phys' = [phys EXCEPT !.mods = @ \cup {m}]
    /\ Pass("mod", phys'.mods)
    /\ IF m = Ctrl
       THEN LET clean == phys.mods = {} /\ phys.keys = {} /\ ~phys.caps
                appClean == phys.mods = {} /\ phys.keys = {} /\ ~HeldNow
                next == IF ~appClean THEN "Idle"
                        ELSE IF ctrlDet = "Up1" THEN "Down2" ELSE "Down1"
            IN /\ gCapsClean' = FALSE
               /\ capsDirty' = TRUE
               /\ gCtrlTaps' = IF clean THEN Min(gCtrlTaps + 1, 3) ELSE 0
               /\ IF Observing
                  THEN /\ ctrlDet' = next
                       /\ ctrlDirty' = IF next = "Down1" THEN FALSE ELSE ctrlDirty
                  ELSE \* The flagsChanged counter moves without the app.
                    /\ ctrlDirty' = TRUE
                    /\ UNCHANGED ctrlDet
       ELSE /\ OtherInput
            /\ ctrlDet' = IF Observing THEN "Idle" ELSE ctrlDet
    /\ UNCHANGED <<env, capsExpired, osKeys>>

ModUp(m) ==
    /\ m \in phys.mods
    /\ phys' = [phys EXCEPT !.mods = @ \ {m}]
    /\ IF m = Ctrl
       THEN /\ gCapsClean' = FALSE
            /\ capsDirty' = TRUE
            /\ UNCHANGED gCtrlTaps
            /\ ctrlDirty' = IF Observing THEN ctrlDirty ELSE TRUE
            /\ IF Observing
               THEN LET trig == /\ ctrlDet = "Down2"
                                /\ phys'.mods = {}
                                /\ (Hardened => ~ctrlDirty)
                    IN /\ out' = Out("mod", phys'.mods \cup
                                        (IF HeldNow THEN HyperFlags ELSE {}),
                                     HeldNow, TRUE,
                                     IF trig THEN "trigger" ELSE "none")
                       /\ hyper' = IF hyper = "Pending" THEN "Chord" ELSE hyper
                       /\ ctrlDet' = IF ctrlDet = "Down1" /\ phys'.mods = {}
                                     THEN "Up1" ELSE "Idle"
               ELSE /\ Pass("mod", phys'.mods)
                    /\ UNCHANGED ctrlDet
       ELSE /\ OtherInput
            /\ Pass("mod", phys'.mods)
            /\ ctrlDet' = IF Observing THEN "Idle" ELSE ctrlDet
    /\ UNCHANGED <<env, capsExpired, osKeys>>

\* The double-tap window passes. The app runs a timer for the same window.
TickCtrl ==
    /\ gCtrlTaps > 0 \/ (env.running /\ ctrlDet /= "Idle")
    /\ gCtrlTaps' = 0
    /\ ctrlDet' = IF env.running THEN "Idle" ELSE ctrlDet
    /\ out' = NoOut
    /\ UNCHANGED <<phys, env, hyper, capsExpired, capsDirty, ctrlDirty, osKeys,
                   gCapsClean>>

-----------------------------------------------------------------------------
(* Environment *)

TapTimeout ==
    /\ env.running /\ env.tapOn
    /\ env' = [env EXCEPT !.tapOn = FALSE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   osKeys, gCapsClean, gCtrlTaps>>

\* kCGEventTapDisabledByTimeout reaches the callback and the app re-enables
\* the tap. The naive design resets its state here. The hardened design
\* keeps it: the hardware key state and the event counters already cover
\* what it missed, and a reset would drop the Escape of a tap that is in
\* progress (TLC found this).
TapReenable ==
    /\ env.running /\ ~env.tapOn
    /\ env' = [env EXCEPT !.tapOn = TRUE]
    /\ hyper' = IF Hardened THEN hyper ELSE "Idle"
    /\ ctrlDet' = IF Hardened THEN ctrlDet ELSE "Idle"
    /\ out' = NoOut
    /\ UNCHANGED <<phys, capsExpired, capsDirty, ctrlDirty, osKeys,
                   gCapsClean, gCtrlTaps>>

SecureOn ==
    /\ ~env.secure
    /\ env' = [env EXCEPT !.secure = TRUE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   osKeys, gCapsClean, gCtrlTaps>>

SecureOff ==
    /\ env.secure
    /\ env' = [env EXCEPT !.secure = FALSE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   osKeys, gCapsClean, gCtrlTaps>>

Crash ==
    /\ env.running
    /\ env' = [env EXCEPT !.running = FALSE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   osKeys, gCapsClean, gCtrlTaps>>

\* launchd (KeepAlive) starts the process again with a fresh state.
Restart ==
    /\ ~env.running
    /\ env' = [env EXCEPT !.running = TRUE, !.tapOn = TRUE]
    /\ hyper' = "Idle"
    /\ ctrlDet' = "Idle"
    /\ out' = NoOut
    /\ UNCHANGED <<phys, capsExpired, capsDirty, ctrlDirty, osKeys,
                   gCapsClean, gCtrlTaps>>

\* Hardened only: a 1 s timer compares the state with the hardware F18 state.
Resync ==
    /\ Hardened
    /\ env.running /\ hyper /= "Idle" /\ ~phys.caps
    /\ hyper' = "Idle"
    /\ out' = NoOut
    /\ UNCHANGED <<phys, env, ctrlDet, capsExpired, capsDirty, ctrlDirty,
                   osKeys, gCapsClean, gCtrlTaps>>

-----------------------------------------------------------------------------

Step ==
    \/ CapsDown \/ CapsRepeat \/ CapsUp \/ TickCaps
    \/ \E k \in Keys : KeyDown(k) \/ KeyRepeat(k) \/ KeyUp(k)
    \/ \E m \in Mods : ModDown(m) \/ ModUp(m)
    \/ TickCtrl
    \/ TapTimeout \/ TapReenable \/ SecureOn \/ SecureOff \/ Crash \/ Restart
    \/ Resync

\* The ghost gCapsSeen follows from each step: the running process saw the
\* current press go down. A restarted process cannot know about a press that
\* began before it started (TLC found this too).
SeenUpdate ==
    gCapsSeen' = CASE ~phys.caps /\ phys'.caps -> Observing
                   [] ~env'.running            -> FALSE
                   [] OTHER                    -> gCapsSeen

Next == Step /\ SeenUpdate

\* Fairness: the tap-disabled notification arrives, launchd restarts the
\* process, and the app's timers fire.
Spec ==
    /\ Init /\ [][Next]_vars
    /\ WF_vars(TapReenable /\ SeenUpdate) /\ WF_vars(Restart /\ SeenUpdate)
    /\ WF_vars(TickCtrl /\ SeenUpdate) /\ WF_vars(Resync /\ SeenUpdate)

-----------------------------------------------------------------------------
(* Safety *)

\* The OS never sees an ordinary key stuck down or dropped.
OSKeysMatchPhysical == osKeys = phys.keys

\* Hyper flags are added only while Caps Lock is physically held.
HyperOnlyWhileCapsHeld == out.hyper => phys.caps

\* Every event the tap sees while Caps Lock is held gets the Hyper flags.
HyperWheneverCapsHeld ==
    (out.observed /\ out.pass \in {"key", "mod"} /\ phys.caps) => out.hyper

\* Real modifiers are never dropped, and nothing else is ever added.
FlagsExact ==
    out.pass \in {"key", "mod"} =>
        out.flags = phys.mods \cup (IF out.hyper THEN HyperFlags ELSE {})

\* Escape only for a tap of Caps Lock alone, within the window.
EscapeOnlyOnCleanTap == out.post = "esc" => gCapsClean /\ ~phys.caps

\* The shortcut only after two clean Control presses within the window.
TriggerOnlyOnDoubleTap ==
    out.post = "trigger" => gCtrlTaps >= 2 /\ Ctrl \notin phys.mods

\* The tap never posts modifier events of its own; what it posts is a
\* complete key-down/key-up pair (see the module comment). So no synthesized
\* key or modifier can stay down.
PostsOnlyPairs == out.post \in {"none", "esc", "trigger"}

Safety ==
    /\ TypeOK /\ OSKeysMatchPhysical /\ HyperOnlyWhileCapsHeld
    /\ HyperWheneverCapsHeld /\ FlagsExact /\ EscapeOnlyOnCleanTap
    /\ TriggerOnlyOnDoubleTap /\ PostsOnlyPairs

\* A clean tap whose press and release the tap both saw always produces
\* Escape. (The first version of this property left out gCapsSeen; TLC found
\* a press that went down during Secure Input while the app was still
\* "Pending" from an earlier press. Not posting Escape there is intended.)
EscapeOnObservedCleanTap ==
    [][(Observing /\ gCapsSeen /\ gCapsClean /\ phys.caps /\ ~phys'.caps)
        => out'.post = "esc"]_vars

(* Liveness *)

AllUp == ~phys.caps /\ phys.keys = {} /\ phys.mods = {}
AppIdle == hyper = "Idle" /\ ctrlDet = "Idle"

\* Once every key is released and stays released, the app returns to idle.
ReturnsToIdle == <>[]AllUp => <>[]AppIdle

=============================================================================
