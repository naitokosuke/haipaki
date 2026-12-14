{
  lib,
  pkgs,
  module,
  package,
}:

# Evaluates the home-manager module against stand-ins for the home-manager
# options it uses, and builds the config files it writes. The installer has
# its own test (installer.nix).
let
  hmLib = lib.extend (
    _: _: {
      hm.dag.entryBetween = before: after: data: { inherit before after data; };
    }
  );
  evaluate =
    haipaki:
    (lib.evalModules {
      specialArgs.lib = hmLib;
      modules = [
        module
        {
          options = {
            assertions = lib.mkOption {
              type = lib.types.listOf lib.types.unspecified;
              default = [ ];
            };
            home.homeDirectory = lib.mkOption { default = "/Users/me"; };
            home.activation = lib.mkOption {
              type = lib.types.attrsOf lib.types.unspecified;
              default = { };
            };
            xdg = {
              configHome = lib.mkOption { default = "/Users/me/.config"; };
              stateHome = lib.mkOption { default = "/Users/me/.local/state"; };
              configFile = lib.mkOption {
                type = lib.types.attrsOf (
                  lib.types.submodule { options.source = lib.mkOption { type = lib.types.path; }; }
                );
                default = { };
              };
            };
            launchd.agents = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submodule (
                  { name, ... }:
                  {
                    options = {
                      enable = lib.mkEnableOption "the agent";
                      config = lib.mkOption {
                        type = lib.types.attrsOf lib.types.unspecified;
                        default = { };
                      };
                    };
                    # As in home-manager's launchd module.
                    config.config.Label = lib.mkDefault "org.nix-community.home.${name}";
                  }
                )
              );
              default = { };
            };
          };
          config = {
            _module.args.pkgs = pkgs;
            programs.haipaki = {
              enable = true;
              inherit package;
            }
            // haipaki;
          };
        }
      ];
    }).config;

  plain = evaluate { };
  signed = evaluate {
    settings = {
      hyper_modifiers = [
        "control"
        "option"
        "command"
        "shift"
      ];
      tap_window_ms = 150;
    };
    signing.identity = "haipaki local signing";
    appPath = "/Users/me/Applications/Tools/haipaki.app";
    launchd.enable = false;
  };
  typo = evaluate { settings.tap_windw_ms = 150; };
  outOfRange = evaluate { settings.tap_window_ms = 5000; };

  activation = config: config.home.activation.haipaki;
  expect =
    name: actual: expected:
    lib.assertMsg (
      actual == expected
    ) "${name}: expected ${builtins.toJSON expected}, got ${builtins.toJSON actual}";
  contains =
    name: text: part:
    lib.assertMsg (lib.hasInfix part text) "${name}: ${part} is missing";
  lacks =
    name: text: part:
    lib.assertMsg (!lib.hasInfix part text) "${name}: ${part} is there";
in
assert expect "agent arguments" plain.launchd.agents.haipaki.config.ProgramArguments [
  "/Users/me/Applications/haipaki.app/Contents/MacOS/haipaki"
  "--config"
  "/Users/me/.config/haipaki/config.json"
];
assert expect "agent keeps running" plain.launchd.agents.haipaki.config.KeepAlive {
  SuccessfulExit = false;
};
assert expect "agent log" plain.launchd.agents.haipaki.config.StandardErrorPath
  "/Users/me/Library/Logs/haipaki.log";
assert expect "no config without settings" (plain.xdg.configFile ? "haipaki/config.json") false;
assert expect "runs between the write boundary and the agents"
  (with activation plain; {
    inherit before after;
  })
  {
    before = [ "setupLaunchAgents" ];
    after = [ "writeBoundary" ];
  };
assert contains "installer" (activation plain).data "/bin/haipaki-install";
assert contains "ad hoc" (activation plain).data "--identity -";
assert contains "plain label" (activation plain).data "--label org.nix-community.home.haipaki";
assert contains "stamp" (activation plain).data
  "--stamp /Users/me/.local/state/haipaki/installed-from";
assert contains "identity" (activation signed).data "--identity 'haipaki local signing'";
assert contains "app path" (activation signed).data
  "--dest /Users/me/Applications/Tools/haipaki.app";
assert lacks "no agent" (activation signed).data "--label";
assert expect "agent off" (signed.launchd.agents ? haipaki) false;
assert expect "macOS only" (map (a: a.assertion) plain.assertions) [
  pkgs.stdenv.hostPlatform.isDarwin
];
pkgs.runCommand "haipaki-home-manager-module-test"
  {
    nativeBuildInputs = [ pkgs.jq ];
    written = signed.xdg.configFile."haipaki/config.json".source;
    typo = pkgs.testers.testBuildFailure typo.xdg.configFile."haipaki/config.json".source;
    outOfRange = pkgs.testers.testBuildFailure outOfRange.xdg.configFile."haipaki/config.json".source;
  }
  ''
    jq -e '.tap_window_ms == 150 and (.hyper_modifiers | length == 4)' "$written"
    grep -F 'unknown field "tap_windw_ms"' "$typo/testBuildFailure.log"
    grep -F 'tap_window_ms must be between 1 and 1000' "$outOfRange/testBuildFailure.log"
    touch "$out"
  ''
