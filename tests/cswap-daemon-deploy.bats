#!/usr/bin/env bats
# Tests for scripts/cswap-daemon-deploy.sh, which installs the macOS cswap
# rotation check as a LaunchDaemon. CSWAP_DAEMON_DIR points it at a sandbox,
# where it needs no root and calls no launchctl.
#
# Run: bats tests/cswap-daemon-deploy.bats
#
# run-tests: parallel

bats_require_minimum_version 1.5.0

REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
SCRIPT="$REPO/scripts/cswap-daemon-deploy.sh"

setup_file() {
  load lib/platform
  stub_uname "$BATS_FILE_TMPDIR/stubs"
}

setup() {
  PATH="$BATS_FILE_TMPDIR/stubs:$PATH"
  export STUB_UNAME=Darwin CSWAP_DAEMON_DIR="$BATS_TEST_TMPDIR"
  PLIST="$BATS_TEST_TMPDIR/com.user.cswap-auto.plist"
  unset SUDO_USER
}

@test "the installed daemon runs as the calling account, from its home, every minute" {
  me=$(id -un)
  home=$(eval "echo ~$me")
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -A1 '<key>UserName</key>' "$PLIST" | grep -qF "<string>$me</string>"
  grep -A1 '<key>HOME</key>' "$PLIST" | grep -qF "<string>$home</string>"
  grep -A1 '<key>StartInterval</key>' "$PLIST" | grep -qF '<integer>60</integer>'
  run ! grep -E '<string>[^<]*@(USER|HOME)@' "$PLIST"
}

@test "the installed plist parses" {
  command -v plutil >/dev/null 2>&1 || skip "plutil is macOS-only"
  "$SCRIPT"
  plutil -lint "$PLIST"
}

@test "no LaunchAgent runs the same check at the desktop" {
  # A desktop tick moves credentials into the login keychain, where the daemon
  # cannot read them.
  run ! grep -rl 'cswap auto' "$REPO/stow/launchagent"
}

@test "it refuses to run the check as root" {
  SUDO_USER=root run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not as root"* ]]
  [ ! -e "$PLIST" ]
}

@test "it changes nothing off macOS" {
  STUB_UNAME=Linux run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$PLIST" ]
}
