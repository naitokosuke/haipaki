# haipaki

Turn Caps Lock into a Hyper key on macOS, built and managed with Nix.

## What it does

- Hold Caps Lock to add ⌃⌥⌘ (configurable, ⇧ optional) to the keys you press, so launchers such as Dupin can bind Hyper+key.
- Tap Caps Lock alone to send Escape.
- Optionally, double-tap Control to send a shortcut (for example ⌘Space to open a launcher).
- No Karabiner-Elements and no kernel or driver extension.

## How it works

- `hidutil` maps Caps Lock to F18 (UserKeyMapping). haipaki applies it at launch and whenever a keyboard is connected, and removes it when it stops.
- A `CGEventTap` at the HID level swallows F18 and adds the Hyper flags to other events while F18 is physically held. It never posts modifier presses, so no modifier can get stuck.
- The key handling is specified in TLA+ and model-checked with TLC before it was implemented. See [spec/README.md](spec/README.md) for the properties, results and the mapping to the code.

## Build and check

```sh
nix build            # result/Applications/haipaki.app (aarch64-darwin)
nix flake check      # TLC model check and the state-machine tests (also on Linux)
nix run .#check-spec # model check and refresh spec/results
```

## Config

`~/.config/haipaki/config.json` (every field is optional):

```json
{
  "hyper_modifiers": ["control", "option", "command"],
  "tap_action": "escape",
  "tap_window_ms": 200,
  "double_tap_control": {
    "enabled": false,
    "window_ms": 400,
    "key_code": 49,
    "modifiers": ["command"]
  }
}
```

`haipaki --check-config` validates it.

## Permissions

haipaki needs Accessibility. It asks on first start and checks the permission every second; if the permission is removed, it stops the event tap at once, because a tap without the permission can freeze keyboard input.

## Status

The spec, the state machine and the macOS event tap are written. Still to do:

- Check on a real Mac the points listed under "Deviations and assumptions" in spec/README.md.
- Sign the app with a stable local identity so the Accessibility permission survives rebuilds, and add a home-manager module with a launchd agent and the generated config.
