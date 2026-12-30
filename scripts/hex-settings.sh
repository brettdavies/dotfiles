#!/usr/bin/env bash
# Compare Hex's settings, ~/Library/Application Support/hex/settings.json, with
# the copy in config/hex/settings.json.
#
# Hex rewrites the whole file when a setting changes and when a release adds
# new ones, so the file is copied rather than stowed: a link would send every
# such write into this checkout.
#
# Usage: scripts/hex-settings.sh           report; exit 1 on drift
#        scripts/hex-settings.sh --apply   copy the repo's file into place; Hex
#                                          must not be running
#
# The report never prints the settings, which can hold names and an API key.
#
# Exit codes: 0 in sync, Hex not installed, or not macOS; 1 drift; 2 usage
#             error; 3 no readable settings in the repo; 4 Hex is running.
# Env:   HEX_SETTINGS_DIR  Hex's data folder (default ~/Library/Application Support/hex)
#        HEX_APP           the Hex app bundle (default /Applications/Hex.app)
#        The bats suite points both at per-test paths.

set -euo pipefail

EXIT_DRIFT=1
EXIT_USAGE=2
EXIT_SETTINGS=3
EXIT_RUNNING=4

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DECLARED="$REPO_ROOT/config/hex/settings.json"
SETTINGS_DIR="${HEX_SETTINGS_DIR:-$HOME/Library/Application Support/hex}"
TARGET="$SETTINGS_DIR/settings.json"
HEX_APP="${HEX_APP:-/Applications/Hex.app}"
HEX="$HEX_APP/Contents/MacOS/hex"

APPLY=false
case "$#:${1:-}" in
  0:) ;;
  1:--apply) APPLY=true ;;
  *)
    echo "usage: $0 [--apply]" >&2
    exit "$EXIT_USAGE"
    ;;
esac

if [ "$(uname -s)" != "Darwin" ]; then
  echo "NOTE: Hex is deployed only on macOS; nothing to do on $(uname -s)." >&2
  exit 0
fi
if [ ! -d "$HEX_APP" ]; then
  echo "NOTE: Hex is not installed at $HEX_APP; nothing to do." >&2
  exit 0
fi
# A locked checkout holds git-crypt ciphertext, which never opens with a brace.
first=''
[ ! -f "$DECLARED" ] || LC_ALL=C IFS= read -r -n 1 first <"$DECLARED" || true
if [ "$first" != '{' ]; then
  echo "ERROR: $DECLARED is missing or still encrypted" >&2
  echo "  fix: cd '$REPO_ROOT' && git-crypt unlock ~/.config/git-crypt/key" >&2
  exit "$EXIT_SETTINGS"
fi

if [ -f "$TARGET" ] && [ ! -L "$TARGET" ] && cmp -s "$DECLARED" "$TARGET"; then
  echo "Hex settings in sync: $TARGET"
  exit 0
fi

if [ "$APPLY" = false ]; then
  echo "WARNING: $TARGET differs from config/hex/settings.json" >&2
  if [ -L "$TARGET" ]; then
    echo "  it is a symlink, so Hex writes its settings into the file it names" >&2
  elif [ -f "$TARGET" ]; then
    echo "  see:  diff '$DECLARED' '$TARGET'" >&2
    echo "  keep: cp '$TARGET' '$DECLARED'" >&2
  else
    echo "  it does not exist" >&2
  fi
  echo "  replace with the repo's: '$HEX' quit; '$REPO_ROOT/scripts/hex-settings.sh' --apply; '$HEX' start" >&2
  exit "$EXIT_DRIFT"
fi

# Hex holds its settings in memory and writes them all back on its next save.
# Its process outlives `hex quit`, and `hex status` stops answering before it
# exits, so ask for the process and give a quit 5 s to finish.
for _ in {1..20}; do
  pgrep -x hex >/dev/null || break
  sleep 0.25
done
if pgrep -x hex >/dev/null; then
  echo "ERROR: Hex is running and would overwrite the copy" >&2
  echo "  fix: '$HEX' quit; '$REPO_ROOT/scripts/hex-settings.sh' --apply; '$HEX' start" >&2
  exit "$EXIT_RUNNING"
fi

mkdir -p "$SETTINGS_DIR"
# cp onto a symlink would write through it into the file it names.
if [ -L "$TARGET" ]; then
  rm -f "$TARGET"
fi
cp "$DECLARED" "$TARGET"
chmod 600 "$TARGET"
cmp -s "$DECLARED" "$TARGET" || {
  echo "ERROR: $TARGET still differs after the copy" >&2
  exit "$EXIT_DRIFT"
}
echo "Hex settings copied to $TARGET; start Hex to load them."
