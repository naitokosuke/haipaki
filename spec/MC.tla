---------------------------------- MODULE MC ----------------------------------
(* Model values for TLC. *)
EXTENDS Haipaki
MCKeys == {"j", "k"}
MCCtrl == "ctrl"
MCOtherMods == {"shift"}
MCHyperFlags == {"ctrl", "opt", "cmd"}

\* Larger model: a real Command key that overlaps with the Hyper flags.
MCKeysL == {"j", "k", "l"}
MCOtherModsL == {"shift", "cmd"}

\* Non-vacuity: TLC must find these violated, which shows that Escape and
\* the double-tap shortcut are reachable in the hardened design.
NeverEscape == out.post /= "esc"
NeverTrigger == out.post /= "trigger"
NeverHyper == ~out.hyper
===============================================================================
