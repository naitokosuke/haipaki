------------------------------ MODULE Haipaki ------------------------------
(***************************************************************************)
(* Key handling of haipaki.                                                *)
(*                                                                         *)
(* hidutil remaps Caps Lock to F18 at the HID level. A CGEventTap then:    *)
(*   - swallows every F18 event,                                           *)
(*   - adds HyperFlags to key and flagsChanged events from the keyboard    *)
(*     while F18 is held,                                                  *)
(*   - leaves events that another process posted (for example the ⌘V of   *)
(*     a launcher's paste) exactly as they are,                            *)
(*   - posts Escape when F18 is tapped alone.                              *)
(*                                                                         *)
(* The environment can disable the tap (timeout), turn Secure Event Input  *)
(* on (the tap is disabled by user input and then sees no key events at   *)
(* all), kill and restart the process, and other processes can post key   *)
(* events at any time.                                                     *)
(* Hardened = FALSE models the first, naive design; it is expected to      *)
(* violate the properties. Hardened = TRUE is the design that the Swift    *)
(* code implements.                                                        *)
(*                                                                         *)
(* One step of the model is one physical event plus everything the tap     *)
(* does with it. A posted event (Escape, or another process's key) is a    *)
(* key-down and key-up pair sent together, so it is modelled as one step.  *)
(* Time is modelled by TickCaps, which closes the tap window for both the  *)
(* user and the app, which reads time from event timestamps.               *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS
    Keys,        \* ordinary keys, e.g. {"j", "k"}
    Mods,        \* real modifiers, e.g. {"ctrl", "shift"}
    HyperFlags,  \* flags added while Hyper is held, e.g. {"ctrl", "opt", "cmd"}
    InjFlags,    \* flags of a key event that another process posts, e.g. {"cmd"}
    Hardened     \* which design to check

ASSUME Hardened \in BOOLEAN

Flags == Mods \cup HyperFlags \cup InjFlags

VARIABLES
    phys,        \* physical keyboard: [caps, keys, mods]
    env,         \* [running, tapOn, secure]
    hyper,       \* app: "Idle" | "Pending" (caps down, nothing else yet) | "Chord"
    capsExpired, \* physical: the current Caps press is longer than the tap window
    capsDirty,   \* readable by the app from the HID system state: some other
                 \* key-down or flagsChanged happened since the app saw F18 go
                 \* down (CGEventSourceSecondsSinceLastEventType)
    osKeys,      \* ordinary keys the OS believes are down
    out,         \* what the tap delivered to the OS in the last step
    gCapsClean,  \* ghost: no other key or modifier went down or changed since
                 \* Caps Lock went down, and the tap window has not passed
    gCapsSeen,   \* ghost: the tap saw the current Caps press go down and
                 \* has seen every event since
    gInjected    \* ghost: another process posted an event during this press

vars == <<phys, env, hyper, capsExpired, capsDirty, osKeys, out,
          gCapsClean, gCapsSeen, gInjected>>

NoOut == [pass |-> "none", flags |-> {}, hyper |-> FALSE,
          observed |-> FALSE, post |-> "none"]

Out(pass, flags, hyp, obs, post) ==
    [pass |-> pass, flags |-> flags, hyper |-> hyp, observed |-> obs, post |-> post]

Observing == env.running /\ env.tapOn /\ ~env.secure

\* Whether the app treats Hyper as held when it sees an event: its own state,
\* built from the F18 key-down and key-up events it swallows. macOS reports
\* a swallowed F18 as down in no key state (CGEventSourceKeyState returns
\* false for the whole press), so the app cannot read it back.
HeldNow == hyper /= "Idle"

TypeOK ==
    /\ phys \in [caps : BOOLEAN, keys : SUBSET Keys, mods : SUBSET Mods]
    /\ env \in [running : BOOLEAN, tapOn : BOOLEAN, secure : BOOLEAN]
    /\ hyper \in {"Idle", "Pending", "Chord"}
    /\ capsExpired \in BOOLEAN /\ capsDirty \in BOOLEAN
    /\ osKeys \in SUBSET Keys
    /\ out \in [pass : {"none", "f18", "key", "mod", "synthetic"},
                flags : SUBSET Flags, hyper : BOOLEAN, observed : BOOLEAN,
                post : {"none", "esc"}]
    /\ gCapsClean \in BOOLEAN
    /\ gCapsSeen \in BOOLEAN
    /\ gInjected \in BOOLEAN

Init ==
    /\ phys = [caps |-> FALSE, keys |-> {}, mods |-> {}]
    /\ env = [running |-> TRUE, tapOn |-> TRUE, secure |-> FALSE]
    /\ hyper = "Idle"
    /\ capsExpired = FALSE /\ capsDirty = FALSE
    /\ osKeys = {}
    /\ out = NoOut
    /\ gCapsClean = FALSE
    /\ gCapsSeen = FALSE
    /\ gInjected = FALSE

\* A physical input other than F18: it spoils a Caps tap.
OtherInput ==
    /\ gCapsClean' = FALSE
    /\ capsDirty' = TRUE

\* Deliver a key or flagsChanged event from the keyboard that the tap does
\* not swallow. A key-up does not spoil a Caps tap (spoils = FALSE):
\* releasing a key that was already down is not "pressing something else".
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
    /\ gInjected' = FALSE
    /\ capsExpired' = FALSE
    /\ IF Observing
       THEN /\ hyper' = "Pending"
            /\ capsDirty' = FALSE
            /\ out' = Out("none", {}, FALSE, TRUE, "none")
       ELSE \* An F18 key-down the app did not see spoils an older snapshot.
            /\ out' = Out("f18", phys.mods, FALSE, FALSE, "none")
            /\ capsDirty' = TRUE
            /\ UNCHANGED hyper
    /\ UNCHANGED <<env, osKeys>>

\* Auto-repeat of F18 is swallowed and changes nothing.
CapsRepeat ==
    /\ phys.caps
    /\ out' = IF Observing THEN Out("none", {}, FALSE, TRUE, "none")
                           ELSE Out("f18", phys.mods, FALSE, FALSE, "none")
    /\ UNCHANGED <<phys, env, hyper, capsExpired, capsDirty, osKeys,
                   gCapsClean, gInjected>>

CapsUp ==
    /\ phys.caps
    /\ phys' = [phys EXCEPT !.caps = FALSE]
    /\ IF Observing
       THEN LET esc == /\ hyper = "Pending"
                       /\ ~capsExpired
                       /\ (Hardened => ~capsDirty)
            IN /\ out' = Out("none", {}, FALSE, TRUE, IF esc THEN "esc" ELSE "none")
               /\ hyper' = "Idle"
       ELSE /\ out' = Out("f18", phys.mods, FALSE, FALSE, "none")
            /\ UNCHANGED hyper
    /\ UNCHANGED <<env, capsExpired, capsDirty, osKeys, gCapsClean, gInjected>>

\* The tap window passes while Caps Lock is held.
TickCaps ==
    /\ phys.caps /\ ~capsExpired
    /\ capsExpired' = TRUE
    /\ gCapsClean' = FALSE
    /\ out' = NoOut
    /\ UNCHANGED <<phys, env, hyper, capsDirty, osKeys, gInjected>>

-----------------------------------------------------------------------------
(* Ordinary keys *)

KeyDown(k) ==
    /\ k \notin phys.keys
    /\ phys' = [phys EXCEPT !.keys = @ \cup {k}]
    /\ osKeys' = osKeys \cup {k}
    /\ OtherInput
    /\ Pass("key", phys.mods)
    /\ UNCHANGED <<env, capsExpired, gInjected>>

KeyRepeat(k) ==
    /\ k \in phys.keys
    /\ OtherInput
    /\ Pass("key", phys.mods)
    /\ UNCHANGED <<phys, env, capsExpired, osKeys, gInjected>>

\* Key-ups are not counted as "other input": the app detects missed input
\* from the times of the last key-down and flagsChanged events, and the
\* F18 key-up it is handling would always look like a recent key-up.
KeyUp(k) ==
    /\ k \in phys.keys
    /\ phys' = [phys EXCEPT !.keys = @ \ {k}]
    /\ osKeys' = osKeys \ {k}
    /\ PassS("key", phys.mods, FALSE)
    /\ UNCHANGED <<env, capsExpired, capsDirty, gCapsClean, gInjected>>

-----------------------------------------------------------------------------
(* Real modifiers. They reach the tap as flagsChanged events. *)

ModDown(m) ==
    /\ m \notin phys.mods
    /\ phys' = [phys EXCEPT !.mods = @ \cup {m}]
    /\ OtherInput
    /\ Pass("mod", phys'.mods)
    /\ UNCHANGED <<env, capsExpired, osKeys, gInjected>>

ModUp(m) ==
    /\ m \in phys.mods
    /\ phys' = [phys EXCEPT !.mods = @ \ {m}]
    /\ OtherInput
    /\ Pass("mod", phys'.mods)
    /\ UNCHANGED <<env, capsExpired, osKeys, gInjected>>

-----------------------------------------------------------------------------
(* Another process posts a key-down and key-up pair, for example Dupin's   *)
(* paste: CGEventPost(kCGHIDEventTap) of ⌘V. The tap sees it like a key    *)
(* from the keyboard. The hardened design tells them apart by the event's  *)
(* source process (kCGEventSourceUnixProcessID is 0 only for the HID       *)
(* system) and passes it unchanged. Whether macOS counts such an event in  *)
(* the HID system state is not documented, so capsDirty may or may not     *)
(* change.                                                                 *)

Inject ==
    /\ out' = IF Observing
              THEN IF Hardened
                   THEN Out("synthetic", InjFlags, FALSE, TRUE, "none")
                   ELSE Out("synthetic",
                            InjFlags \cup (IF HeldNow THEN HyperFlags ELSE {}),
                            HeldNow, TRUE, "none")
              ELSE Out("synthetic", InjFlags, FALSE, FALSE, "none")
    \* The naive design treats it as a key, so it spoils a pending tap.
    /\ hyper' = IF Observing /\ ~Hardened /\ hyper = "Pending"
                THEN "Chord" ELSE hyper
    /\ capsDirty' \in {capsDirty, TRUE}
    /\ gInjected' = TRUE
    /\ UNCHANGED <<phys, env, capsExpired, osKeys, gCapsClean>>

-----------------------------------------------------------------------------
(* Environment *)

TapTimeout ==
    /\ env.running /\ env.tapOn
    /\ env' = [env EXCEPT !.tapOn = FALSE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, capsExpired, capsDirty, osKeys,
                   gCapsClean, gInjected>>

\* kCGEventTapDisabledByTimeout reaches the callback and the app re-enables
\* the tap. The F18 key-up may have come while the tap was off, so both
\* designs go back to idle.
TapReenable ==
    /\ env.running /\ ~env.tapOn
    /\ env' = [env EXCEPT !.tapOn = TRUE]
    /\ hyper' = "Idle"
    /\ out' = NoOut
    /\ UNCHANGED <<phys, capsExpired, capsDirty, osKeys, gCapsClean, gInjected>>

\* Secure Event Input disables the tap with kCGEventTapDisabledByUserInput.
\* The app re-enables it, but sees nothing until Secure Event Input ends.
\* The hardened design goes back to idle here: the F18 key-up may come while
\* it cannot see it.
SecureOn ==
    /\ ~env.secure
    /\ env' = [env EXCEPT !.secure = TRUE]
    /\ hyper' = IF Hardened /\ env.running THEN "Idle" ELSE hyper
    /\ out' = NoOut
    /\ UNCHANGED <<phys, capsExpired, capsDirty, osKeys,
                   gCapsClean, gInjected>>

SecureOff ==
    /\ env.secure
    /\ env' = [env EXCEPT !.secure = FALSE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, capsExpired, capsDirty, osKeys,
                   gCapsClean, gInjected>>

Crash ==
    /\ env.running
    /\ env' = [env EXCEPT !.running = FALSE]
    /\ out' = NoOut
    /\ UNCHANGED <<phys, hyper, capsExpired, capsDirty, osKeys,
                   gCapsClean, gInjected>>

\* launchd (KeepAlive) starts the process again with a fresh state.
Restart ==
    /\ ~env.running
    /\ env' = [env EXCEPT !.running = TRUE, !.tapOn = TRUE]
    /\ hyper' = "Idle"
    /\ out' = NoOut
    /\ UNCHANGED <<phys, capsExpired, capsDirty, osKeys, gCapsClean, gInjected>>

\* Hardened only: a 1 s timer goes back to idle while Secure Event Input is on
\* (IsSecureEventInputEnabled), in case the tap-disabled event was missed.
Resync ==
    /\ Hardened
    /\ env.running /\ env.secure /\ hyper /= "Idle"
    /\ hyper' = "Idle"
    /\ out' = NoOut
    /\ UNCHANGED <<phys, env, capsExpired, capsDirty, osKeys,
                   gCapsClean, gInjected>>

-----------------------------------------------------------------------------

Step ==
    \/ CapsDown \/ CapsRepeat \/ CapsUp \/ TickCaps
    \/ \E k \in Keys : KeyDown(k) \/ KeyRepeat(k) \/ KeyUp(k)
    \/ \E m \in Mods : ModDown(m) \/ ModUp(m)
    \/ Inject
    \/ TapTimeout \/ TapReenable \/ SecureOn \/ SecureOff \/ Crash \/ Restart
    \/ Resync

\* The ghost gCapsSeen follows from each step: the running process saw the
\* current press go down and has seen every event since. A press that the tap
\* stops seeing for a while (timeout, Secure Event Input, a crash) does not
\* count as seen any more, even once the tap sees events again.
SeenUpdate ==
    gCapsSeen' = CASE ~phys.caps /\ phys'.caps -> Observing
                   [] ~(env'.running /\ env'.tapOn /\ ~env'.secure) -> FALSE
                   [] OTHER                    -> gCapsSeen

Next == Step /\ SeenUpdate

\* Fairness: the tap-disabled notification arrives, launchd restarts the
\* process, and the app's timer fires.
Spec ==
    /\ Init /\ [][Next]_vars
    /\ WF_vars(TapReenable /\ SeenUpdate) /\ WF_vars(Restart /\ SeenUpdate)
    /\ WF_vars(Resync /\ SeenUpdate)

-----------------------------------------------------------------------------
(* Safety *)

\* The OS never sees an ordinary key stuck down or dropped.
OSKeysMatchPhysical == osKeys = phys.keys

\* Hyper flags are added only while Caps Lock is physically held.
HyperOnlyWhileCapsHeld == out.hyper => phys.caps

\* Every keyboard event the tap sees while Caps Lock is held gets the Hyper
\* flags, as long as the tap has seen the whole press. A press that the tap
\* stopped seeing gets no Hyper until Caps Lock is pressed again: the app
\* cannot know whether it was released in between.
HyperWheneverCapsHeld ==
    (out.observed /\ out.pass \in {"key", "mod"} /\ phys.caps /\ gCapsSeen)
        => out.hyper

\* Real modifiers are never dropped, and nothing else is ever added.
FlagsExact ==
    out.pass \in {"key", "mod"} =>
        out.flags = phys.mods \cup (IF out.hyper THEN HyperFlags ELSE {})

\* An event that another process posted reaches the OS exactly as posted.
SyntheticUntouched ==
    out.pass = "synthetic" => out.flags = InjFlags /\ ~out.hyper

\* Escape only for a tap of Caps Lock alone, within the window.
EscapeOnlyOnCleanTap == out.post = "esc" => gCapsClean /\ ~phys.caps

\* The tap never posts modifier events of its own; what it posts is a
\* complete key-down/key-up pair (see the module comment). So no synthesized
\* key or modifier can stay down.
PostsOnlyPairs == out.post \in {"none", "esc"}

Safety ==
    /\ TypeOK /\ OSKeysMatchPhysical /\ HyperOnlyWhileCapsHeld
    /\ HyperWheneverCapsHeld /\ FlagsExact /\ SyntheticUntouched
    /\ EscapeOnlyOnCleanTap /\ PostsOnlyPairs

\* A clean tap whose press and release the tap both saw always produces
\* Escape, unless another process posted a key during the press (macOS may
\* then report input that the app cannot tell from a missed key). (The
\* first version of this property left out gCapsSeen; TLC found a press
\* that went down during Secure Input while the app was still "Pending" from
\* an earlier press. Not posting Escape there is intended.)
EscapeOnObservedCleanTap ==
    [][(Observing /\ gCapsSeen /\ gCapsClean /\ ~gInjected
        /\ phys.caps /\ ~phys'.caps)
        => out'.post = "esc"]_vars

(* Liveness *)

AllUp == ~phys.caps /\ phys.keys = {} /\ phys.mods = {}

\* Once every key is released and stays released, the app returns to idle.
ReturnsToIdle == <>[]AllUp => <>[](hyper = "Idle")

=============================================================================
