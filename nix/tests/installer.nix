{
  runCommand,
  writeShellScriptBin,
  installer,
}:

# Runs the installer with stand-ins for macOS's ditto, codesign and launchctl,
# which log what they are asked to do.
let
  ditto = writeShellScriptBin "ditto" ''cp -R "$1" "$2"'';
  codesign = writeShellScriptBin "codesign" ''
    echo "codesign $*" >>"$LOG"
    app=''${*: -1}
    case "$1" in
    --verify) [ -f "$app/signed-by" ] ;;
    *)
      identity=''${*: -2:1}
      [ "$identity" != "missing identity" ] || exit 1
      echo "$identity" >"$app/signed-by"
      ;;
    esac
  '';
  launchctl = writeShellScriptBin "launchctl" ''
    echo "launchctl $*" >>"$LOG"
    [ "$1" != print ] || [ -n "''${LOADED:-}" ]
  '';
in
runCommand "haipaki-installer-test"
  {
    nativeBuildInputs = [
      ditto
      codesign
      launchctl
      installer
    ];
  }
  ''
    set -euo pipefail
    export LOG=$TMPDIR/log
    src=$TMPDIR/store/1/haipaki.app
    mkdir -p "$src/Contents/MacOS"
    echo one >"$src/Contents/MacOS/haipaki"
    chmod -R a-w "$TMPDIR/store"
    dest=$TMPDIR/home/Applications/haipaki.app
    stamp=$TMPDIR/home/state/installed-from
    install() {
      : >"$LOG"
      haipaki-install --source "$1" --dest "$dest" --identity "$2" --stamp "$stamp" --label haipaki 2>"$TMPDIR/err"
    }
    fail() { echo "FAIL: $*"; cat "$LOG"; exit 1; }

    install "$src" -
    [ "$(cat "$dest/Contents/MacOS/haipaki")" = one ] || fail "first install copied"
    [ "$(cat "$dest/signed-by")" = - ] || fail "first install signed ad hoc"
    [ "$(cat "$stamp")" = "$src -" ] || fail "stamp"
    ! grep -q kickstart "$LOG" || fail "nothing to restart when the agent is not loaded"

    install "$src" -
    ! grep -q -- --sign "$LOG" || fail "same source and identity is a no-op"

    export LOADED=1
    install "$src" "my identity"
    [ "$(cat "$dest/signed-by")" = "my identity" ] || fail "new identity re-signs"
    grep -q "kickstart -k gui/$(id -u)/haipaki" "$LOG" || fail "loaded agent restarts"
    [ ! -e "$dest.old" ] && [ ! -e "$dest.new" ] || fail "no leftovers"

    src2=$TMPDIR/store/2/haipaki.app
    chmod u+w "$TMPDIR/store"
    mkdir -p "$src2/Contents/MacOS"
    echo two >"$src2/Contents/MacOS/haipaki"
    install "$src2" "missing identity"
    [ "$(cat "$dest/Contents/MacOS/haipaki")" = two ] || fail "update copied"
    [ "$(cat "$dest/signed-by")" = - ] || fail "falls back to ad hoc"
    grep -q 'could not sign with "missing identity"' "$TMPDIR/err" || fail "warns"
    install "$src2" "missing identity"
    grep -q -- '--sign missing identity' "$LOG" || fail "tries the identity again"

    rm "$dest/signed-by"
    install "$src2" -
    [ "$(cat "$dest/signed-by")" = - ] || fail "a broken signature is repaired"

    if haipaki-install --source "$src" 2>/dev/null; then fail "missing arguments"; fi
    touch "$out"
  ''
