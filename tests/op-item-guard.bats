#!/usr/bin/env bats
# Tests for the PreToolUse Bash hook that denies a command whose text names
# `op item` unless the command opens with `op item` as one plain call, which is
# the only shape the `Bash(op item *)` ask rule reads.
#
# Run: bats tests/op-item-guard.bats
# run-tests: parallel

HOOK="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/op-item-guard.sh"
SETTINGS="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/settings.json"
REASON_CODE=op-item-text-not-plain-op

load lib/json-parser

# Runs the hook on the JSON payload $1 and echoes ALLOW, DENY, or HOOK_ERROR.
classify_payload() {
  local out rc=0
  out=$("$HOOK" <<<"$1" 2>&1) || rc=$?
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

# The command is denied, and its deny names the reason code.
assert_denied() {
  local reason
  echo "command: $1"
  [ "$(classify_payload "$(bash_payload "$1")")" = "DENY" ]
  reason=$(bash_payload "$1" | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason')
  [[ $reason == "op-item-guard denied [$REASON_CODE]"* ]]
}

assert_allowed() {
  echo "command: $1"
  [ "$(classify_payload "$(bash_payload "$1")")" = "ALLOW" ]
}

deny_reason() {
  bash_payload "$1" | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason'
}

# ---------------------------------------------------------------------------
# op item reached through a wrapper the ask rule does not read
# ---------------------------------------------------------------------------

@test "op item inside a shell, over ssh, or in a heredoc → DENY" {
  assert_denied "bash -c 'op item get x --vault v'"
  assert_denied 'sh -c "op item list --vault v"'
  assert_denied "zsh -c 'op item get x'"
  assert_denied "bash -lc 'op item get x'"
  assert_denied "ssh host 'op item get x'"
  assert_denied 'ssh host op item get x'
  assert_denied "ssh -t host 'cd /x && op item list'"
  assert_denied "eval 'op item get x'"
  assert_denied 'bash <<EOF
op item get x
EOF'
  assert_denied "bash <<'EOF'
op item edit x password=y
EOF"
  assert_denied 'cat <<EOF | sh
op item get x
EOF'
}

@test "op item after another command, in a substitution, or with a pipe or redirect → DENY" {
  assert_denied 'cd /x && op item get x'
  assert_denied 'echo hi; op item list'
  assert_denied 'op item get x | jaq .fields'
  assert_denied 'op item get x > out.json'
  assert_denied 'op item get x 2>&1'
  assert_denied 'op item get "$TITLE"'
  assert_denied 'token=$(op item get x --fields password)'
  assert_denied 'echo `op item get x`'
  assert_denied 'op item get x --vault v && echo done'
  assert_denied '(op item get x)'
  assert_denied '{ op item get x; }'
  assert_denied 'if true; then op item list; fi'
}

@test "op item after a wrapper word, a variable, or a path → DENY" {
  assert_denied 'env op item get x'
  assert_denied 'sudo op item get x'
  assert_denied 'command op item get x'
  assert_denied 'timeout 30 op item get x'
  assert_denied 'echo x | xargs op item get'
  assert_denied 'nohup op item list &'
  assert_denied 'OP_ACCOUNT=a op item get x'
  assert_denied 'FOO=1 BAR=2 op item get x'
  assert_denied '/usr/local/bin/op item get x'
  assert_denied '/home/linuxbrew/.linuxbrew/bin/op item get x'
  assert_denied 'OP item get x'
}

@test "op item behind a global flag is denied: the ask rule reads op, then the flag" {
  assert_denied 'op --account a item get x'
  assert_denied 'op --account=a item get x'
  assert_denied 'op --debug item list'
  assert_denied 'op --account a --debug item get x'
}

@test "op item behind a flag whose value is quoted, braced, or several words is denied → DENY" {
  assert_denied 'op --account="$OP_ACCOUNT" item get x --reveal'
  assert_denied "op --account='my' item get x"
  assert_denied 'op --format="json" item get x'
  assert_denied 'op --account "My Family" item get x'
  assert_denied 'op --account "${OP_ACCOUNT}" item get x'
  assert_denied 'op --account ${OP_ACCOUNT} item get x'
  assert_denied 'op --session "$(op signin --raw)" item get x'
  assert_denied "bash -c 'op --account=\"\$A\" item get x'"
}

@test "a flag before another op subcommand, with no item after it, is not op item → ALLOW" {
  assert_allowed 'op --account a vault list'
  assert_allowed 'op --account "My Family" vault list'
  assert_allowed 'op --account="$OP_ACCOUNT" vault list'
  assert_allowed 'op --format json whoami'
  assert_allowed 'op --version'
  assert_allowed 'op --account a read op://v/Title/field'
  assert_allowed 'op --version
echo item'
}

@test "known false positive: a flag before another subcommand, then the word item on the same line → DENY" {
  assert_denied 'op --account a document get item'
  assert_denied 'op --version && echo item'
  assert_denied 'op --debug whoami | grep -c item'
}

@test "op item behind a flag whose value holds a separator or a redirect is denied → DENY" {
  assert_denied 'op --account "$(op account list --format json | jq -r ".[0].user_uuid")" item get x'
  assert_denied 'op --session "$(op signin --raw; true)" item get x'
  assert_denied 'op --session "$(op signin --raw || true)" item get x'
  assert_denied 'op --session "$(cat ~/.s 2>&1)" item get x'
  assert_denied 'op --session `cat f | head -1` item get x'
  assert_denied 'op --account "Family & Co" item get x'
  assert_denied 'op --config "/tmp/x|y" item get x'
  assert_denied 'op --account a\;b item get x'
  assert_denied 'op --account a 2>&1 item get x'
}

@test "a command with many flagged op words and no item on their line is checked in linear time → ALLOW" {
  local cmd='' i start
  for ((i = 0; i < 2000; i++)); do cmd+='op -x '; done
  cmd+=$'\nitem'
  start=$SECONDS
  assert_allowed "$cmd"
  [ $((SECONDS - start)) -le 4 ]
}

@test "op item as an argument list in an interpreter's code → DENY" {
  assert_denied "python3 -c \"import subprocess; subprocess.run(['op', 'item', 'get', 'x'])\""
  assert_denied "node -e \"require('child_process').execFileSync('op', ['item', 'get', 'x'])\""
  assert_denied "ruby -e 'system(\"op\", \"item\", \"get\", \"x\")'"
}

@test "op item split across a backslash-newline is read as written → DENY" {
  assert_denied 'bash -c "op \
item get x"'
  assert_denied 'op item create \
  --vault v --title t'
}

@test "op item spelled with a \\u escape is read after the harness decodes it → DENY" {
  [ "$(classify_payload '{"tool_name":"Bash","tool_input":{"command":"bash -c \"op \u0069tem get x\""}}')" = DENY ]
  [ "$(classify_payload '{"tool_name":"Bash","tool_input":{"command":"bash -c \"\u006fp item get x\""}}')" = DENY ]
}

