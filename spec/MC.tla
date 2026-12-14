---------------------------------- MODULE MC ----------------------------------
(* Model values for TLC. *)
EXTENDS Haipaki
MCKeys == {"j", "k"}
MCMods == {"ctrl", "shift"}
MCHyperFlags == {"ctrl", "opt", "cmd"}
\* Dupin's paste posts ⌘V.
MCInjFlags == {"cmd"}

\* Larger model: a real Command key that overlaps with the Hyper flags.
MCKeysL == {"j", "k", "l"}
MCModsL == {"ctrl", "shift", "cmd"}

\* Non-vacuity: TLC must find these violated, which shows that Escape,
\* Hyper and a posted event while Caps Lock is held are all reachable in the
\* hardened design.
NeverEscape == out.post /= "esc"
NeverHyper == ~out.hyper
NeverSyntheticWhileHeld == ~(out.pass = "synthetic" /\ out.observed /\ phys.caps)
===============================================================================
