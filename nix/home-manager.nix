self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.haipaki;
  json = pkgs.formats.json { };

  # Checked with haipaki's own parser when the configuration builds, so that a
  # typo fails the build instead of stopping the agent at login.
  checkedConfig = pkgs.runCommand "haipaki-config.json" { } ''
    ${lib.getExe cfg.package} --check-config --config ${json.generate "haipaki-config.json" cfg.settings}
    cp ${json.generate "haipaki-config.json" cfg.settings} "$out"
  '';
in
{
  imports = [
    (lib.mkRemovedOptionModule [ "programs" "haipaki" "appPath" ] ''
      haipaki now runs from the Nix store, as other apps installed with Nix do.
    '')
    (lib.mkRemovedOptionModule [ "programs" "haipaki" "signing" "identity" ] ''
      haipaki is no longer copied out of the Nix store and signed. macOS asks for the
      Accessibility permission again after each update of haipaki.
    '')
  ];

  options.programs.haipaki = {
    enable = lib.mkEnableOption "haipaki, which turns Caps Lock into a Hyper key";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.haipaki;
      defaultText = lib.literalExpression "haipaki.packages.\${system}.haipaki";
      description = "The haipaki package. The launchd agent runs the app in it.";
    };

    settings = lib.mkOption {
      inherit (json) type;
      default = { };
      example = {
        hyper_modifiers = [
          "control"
          "option"
          "command"
        ];
        tap_action = "escape";
        tap_window_ms = 200;
      };
      description = ''
        The config, checked with `haipaki --check-config` when the configuration builds and
        passed to the launchd agent by its store path, so a change restarts haipaki. Leave it
        empty to have haipaki read {file}`~/.config/haipaki/config.json`, or use its defaults
        if there is none. See <https://github.com/naitokosuke/haipaki#config>.
      '';
    };

    configFile = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      readOnly = true;
      default = if cfg.settings == { } then null else checkedConfig;
      defaultText = lib.literalMD "the checked {option}`programs.haipaki.settings`, or `null` when empty";
      description = "The config file the launchd agent passes to haipaki.";
    };

    launchd.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to start haipaki at login with a launchd agent.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isDarwin;
        message = "programs.haipaki: haipaki runs only on macOS.";
      }
    ];

    # Puts the haipaki command and, through home-manager's app handling,
    # haipaki.app under ~/Applications/Home Manager Apps, where it can be found
    # in System Settings.
    home.packages = [ cfg.package ];

    # The agent runs the app from the store, so a new build changes the agent
    # and home-manager restarts it. macOS asks for Accessibility again then:
    # the build is signed ad hoc, and the permission is tied to its signature.
    launchd.agents.haipaki = lib.mkIf cfg.launchd.enable {
      enable = true;
      config = {
        ProgramArguments = [
          "${cfg.package}/Applications/haipaki.app/Contents/MacOS/haipaki"
        ]
        ++ lib.optionals (cfg.configFile != null) [
          "--config"
          "${cfg.configFile}"
        ];
        RunAtLoad = true;
        KeepAlive.SuccessfulExit = false;
        ProcessType = "Interactive";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/haipaki.log";
      };
    };

  };
}