@test "a \\u escape that decodes to no op item is allowed" {
  [ "$(classify_payload '{"tool_name":"Bash","tool_input":{"command":"echo \u00e9clair \u0041"}}')" = ALLOW ]
}

# ---------------------------------------------------------------------------
# One plain op item call: the ask rule decides
# ---------------------------------------------------------------------------

@test "a plain op item call passes untouched → ALLOW" {
  assert_allowed 'op item get x --vault secrets-dev --format json'
  assert_allowed 'op item list --vault secrets-dev'
  assert_allowed 'op item create --category login --title t --vault v'
  assert_allowed 'op item edit x --vault v --tags a,b'
  assert_allowed 'op item delete x --archive'
  assert_allowed 'op item get x --account a --reveal'
  assert_allowed 'op item get "Some Title" --vault v'
  assert_allowed "op item get 'Some Title' --vault v --fields label=password"
  assert_allowed 'op item'
  assert_allowed '  op item get x'
}

@test "a plain op item call with a trailing newline passes → ALLOW" {
  assert_allowed $'op item get x\n'
}

# ---------------------------------------------------------------------------
# The 1password skill's scripts run op item inside the script
# ---------------------------------------------------------------------------

@test "a command that only runs a skill script names no op item → ALLOW" {
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_allowed '~/.claude/skills/1password/scripts/get_item.sh "Some Title"'
  assert_allowed 'bash ~/.claude/skills/1password/scripts/list_items.sh'
  assert_allowed '$HOME/.claude/skills/1password/scripts/read_field.sh Title token'
  assert_allowed '/home/u/.claude/skills/1password/scripts/search_by_tag.sh tag'
  assert_allowed '$HOME/.claude/skills/1password/scripts/retype_field.sh ITEM field concealed'
  assert_allowed 'cd ~/.claude/skills/1password/scripts && ./edit_item.sh Title field=value'
  assert_allowed '$HOME/.claude/skills/1password/scripts/read_field.sh Title token | gh secret set TOKEN'
  assert_allowed 'ssh host ~/.claude/skills/1password/scripts/get_item.sh Title'
  assert_allowed 'bash <<EOF
~/.claude/skills/1password/scripts/get_item.sh Title
EOF'
}

