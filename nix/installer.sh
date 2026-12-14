# usage: haipaki-install --source APP --dest APP --identity ID --stamp FILE [--label LABEL]
#
# ID is a code-signing identity in the login keychain, or "-" to sign ad hoc.
# LABEL is the launchd agent to restart after a new copy is installed.

# macOS's own codesign, ditto and launchctl. The codesign in nixpkgs cannot
# use keychain identities.
export PATH="/usr/bin:/bin:${PATH:-}"

usage() {
  echo "usage: haipaki-install --source APP --dest APP --identity ID --stamp FILE [--label LABEL]" >&2
  exit 64
}

source="" dest="" identity="" stamp="" label=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
  --source) source=$2 ;;
  --dest) dest=$2 ;;
  --identity) identity=$2 ;;
  --stamp) stamp=$2 ;;
  --label) label=$2 ;;
  *) usage ;;
  esac
  shift 2
done
[ -n "$source" ] && [ -n "$dest" ] && [ -n "$identity" ] && [ -n "$stamp" ] || usage

if [ -f "$stamp" ] && [ "$(cat -- "$stamp")" = "$source $identity" ] &&
  codesign --verify "$dest" 2>/dev/null; then
  exit 0
fi

next="$dest.new"
previous="$dest.old"
rm -rf -- "$next" "$previous"
mkdir -p -- "$(dirname -- "$dest")"
ditto "$source" "$next"
chmod -R u+w -- "$next"

signed=$identity
if ! codesign --force --timestamp=none --sign "$identity" "$next"; then
  [ "$identity" != "-" ] || exit 1
  echo "haipaki-install: could not sign with \"$identity\", so signing ad hoc;" \
    "macOS will ask for the Accessibility permission again after each update" >&2
  codesign --force --timestamp=none --sign - "$next"
  signed=-
fi

if [ -e "$dest" ]; then
  mv -- "$dest" "$previous"
fi
mv -- "$next" "$dest"
rm -rf -- "$previous"

mkdir -p -- "$(dirname -- "$stamp")"
printf '%s\n' "$source $signed" >"$stamp"
echo "haipaki-install: installed $dest" >&2

# A running agent keeps the old code until it restarts. A new agent is started
# by home-manager after this.
if [ -n "$label" ] && launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
  launchctl kickstart -k "gui/$(id -u)/$label"
fi
