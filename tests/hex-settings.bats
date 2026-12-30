#!/usr/bin/env bats
# Tests for scripts/hex-settings.sh, which compares Hex's settings with
# config/hex/settings.json and copies the repo's file into place on --apply.
#
# Run: bats tests/hex-settings.bats
#
# The script runs from a sandbox checkout holding a plain settings file, since
# CI has only the ciphertext of the real one. `uname`, `pgrep`, and `sleep` are
# stubs, and nothing reads or writes the host's Hex.

bats_require_minimum_version 1.5.0

REPO_ROOT="$BATS_TEST_DIRNAME/.."
STOW_DEPLOY="$REPO_ROOT/scripts/stow-deploy"

setup() {
  STUBS="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$STUBS"
  load lib/platform
  stub_uname "$STUBS"
  export STUB_UNAME=Darwin
  PATH="$STUBS:$PATH"

  local checkout="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$checkout/scripts" "$checkout/config/hex"
  cp "$REPO_ROOT/scripts/hex-settings.sh" "$checkout/scripts/"
  SCRIPT="$checkout/scripts/hex-settings.sh"
  DECLARED_FILE="$checkout/config/hex/settings.json"
  printf '{"from": "repo"}\n' >"$DECLARED_FILE"

  export HEX_SETTINGS_DIR="$BATS_TEST_TMPDIR/Application Support/hex"
  export HEX_APP="$BATS_TEST_TMPDIR/Hex.app"
  mkdir -p "$HEX_APP" "$HEX_SETTINGS_DIR"
  # Hex runs for the first STUB_HEX_POLLS looks at it, and is gone after them.
  export POLLS="$BATS_TEST_TMPDIR/polls"
  cat >"$STUBS/pgrep" <<'STUB'
#!/bin/sh
echo "$*" >>"$POLLS"
[ "$(wc -l <"$POLLS")" -le "${STUB_HEX_POLLS:-0}" ]
STUB
  printf '#!/bin/sh\n' >"$STUBS/sleep"
  chmod +x "$STUBS/pgrep" "$STUBS/sleep"
  TARGET="$HEX_SETTINGS_DIR/settings.json"
}

@test "the repo's settings file is git-crypt encrypted" {
  [ -f "$REPO_ROOT/config/hex/settings.json" ]
  run git -C "$REPO_ROOT" check-attr filter -- config/hex/settings.json
  [[ "$output" == *": filter: git-crypt" ]]
}

@test "the path a leftover stow link names is encrypted, so a Hex that writes through it leaks nothing" {
  run git -C "$REPO_ROOT" check-attr filter -- "stow/hex/Library/Application Support/hex/settings.json"
  [[ "$output" == *": filter: git-crypt" ]]
}

@test "settings that match the repo's are in sync" {
  cp "$DECLARED_FILE" "$TARGET"
  run --separate-stderr "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"in sync"* ]]
}

@test "settings Hex changed are drift: the report names both ways to settle it, prints no setting, and changes nothing" {
  printf '{"jevApiKey": "hunter2"}\n' >"$TARGET"
  run --separate-stderr "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"keep: cp "* ]]
  [[ "$stderr" == *"'$SCRIPT' --apply"* ]]
  [[ "$stderr" != *hunter2* ]]
  [ "$(cat "$TARGET")" = '{"jevApiKey": "hunter2"}' ]
  [ "$(cat "$DECLARED_FILE")" = '{"from": "repo"}' ]
}

@test "missing settings are drift, and --apply installs the repo's, readable by the owner alone" {
  run --separate-stderr "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"does not exist"* ]]
  run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  cmp -s "$DECLARED_FILE" "$TARGET"
  [[ "$(ls -l "$TARGET")" == -rw-------* ]]
}

@test "--apply while Hex runs changes nothing and says to quit it" {
  printf '{"from": "hex"}\n' >"$TARGET"
  STUB_HEX_POLLS=999 run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"quit; '$SCRIPT' --apply"* ]]
  [ "$(cat "$TARGET")" = '{"from": "hex"}' ]
}

@test "--apply waits for a Hex that is still quitting" {
  printf '{"from": "hex"}\n' >"$TARGET"
  STUB_HEX_POLLS=3 run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  cmp -s "$DECLARED_FILE" "$TARGET"
  [ "$(sort -u "$POLLS")" = '-x hex' ]
}

@test "a symlink to the same settings is drift" {
  cp "$DECLARED_FILE" "$BATS_TEST_TMPDIR/same.json"
  ln -s "$BATS_TEST_TMPDIR/same.json" "$TARGET"
  run --separate-stderr "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"symlink"* ]]
}

@test "a symlink is drift, and --apply replaces it without writing through it" {
  printf '{"from": "link"}\n' >"$BATS_TEST_TMPDIR/elsewhere.json"
  ln -s "$BATS_TEST_TMPDIR/elsewhere.json" "$TARGET"
  run --separate-stderr "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"symlink"* ]]
  run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ ! -L "$TARGET" ]
  cmp -s "$DECLARED_FILE" "$TARGET"
  [ "$(cat "$BATS_TEST_TMPDIR/elsewhere.json")" = '{"from": "link"}' ]
}

@test "a locked checkout's ciphertext is never copied" {
  printf '\0GITCRYPT\0junk' >"$DECLARED_FILE"
  printf '{"from": "hex"}\n' >"$TARGET"
  run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"cd '$BATS_TEST_TMPDIR/checkout' && git-crypt unlock"* ]]
  [ "$(cat "$TARGET")" = '{"from": "hex"}' ]
}

@test "without Hex, and off macOS, there is nothing to do" {
  STUB_UNAME=Linux run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"macOS"* ]]
  HEX_APP="$BATS_TEST_TMPDIR/absent.app" run --separate-stderr "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"not installed"* ]]
  [ ! -e "$TARGET" ]
}

@test "an unknown argument is a usage error" {
  run --separate-stderr "$SCRIPT" --force
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"usage:"* ]]
}

@test "stow-deploy runs the check and never applies it" {
  grep -q 'scripts/hex-settings.sh"' "$STOW_DEPLOY"
  run ! bash -c "grep -v '^[[:space:]]*#' '$STOW_DEPLOY' | grep -q 'hex-settings.sh.*--apply'"
}