# ---------------------------------------------------------------------------
# op subcommands outside this guard
# ---------------------------------------------------------------------------

@test "op read, op vault, and the other subcommands pass, plain or wrapped → ALLOW" {
  assert_allowed 'op read op://secrets-dev/Title/field'
  assert_allowed 'op vault list'
  assert_allowed 'op whoami'
  assert_allowed 'op signin'
  assert_allowed "bash -c 'op read op://secrets-dev/Title/field'"
  assert_allowed "ssh host 'op vault list'"
  assert_allowed 'op read "op://secrets-dev/Title/field" | gh secret set TOKEN'
  assert_allowed 'op --account a vault list'
  assert_allowed 'op document get x'
  assert_allowed 'op run --env-file=.env -- ./tool'
}

# ---------------------------------------------------------------------------
# Text that only mentions op item
# ---------------------------------------------------------------------------

@test "text that only mentions op item is denied too: an rg pattern, an echo, a grep → DENY" {
  assert_denied "rg 'op item' docs"
  assert_denied 'rg -n "op item get" stow'
  assert_denied 'grep -rn "op item" .'
  assert_denied 'echo "run op item get yourself"'
  assert_denied "echo 'see op item list'"
  assert_denied 'git log --grep="op item"'
}

@test "a search for op item that leaves the two words unadjacent passes → ALLOW" {
  assert_allowed "rg 'op.item' docs"
  assert_allowed "rg 'op\\sitem' docs"
  assert_allowed 'echo "list items with op"'
  assert_allowed 'echo op itemsx'
}

@test "a name that holds op-item as one word is not op item → ALLOW" {
  assert_allowed 'bats tests/op-item-guard.bats'
  assert_allowed 'git add stow/claude/dot-claude/op-item-guard.sh tests/op-item-guard.bats'
  assert_allowed 'shellcheck stow/claude/dot-claude/op-item-guard.sh'
  assert_allowed 'scripts/run-tests --affected-by stow/claude/dot-claude/op-item-guard.sh'
  assert_allowed 'ls ~/.claude/op-item-guard.sh'
}

@test "op and item far apart, or item with no op before it, are not op item → ALLOW" {
  assert_allowed 'echo op and then item'
  assert_allowed 'ls /usr/bin/op item.txt'
  assert_allowed 'echo item; echo op'
  assert_allowed 'git status'
  assert_allowed 'echo "a menu item"'
  assert_allowed 'stop item'
}

# ---------------------------------------------------------------------------
# Residuals: what a text guard cannot read
# ---------------------------------------------------------------------------

@test "known residual: a spelling that hides op or item from the text is not read" {
  assert_allowed "bash -c 'o\"\"p item get x'"
  assert_allowed "bash -c 'op ite\"\"m get x'"
  assert_allowed "bash -c 'op i\\tem get x'"
  assert_allowed 'c=op; $c item get x'
  assert_allowed '"$BIN" item get x'
  assert_allowed 'eval "$(echo b3AgaXRlbSBnZXQgeA== | base64 -d)"'
}

