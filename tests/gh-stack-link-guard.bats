#!/usr/bin/env bats
# Tests for the PreToolUse Bash hook that denies `gh stack link` with no --base,
# which would target the bottom PR at the repository's default branch.
#
# Run: bats tests/gh-stack-link-guard.bats
# run-tests: parallel

HOOK="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/gh-stack-link-guard.sh"
SETTINGS="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/settings.json"

load lib/json-parser

# Runs the hook on a faked Bash tool call and echoes ALLOW, DENY, or HOOK_ERROR.
classify() {
  local out rc=0
  out=$(bash_payload "$1" | "$HOOK" 2>&1) || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "HOOK_ERROR"
  elif [ -z "$out" ]; then
    echo "ALLOW"
  elif jaq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1; then
    echo "DENY"
  else
    printf 'OTHER:%s' "$out"
  fi
}

deny_reason() {
  bash_payload "$1" | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason'
}

assert_denied() {
  local reason
  echo "command: $1"
  [ "$(classify "$1")" = "DENY" ]
  reason=$(deny_reason "$1")
  [[ $reason == "gh-stack-link-guard denied [stack-link-without-base]"* ]]
}

assert_allowed() {
  echo "command: $1"
  [ "$(classify "$1")" = "ALLOW" ]
}

# The deny for $1 hands back exactly $2, and $2 passes the hook.
assert_rebuilt() {
  local reason cmd
  reason=$(deny_reason "$1")
  cmd=${reason#*$'right after link:\n'}
  cmd=${cmd%$'\nA repository with no dev branch'*}
  echo "command: $1"
  echo "rebuilt: $cmd"
  [ "$cmd" = "$2" ]
  assert_allowed "$cmd"
}

# ---------------------------------------------------------------------------
# No --base
# ---------------------------------------------------------------------------

@test "gh stack link with no --base → DENY" {
  assert_denied 'gh stack link 41 42'
  assert_denied 'gh stack link feat/a feat/b --open'
  assert_denied 'gh  stack   link 41 42'
  assert_denied $'gh stack \\\n  link 41 42'
}

@test "gh stack link as a command word after an assignment, a wrapper word, or a separator → DENY" {
  assert_denied 'GH_REPO=o/r gh stack link 41 42'
  assert_denied 'GH_REPO="o/r" gh stack link 41 42'
  assert_denied 'env GH_REPO=o/r gh stack link 41 42'
  assert_denied 'command gh stack link 41 42'
  assert_denied 'cd /x/repo && gh stack link 41 42'
  assert_denied 'cd /x/repo; gh stack link 41 42'
  assert_denied $'cd /x/repo\ngh stack link 41 42'
  assert_denied 'if true; then gh stack link 41 42; fi'
  assert_denied 'echo "$(gh stack link 41 42)"'
}

@test "gh stack link in text that a shell or a runner runs → DENY" {
  assert_denied "bash -c 'gh stack link 41 42'"
  assert_denied 'sh -c "gh stack link 41 42"'
  assert_denied "bash -lc 'cd x; gh stack link 41 42'"
  assert_denied "ssh host 'cd x && gh stack link 41 42'"
}

@test "a --base that is another command's, or has no value, does not count → DENY" {
  assert_denied 'gh pr list --base dev && gh stack link 41 42'
  assert_denied 'gh stack link 41 42; echo --base dev'
  assert_denied $'gh stack link 41 42\necho --base dev'
  assert_denied 'gh stack link --base dev 41 42 && gh stack link 43 44'
  assert_denied 'gh stack link 41 42 --base'
  assert_denied 'gh stack link 41 42 --base='
  assert_denied 'gh stack link 41 42 # --base dev'
}

# ---------------------------------------------------------------------------
# Allowed
# ---------------------------------------------------------------------------

@test "gh stack link with --base, before or after the PR arguments → ALLOW" {
  assert_allowed 'gh stack link --base dev 41 42'
  assert_allowed 'gh stack link 41 42 --base dev'
  assert_allowed 'gh stack link --base=dev 41 42'
  assert_allowed 'gh stack link 41 42 --base=dev'
  assert_allowed 'gh stack link --open --base dev 41 42'
  assert_allowed 'gh stack link --base "dev" 41 42'
  assert_allowed "gh stack link --base='release/2026' 41 42"
  assert_allowed 'gh stack link --base "$TRUNK" 41 42'
  assert_allowed 'gh stack link --base=${TRUNK} 41 42'
  assert_allowed $'gh stack link 41 42 \\\n  --base dev'
  assert_allowed 'GH_REPO=o/r gh stack link --base dev 41 42'
  assert_allowed "bash -c 'gh stack link --base dev 41 42'"
}

@test "gh stack link -h or --help → ALLOW" {
  assert_allowed 'gh stack link --help'
  assert_allowed 'gh stack link -h'
  assert_allowed 'gh stack link --help 2>&1 | head -40'
}

@test "text that only mentions gh stack link → ALLOW" {
  assert_allowed "rg 'gh stack link' stow"
  assert_allowed 'grep -n "gh stack link" docs/x.md'
  assert_allowed 'echo "run gh stack link next"'
  assert_allowed 'echo gh stack link'
  assert_allowed 'git log --grep "gh stack link"'
}

@test "other commands → ALLOW" {
  assert_allowed 'git status'
  assert_allowed 'gh stack view --short'
  assert_allowed 'gh stack init --base dev a b'
  assert_allowed 'gh stack push'
  assert_allowed 'gh stack linked'
  assert_allowed 'gh pr create --base dev --title "stack link"'
  assert_allowed ''
}

# ---------------------------------------------------------------------------
# The deny
# ---------------------------------------------------------------------------

@test "the deny names its reason, the default branch, the rebuilt command, and the docs" {
  local out reason
  out=$(bash_payload 'gh stack link 41 42' | "$HOOK")
  reason=$(jaq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")
  echo "$reason"
  [[ $reason == "gh-stack-link-guard denied [stack-link-without-base]: "* ]]
  [[ $reason == *"the bottom PR would target the repository's default branch"* ]]
  [[ $reason == *$'next_step [rerun-with-base]: run your command with --base dev right after link:\ngh stack link --base dev 41 42\n'* ]]
  [[ $reason == *"A repository with no dev branch takes its own trunk after --base."* ]]
  [[ $reason == *'docs: ~/.claude/guides/git-and-github.md § "Stacked PRs"' ]]
  [ "$(jaq -r '.systemMessage' <<<"$out")" = "gh-stack-link-guard denied [stack-link-without-base]: the bottom PR would target the repository's default branch" ]
}

@test "the rebuilt command is the call with --base dev after the link that was denied, and it passes" {
  assert_rebuilt 'gh stack link 41 42' 'gh stack link --base dev 41 42'
  assert_rebuilt 'GH_REPO=o/r gh stack link 41 42 --open' 'GH_REPO=o/r gh stack link --base dev 41 42 --open'
  assert_rebuilt 'cd /x && gh stack link 41 42' 'cd /x && gh stack link --base dev 41 42'
  assert_rebuilt "bash -c 'gh stack link 41 42'" "bash -c 'gh stack link --base dev 41 42'"
  assert_rebuilt "rg 'gh stack link' x && gh stack link 41 42" "rg 'gh stack link' x && gh stack link --base dev 41 42"
  assert_rebuilt 'gh stack link --base dev a b && gh stack link c d' \
    'gh stack link --base dev a b && gh stack link --base dev c d'
  assert_rebuilt $'gh stack \\\n link 41 42' $'gh stack \\\n link --base dev 41 42'
}

@test "every denied call in one command gets --base dev" {
  assert_rebuilt 'gh stack link a b && gh stack link c d' \
    'gh stack link --base dev a b && gh stack link --base dev c d'
}

@test "the insert lands on the denied call when earlier text reads the same" {
  assert_rebuilt 'echo x; gh stack linked; gh stack link' \
    'echo x; gh stack linked; gh stack link --base dev'
}

# ---------------------------------------------------------------------------
# JSON parser
# ---------------------------------------------------------------------------

@test "with neither jaq nor jq, a gh stack link call blocks and names the install" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'gh stack link 41 42')"
  assert_parser_block json-parser-missing
  # shellcheck disable=SC2153  # REASON is set by assert_parser_block
  [[ $REASON == *"install jaq"* ]]
}

