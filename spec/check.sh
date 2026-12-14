#!/usr/bin/env bash
# Model-check the haipaki spec with TLC and compare every result with the
# expected one. Results are written to spec/results/.
#
#   nix run .#check-spec            (from the repository root)
#   TLA2TOOLS_JAR=/path/tla2tools.jar spec/check.sh
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
mkdir -p results
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tlc() {
  if [ -n "${TLA2TOOLS_JAR:-}" ]; then
    java -XX:+UseParallelGC -cp "$TLA2TOOLS_JAR" tlc2.TLC "$@"
  else
    command tlc "$@"
  fi
}

failures=0

# run NAME CFG EXPECT   EXPECT is "pass" or "fail"
run() {
  local name=$1 cfg=$2 expect=$3 out=results/$1.txt got
  cp Haipaki.tla MC.tla "$work/"
  cp "$cfg" "$work/$name.cfg"
  if (cd "$work" && tlc -workers auto -config "$name.cfg" \
        -metadir "$work/states-$name" MC) > "$out" 2>&1; then
    got=pass
  else
    got=fail
  fi
  # Drop the JVM's note about JAVA_TOOL_OPTIONS, which can hold local paths.
  grep -v '^Picked up JAVA_TOOL_OPTIONS' "$out" > "$work/out" || true
  cat "$work/out" > "$out"
  if grep -q 'Model checking completed. No error has been found.' "$out"; then
    got=pass
  elif grep -qE 'is violated|were violated' "$out"; then
    got=fail
  else
    got=error
  fi
  if [ "$got" = "$expect" ]; then
    printf 'ok    %-40s %s\n' "$name" "$got"
  else
    printf 'FAIL  %-40s expected %s, got %s\n' "$name" "$expect" "$got"
    failures=$((failures + 1))
  fi
}

header() {
  printf 'CONSTANTS\n    Keys <- MCKeys\n    Mods <- MCMods\n    HyperFlags <- MCHyperFlags\n    InjFlags <- MCInjFlags\n    Hardened = %s\nSPECIFICATION Spec\n' "$1"
}

# 1. The hardened design satisfies every property.
run hardened MC_Hardened.cfg pass
run hardened-large MC_HardenedLarge.cfg pass

# 2. Non-vacuity: Escape, Hyper flags and a posted event while Caps Lock is
#    held all happen.
for inv in NeverEscape NeverHyper NeverSyntheticWhileHeld; do
  { header TRUE; echo "INVARIANT $inv"; } > "$work/s.cfg"
  run "sanity-$inv" "$work/s.cfg" fail
done

# 3. The naive design breaks these properties (see spec/README.md).
for p in HyperOnlyWhileCapsHeld HyperWheneverCapsHeld EscapeOnlyOnCleanTap \
         SyntheticUntouched EscapeOnObservedCleanTap ReturnsToIdle; do
  case $p in
    EscapeOnObservedCleanTap|ReturnsToIdle) kind=PROPERTY ;;
    *) kind=INVARIANT ;;
  esac
  { header FALSE; echo "$kind $p"; } > "$work/n.cfg"
  run "naive-$p" "$work/n.cfg" fail
done

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) did not match the expected result" >&2
  exit 1
fi
echo "all checks match"
