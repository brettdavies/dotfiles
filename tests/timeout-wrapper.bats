#!/usr/bin/env bats
# Tests for stow/timeout/dot-local/bin/timeout, the macOS name for Homebrew's
# gtimeout. gtimeout is a stub, so the suite runs on Linux too.
#
# Run: bats tests/timeout-wrapper.bats

@test "timeout hands gtimeout its arguments unchanged and returns its exit status" {
  local stubs="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$stubs"
  printf '#!/bin/sh\nprintf "<%%s>" "$@"\nexit 124\n' >"$stubs/gtimeout"
  chmod +x "$stubs/gtimeout"
  PATH="$stubs:$PATH" run "$BATS_TEST_DIRNAME/../stow/timeout/dot-local/bin/timeout" -k 5 2 sh -c 'sleep 9'
  [ "$status" -eq 124 ]
  [ "$output" = '<-k><5><2><sh><-c><sleep 9>' ]
}
