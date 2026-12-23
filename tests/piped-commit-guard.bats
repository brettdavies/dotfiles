#!/usr/bin/env bats
# Tests for the PreToolUse Bash hook that denies a piped `git commit` whose
# message file a later step deletes or moves.
#
# Run: bats tests/piped-commit-guard.bats
# run-tests: parallel

HOOK="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/piped-commit-guard.sh"

load lib/json-parser

# Feed a faked Bash tool input to the hook. Sets DECISION (ALLOW, DENY, or
# HOOK_ERROR) and TEXT (the deny reason shown to the agent).
# Args: command
decide() {
  local out rc
  out=$(jaq -n --arg cmd "$1" '{tool_input: {command: $cmd}}' | "$HOOK" 2>&1)
  rc=$?
  TEXT=""
  if [ "$rc" -ne 0 ]; then
    DECISION=HOOK_ERROR
    TEXT=$out
  elif [ -z "$out" ]; then
    DECISION=ALLOW
  elif printf '%s' "$out" | jaq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    DECISION=DENY
    TEXT=$(printf '%s' "$out" | jaq -r '.hookSpecificOutput.permissionDecisionReason')
  else
    DECISION="OTHER:$out"
  fi
}

# Everything between the "next_step" line and the "docs:" line: the rebuilt command.
next_command() { awk '/^docs: / { exit } f { print } /^next_step/ { f = 1 }' <<<"$TEXT"; }

setup() { command -v jaq >/dev/null 2>&1 || skip "jaq not available"; }

# Runs the hook on the command in file $1 and sets CPU_MS to the CPU time it
# used, with what it printed in $BATS_TEST_TMPDIR/out. CPU time, since a busy
# machine stretches wall time far more than it stretches CPU time. The payload
# goes in through a file, since an argument over 128 KiB fails with E2BIG.
timed_hook() {
  local user sys
  jaq -n --rawfile c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' >"$BATS_TEST_TMPDIR/payload.json"
  TIMEFORMAT='%3U %3S'
  { time "$HOOK" <"$BATS_TEST_TMPDIR/payload.json" >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"; } 2>"$BATS_TEST_TMPDIR/cpu"
  read -r user sys <"$BATS_TEST_TMPDIR/cpu"
  CPU_MS=$((10#${user//[.,]/} + 10#${sys//[.,]/}))
  echo "cpu=$CPU_MS ms stderr=$(<"$BATS_TEST_TMPDIR/err")"
}

# Sets STMT to one construct, picked by $1 from a word, a quoted string, a
# substitution, an expansion, a comment, a heredoc, multi-byte characters and a
# descriptor number, with $2 bytes of padding in it, then $3, and spaces up to
# $4 bytes. Bytes, as the guard counts them.
window_stmt() {
  local LC_ALL=C pad
  printf -v pad '%*s' "$2" ''
  pad=${pad// /x}
  case $(($1 % 10)) in
    0) STMT=": $pad; $3" ;;
    1) STMT=": \"$pad\"; $3" ;;
    2) STMT=": '$pad'; $3" ;;
    3) STMT=": \$(: $pad); $3" ;;
    4) STMT=": \`: $pad\`; $3" ;;
    5) STMT=": \${x:-$pad}; $3" ;;
    6) STMT="# $pad"$'\n'"$3" ;;
    7) STMT=": <<EOF"$'\n'"$pad"$'\n'"EOF"$'\n'"$3" ;;
    8) STMT=": é€$pad; $3" ;;
    9) STMT=": >&1${pad//x/1}; $3" ;;
  esac
  printf -v STMT '%-*s' "$4" "$STMT"
}

# ---------------------------------------------------------------------------
# Denied: the pipe's status, not the commit's, decides whether the file goes
# ---------------------------------------------------------------------------

@test "a commit piped into tail before trash of its message file is denied" {
  decide 'git commit --file /tmp/m.md | tail -2 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"[commit-status-masked-by-pipe]"* ]]
  [[ "$TEXT" == *'`git commit --file /tmp/m.md | tail -2` exits with the status of `tail`'* ]]
  [[ "$TEXT" == *'`trash /tmp/m.md` runs even when the commit fails'* ]]
  [[ "$TEXT" == *"next_step [rerun-unpiped]"* ]]
  [ "$(next_command)" = 'git commit --file /tmp/m.md && trash /tmp/m.md' ]
}

@test "the rebuilt command drops the 2>&1 that only fed the pipe" {
  decide 'git commit --file /tmp/m.md 2>&1 | tail -5 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'git commit --file /tmp/m.md && trash /tmp/m.md' ]
}