@test "op items is read as op item, plain or wrapped → DENY" {
  assert_denied 'op items get x'
  assert_denied 'op items list --vault v'
  assert_denied 'OP items get x'
  assert_denied 'op --account a items get x'
  assert_denied "bash -c 'op items get x'"
  assert_denied "ssh host 'op items list'"
  assert_denied 'echo "op items"'
  assert_denied 'op --account="$A" items get x'
}

@test "a deny for op items tells the agent to spell it op item, and a deny for op item does not" {
  local reason
  reason=$(deny_reason 'op items get x')
  echo "$reason"
  [[ $reason == *$'\noffending: op items\n'* ]]
  [[ $reason == *'`op items` is read as `op item` here: the ask rule matches `op item *` only, so spell the subcommand `item`.'* ]]
  [[ $(deny_reason 'op --account a items get x') == *$'\noffending: op ... items\n'* ]]
  [[ $(deny_reason "bash -c 'op item get x'") != *'is read as'* ]]
}

@test "a skill script called with op item in its text is denied as mention-only text → DENY" {
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_denied '~/.claude/skills/1password/scripts/read_field.sh "op item demo" credential'
}

@test "known residual: a redirect, or a newline inside a flag value, between op and item is not read" {
  assert_allowed 'op 2>/dev/null item get x'
  assert_allowed 'op >/dev/null item get x'
  assert_allowed 'op </dev/null item get x'
  assert_allowed 'op 2>&1 item get x'
  assert_allowed 'op --account "a
b" item get x'
  assert_allowed 'op --account $(echo a
b) item get x'
}

@test "known residual: a word between op and item that expands to nothing, or to a flag, is not read" {
  assert_allowed 'op $(true) item get x'
  assert_allowed 'op "${F[@]}" item get x'
  assert_allowed 'op ${A:+--account "$A"} item get x'
}

@test "known residual: a script or file whose body holds op item is not read" {
  assert_allowed 'bash ./my-script.sh'
  assert_allowed 'bash < body.sh'
  assert_allowed 'source ./fetch-secrets.sh'
}

# ---------------------------------------------------------------------------
# The deny
# ---------------------------------------------------------------------------

