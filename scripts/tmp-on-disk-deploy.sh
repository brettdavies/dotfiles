#!/usr/bin/env bash
set -euo pipefail

# Keep /tmp on the root file system by masking tmp.mount: the link
# /etc/systemd/system/tmp.mount -> /dev/null, which is what `systemctl mask`
# writes. Ubuntu 26.04 mounts a tmpfs on /tmp through that unit; 24.04 ships it
# inactive, so there the mask changes nothing. A mask applies from the next
# boot, so a host already running a tmpfs /tmp keeps it until then.
#
# Usage: sudo scripts/tmp-on-disk-deploy.sh
#        scripts/tmp-on-disk-deploy.sh --check [--dest DIR]
#        scripts/tmp-on-disk-deploy.sh --dest DIR
#
#   --check      read the mask and the file system /tmp is on, and change
#                nothing; needs no root.
#   --dest DIR   write or read the mask under DIR instead of
#                /etc/systemd/system, with no root check and no reload.
#                tests/tmp-on-disk-deploy.bats drives this.
#
# Exit 0 on success, including on a host that is not Linux; 1 on drift, a
# pending reboot, or a failed pre-flight; 2 on a usage error. Every failure is a
# FATAL: line on stderr followed by the command that resolves it.

EXIT_FAILURE=1
EXIT_USAGE=2

SELF="$(cd "$(dirname "$0")" && pwd)/${0##*/}"
UNIT=tmp.mount

# usage WHAT: the FATAL line naming the bad argument, then the usage line.
usage() {
  printf 'FATAL: %s\nusage: %s [--check] [--dest DIR]\n' "$1" "$0" >&2
  exit "$EXIT_USAGE"
}

# fail WHAT NEXT: the FATAL line, then the command that resolves it, as the last line.
fail() {
  printf 'FATAL: %s\n%s\n' "$1" "$2" >&2
  exit "$EXIT_FAILURE"
}

mode=deploy
dest=/etc/systemd/system
dest_given=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --check)
      [ "$mode" = deploy ] || usage "--check given twice"
      mode=check
      ;;
    --dest)
      [ -z "$dest_given" ] || usage "--dest given twice"
      { [ "$#" -ge 2 ] && [ -n "$2" ]; } || usage "--dest needs a directory"
      dest=$2
      dest_given=1
      shift
      ;;
    *) usage "unknown argument: $1" ;;
  esac
  shift
done

target="$dest/$UNIT"
if [ -n "$dest_given" ]; then
  printf -v deploy_cmd '%q --dest %q' "$SELF" "$dest"
else
  printf -v deploy_cmd 'sudo %q' "$SELF"
fi
printf -v inspect_cmd 'ls -l %q' "$target"

# masked, absent, or other: a file or link at the unit's path that is not the mask.
mask_state() {
  if [ -L "$target" ] && [ "$(readlink "$target")" = /dev/null ]; then
    echo masked
  elif [ -e "$target" ] || [ -L "$target" ]; then
    echo other
  else
    echo absent
  fi
}

# --- Pre-flight checks ---

if [ "$(uname -s)" != Linux ]; then
  echo "NOTE: tmp.mount is a systemd unit on Linux; nothing to do on $(uname -s)" >&2
  exit 0
fi

state="$(mask_state)"

if [ "$mode" = check ]; then
  case "$state" in
    absent) fail "tmp.mount is not masked: $target does not exist" "$deploy_cmd" ;;
    other) fail "$target is not the mask, a link to /dev/null; read it before replacing it" "$inspect_cmd" ;;
  esac
  fstype="$(findmnt -n -o FSTYPE -T /tmp)" \
    || fail "findmnt could not name the file system /tmp is on" "findmnt -T /tmp"
  if [ "$fstype" = tmpfs ]; then
    fail "tmp.mount is masked, but /tmp stays a tmpfs until the next boot" "sudo systemctl reboot"
  fi
  echo "OK: tmp.mount is masked and /tmp is on $fstype"
  exit 0
fi

if [ -z "$dest_given" ] && [ "$(id -u)" -ne 0 ]; then
  fail "writing the mask into $dest needs root" "$deploy_cmd"
fi

[ -d "$dest" ] || fail "destination not found: $dest" "mkdir -p $(printf %q "$dest")"

# --- Deploy ---

case "$state" in
  masked)
    echo "OK: tmp.mount is already masked ($target -> /dev/null)"
    exit 0
    ;;
  other) fail "$target is not the mask, a link to /dev/null; read it before replacing it" "$inspect_cmd" ;;
esac

ln -s /dev/null "$target"
[ -n "$dest_given" ] || systemctl daemon-reload
echo "OK: masked tmp.mount ($target -> /dev/null); /tmp stays on disk from the next boot"
