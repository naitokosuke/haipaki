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
  installer = pkgs.callPackage ./installer.nix { };
  agent = config.launchd.agents.haipaki or null;

  # Checked with haipaki's own parser when the configuration builds, so that a
  # typo fails the build instead of stopping the agent at login.
  checkedConfig = pkgs.runCommand "haipaki-config.json" { } ''
    ${lib.getExe cfg.package} --check-config --config ${json.generate "haipaki-config.json" cfg.settings}
    cp ${json.generate "haipaki-config.json" cfg.settings} "$out"
  '';
in
{
  options.programs.haipaki = {
    enable = lib.mkEnableOption "haipaki, which turns Caps Lock into a Hyper key";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.haipaki;
      defaultText = lib.literalExpression "haipaki.packages.\${system}.haipaki";
      description = "The haipaki package. Its app is copied to {option}`programs.haipaki.appPath`.";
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

    appPath = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/Applications/haipaki.app";
      defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/Applications/haipaki.app"'';
      description = ''
        Where the app is copied and signed. macOS ties the Accessibility permission to this
        path and to the signature, so it has to stay the same.
      '';
    };

    signing.identity = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "haipaki local signing";
      description = ''
        The name or SHA-1 hash of a code-signing identity in the login keychain, such as a
        self-signed certificate made with Keychain Access. With an identity, the
        Accessibility permission survives updates. Without one, or if signing fails, the
        app is signed ad hoc and macOS asks for the permission again after each update.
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

    # The package is not added to home.packages: a second haipaki.app under
    # ~/Applications/Home Manager Apps would have the same bundle identifier
    # and show up again in the Accessibility list.
    launchd.agents.haipaki = lib.mkIf cfg.launchd.enable {
      enable = true;
      config = {
        ProgramArguments = [
          "${cfg.appPath}/Contents/MacOS/haipaki"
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

    # Before setupLaunchAgents, so that a new agent starts the installed copy.
    home.activation.haipaki = lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
      run ${lib.getExe installer} \
        --source ${lib.escapeShellArg "${cfg.package}/Applications/haipaki.app"} \
        --dest ${lib.escapeShellArg cfg.appPath} \
        --identity ${
          lib.escapeShellArg (if cfg.signing.identity == null then "-" else cfg.signing.identity)
        } \
        --stamp ${lib.escapeShellArg "${config.xdg.stateHome}/haipaki/installed-from"} ${
          lib.optionalString (
            agent != null && agent.enable
          ) "--label ${lib.escapeShellArg agent.config.Label}"
        }
    '';
  };
}
