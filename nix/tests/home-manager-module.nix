{
  lib,
  pkgs,
  module,
  package,
}:

# Evaluates the home-manager module against stand-ins for the home-manager
# options it uses, and builds the config files it writes.
let
  evaluate =
    haipaki:
    (lib.evalModules {
      modules = [
        module
        {
          options = {
            assertions = lib.mkOption {
              type = lib.types.listOf lib.types.unspecified;
              default = [ ];
            };
            home.homeDirectory = lib.mkOption { default = "/Users/me"; };
            home.packages = lib.mkOption {
              type = lib.types.listOf lib.types.package;
              default = [ ];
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
  configured = evaluate { settings.tap_window_ms = 150; };
  noAgent = evaluate { launchd.enable = false; };
  removed = evaluate { signing.identity = "haipaki local signing"; };
  typo = evaluate { settings.tap_windw_ms = 150; };
  outOfRange = evaluate { settings.tap_window_ms = 5000; };

  configOf = config: config.programs.haipaki.configFile;
  expect =
    name: actual: expected:
    lib.assertMsg (
      actual == expected
    ) "${name}: expected ${builtins.toJSON expected}, got ${builtins.toJSON actual}";
  app = "${package}/Applications/haipaki.app/Contents/MacOS/haipaki";
  failedAssertions = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
in
assert expect "agent arguments" plain.launchd.agents.haipaki.config.ProgramArguments [
  app
];
assert expect "agent reads the checked config"
  configured.launchd.agents.haipaki.config.ProgramArguments
  [
    app
    "--config"
    "${configOf configured}"
  ];
assert expect "no config without settings" (configOf plain) null;
assert expect "agent keeps running" plain.launchd.agents.haipaki.config.KeepAlive {
  SuccessfulExit = false;
};
assert expect "agent log" plain.launchd.agents.haipaki.config.StandardErrorPath
  "/Users/me/Library/Logs/haipaki.log";
assert expect "installed with the other packages" plain.home.packages [ package ];
assert expect "agent off" (noAgent.launchd.agents ? haipaki) false;
assert lib.assertMsg (lib.any (lib.hasInfix "programs.haipaki.signing.identity") (
  failedAssertions removed
)) "a removed option is an error";
assert expect "macOS only" (failedAssertions plain) (
  lib.optional (!pkgs.stdenv.hostPlatform.isDarwin) "programs.haipaki: haipaki runs only on macOS."
);
pkgs.runCommand "haipaki-home-manager-module-test"
  {
    nativeBuildInputs = [ pkgs.jq ];
    written = configOf configured;
    typo = pkgs.testers.testBuildFailure (configOf typo);
    outOfRange = pkgs.testers.testBuildFailure (configOf outOfRange);
  }
  ''
    jq -e '. == {tap_window_ms: 150}' "$written"
    grep -F 'unknown field "tap_windw_ms"' "$typo/testBuildFailure.log"
    grep -F 'tap_window_ms must be between 1 and 1000' "$outOfRange/testBuildFailure.log"
    touch "$out"
  ''