@test "rm and mv of the message file are denied like trash" {
  decide 'git commit -F /tmp/m.md | tail && rm -f /tmp/m.md'
  [ "$DECISION" = DENY ]
  decide 'git commit --file=/tmp/m.md | cat && mv /tmp/m.md /tmp/sent/'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'git commit --file=/tmp/m.md && mv /tmp/m.md /tmp/sent/' ]
}

@test "a semicolon after the pipe is denied and rebuilt as &&" {
  decide 'git commit --file /tmp/m.md | tail -1; trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'git commit --file /tmp/m.md && trash /tmp/m.md' ]
}

@test "a stderr pipe |& is denied" {
  decide 'git commit --file /tmp/m.md |& tail -3 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'git commit --file /tmp/m.md && trash /tmp/m.md' ]
}

@test "every stage of a longer pipe is dropped from the rebuilt command" {
  decide "git commit -F /tmp/m.md | tail -3 | sed 's/^/  /' && trash /tmp/m.md"
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'git commit -F /tmp/m.md && trash /tmp/m.md' ]
}

@test "the commands before the commit stay in the rebuilt command" {
  decide 'cd repo && git add a.md && git commit --file /tmp/m.md | tail -2 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'cd repo && git add a.md && git commit --file /tmp/m.md && trash /tmp/m.md' ]
}

# ---------------------------------------------------------------------------
# Red team: spellings that must still be denied
# ---------------------------------------------------------------------------

@test "RED: the message file named through a variable on both sides" {
  decide 'MSG=/tmp/commit-msg-1.md; git commit --file "$MSG" | tail -2 && trash "$MSG"'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'MSG=/tmp/commit-msg-1.md; git commit --file "$MSG" && trash "$MSG"' ]
}

@test "RED: \${MSG} on one side and \$MSG on the other" {
  decide 'git commit --file "${MSG}" | tail && trash $MSG'
  [ "$DECISION" = DENY ]
}

