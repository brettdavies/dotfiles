#!/usr/bin/env bats
# Tests for the PreToolUse Bash hook that denies a merge run through a gh named
# by a path, which skips the gh wrapper's base check, and through the gh-stack
# extension binary, which merges by calling the API itself.
#
# Run: bats tests/gh-merge-guard.bats
# run-tests: parallel

HOOK="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/gh-merge-guard.sh"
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

# The command the deny's next_step carries.
rebuilt() {
  bash_payload "$1" | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason' \
    | sed -n '/^next_step \[/,/^docs:/p' | sed '1d;$d'
}

# The command is denied, and the command the deny hands back passes the hook.
# With a second argument, that command is exactly the one the deny hands back.
assert_denied_and_fixed() {
  local fixed
  [ "$(classify "$1")" = "DENY" ]
  fixed=$(rebuilt "$1")
  echo "rebuilt: $fixed"
  [ -z "${2-}" ] || [ "$fixed" = "$2" ]
  [ "$(classify "$fixed")" = "ALLOW" ]
}

# ---------------------------------------------------------------------------
# DENY: pr merge through a gh named by a path
# ---------------------------------------------------------------------------

@test "an absolute path to gh running pr merge → DENY, rebuilt with plain gh" {
  assert_denied_and_fixed '/home/linuxbrew/.linuxbrew/bin/gh pr merge 5 --squash' 'gh pr merge 5 --squash'
}

@test "the wrapper's own path running pr merge → DENY" {
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_denied_and_fixed '~/.local/bin/gh pr merge 5' 'gh pr merge 5'
  assert_denied_and_fixed '$HOME/.local/bin/gh pr merge 5' 'gh pr merge 5'
}

@test "a quoted path to gh → DENY, the whole word replaced" {
  assert_denied_and_fixed '"$HOME/.local/bin/gh" pr merge 5' 'gh pr merge 5'
  assert_denied_and_fixed "'/usr/bin/gh' pr merge 5" 'gh pr merge 5'
}

@test "a relative path to gh → DENY" {
  assert_denied_and_fixed './gh pr merge 5' 'gh pr merge 5'
  assert_denied_and_fixed '../bin/gh pr merge 5' 'gh pr merge 5'
}

@test "pr merge with flags before either word → DENY" {
  assert_denied_and_fixed '/usr/bin/gh -R o/r pr merge 5' 'gh -R o/r pr merge 5'
  assert_denied_and_fixed '/usr/bin/gh pr -R o/r merge 5' 'gh pr -R o/r merge 5'
  assert_denied_and_fixed '/usr/bin/gh pr --squash 5 merge' 'gh pr --squash 5 merge'
}

@test "pr merge after a flag that takes a value cobra reads past → DENY" {
  assert_denied_and_fixed '/usr/bin/gh pr --author-email a merge 5' 'gh pr --author-email a merge 5'
}

@test "pr merge --help through a path is denied too, and the rebuilt command passes" {
  assert_denied_and_fixed '/usr/bin/gh pr merge --help' 'gh pr merge --help'
}

@test "gh stack merge through a path → DENY" {
  assert_denied_and_fixed '/usr/bin/gh stack merge 7 --squash --yes' 'gh stack merge 7 --squash --yes'
  assert_denied_and_fixed '/usr/bin/gh stack merge' 'gh stack merge'
}

# ---------------------------------------------------------------------------
# DENY: the gh-stack binary
# ---------------------------------------------------------------------------

@test "the gh-stack extension binary running merge → DENY, rebuilt as gh stack merge" {
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_denied_and_fixed '~/.local/share/gh/extensions/gh-stack/gh-stack merge 7 --squash --yes' 'gh stack merge 7 --squash --yes'
  assert_denied_and_fixed '/home/linuxbrew/.linuxbrew/bin/gh-stack merge 7' 'gh stack merge 7'
}

@test "gh-stack with no path running merge → DENY" {
  assert_denied_and_fixed 'gh-stack merge 7' 'gh stack merge 7'
  assert_denied_and_fixed 'gh-stack merge' 'gh stack merge'
}

@test "gh-stack with merge after a flag → DENY" {
  assert_denied_and_fixed 'gh-stack --yes merge 7' 'gh stack --yes merge 7'
}

# ---------------------------------------------------------------------------
# DENY: gh api merges through a path
# ---------------------------------------------------------------------------

@test "a PUT to a merge endpoint through a path → DENY" {
  assert_denied_and_fixed '/usr/bin/gh api -X PUT repos/o/r/pulls/5/merge' 'gh api -X PUT repos/o/r/pulls/5/merge'
  assert_denied_and_fixed '/usr/bin/gh api --method PUT repos/o/r/pulls/5/merge'
  assert_denied_and_fixed '/usr/bin/gh api --method=PUT repos/o/r/pulls/5/merge'
  assert_denied_and_fixed '/usr/bin/gh api repos/o/r/pulls/5/merge -XPUT'
}

@test "a merge endpoint with a field and no method, a POST, → DENY" {
  assert_denied_and_fixed '/usr/bin/gh api repos/o/r/pulls/5/merge -f merge_method=squash' 'gh api repos/o/r/pulls/5/merge -f merge_method=squash'
  assert_denied_and_fixed '/usr/bin/gh api repos/o/r/pulls/5/merge --input body.json'
}

@test "the merge-async endpoint through a path → DENY" {
  assert_denied_and_fixed '/usr/bin/gh api -X POST repos/o/r/pulls/5/merge-async'
}

@test "a merge endpoint written as a URL, with a placeholder, a query, or a slash → DENY" {
  assert_denied_and_fixed '/usr/bin/gh api -X PUT https://api.github.com/repos/o/r/pulls/5/merge'
  assert_denied_and_fixed '/usr/bin/gh api -X PUT /repos/o/r/pulls/5/merge'
  assert_denied_and_fixed '/usr/bin/gh api -X PUT "repos/{owner}/{repo}/pulls/5/merge"'
  assert_denied_and_fixed '/usr/bin/gh api -X PUT "repos/o/r/pulls/5/merge?x=1"'
  assert_denied_and_fixed '/usr/bin/gh api -X PUT repos/o/r/pulls/5/merge/'
}

@test "a GraphQL merge, auto-merge, or enqueue mutation through a path → DENY" {
  assert_denied_and_fixed "/usr/bin/gh api graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'" \
    "gh api graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'"
  assert_denied_and_fixed "/usr/bin/gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {}) { clientMutationId } }'"
  assert_denied_and_fixed "/usr/bin/gh api graphql -f query='mutation { enqueuePullRequest(input: {}) { clientMutationId } }'"
}

@test "a GraphQL call through a path that reads its body from a file or stdin → DENY, since the hook cannot read it" {
  assert_denied_and_fixed '/usr/bin/gh api graphql --input body.json' 'gh api graphql --input body.json'
  assert_denied_and_fixed '/usr/bin/gh api graphql --input=body.json'
  assert_denied_and_fixed '/usr/bin/gh api graphql --input -'
  assert_denied_and_fixed '/usr/bin/gh api graphql -F query=@m.graphql'
  assert_denied_and_fixed '/usr/bin/gh api graphql --field query=@m.graphql'
  assert_denied_and_fixed '/usr/bin/gh api https://api.github.com/graphql -F query=@-'
}

# ---------------------------------------------------------------------------
# DENY: where the command sits
# ---------------------------------------------------------------------------

@test "a path gh merge after an assignment, a wrapper, or time → DENY" {
  assert_denied_and_fixed 'FOO=1 /usr/bin/gh pr merge 5' 'FOO=1 gh pr merge 5'
  assert_denied_and_fixed 'env FOO=1 /usr/bin/gh pr merge 5' 'env FOO=1 gh pr merge 5'
  assert_denied_and_fixed 'sudo /usr/bin/gh pr merge 5' 'sudo gh pr merge 5'
  assert_denied_and_fixed 'time /usr/bin/gh pr merge 5' 'time gh pr merge 5'
  assert_denied_and_fixed 'command /usr/bin/gh pr merge 5' 'command gh pr merge 5'
}

@test "a path gh merge after a list operator, a pipe, or in a group → DENY" {
  assert_denied_and_fixed 'git push && /usr/bin/gh pr merge 5' 'git push && gh pr merge 5'
  assert_denied_and_fixed 'echo ok; /usr/bin/gh pr merge 5' 'echo ok; gh pr merge 5'
  assert_denied_and_fixed 'false || /usr/bin/gh pr merge 5' 'false || gh pr merge 5'
  assert_denied_and_fixed '/usr/bin/gh pr merge 5 | cat' 'gh pr merge 5 | cat'
  assert_denied_and_fixed '( /usr/bin/gh pr merge 5 )' '( gh pr merge 5 )'
  assert_denied_and_fixed '{ /usr/bin/gh pr merge 5; }' '{ gh pr merge 5; }'
  assert_denied_and_fixed 'echo $(/usr/bin/gh pr merge 5)' 'echo $(gh pr merge 5)'
  assert_denied_and_fixed 'if /usr/bin/gh pr merge 5; then echo ok; fi' 'if gh pr merge 5; then echo ok; fi'
  assert_denied_and_fixed $'echo start\n/usr/bin/gh pr merge 5' $'echo start\ngh pr merge 5'
}

@test "two path gh merges in one call → both replaced in the rebuilt command" {
  assert_denied_and_fixed '/usr/bin/gh pr merge 5 && /opt/x/gh stack merge 7' 'gh pr merge 5 && gh stack merge 7'
  assert_denied_and_fixed '/usr/bin/gh pr merge 5 && gh-stack merge 7' 'gh pr merge 5 && gh stack merge 7'
}

# ---------------------------------------------------------------------------
# The deny's text
# ---------------------------------------------------------------------------

@test "a deny of a path gh names its reason, says main and master are Brett's, and points to plain gh" {
  run "$HOOK" <<<"$(bash_payload '/usr/bin/gh pr merge 5')"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  local text sys
  text=$(jaq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output")
  sys=$(jaq -r '.systemMessage' <<<"$output")
  [[ $text == "gh-merge-guard denied [path-gh-merge]: "* ]]
  [[ $text == *"Brett"*"GitHub web UI"* ]]
  [[ $text == *"next_step [rerun-with-plain-gh]:"* ]]
  [[ $text == *$'\n'"gh pr merge 5"$'\n'* ]]
  [[ $text == *"docs: "* ]]
  [[ $sys == "gh-merge-guard denied [path-gh-merge]: "* ]]
}

@test "a deny of the gh-stack binary names its own reason" {
  run "$HOOK" <<<"$(bash_payload 'gh-stack merge 7')"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ $(jaq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output") == "gh-merge-guard denied [gh-stack-binary-merge]: "* ]]
}

@test "a deny that finds both kinds names the first and describes each" {
  run "$HOOK" <<<"$(bash_payload '/usr/bin/gh pr merge 5 && gh-stack merge 7')"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  local text
  text=$(jaq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output")
  [[ $text == "gh-merge-guard denied [path-gh-merge]: "* ]]
  [[ $text == *"/usr/bin/gh pr merge"* ]]
  [[ $text == *"gh-stack merge"* ]]
}

# ---------------------------------------------------------------------------
# ALLOW: plain gh, which the wrapper checks
# ---------------------------------------------------------------------------

@test "plain gh pr merge, stack merge, and api merge → ALLOW, the wrapper decides" {
  [ "$(classify 'gh pr merge 5 --squash')" = "ALLOW" ]
  [ "$(classify 'gh stack merge 7 --squash --yes')" = "ALLOW" ]
  [ "$(classify 'gh api -X PUT repos/o/r/pulls/5/merge')" = "ALLOW" ]
  [ "$(classify 'command gh pr merge 5')" = "ALLOW" ]
}

# ---------------------------------------------------------------------------
# ALLOW: a path gh that merges nothing
# ---------------------------------------------------------------------------

@test "a path gh running other commands → ALLOW" {
  [ "$(classify '/usr/bin/gh pr view 5')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh pr create --draft --title t')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh run list --limit 5')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh stack view --short')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh stack submit --auto')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh --version')" = "ALLOW" ]
}

@test "a path gh reading a merge endpoint → ALLOW" {
  [ "$(classify '/usr/bin/gh api repos/o/r/pulls/5/merge')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api -X GET repos/o/r/pulls/5/merge')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api --method=get repos/o/r/pulls/5/merge')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api -X HEAD repos/o/r/pulls/5/merge')" = "ALLOW" ]
}

@test "a path gh calling another endpoint → ALLOW" {
  [ "$(classify '/usr/bin/gh api repos/o/r/pulls/5')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api -X PATCH repos/o/r/pulls/5 -f state=closed')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api -X POST repos/o/r/pulls/5/comments -f body=x')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api -X PUT repos/o/r/pulls/5/update-branch')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh api user')" = "ALLOW" ]
}

@test "a path gh running a GraphQL query inline → ALLOW" {
  [ "$(classify "/usr/bin/gh api graphql -f query='{ viewer { login } }'")" = "ALLOW" ]
}

@test "a path gh commenting with a merge word in one quoted string → ALLOW" {
  [ "$(classify "/usr/bin/gh issue comment 5 --body 'pr merge failed'")" = "ALLOW" ]
  [ "$(classify "/usr/bin/gh api -X POST repos/o/r/issues/5/comments -f body='mergePullRequest failed'")" = "ALLOW" ]
}

@test "gh-stack running other commands → ALLOW" {
  [ "$(classify 'gh-stack view --json')" = "ALLOW" ]
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  [ "$(classify '~/.local/share/gh/extensions/gh-stack/gh-stack submit --auto')" = "ALLOW" ]
  [ "$(classify 'gh-stack sync')" = "ALLOW" ]
}

@test "another program whose name ends in gh → ALLOW" {
  [ "$(classify '/usr/bin/ghx pr merge 5')" = "ALLOW" ]
  [ "$(classify '/usr/bin/xgh pr merge 5')" = "ALLOW" ]
  [ "$(classify '/usr/bin/gh-stacks merge 7')" = "ALLOW" ]
}

# ---------------------------------------------------------------------------
# ALLOW: text that only names a merge
# ---------------------------------------------------------------------------

@test "text that only names a path gh merge → ALLOW" {
  [ "$(classify 'echo "/usr/bin/gh pr merge 5"')" = "ALLOW" ]
  [ "$(classify "echo '/usr/bin/gh stack merge 7'")" = "ALLOW" ]
  [ "$(classify 'git commit --file /tmp/msg.md')" = "ALLOW" ]
  [ "$(classify 'rg -n "gh-stack merge" docs')" = "ALLOW" ]
  [ "$(classify 'ls /usr/bin/gh')" = "ALLOW" ]
  [ "$(classify '# /usr/bin/gh pr merge 5')" = "ALLOW" ]
}

@test "a heredoc body that names a path gh merge → ALLOW" {
  [ "$(classify $'cat > /tmp/b.md <<\'EOF\'\n/usr/bin/gh pr merge 5\nEOF\ngit status')" = "ALLOW" ]
}

@test "commands with no gh in them → ALLOW" {
  [ "$(classify 'git status')" = "ALLOW" ]
  [ "$(classify 'ls -la')" = "ALLOW" ]
  [ "$(classify '')" = "ALLOW" ]
}

# ---------------------------------------------------------------------------
# JSON parser
# ---------------------------------------------------------------------------

@test "with neither jaq nor jq, a call that could merge blocks and names the install" {
  run_hook_with_parser none "$HOOK" "$(bash_payload '/usr/bin/gh pr merge 5')"
  assert_parser_block json-parser-missing
  [[ $REASON == *"install jaq"* ]]
}

@test "with neither jaq nor jq, calls that cannot merge still run" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'git status')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run_hook_with_parser none "$HOOK" "$(bash_payload '/usr/bin/gh pr view 12')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "with jq and no jaq, the guard denies as it does with jaq" {
  assert_same_deny_with_jq "$HOOK" "$(bash_payload 'git push && /usr/bin/gh pr merge 5')"
}

@test "with a jaq that fails, the guard blocks naming its own failure" {
  run_hook_with_parser broken "$HOOK" "$(bash_payload '/usr/bin/gh pr merge 5')"
  assert_parser_block guard-internal-error
  [[ $REASON == "gh-merge-guard failed [guard-internal-error] at line "* ]]
}

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

@test "settings.json runs the guard on Bash right after rm-guard, blocking when it fails" {
  run jaq -c '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]] as $h
    | ($h | map(.command) | index("~/.claude/rm-guard.sh")) as $i
    | $h[$i + 1]' "$SETTINGS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = '{"type":"command","command":"~/.claude/gh-merge-guard.sh","timeout":5,"onFailure":"block"}' ]
}

@test "the guard is registered once, and its file is executable" {
  run jaq '[.hooks.PreToolUse[] | .hooks[] | select(.command == "~/.claude/gh-merge-guard.sh")] | length' "$SETTINGS"
  [ "$output" = "1" ]
  [ -x "$HOOK" ]
}

@test "the guard passes shellcheck" {
  command -v shellcheck >/dev/null || skip "shellcheck not installed"
  run shellcheck "$HOOK"
  echo "$output"
  [ "$status" -eq 0 ]
}
