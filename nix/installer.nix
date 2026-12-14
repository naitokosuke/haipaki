{ writeShellApplication }:

# Copies haipaki.app out of the Nix store to a fixed path and signs it there,
# so that the Accessibility permission, which macOS ties to the app's path and
# code signature, survives rebuilds. Run by the home-manager module's
# activation; it does nothing when the installed copy is already from the same
# store path and identity.
writeShellApplication {
  name = "haipaki-install";
  text = builtins.readFile ./installer.sh;
}