@test "with neither jaq nor jq, a call that cannot match still runs" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'gh stack view')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "with jq and no jaq, the guard denies as it does with jaq" {
  assert_same_deny_with_jq "$HOOK" "$(bash_payload 'cd /x && gh stack link 41 42')"
}

@test "with a jaq that fails, the guard blocks naming its own failure" {
  run_hook_with_parser broken "$HOOK" "$(bash_payload 'gh stack link 41 42')"
  assert_parser_block guard-internal-error
  [[ $REASON == "gh-stack-link-guard failed [guard-internal-error] at line "* ]]
}

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

@test "settings.json runs the guard on Bash right after gh-merge-guard, blocking when it fails" {
  run jaq -c '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]] as $h
    | ($h | map(.command) | index("~/.claude/gh-merge-guard.sh")) as $i
    | $h[$i + 1]' "$SETTINGS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = '{"type":"command","command":"~/.claude/gh-stack-link-guard.sh","timeout":5,"onFailure":"block"}' ]
}

@test "the guard is registered once, and its file is executable" {
  run jaq '[.hooks.PreToolUse[] | .hooks[] | select(.command == "~/.claude/gh-stack-link-guard.sh")] | length' "$SETTINGS"
  [ "$output" = "1" ]
  [ -x "$HOOK" ]
}