@test "a deny names its reason, the matched words, the next step, and the docs" {
  local out reason
  out=$(bash_payload "bash -c 'op item get x --vault v'" | "$HOOK")
  reason=$(jaq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")
  echo "$reason"
  [[ $reason == "op-item-guard denied [op-item-text-not-plain-op]: this command names \`op item\` and is not one plain call that opens with it"* ]]
  [[ $reason == *'The ask rule matches the first words of a command.'* ]]
  [[ $reason == *$'\noffending: op item\n'* ]]
  [[ $reason == *'next_step [rerun-as-plain-op]: run it as a command of its own that opens with `op item`'* ]]
  [[ $reason == *'none of ; & | $ ` ( ) < > or a newline'* ]]
  [[ $reason == *$'\n  op item get <item> --vault <vault> --format json\n'* ]]
  [[ $reason == *'Text that only mentions op item'*'is denied too'*'one rewrite'* ]]
  [[ $reason == *'op.item'* ]]
  [[ $reason == *'A plain call asks the user first, and an agent slot denies every ask.'* ]]
  [[ $reason == *'When a 1password skill script fits (get_item.sh or list_items.sh under ~/.claude/skills/1password/scripts/), run that instead: a call to it that holds no `op item` text is not denied here and runs without an ask.'* ]]
  [[ $reason != *read_field* && $reason != *create_item* && $reason != *edit_item* ]]
  [[ $reason == *$'\ndocs: ~/.claude/skills/1password/SKILL.md' ]]
  [ "$(jaq -r '.hookSpecificOutput.hookEventName' <<<"$out")" = PreToolUse ]
  [ "$(jaq -r '.systemMessage' <<<"$out")" = "op-item-guard denied [op-item-text-not-plain-op]: this command names \`op item\` and is not one plain call that opens with it, so the ask rule for \`op item *\` cannot be relied on to see it" ]
}

@test "the offending words are op item, or op ... item when words stand between them" {
  [[ $(deny_reason 'op --account a item get x') == *$'\noffending: op ... item\n'* ]]
  [[ $(deny_reason 'op --account="$A" item get x') == *$'\noffending: op ... item\n'* ]]
  [[ $(deny_reason '/usr/bin/op --debug item list') == *$'\noffending: op ... item\n'* ]]
  [[ $(deny_reason 'op --debug --account "My Family" item list') == *$'\noffending: op ... item\n'* ]]
  [[ $(deny_reason "rg 'op item' docs") == *$'\noffending: op item\n'* ]]
  [[ $(deny_reason 'op item get x | jaq .') == *$'\noffending: op item\n'* ]]
}

@test "a flag value is never in the offending words, whatever it starts with" {
  local reason
  reason=$(deny_reason 'op --session -sekret item get x')
  echo "$reason"
  [[ $reason == *$'\noffending: op ... item\n'* ]]
  [[ $reason != *sekret* ]]
  reason=$(deny_reason 'op --session --sekret item get x')
  [[ $reason == *$'\noffending: op ... item\n'* ]]
  [[ $reason != *sekret* ]]
  reason=$(deny_reason 'op --version && mytool --api-key=S --hunter2pass && echo item')
  [[ $reason == *$'\noffending: op ... item\n'* ]]
  [[ $reason != *hunter2pass* && $reason != *api-key* ]]
}

@test "a deny does not repeat the rest of the command, which may carry a secret value" {
  local reason
  reason=$(deny_reason "bash -c 'op item create --title t password=hunter2'")
  echo "$reason"
  [[ $reason == *'op item'* ]]
  [[ $reason != *hunter2* ]]
  reason=$(bash_payload "bash -c 'op item create --title t password=hunter2'" | "$HOOK" | jaq -r '.systemMessage')
  [[ $reason != *hunter2* ]]
}

@test "a deny does not repeat a flag's value or a NAME=value before op, which may be a session token" {
  local reason
  reason=$(deny_reason 'op --session abc123secret item get x')
  echo "$reason"
  [[ $reason == *$'\noffending: op ... item\n'* ]]
  [[ $reason != *abc123secret* ]]
  reason=$(deny_reason 'op --session=abc123secret item get x')
  [[ $reason != *abc123secret* ]]
  reason=$(deny_reason 'OP_SESSION_my=tok123/op item get x')
  echo "$reason"
  [[ $reason == *$'\noffending: op item\n'* ]]
  [[ $reason != *tok123* ]]
}

# ---------------------------------------------------------------------------
# JSON parser
# ---------------------------------------------------------------------------

@test "with neither jaq nor jq, a call that could name op item blocks and names the install" {
  run_hook_with_parser none "$HOOK" "$(bash_payload "bash -c 'op item get x'")"
  assert_parser_block json-parser-missing
  # shellcheck disable=SC2153  # REASON is set by assert_parser_block
  [[ $REASON == *"install jaq"* ]]
}

@test "with neither jaq nor jq, calls that cannot name op item still run" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'git status')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run_hook_with_parser none "$HOOK" "$(bash_payload 'op read op://v/t/f')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "with jq and no jaq, the guard denies as it does with jaq" {
  assert_same_deny_with_jq "$HOOK" "$(bash_payload "bash -c 'op item get x'")"
}

@test "with a jaq that fails, the guard blocks naming its own failure" {
  run_hook_with_parser broken "$HOOK" "$(bash_payload "bash -c 'op item get x'")"
  assert_parser_block guard-internal-error
  [[ $REASON == "op-item-guard failed [guard-internal-error] at line "* ]]
}

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

@test "settings.json runs the guard on Bash right after gh-stack-link-guard, blocking when it fails" {
  run jaq -c '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]] as $h
    | ($h | map(.command) | index("~/.claude/gh-stack-link-guard.sh")) as $i
    | $h[$i + 1]' "$SETTINGS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = '{"type":"command","command":"~/.claude/op-item-guard.sh","timeout":5,"onFailure":"block"}' ]
}

@test "the guard is registered once, and its file is executable" {
  run jaq '[.hooks.PreToolUse[] | .hooks[] | select(.command == "~/.claude/op-item-guard.sh")] | length' "$SETTINGS"
  [ "$output" = "1" ]
  [ -x "$HOOK" ]
}