@test "RED: a variable in the commit and its literal value in the trash" {
  decide 'MSG=/tmp/m.md; git commit --file "$MSG" | tail && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

@test "RED: a glob in the trash that matches the message file" {
  decide 'git commit --file /tmp/commit-msg-01a.md | tail && trash /tmp/commit-msg-*.md'
  [ "$DECISION" = DENY ]
}

@test "RED: git global options, an env prefix, and commit options before -F" {
  decide 'GIT_EDITOR=true git -C sub -c commit.gpgsign=true commit -s -F /tmp/m.md | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

@test "RED: -F bundled with other short options or attached to its value" {
  decide 'git commit -sF /tmp/m.md | tail && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  decide 'git commit -F/tmp/m.md | tail && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

@test "RED: a subshell or a brace group around the commit is piped" {
  decide '(git commit --file /tmp/m.md) | tail && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = '(git commit --file /tmp/m.md) && trash /tmp/m.md' ]
  decide '{ git commit --file /tmp/m.md; } 2>&1 | tail && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

@test "RED: a command substitution that pipes the commit" {
  decide 'out=$(git commit --file /tmp/m.md 2>&1 | tail -1) && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'out=$(git commit --file /tmp/m.md) && trash /tmp/m.md' ]
}

@test "RED: the pipe and the trash on continuation lines" {
  decide 'git commit --file /tmp/m.md \
  | tail -2 \
  && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

@test "RED: the trash on the next line of the command" {
  decide 'git commit --file /tmp/m.md | tail -2
trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'git commit --file /tmp/m.md &&
trash /tmp/m.md' ]
}

@test "RED: rm reached through command, a backslash, or a path" {
  decide 'git commit -F /tmp/m.md | tail && command rm -f /tmp/m.md'
  [ "$DECISION" = DENY ]
  decide 'git commit -F /tmp/m.md | tail && \rm /tmp/m.md'
  [ "$DECISION" = DENY ]
  decide 'git commit -F /tmp/m.md | tail && /bin/rm /tmp/m.md'
  [ "$DECISION" = DENY ]
}

@test "RED: an if whose condition is the piped commit" {
  decide 'if git commit -F /tmp/m.md | tail -2; then trash /tmp/m.md; fi'
  [ "$DECISION" = DENY ]
}

@test "RED: pipefail does not cover a semicolon after the pipe" {
  decide 'set -o pipefail; git commit --file /tmp/m.md | tail -2; trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

# ---------------------------------------------------------------------------
# Allowed
# ---------------------------------------------------------------------------

@test "an unpiped commit before trash of its message file is allowed" {
  decide 'git commit --file /tmp/m.md && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "piping an unrelated command is allowed" {
  decide 'git log --oneline | head -3 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'git commit --file /tmp/m.md && git log -1 --stat | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'git log | head; git commit --file /tmp/m.md && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "a piped commit with no destructive step after it is allowed" {
  decide 'git commit --file /tmp/m.md 2>&1 | tail -15; echo "rc=${PIPESTATUS[0]}"'
  [ "$DECISION" = ALLOW ]
}

@test "a piped commit followed by trash of some other file is allowed" {
  decide 'git commit --file /tmp/m.md | tail && trash /tmp/build.log'
  [ "$DECISION" = ALLOW ]
}

@test "a piped commit with -m and no message file is allowed" {
  decide 'git commit -m "fix: x" | tail && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "a trash before the piped commit is allowed" {
  decide 'trash /tmp/m.md; git commit --file /tmp/m.md | tail'
  [ "$DECISION" = ALLOW ]
}

@test "a commit that reads the pipe as its last stage is allowed" {
  decide 'cat /tmp/m.md | git commit -F - && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "a trash inside the piped group, gated on the commit, is allowed" {
  decide '{ git commit --file /tmp/m.md && trash /tmp/m.md; } 2>&1 | tail -3'
  [ "$DECISION" = ALLOW ]
}

@test "process substitution is not a pipe" {
  decide 'git commit --file /tmp/m.md > >(tail -2) && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "pipefail before the commit with && to the trash is allowed" {
  decide 'set -o pipefail; git commit --file /tmp/m.md | tail -2 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'set -euo pipefail
git commit --file /tmp/m.md 2>&1 | tail -2 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "other git subcommands are not commits" {
  decide 'git commit-tree HEAD^{tree} -F /tmp/m.md | tail && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'git log --grep commit -F | head && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

# ---------------------------------------------------------------------------
# Red team: text that only mentions the pattern
# ---------------------------------------------------------------------------

@test "RED: the pattern inside quotes is allowed" {
  decide "rg 'git commit --file m | tail && trash m' docs/"
  [ "$DECISION" = ALLOW ]
  decide 'echo "git commit -F m | tail && trash m"'
  [ "$DECISION" = ALLOW ]
}

@test "RED: the pattern inside a heredoc body is allowed" {
  decide "cat >/tmp/x.sh <<'EOF'
git commit --file /tmp/m.md | tail && trash /tmp/m.md
EOF
bash -n /tmp/x.sh"
  [ "$DECISION" = ALLOW ]
}

@test "RED: the pattern in a comment is allowed" {
  decide 'git commit --file /tmp/m.md && trash /tmp/m.md  # never: git commit -F f | tail && trash f'
  [ "$DECISION" = ALLOW ]
}

# The guard does not follow the commit's status through a variable, so a step
# gated on PIPESTATUS is still denied; the unpiped form is the one that passes.
@test "RED LIMIT: a step gated on PIPESTATUS is still denied" {
  decide 'git commit --file /tmp/m.md 2>&1 | tail -4; rc=${PIPESTATUS[0]}; [ "$rc" -eq 0 ] && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
}

# A script handed to `bash -c` is one quoted word here, and the guard reads
# only the command it was given.
@test "RED LIMIT: a bash -c script is not parsed" {
  decide "bash -c 'git commit -F /tmp/m.md | tail && trash /tmp/m.md'"
  [ "$DECISION" = ALLOW ]
}

# ---------------------------------------------------------------------------
# sd-commit-doc and gh body and notes files: every command that reads a
# message file loses it the same way
# ---------------------------------------------------------------------------

@test "sd-commit-doc piped into tail before trash of its message file is denied" {
  decide 'sd-commit-doc /tmp/m.md workflow-issues/x.md | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"[commit-status-masked-by-pipe]"* ]]
  [[ "$TEXT" == *'`sd-commit-doc /tmp/m.md workflow-issues/x.md | tail -3` exits with the status of `tail`, not of sd-commit-doc,'* ]]
  [[ "$TEXT" == *'`trash /tmp/m.md` runs even when sd-commit-doc fails'* ]]
  [ "$(next_command)" = 'sd-commit-doc /tmp/m.md workflow-issues/x.md && trash /tmp/m.md' ]
}

@test "sd-commit-doc by path, through a variable, with 2>&1 is denied" {
  decide 'MSG=/tmp/sd-msg-1.md; ~/.local/bin/sd-commit-doc "$MSG" a/x.md b/y.md 2>&1 | tail -5 && trash "$MSG"'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'MSG=/tmp/sd-msg-1.md; ~/.local/bin/sd-commit-doc "$MSG" a/x.md b/y.md && trash "$MSG"' ]
}

@test "each gh pr and issue submission piped before trash of its body file is denied" {
  local c
  for c in 'pr create' 'pr new' 'pr edit 12' 'pr comment 12' 'pr review 12' 'issue create' 'issue new' 'issue edit 7' 'issue comment 7'; do
    decide "gh $c --body-file /tmp/b.md | tail -1 && trash /tmp/b.md"
    if [ "$DECISION" != DENY ]; then
      echo "not denied: gh $c ($DECISION)"
      return 1
    fi
    [ "$(next_command)" = "gh $c --body-file /tmp/b.md && trash /tmp/b.md" ]
  done
}

@test "each gh release submission piped before trash of its notes file is denied" {
  local c
  for c in 'release create v1.2.0' 'release new v1.2.0' 'release edit v1.2.0'; do
    decide "gh $c --notes-file /tmp/n.md | tail -1 && trash /tmp/n.md"
    if [ "$DECISION" != DENY ]; then
      echo "not denied: gh $c ($DECISION)"
      return 1
    fi
    [ "$(next_command)" = "gh $c --notes-file /tmp/n.md && trash /tmp/n.md" ]
  done
}

@test "a gh deny names the gh subcommand" {
  decide 'gh pr create --base dev --title "fix: x" --body-file /tmp/b.md | tail -1 && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *'exits with the status of `tail`, not of gh pr create,'* ]]
  [[ "$TEXT" == *'`trash /tmp/b.md` runs even when gh pr create fails'* ]]
  [ "$(next_command)" = 'gh pr create --base dev --title "fix: x" --body-file /tmp/b.md && trash /tmp/b.md' ]
}

@test "RED: the PR-body flow through a variable" {
  decide 'BODY=/tmp/pr-body-dotfiles.fix-x.md; gh pr create --base dev --title "fix: x" --body-file "$BODY" | tail -1 && trash "$BODY"'
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = 'BODY=/tmp/pr-body-dotfiles.fix-x.md; gh pr create --base dev --title "fix: x" --body-file "$BODY" && trash "$BODY"' ]
}

@test "RED: the gh file flag as -F, attached, =value, or after a bundle" {
  decide 'gh pr comment 12 -F /tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
  decide 'gh pr comment 12 -F/tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
  decide 'gh issue comment 7 --body-file=/tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
  decide 'gh release create v1 --notes-file=/tmp/n.md | cat && rm /tmp/n.md'
  [ "$DECISION" = DENY ]
  decide 'gh pr create -dF /tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
}

@test "RED: gh's boolean -c before the body file does not hide it" {
  decide 'gh pr review 12 -c --body-file /tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
  decide 'gh pr review 12 -c -F /tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
}

@test "RED: --repo before the gh subcommand" {
  decide 'gh pr -R brettdavies/dotfiles create --body-file /tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
  decide 'gh --repo=brettdavies/dotfiles issue comment 7 -F /tmp/b.md | tail && trash /tmp/b.md'
  [ "$DECISION" = DENY ]
}

@test "RED: pipefail does not cover a semicolon after a piped sd-commit-doc or gh" {
  decide 'set -o pipefail; sd-commit-doc /tmp/m.md workflow-issues/x.md | tail; trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  decide 'set -o pipefail; gh pr comment 12 --body-file /tmp/b.md | tail; trash /tmp/b.md'
  [ "$DECISION" = DENY ]
}

@test "unpiped sd-commit-doc and gh submissions before trash of their file are allowed" {
  decide 'sd-commit-doc /tmp/m.md workflow-issues/x.md && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'gh pr create --base dev --title "fix: x" --body-file /tmp/b.md && trash /tmp/b.md'
  [ "$DECISION" = ALLOW ]
  decide 'gh release create v1 --notes-file /tmp/n.md && trash /tmp/n.md'
  [ "$DECISION" = ALLOW ]
}

@test "pipefail before sd-commit-doc or gh with && to the trash is allowed" {
  decide 'set -o pipefail; sd-commit-doc /tmp/m.md workflow-issues/x.md 2>&1 | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'set -o pipefail; gh pr comment 12 --body-file /tmp/b.md | tail -1 && trash /tmp/b.md'
  [ "$DECISION" = ALLOW ]
}

@test "piped sd-commit-doc and gh submissions that keep their file are allowed" {
  decide 'sd-commit-doc /tmp/m.md workflow-issues/x.md 2>&1 | tail -3'
  [ "$DECISION" = ALLOW ]
  decide 'gh pr create --body-file /tmp/b.md | tail -1 && trash /tmp/build.log'
  [ "$DECISION" = ALLOW ]
  decide 'gh release edit v1 --notes-file /tmp/n.md | tail'
  [ "$DECISION" = ALLOW ]
}

@test "gh and sd-commit-doc calls that submit no file are allowed" {
  decide 'gh pr view 12 --json body | jaq -r .body && trash /tmp/b.md'
  [ "$DECISION" = ALLOW ]
  decide 'gh pr create --body "x" | tail && trash /tmp/b.md'
  [ "$DECISION" = ALLOW ]
  decide 'gh pr comment 12 -F - < /tmp/b.md && trash /tmp/b.md'
  [ "$DECISION" = ALLOW ]
  decide 'sd-commit-doc --help | head -20 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "RED: the sd-commit-doc and gh patterns inside quotes are allowed" {
  decide "rg 'sd-commit-doc m x | tail && trash m' docs/"
  [ "$DECISION" = ALLOW ]
  decide 'echo "gh pr create --body-file b | tail && trash b"'
  [ "$DECISION" = ALLOW ]
}

# ---------------------------------------------------------------------------
# timeout runs the command after its options and its duration, so that command
# is the one checked and the rebuilt command keeps the timeout
# ---------------------------------------------------------------------------

TIMEOUT_OPTION_PREFIXES=(
  'timeout -s INT 300'
  'timeout -k 30 300'
  'timeout -s INT -k 30 300'
  'timeout -sINT -k30 300'
  'timeout --signal=INT --kill-after=30 300'
  'timeout --signal INT --kill-after 30 300'
  'timeout --preserve-status --foreground -v 300'
  'timeout -vs INT 300'
  'timeout -s INT -- 300'
  'gtimeout -s INT -k 30 300'
)

@test "a commit run under timeout, piped before trash of its message file, is denied" {
  decide 'timeout 300 git commit --file /tmp/m.md | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"[commit-status-masked-by-pipe]"* ]]
  [[ "$TEXT" == *'`git commit --file /tmp/m.md | tail -3` exits with the status of `tail`, not of git commit,'* ]]
  [ "$(next_command)" = 'timeout 300 git commit --file /tmp/m.md && trash /tmp/m.md' ]
}

@test "a commit under timeout with -s, -k, and long options is denied and the timeout kept" {
  local p
  for p in "${TIMEOUT_OPTION_PREFIXES[@]}"; do
    decide "$p git commit --file /tmp/m.md 2>&1 | tail -3 && trash /tmp/m.md"
    [ "$DECISION" = DENY ] || { echo "not denied: $p"; false; }
    [ "$(next_command)" = "$p git commit --file /tmp/m.md && trash /tmp/m.md" ] || { echo "bad rebuild: $p"; false; }
  done
}

@test "sd-commit-doc run under timeout, piped before trash of its message file, is denied" {
  decide 'timeout 300 sd-commit-doc /tmp/m.md workflow-issues/x.md | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *'`sd-commit-doc /tmp/m.md workflow-issues/x.md | tail -3` exits with the status of `tail`, not of sd-commit-doc,'* ]]
  [ "$(next_command)" = 'timeout 300 sd-commit-doc /tmp/m.md workflow-issues/x.md && trash /tmp/m.md' ]
}

@test "sd-commit-doc under timeout with -s, -k, and long options is denied and the timeout kept" {
  local p
  for p in "${TIMEOUT_OPTION_PREFIXES[@]}"; do
    decide "$p sd-commit-doc /tmp/m.md a/x.md | tail -3 && trash /tmp/m.md"
    [ "$DECISION" = DENY ] || { echo "not denied: $p"; false; }
    [ "$(next_command)" = "$p sd-commit-doc /tmp/m.md a/x.md && trash /tmp/m.md" ] || { echo "bad rebuild: $p"; false; }
  done
}

@test "an unpiped commit under timeout before trash of its message file is allowed" {
  decide 'timeout -s INT -k 30 300 git commit --file /tmp/m.md && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'timeout 300 sd-commit-doc /tmp/m.md a/x.md && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

@test "a timeout that wraps no submission is allowed" {
  decide 'timeout 300 git status | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
  decide 'timeout 300 git commit -m wip | tail -3 && trash /tmp/m.md'
  [ "$DECISION" = ALLOW ]
}

# ---------------------------------------------------------------------------
# Long commands
# ---------------------------------------------------------------------------

@test "a 48 KB command is checked inside 4 s of CPU time" {
  {
    printf 'echo '
    head -c 48000 /dev/zero | tr '\0' x
    printf '; git commit --file /tmp/m.md | tail -3 && trash /tmp/m.md'
  } >"$BATS_TEST_TMPDIR/cmd.txt"
  timed_hook "$BATS_TEST_TMPDIR/cmd.txt"
  [ "$(jaq -r '.hookSpecificOutput.permissionDecision' "$BATS_TEST_TMPDIR/out")" = deny ]
  [ "$CPU_MS" -lt 4000 ]
}

# The deny hands the rebuilt command to jaq as one argument, and Linux caps an
# argument at 128 KiB, so the command stays under that.
@test "a 124 KB heredoc body is checked inside 1.5 s of CPU time" {
  local k
  {
    printf "cat <<'EOF'\n"
    for ((k = 0; k < 2100; k++)); do printf 'a line of padding with no quote, separator or dollar in it\n'; done
    printf 'EOF\ngit commit --file /tmp/m.md | tail -3 && trash /tmp/m.md'
  } >"$BATS_TEST_TMPDIR/cmd.txt"
  timed_hook "$BATS_TEST_TMPDIR/cmd.txt"
  [ "$(jaq -r '.hookSpecificOutput.permissionDecisionReason' "$BATS_TEST_TMPDIR/out" | tail -n 2 | head -n 1)" = 'git commit --file /tmp/m.md && trash /tmp/m.md' ]
  [ "$CPU_MS" -lt 1500 ]
}

# The first 224 statements are 61 bytes each, so each starts one byte further
# along the 224 bytes the read window moves at a time than the one before it.
# The 132 between the pipe and trash are all rewritten, the last 20 of them
# around strings of 130 to 263 bytes, longer than the inner window, so one
# misread offset shows in the rebuilt command.
@test "tokens at every offset of the read window are read as written" {
  local pre="" mid="" k m=(0 1 2 3 4 5 8 9)
  shopt -u patsub_replacement 2>/dev/null || true
  for ((k = 0; k < 224; k++)); do
    window_stmt "$k" $((k * 7 % 31)) ':;' 61
    pre+=$STMT
  done
  for ((k = 0; k < 112; k++)); do
    window_stmt "${m[k % 8]}" $((k * 7 % 31)) ':;' 61
    mid+=$STMT
  done
  for ((k = 0; k < 20; k++)); do
    window_stmt "${m[k % 8]}" $((130 + k * 7)) ':;' 0
    mid+=$STMT
  done
  decide "${pre}git commit --file /tmp/m.md 2>&1 | tail -1; ${mid}trash /tmp/m.md"
  [ "$DECISION" = DENY ]
  [ "$(next_command)" = "${pre}git commit --file /tmp/m.md && ${mid//;/ &&}trash /tmp/m.md" ]
}

# ---------------------------------------------------------------------------
# Without a working JSON parser the guard blocks what it checks, never allows it
# ---------------------------------------------------------------------------

@test "with neither jaq nor jq, a call this guard checks is blocked naming the fix" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'git commit --file /tmp/m.md | tail -2 && trash /tmp/m.md')"
  assert_parser_block json-parser-missing
  [[ $REASON == "piped-commit-guard blocked [json-parser-missing]: "* ]]
  [ "${REASON##*$'\n'}" = 'brew install jaq' ]
}

@test "with neither jaq nor jq, a piped gh submission is blocked naming the fix" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'gh pr create -F /tmp/b.md | tail -1 && trash /tmp/b.md')"
  assert_parser_block json-parser-missing
}

@test "with neither jaq nor jq, a call without this guard's trigger text still runs" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'brew install jaq')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "with jq and no jaq, the guard denies as it does with jaq" {
  assert_same_deny_with_jq "$HOOK" "$(bash_payload 'git commit --file /tmp/m.md | tail -2 && trash /tmp/m.md')"
}

@test "with a jaq that fails, the guard blocks naming its own failure" {
  run_hook_with_parser broken "$HOOK" "$(bash_payload 'git commit --file /tmp/m.md | tail -2 && trash /tmp/m.md')"
  assert_parser_block guard-internal-error
  [[ $REASON == "piped-commit-guard failed [guard-internal-error] at line "* ]]
}
