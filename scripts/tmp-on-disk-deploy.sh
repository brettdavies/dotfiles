#!/usr/bin/env bash
set -euo pipefail

# Keep /tmp on the root file system by masking tmp.mount: the link
# /etc/systemd/system/tmp.mount -> /dev/null, which is what `systemctl mask`
# writes. Ubuntu 26.04 mounts a tmpfs on /tmp through that unit; 24.04 ships it
# inactive, so there the mask changes nothing. A mask applies from the next
# boot, so a host already running a tmpfs /tmp keeps it until then.
#
# Where /etc/fstab mounts a disk on /tmp, systemd generates tmp.mount from that
# line, and a mask would stop it. There the script writes no mask, and a mask
# already in place is a failure.
#
# It also copies config/tmpfiles.d/tmp.conf to /etc/tmpfiles.d: /tmp is emptied
# at boot and its files are kept for 30 days, as Ubuntu 24.04 does by default.
# 26.04's own rule keeps them for 10 days and does not empty /tmp at boot. The
# copy replaces the vendor's whole tmp.conf, so files in /var/tmp are not cleaned
# by age on 26.04 either, as on 24.04.
#
# Usage: sudo scripts/tmp-on-disk-deploy.sh
#        scripts/tmp-on-disk-deploy.sh --check [--dest DIR]
#        scripts/tmp-on-disk-deploy.sh --dest DIR
#
#   --check      read the mask, the rule, and the file system /tmp is on, and
#                change nothing; needs no root.
#   --dest DIR   write or read the mask and the rule under DIR instead of
#                /etc/systemd/system and /etc/tmpfiles.d, with no root check
#                and no reload. tests/tmp-on-disk-deploy.bats drives this.
#
# Exit 0 on success, including on a host that is not Linux; 1 on drift, a
# pending reboot, or a failed pre-flight; 2 on a usage error. Every failure is a
# FATAL: line on stderr followed by the command that resolves it.

EXIT_FAILURE=1
EXIT_USAGE=2

SELF="$(cd "$(dirname "$0")" && pwd)/${0##*/}"
UNIT=tmp.mount
RULE_SRC="${SELF%/*/*}/config/tmpfiles.d/tmp.conf"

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
rule_dest=/etc/tmpfiles.d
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
      rule_dest=$2
      dest_given=1
      shift
      ;;
    *) usage "unknown argument: $1" ;;
  esac
  shift
done

target="$dest/$UNIT"
rule_target="$rule_dest/${RULE_SRC##*/}"
if [ -n "$dest_given" ]; then
  printf -v deploy_cmd '%q --dest %q' "$SELF" "$dest"
  printf -v unmask_cmd 'rm %q' "$target"
else
  printf -v deploy_cmd 'sudo %q' "$SELF"
  unmask_cmd="sudo systemctl unmask $UNIT"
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
[ "$state" != other ] \
  || fail "$target is not the mask, a link to /dev/null; read it before replacing it" "$inspect_cmd"

# findmnt exits 1 when fstab has no line for /tmp. A tmpfs line is no disk, so the mask is still what stops it.
fstab_type="$(findmnt --fstab -n -o FSTYPE -M /tmp || true)"
from_fstab=
if [ -n "$fstab_type" ] && [ "$fstab_type" != tmpfs ]; then
  from_fstab=1
  [ "$state" = absent ] || fail "$target masks the /tmp mount that /etc/fstab declares" "$unmask_cmd"
fi

if [ "$mode" = check ]; then
  if [ -z "$from_fstab" ] && [ "$state" = absent ]; then
    fail "tmp.mount is not masked: $target does not exist" "$deploy_cmd"
  fi
  cmp -s "$RULE_SRC" "$rule_target" || fail "$rule_target differs from $RULE_SRC or is missing" "$deploy_cmd"
  fstype="$(findmnt -n -o FSTYPE -T /tmp)" \
    || fail "findmnt could not name the file system /tmp is on" "findmnt -T /tmp"
  if [ "$fstype" = tmpfs ]; then
    fail "/tmp is still a tmpfs, and stays one until the next boot" "sudo systemctl reboot"
  fi
  if [ -n "$from_fstab" ]; then
    findmnt -M /tmp >/dev/null \
      || fail "/etc/fstab puts a disk on /tmp, but it is not mounted until the next boot" "sudo systemctl reboot"
    echo "OK: /etc/fstab mounts /tmp, on $fstype, and tmp.mount is not masked"
  else
    echo "OK: tmp.mount is masked and /tmp is on $fstype"
  fi
  exit 0
fi

if [ -z "$dest_given" ] && [ "$(id -u)" -ne 0 ]; then
  fail "writing into $dest and $rule_dest needs root" "$deploy_cmd"
fi

[ -d "$dest" ] || fail "destination not found: $dest" "mkdir -p $(printf %q "$dest")"

# --- Deploy ---

[ -n "$dest_given" ] || mkdir -p "$rule_dest"
if cmp -s "$RULE_SRC" "$rule_target"; then
  echo "OK: $rule_target is already in place"
else
  install -m 644 "$RULE_SRC" "$rule_target" || fail "could not write $rule_target" "$deploy_cmd"
  echo "OK: copied the /tmp cleaning rule to $rule_target"
fi

if [ -n "$from_fstab" ]; then
  echo "OK: /etc/fstab mounts a disk on /tmp, so tmp.mount is left unmasked"
elif [ "$state" = masked ]; then
  echo "OK: tmp.mount is already masked ($target -> /dev/null)"
else
  ln -s /dev/null "$target"
  [ -n "$dest_given" ] || systemctl daemon-reload
  echo "OK: masked tmp.mount ($target -> /dev/null); /tmp stays on disk from the next boot"
fi
