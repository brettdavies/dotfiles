#!/usr/bin/env bats
# Tests for scripts/tmp-on-disk-deploy.sh, which masks tmp.mount so /tmp stays on
# the root file system, and whose --check reads the mask and the file system
# /tmp is on.
#
# The mask goes into a sandbox through --dest DIR. findmnt, systemctl, and uname
# are stubs written once in setup_file and put first on PATH: findmnt answers
# STUB_TMP_FSTYPE only in the form `findmnt -n -o FSTYPE -T /tmp`, systemctl
# logs its arguments and changes nothing, and uname is stub_uname's.
#
# Run: bats tests/tmp-on-disk-deploy.bats
#
# run-tests: parallel

bats_require_minimum_version 1.5.0

SCRIPT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/scripts/tmp-on-disk-deploy.sh"

setup_file() {
  local stubs="$BATS_FILE_TMPDIR/stubs"
  load lib/platform
  stub_uname "$stubs"
  cat >"$stubs/findmnt" <<'EOF'
#!/bin/sh
[ "$*" = "-n -o FSTYPE -T /tmp" ] || exit 1
echo "$STUB_TMP_FSTYPE"
EOF
  cat >"$stubs/systemctl" <<'EOF'
#!/bin/sh
echo "$*" >>"$STUB_SYSTEMCTL_LOG"
EOF
  chmod 555 "$stubs/findmnt" "$stubs/systemctl"
}

setup() {
  DEST="$BATS_TEST_TMPDIR/system"
  mkdir -p "$DEST"
  PATH="$BATS_FILE_TMPDIR/stubs:$PATH"
  export STUB_UNAME=Linux STUB_TMP_FSTYPE=ext4 STUB_SYSTEMCTL_LOG="$BATS_TEST_TMPDIR/systemctl.log"
}

@test "--dest writes tmp.mount as a link to /dev/null, and a second run changes nothing" {
  run "$SCRIPT" --dest "$DEST"
  [ "$status" -eq 0 ]
  [ -L "$DEST/tmp.mount" ]
  [ "$(readlink "$DEST/tmp.mount")" = /dev/null ]
  local inode
  inode="$(ls -i "$DEST/tmp.mount")"
  run "$SCRIPT" --dest "$DEST"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already masked"* ]]
  [ "$(ls -i "$DEST/tmp.mount")" = "$inode" ]
  [ ! -e "$STUB_SYSTEMCTL_LOG" ]
}

@test "--check passes with the mask in place and /tmp on disk" {
  ln -s /dev/null "$DEST/tmp.mount"
  run "$SCRIPT" --check --dest "$DEST"
  [ "$status" -eq 0 ]
  [[ "$output" == "OK: "*"ext4"* ]]
}

@test "--check without the mask fails and prints the command that writes it" {
  run --separate-stderr "$SCRIPT" --check --dest "$DEST"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "FATAL: tmp.mount is not masked"* ]]
  [ "${stderr##*$'\n'}" = "$SCRIPT --dest $DEST" ]
}

@test "--check with the mask while /tmp is still a tmpfs names the pending reboot" {
  ln -s /dev/null "$DEST/tmp.mount"
  export STUB_TMP_FSTYPE=tmpfs
  run --separate-stderr "$SCRIPT" --check --dest "$DEST"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "FATAL: "*"reboot"* ]]
  [ "${stderr##*$'\n'}" = "sudo systemctl reboot" ]
}

@test "a tmp.mount that is not the mask is left in place: the deploy refuses it and --check reports it" {
  printf '[Mount]\nWhat=tmpfs\n' >"$DEST/tmp.mount"
  run --separate-stderr "$SCRIPT" --dest "$DEST"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "FATAL: $DEST/tmp.mount is not the mask"* ]]
  [ "${stderr##*$'\n'}" = "ls -l $DEST/tmp.mount" ]
  [ ! -L "$DEST/tmp.mount" ]
  grep -q What=tmpfs "$DEST/tmp.mount"
  run --separate-stderr "$SCRIPT" --check --dest "$DEST"
  [ "$status" -eq 1 ]
  [ "${stderr##*$'\n'}" = "ls -l $DEST/tmp.mount" ]
}

@test "run live without root, the script exits 1 before changing anything, and its last line is the sudo command" {
  [ "$(id -u)" -ne 0 ] || skip "running as root"
  local before
  before="$(ls -l /etc/systemd/system/tmp.mount 2>&1 || true)"
  run --separate-stderr "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "FATAL: "*"root"* ]]
  [ "${stderr##*$'\n'}" = "sudo $SCRIPT" ]
  [ "$(ls -l /etc/systemd/system/tmp.mount 2>&1 || true)" = "$before" ]
  [ ! -e "$STUB_SYSTEMCTL_LOG" ]
}

@test "an unknown flag, a bare --dest, and a repeated flag are usage errors (exit 2) that name the argument" {
  run --separate-stderr "$SCRIPT" --bogus
  [ "$status" -eq 2 ]
  [[ "$stderr" == "FATAL: unknown argument: --bogus"$'\n'"usage: "* ]]
  run --separate-stderr "$SCRIPT" --dest
  [ "$status" -eq 2 ]
  [[ "$stderr" == "FATAL: --dest needs a directory"$'\n'"usage: "* ]]
  run --separate-stderr "$SCRIPT" --check --check
  [ "$status" -eq 2 ]
  [[ "$stderr" == "FATAL: --check given twice"$'\n'"usage: "* ]]
}

@test "on a host that is not Linux the script exits 0 with a NOTE and writes nothing" {
  export STUB_UNAME=Darwin
  run "$SCRIPT" --dest "$DEST"
  [ "$status" -eq 0 ]
  [[ "$output" == "NOTE: "* ]]
  [ -z "$(ls -A "$DEST")" ]
  run "$SCRIPT" --check --dest "$DEST"
  [ "$status" -eq 0 ]
  [[ "$output" == "NOTE: "* ]]
}
