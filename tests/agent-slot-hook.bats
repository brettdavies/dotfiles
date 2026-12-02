#!/usr/bin/env bats
# Tests for stow/claude/dot-claude/agent-slot-hook.sh, the wrapper settings.json names each of agent-slot's slot hooks
# through. Its one input is whether $HOME/.local/bin/agent-slot exists, so each test runs it under a sandbox HOME that
# holds stub hooks in .claude/ and, when the test installs agent-slot, a stub .local/bin/agent-slot.
#
# Run: bats tests/agent-slot-hook.bats
# run-tests: parallel

WRAPPER="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/agent-slot-hook.sh"

setup() {
  H=$BATS_TEST_TMPDIR/home
  mkdir -p "$H/.claude" "$H/.local/bin"
  cat >"$H/.claude/slot-status.sh" <<'EOF'
#!/bin/sh
cat >"$HOME/hook-stdin"
echo "hook out"
echo "hook err" >&2
exit "${STUB_EXIT:-0}"
EOF
  chmod 755 "$H/.claude/slot-status.sh"
}

install_agent_slot() {
  printf '#!/bin/sh\n' >"$H/.local/bin/agent-slot"
  chmod 755 "$H/.local/bin/agent-slot"
}

@test "with no agent-slot installed, or only a dangling link to it, the hook does not run and the wrapper exits 0 silently" {
  run env HOME="$H" "$WRAPPER" slot-status.sh <<<'{"hook_event_name":"Stop"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  ln -s "$H/moved-aside" "$H/.local/bin/agent-slot"
  run env HOME="$H" "$WRAPPER" slot-status.sh <<<'{"hook_event_name":"Stop"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$H/hook-stdin" ]
}

@test "with agent-slot installed, the hook reads the payload and its exit status comes through, a deny's 2 included" {
  install_agent_slot
  local code
  for code in 0 1 2; do
    STUB_EXIT=$code run env HOME="$H" "$WRAPPER" slot-status.sh <<<'{"hook_event_name":"PreToolUse"}'
    [ "$status" -eq "$code" ] || { echo "exit $code came through as $status"; return 1; }
    [[ $output == *"hook out"*"hook err"* ]]
    [ "$(cat "$H/hook-stdin")" = '{"hook_event_name":"PreToolUse"}' ]
  done
}

@test "with agent-slot installed, a hook that is missing fails the run and names it" {
  install_agent_slot
  run env HOME="$H" "$WRAPPER" slot-scope-guard.sh </dev/null
  [ "$status" -ne 0 ]
  [[ $output == *"slot-scope-guard.sh"* ]]
}
