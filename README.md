# haipaki

Turn Caps Lock into a Hyper key on macOS, built and managed with Nix.

## What it does

- Hold Caps Lock to add ⌃⌥⌘ (configurable, ⇧ optional) to the keys you press, so launchers such as Dupin can bind Hyper+key.
- Tap Caps Lock alone to send Escape.
- Leave keys that other apps post untouched, such as a launcher pasting with ⌘V while Caps Lock is held.
- No Karabiner-Elements and no kernel or driver extension.

## How it works

- `hidutil` maps Caps Lock to F18 (UserKeyMapping). haipaki applies it at launch and whenever a keyboard is connected, and removes it when it stops.
- A `CGEventTap` at the HID level swallows F18 and adds the Hyper flags to keyboard events while F18 is physically held. Events that another process posted are passed on as they are. haipaki never posts modifier presses, so no modifier can get stuck.
- The key handling is specified in TLA+ and model-checked with TLC before it was implemented. See [spec/README.md](spec/README.md) for the properties, results and the mapping to the code.

## Install with home-manager

```nix
{
  inputs.haipaki.url = "github:naitokosuke/haipaki";
  # home-manager.sharedModules = [ inputs.haipaki.homeManagerModules.default ];
}
```

```nix
programs.haipaki = {
  enable = true;
  settings.tap_window_ms = 200;
};
```

The module only declares things; it runs no scripts of its own when you switch. It:

- adds haipaki to `home.packages`, so home-manager puts `haipaki.app` under `~/Applications/Home Manager Apps` with your other apps,
- starts the app in the Nix store at login with a launchd agent, which logs to `~/Library/Logs/haipaki.log`. A new build changes the agent, so home-manager restarts it,
- checks `settings` with `haipaki --check-config` when the configuration builds, and passes them to the agent by their store path, so a change restarts haipaki. With no `settings`, haipaki reads `~/.config/haipaki/config.json` if there is one.

### Accessibility

Allow haipaki in System Settings › Privacy & Security › Accessibility after the first switch. haipaki checks every second and starts as soon as it is allowed.

macOS ties the permission to the app's code signature. A Nix build is signed ad hoc, so its signature changes with every new build of haipaki and macOS asks again, as it does for other apps built with Nix. When that happens, remove the old haipaki from the list with the minus button and allow the new one. Changing `settings` does not rebuild the app and keeps the permission.

## Config

Set these in `programs.haipaki.settings`, or without the module in `~/.config/haipaki/config.json` (restart haipaki after editing it). Every field is optional:

```json
{
  "hyper_modifiers": ["control", "option", "command"],
  "tap_action": "escape",
  "tap_window_ms": 200,
  "diagnostics": false
}
```

- `hyper_modifiers`: any of `control`, `option`, `command`, `shift`. ⌃⌥⇧⌘ chords are used by macOS itself (⌃⌥⇧⌘. starts a sysdiagnose), so shift is left out by default.
- `tap_action`: `escape` or `none`.
- `tap_window_ms`: how long Caps Lock may be held and still count as a tap, 1 to 1000.
- `diagnostics`: log each key event's kind and haipaki's decision, for checking a setup. It never logs which letter or number was typed.

Unknown fields are an error, so a typo is caught by `haipaki --check-config` instead of being ignored. `double_tap_control` was removed; use Dupin's `double-ctrl` hotkey instead (see below).

## With Dupin

- Dupin matches global shortcuts on their exact modifiers and has no "hyper" name, so write a Hyper binding with all of them, for example `"ctrl+alt+cmd+t"` in `bindings`. Dupin's Settings writes the same chord as `ctrl+alt+super+t`.
- To open Dupin by double-tapping Control, set Dupin's `"hotkey": "double-ctrl"`. A Hyper chord never counts as a Control press there, because haipaki adds the flags to the key itself and posts no Control presses.
- Inside Dupin's panel, a Hyper key that no binding uses acts as the ⌘ shortcut with that key: Hyper+Q quits Dupin and Hyper+, opens its settings. Bind the Hyper keys you use.
- A Caps Lock tap is Escape, so it closes the panel, goes back, or cancels a form or a shortcut being recorded.
- Caps Lock no longer switches the input source. Dupin already switches to an ASCII source while its panel is open (its `input_source` setting, `"ascii"` by default).
- If you record a shortcut in Dupin while haipaki is not running, Caps Lock is recorded as `f18`. Record Hyper shortcuts with haipaki running.
- Dupin pastes with ⌘V posted from its own process. haipaki passes it on unchanged even while Caps Lock is held.

## Build and check

```sh
nix build            # result/Applications/haipaki.app (aarch64-darwin)
nix flake check      # TLC model check, state-machine tests and module test (also on Linux)
nix run .#check-spec # model check and refresh spec/results
nix fmt -- <files>   # nixfmt
```

CI runs `nix flake check` on Linux and builds the app on macOS.

## Permissions

haipaki needs Accessibility. It asks on first start and checks the permission every second; if the permission is removed, it stops the event tap at once, because a tap without the permission can freeze keyboard input.

## Status

The spec, the state machine, the macOS event tap and the home-manager module are written and tested. Still to check on a real Mac, with `"diagnostics": true`: the points listed under "Deviations and assumptions" in spec/README.md.
