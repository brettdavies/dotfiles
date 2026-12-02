#!/usr/bin/env bats
# Tests for scripts/rexurrect-save.sh, the gated `rexurrect save` that rexurrect-save.timer and rex-server.service run.
# rex and rexurrect are stubs; the start-up record and rexurrect's restored-instances live under BATS_TEST_TMPDIR,
# found through agent-slot-rex's and rexurrect's own directory overrides.
#
# Run: bats tests/rexurrect-save.bats
# run-tests: parallel

SCRIPT="$BATS_TEST_DIRNAME/../scripts/rexurrect-save.sh"
INSTANCE=77a8663c-1665-470a-8e6e-318b2b920e90

setup() {
  command -v jaq >/dev/null 2>&1 || command -v jq >/dev/null 2>&1 || skip "neither jaq nor jq available"
  T=$BATS_TEST_TMPDIR
  mkdir -p "$T/bin" "$T/agent-slot-rex" "$T/rexurrect"
  export AGENT_SLOT_REX_STATE_DIR=$T/agent-slot-rex REXURRECT_STATE_DIR=$T/rexurrect
  export AGENT_SLOT_REX_REXURRECT=$T/bin/rexurrect SAVES=$T/saves STUB_INSTANCE=$INSTANCE
  cat >"$T/bin/rex" <<'EOF'
#!/bin/sh
[ -z "$STUB_REX_DOWN" ] || { echo "no server" >&2; exit 1; }
printf 'pid: 42\ninstance: %s\nversion: 0.1.0-preview.10\n' "$STUB_INSTANCE"
EOF
  cat >"$T/bin/rexurrect" <<'EOF'
#!/bin/sh
echo "$*" >>"$SAVES"
exit "${STUB_SAVE_EXIT:-0}"
EOF
  chmod 755 "$T/bin/rex" "$T/bin/rexurrect"
  PATH="$T/bin:$PATH"
}

# record INSTANCE OUTCOME: the start-up step's record, as agent-slot-rex writes it.
record() {
  printf '{"instance":"%s","rexurrect":"%s","at":"2026-11-20T10:02:27Z"}\n' "$1" "$2" \
    >"$AGENT_SLOT_REX_STATE_DIR/startup.json"
}

# restored INSTANCE...: rexurrect's restored-instances, one instance per line.
restored() {
  printf '%s\n' "$@" >"$REXURRECT_STATE_DIR/restored-instances"
}

@test "a server the start-up step restored into is saved" {
  record "$INSTANCE" "done"
  restored old-instance "$INSTANCE"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$SAVES")" = save ]
  [[ $output == *"saved the operator's own tabs in Rex server instance $INSTANCE"* ]]
}

@test "a restore that failed or stopped at its bound still saves once rexurrect lists the server" {
  local outcome
  for outcome in failed stopped; do
    : >"$SAVES"
    record "$INSTANCE" "$outcome"
    restored "$INSTANCE"
    run "$SCRIPT"
    [ "$status" -eq 0 ] || { echo "$outcome: $output"; return 1; }
    [ "$(cat "$SAVES")" = save ]
  done
}

@test "no save runs before the start-up step records the running server, and the pause exits 0" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ $output == "NOTE: the start-up step has not yet restored"*"$INSTANCE"* ]]
  record previous-instance "done"
  restored previous-instance "$INSTANCE"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ $output == "NOTE: the start-up step has not yet restored"* ]]
  [ ! -e "$SAVES" ]
}

@test "a recorded server rexurrect never restored into fails with the restart that clears it, and saves nothing" {
  local outcome
  for outcome in skipped failed; do
    record "$INSTANCE" "$outcome"
    restored previous-instance
    run "$SCRIPT"
    [ "$status" -eq 1 ] || { echo "$outcome: $output"; return 1; }
    [[ $output == *"as $outcome, and rexurrect never restored into it"*"systemctl --user restart rex-server.service"* ]]
  done
  [ ! -e "$SAVES" ]
}

@test "no Rex server means nothing to save, and exits 0" {
  record "$INSTANCE" "done"
  restored "$INSTANCE"
  STUB_REX_DOWN=1 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ $output == "NOTE: no Rex server answers"* ]]
  [ ! -e "$SAVES" ]
}

@test "a failed rexurrect save fails the run and names rexurrect's log" {
  record "$INSTANCE" "done"
  restored "$INSTANCE"
  STUB_SAVE_EXIT=3 run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ $output == "ERROR: rexurrect save exited 3; its log is $REXURRECT_STATE_DIR/rexurrect.log" ]]
}

@test "a missing rexurrect fails the run with the deploy that installs it, also when the step skipped its restore" {
  record "$INSTANCE" "done"
  restored "$INSTANCE"
  AGENT_SLOT_REX_REXURRECT=$T/missing run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ $output == *"rexurrect is not installed at $T/missing"*"scripts/rexurrect-deploy.sh" ]]
  record "$INSTANCE" skipped
  restored previous-instance
  AGENT_SLOT_REX_REXURRECT=$T/missing run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ $output == *"rexurrect is not installed at $T/missing"*"scripts/rexurrect-deploy.sh" ]]
}

@test "an argument is a usage error" {
  run "$SCRIPT" --help
  [ "$status" -eq 2 ]
  [[ $output == "ERROR: rexurrect-save.sh takes no arguments"* ]]
}
