{
  description = "Turn Caps Lock into a Hyper key on macOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      # nixpkgs dropped x86_64-darwin in 26.11.
      darwinSystems = [ "aarch64-darwin" ];
      allSystems = darwinSystems ++ [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forSystems = systems: f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forSystems darwinSystems (pkgs: rec {
        haipaki = pkgs.callPackage ./nix/package.nix { };
        default = haipaki;
      });

      checks = forSystems allSystems (
        pkgs:
        {
          spec = pkgs.callPackage ./nix/spec-check.nix { };
          core-tests = pkgs.callPackage ./nix/core-tests.nix { };
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        }
      );

      # nix run .#check-spec   (from the repository root; writes spec/results)
      apps = forSystems allSystems (pkgs: {
        check-spec = {
          type = "app";
          program = toString (
            pkgs.writeShellScript "check-spec" ''
              export PATH=${
                lib.makeBinPath [
                  pkgs.jre_headless
                  pkgs.gnugrep
                  pkgs.coreutils
                ]
              }:$PATH
              export TLA2TOOLS_JAR=${pkgs.tlaplus}/share/java/tla2tools.jar
              exec ${pkgs.bash}/bin/bash spec/check.sh "$@"
            ''
          );
        };
      });

      devShells = forSystems allSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.swift
            pkgs.swiftpm
            pkgs.tlaplus
            pkgs.jre_headless
          ];
          TLA2TOOLS_JAR = "${pkgs.tlaplus}/share/java/tla2tools.jar";
        };
      });

      formatter = forSystems allSystems (pkgs: pkgs.nixfmt);
    };
}
