#!/usr/bin/env bash
set -euo pipefail

# Install the cswap rotation check as a LaunchDaemon, so it runs on a Mac with
# nobody logged in:
#
#   config/launchd/com.user.cswap-auto.plist -> /Library/LaunchDaemons/
#
# The plist is a template: the account that runs the check, and its home, are
# filled in from the user who called sudo.
#
# Usage: sudo scripts/cswap-daemon-deploy.sh
#
# Env: CSWAP_DAEMON_DIR  write there instead, with no root check and no
#                        launchctl. tests/cswap-daemon-deploy.bats drives this.
#
# Exit 0 on success or when not macOS; 1 on a failed pre-flight or load; 2 on a
# usage error.

EXIT_FAILURE=1
EXIT_USAGE=2

LABEL=com.user.cswap-auto
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$REPO_ROOT/config/launchd/$LABEL.plist"
DEST_DIR="${CSWAP_DAEMON_DIR:-/Library/LaunchDaemons}"
DEST="$DEST_DIR/$LABEL.plist"

if [ "$#" -ne 0 ]; then
  echo "ERROR: unexpected argument: $1 (usage: sudo $0)" >&2
  exit "$EXIT_USAGE"
fi

if [ "$(uname -s)" != Darwin ]; then
  echo "NOTE: the cswap LaunchDaemon is macOS-only; nothing to do on $(uname -s)" >&2
  exit 0
fi

if [ -z "${CSWAP_DAEMON_DIR:-}" ] && [ "$(id -u)" -ne 0 ]; then
  echo "FATAL: This script must be run as root (use sudo)" >&2
  exit "$EXIT_FAILURE"
fi

account="${SUDO_USER:-$(id -un)}"
if [ "$account" = root ]; then
  echo "FATAL: run this through sudo from the account that owns the cswap accounts, not as root" >&2
  exit "$EXIT_FAILURE"
fi
home=$(eval "echo ~$account")

rendered=$(mktemp)
trap 'rm -f "$rendered"' EXIT
sed -e "s|@USER@|$account|g" -e "s|@HOME@|$home|g" "$TEMPLATE" >"$rendered"

if [ -n "${CSWAP_DAEMON_DIR:-}" ]; then
  install -m 644 "$rendered" "$DEST"
  echo "installed $DEST"
  exit 0
fi

install -o root -g wheel -m 644 "$rendered" "$DEST"
echo "installed $DEST (runs as $account)"

# launchd refuses to load a label that is still loaded, and an unload can
# finish after bootout returns.
launchctl bootout "system/$LABEL" 2>/dev/null || true
for _ in 1 2 3 4 5; do
  if launchctl bootstrap system "$DEST" 2>/dev/null; then
    echo "loaded system/$LABEL; decisions go to $home/Library/Logs/cswap-auto.log"
    exit 0
  fi
  sleep 1
done
echo "FATAL: launchd did not load $DEST; see why with: sudo launchctl bootstrap system $DEST" >&2
exit "$EXIT_FAILURE"
