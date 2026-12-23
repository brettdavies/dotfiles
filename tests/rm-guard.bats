#!/usr/bin/env bats
# Tests for the PreToolUse Bash hook that denies a command deleting files for
# good wherever the shell would run it, and rebuilds it with trash.
#
# Run: bats tests/rm-guard.bats
# run-tests: parallel

HOOK="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/rm-guard.sh"
SETTINGS="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/settings.json"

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

# The command is denied, and its rebuilt form is $2.
# Args: command, rebuilt command
assert_rebuilt() {
  decide "$1"
  echo "decision=$DECISION text=$TEXT"
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == "rm-guard denied [permanent-delete]: "* ]]
  [[ "$TEXT" == *"next_step [use-trash]: rerun it with trash in place of each deletion:"* ]]
  [ "$(next_command)" = "$2" ]
}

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
# Denied: rm and git rm wherever the shell runs them
# ---------------------------------------------------------------------------

@test "an rm in the script ssh runs is denied and rebuilt with trash" {
  assert_rebuilt "timeout 30 ssh -o BatchMode=yes linux-server '…; rm -f /tmp/statusline.legacy.sh'" \
    "timeout 30 ssh -o BatchMode=yes linux-server '…; trash /tmp/statusline.legacy.sh'"
  [[ "$TEXT" == *$'\n  rm -f /tmp/statusline.legacy.sh (inside ssh)\n'* ]]
}

@test "an rm after other steps in the script ssh runs is denied" {
  assert_rebuilt "timeout 30 ssh -o BatchMode=yes linux-server '…; python3 -I /tmp/sockstdin-check.py …; rm -f /tmp/sockstdin-check.py'" \
    "timeout 30 ssh -o BatchMode=yes linux-server '…; python3 -I /tmp/sockstdin-check.py …; trash /tmp/sockstdin-check.py'"
}

@test "a script ssh runs keeps its newlines, so an rm on its own line is found" {
  assert_rebuilt $'ssh host \'\n  set -e\n  rm -rf /tmp/a\n\'' $'ssh host \'\n  set -e\n  trash /tmp/a\n\''
}

@test "a local rm -f is denied and rebuilt as trash" {
  assert_rebuilt 'rm -f x' 'trash x'
  [[ "$TEXT" == *$'\n  rm -f x\n'* ]]
}

@test "git rm is denied, rebuilt as trash, and says how to stage the deletion" {
  assert_rebuilt 'git rm x' 'trash x'
  [[ "$TEXT" == *'after trash, `git add -- <path>` stages it.'* ]]
}

@test "an rm in the script bash -c runs is denied" {
  assert_rebuilt "bash -c 'rm x'" "bash -c 'trash x'"
  [[ "$TEXT" == *"rm x (inside bash -c)"* ]]
}

@test "sh -c and zsh -c scripts are read like bash -c" {
  assert_rebuilt "sh -c 'rm a' && zsh -lc 'rm b'" "sh -c 'trash a' && zsh -lc 'trash b'"
}

@test "an rm that eval runs is denied" {
  assert_rebuilt 'eval "rm x"' 'eval "trash x"'
}

@test "an rm in a command substitution, quoted or not, is denied" {
  assert_rebuilt 'echo "$(rm -v x)" `rm y`' 'echo "$(trash x)" `trash y`'
  assert_rebuilt 'x=$(rm -v a)' 'x=$(trash a)'
  decide 'echo `\`rm x\``'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"edit it by hand."* ]]
}

@test "an rm behind a wrapper is denied, and the wrapper stays" {
  assert_rebuilt 'sudo -u bob rm x' 'sudo -u bob trash x'
  assert_rebuilt '$HOME/bin/sudo rm x' '$HOME/bin/sudo trash x'
  assert_rebuilt 'x/sud[o]~y/sudo rm x' 'x/sud[o]~y/sudo trash x'
  assert_rebuilt '${x%/*}/sudo rm x' '${x%/*}/sudo trash x'
  assert_rebuilt 'env FOO=1 nice -n 5 gtime -f %e rm x' 'env FOO=1 nice -n 5 gtime -f %e trash x'
  assert_rebuilt 'timeout -k 5 30 rm x && nohup rm y' 'timeout -k 5 30 trash x && nohup trash y'
}

@test "gtimeout, timeout's name on the Mac, is read as timeout" {
  assert_rebuilt 'gtimeout 30 ssh h "rm -rf /tmp/x"' 'gtimeout 30 ssh h "trash /tmp/x"'
}

@test "an rm in a trap's command is denied" {
  assert_rebuilt "tmp=\$(mktemp -d); trap 'rm -rf \"\$tmp\"' EXIT" "tmp=\$(mktemp -d); trap 'trash \"\$tmp\"' EXIT"
}

@test "an rm that fd -x runs is denied" {
  assert_rebuilt 'fd -e pyc -x rm' 'fd -e pyc -x trash'
}

@test "an rm after eval -- is denied" {
  assert_rebuilt "eval -- 'rm x'" "eval -- 'trash x'"
}

@test "an rm after nohup -- is denied" {
  assert_rebuilt 'nohup -- rm x' 'nohup -- trash x'
}

@test "a heredoc delimiter quoted with a backslash still ends its body" {
  assert_rebuilt $'cat <<\\EOF >/dev/null\nhello\nEOF\nrm -rf /tmp/x' $'cat <<\\EOF >/dev/null\nhello\nEOF\ntrash /tmp/x'
}

@test "a \$'...' string does not hide the rm after it" {
  assert_rebuilt "echo \$'don\\'t'; rm -f x" "echo \$'don\\'t'; trash x"
}

@test "an rm after a += assignment prefix is denied" {
  assert_rebuilt 'X+=1 rm x' 'X+=1 trash x'
}

@test "an rm in the script dash -c runs is denied" {
  assert_rebuilt "dash -c 'rm x'" "dash -c 'trash x'"
}

@test "gfind -delete is denied like find -delete" {
  assert_rebuilt "gfind . -name '*.pyc' -delete" "gfind . -name '*.pyc' -exec trash {} + -prune"
}

@test "an rm after a newline or a tab is denied, which the JSON writes as \n and \t" {
  assert_rebuilt $'cd d\nrm x' $'cd d\ntrash x'
  assert_rebuilt $'find .\t-delete' $'find .\t-exec trash {} + -prune'
}

@test "an unquoted \$( ) leaves the rest of its command one command" {
  assert_rebuilt 'find $(pwd) -name x -delete' 'find $(pwd) -name x -exec trash {} + -prune'
  assert_rebuilt "ssh \$(cat h) 'rm -f x'" "ssh \$(cat h) 'trash x'"
}

@test "a ) quoted inside a \$( ) body does not end it" {
  assert_rebuilt "echo \"\$(echo ')'; rm -rf x)\"" "echo \"\$(echo ')'; trash x)\""
  assert_rebuilt "x=\$(printf ')'; rm y)" "x=\$(printf ')'; trash y)"
}

@test "an apostrophe in a heredoc or comment inside a \$( ) does not hide the rm after it" {
  assert_rebuilt $'git commit -m "$(cat <<\'EOF\'\ndon\'t break\nEOF\n)" && rm -rf build' \
    $'git commit -m "$(cat <<\'EOF\'\ndon\'t break\nEOF\n)" && trash build'
  assert_rebuilt $'x=$(cat <<EOF\nit\'s\nEOF\nrm -rf y)' $'x=$(cat <<EOF\nit\'s\nEOF\ntrash y)'
  assert_rebuilt $'x=$(echo hi # it\'s\nrm -rf y)' $'x=$(echo hi # it\'s\ntrash y)'
}

@test "an escaped quote in a string inside a \$( ) does not end the string" {
  assert_rebuilt 'out=$(jq -r ".a | select(.b == \"x\")" f.json); rm -rf tmp' \
    'out=$(jq -r ".a | select(.b == \"x\")" f.json); trash tmp'
  assert_rebuilt 'echo "$(printf "%s\"" a)"; rm -rf y' 'echo "$(printf "%s\"" a)"; trash y'
  assert_rebuilt $'ssh $(jq -r ".h[] | select(.n == \\"a\\")" f) \'rm -rf /srv/x\'' \
    $'ssh $(jq -r ".h[] | select(.n == \\"a\\")" f) \'trash /srv/x\''
}

@test "an rm in a { } group after then, do, time or ! is denied" {
  assert_rebuilt 'if true; then { rm -rf x; }; fi' 'if true; then { trash x; }; fi'
  assert_rebuilt 'for f in a; do { rm "$f"; }; done' 'for f in a; do { trash "$f"; }; done'
  assert_rebuilt 'time { rm -rf x; }' 'time { trash x; }'
  assert_rebuilt '! { rm x; }' '! { trash x; }'
}

@test "an rm in a substitution inside an array literal is denied, and a quoted ) does not end the literal" {
  assert_rebuilt 'arr=($(rm -rf x))' 'arr=($(trash x))'
  assert_rebuilt "arr=(')' a); rm -rf y" "arr=(')' a); trash y"
}

@test "a << inside (( )) is not a heredoc, so the lines after it are read" {
  assert_rebuilt $'for i in 1 2; do ((m = 1 << i)); done\nrm -f /tmp/x' $'for i in 1 2; do ((m = 1 << i)); done\ntrash /tmp/x'
}

@test "a script written as \$'...' or \$\"...\" is read, with its escapes" {
  decide "bash -c \$'cd /tmp\\nrm -f x'"
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"rm -f x (inside bash -c)"* ]]
  decide "eval \$'rm x'"
  [ "$DECISION" = DENY ]
  decide 'bash -c $"rm x"'
  [ "$DECISION" = DENY ]
}

@test "every deletion in one command is rebuilt" {
  assert_rebuilt 'rm a; ssh h "rm b" && find . -delete' 'trash a; ssh h "trash b" && find . -exec trash {} + -prune'
}

@test "an rm behind coproc, flock, setsid, noglob or busybox is denied, and the wrapper stays" {
  assert_rebuilt 'coproc rm x' 'coproc trash x'
  assert_rebuilt 'coproc NAME { rm x; }' 'coproc NAME { trash x; }'
  assert_rebuilt 'flock -w 5 /tmp/l rm x' 'flock -w 5 /tmp/l trash x'
  assert_rebuilt 'setsid -f rm x && noglob rm y && busybox rm z' 'setsid -f trash x && noglob trash y && busybox trash z'
}

@test "an rm behind zsh's nocorrect or - is denied, and the modifier stays" {
  assert_rebuilt 'nocorrect rm x' 'nocorrect trash x'
  assert_rebuilt '- rm x' '- trash x'
  assert_rebuilt 'command - rm x' 'command - trash x'
  local c
  for c in '[-] rm x' '-{,} rm x'; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "the command string of flock -c and sg is read as a script" {
  assert_rebuilt "flock /tmp/l -c 'rm x'" "flock /tmp/l -c 'trash x'"
  assert_rebuilt "sg wheel -c 'rm x'" "sg wheel -c 'trash x'"
  assert_rebuilt "sg - wheel 'rm x'" "sg - wheel 'trash x'"
}

@test "the string env -S splits is read as a script, to be edited by hand" {
  decide "env -S 'rm -rf x'"
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *$'\n  rm -rf x (inside env -S)\n'* ]]
  [[ "$TEXT" == *"edit it by hand."* ]]
  decide "env -iS 'rm x'"
  [ "$DECISION" = DENY ]
  decide "env --split-string='rm' x"
  [ "$DECISION" = DENY ]
}

@test "the RemoteCommand that ssh -o sets is read as a script" {
  decide "ssh -o RemoteCommand='rm x' h"
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *$'\n  rm x (inside ssh RemoteCommand)\n'* ]]
  decide "ssh -oremotecommand='rm x' h"
  [ "$DECISION" = DENY ]
  decide "ssh -v -o 'RemoteCommand rm x' h"
  [ "$DECISION" = DENY ]
}

@test "git --attr-source takes a value, so the rm after it is still found" {
  decide 'git --attr-source HEAD rm x'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"edit it by hand."* ]]
}

@test "an rm in a function body is denied, with or without the function keyword" {
  assert_rebuilt 'function f { rm x; }' 'function f { trash x; }'
  assert_rebuilt 'f() { rm x; }' 'f() { trash x; }'
}

@test "an rm in a substitution inside \${...} or \$(( )) is denied" {
  assert_rebuilt 'echo ${x:-$(rm -rf y)}' 'echo ${x:-$(trash y)}'
  assert_rebuilt 'echo $(( $(rm -rf y) + 1 ))' 'echo $(( $(trash y) + 1 ))'
  assert_rebuilt '(( $(rm -rf y) ))' '(( $(trash y) ))'
}

@test "a case statement inside a \$( ) does not end the body at its patterns" {
  assert_rebuilt 'echo "$(case $y in a) rm -rf z;; esac)"' 'echo "$(case $y in a) trash z;; esac)"'
  assert_rebuilt 'x="$(case $y in (a) echo;; b) rm z;; esac)"' 'x="$(case $y in (a) echo;; b) trash z;; esac)"'
}

@test "a (( or \$(( that bash reads as subshells is read as commands" {
  assert_rebuilt '((cd x && rm y) && ls)' '((cd x && trash y) && ls)'
  assert_rebuilt 'echo $((cd x && rm y) )' 'echo $((cd x && trash y) )'
}

@test "an rm whose name is split by quotes or backslashes is denied" {
  assert_rebuilt "r''m x" 'trash x'
  assert_rebuilt '"r"m -f x' 'trash x'
  assert_rebuilt '\r\m x' 'trash x'
  assert_rebuilt "r\$''m x" 'trash x'
  assert_rebuilt 'find . -de""lete' 'find . -exec trash {} + -prune'
  assert_rebuilt "find . -\$''delete" 'find . -exec trash {} + -prune'
}

@test "a script a shell reads from a heredoc or a here-string is read" {
  assert_rebuilt $'bash <<EOF\nrm x\nEOF' $'bash <<EOF\ntrash x\nEOF'
  assert_rebuilt $'sudo bash -s <<\'EOF\'\nset -e\nrm -rf x\nEOF' $'sudo bash -s <<\'EOF\'\nset -e\ntrash x\nEOF'
  assert_rebuilt "sh <<<'rm x'" "sh <<<'trash x'"
  assert_rebuilt $'ssh h <<\'EOF\'\nrm -rf x\nEOF' $'ssh h <<\'EOF\'\ntrash x\nEOF'
  assert_rebuilt $'ssh h bash -s <<\'EOF\'\nrm -rf x\nEOF' $'ssh h bash -s <<\'EOF\'\ntrash x\nEOF'
}

@test "a script piped to a shell from a cat heredoc, echo or printf is read" {
  assert_rebuilt $'cat <<\'EOF\' | bash\nrm x\nEOF' $'cat <<\'EOF\' | bash\ntrash x\nEOF'
  decide "echo 'rm x' | sh"
  [ "$DECISION" = DENY ]
  decide "printf 'rm -f %s\n' x | bash"
  [ "$DECISION" = DENY ]
  decide "echo - 'rm x' | bash"
  [ "$DECISION" = DENY ]
}

@test "a cat, echo or printf whose name is a glob is denied, to be edited by hand" {
  local c
  for c in 'ech[o] "rm x" | bash' $'/bin/ca[t] <<E | bash\nrm x\nE' 'bash <(ech[o] "rm x")' '$(ech[o] rm) x' \
    "prin[t]f 'rm x' | sh"; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "an rm printf builds, piped into a shell however it is named, is denied" {
  local c
  for c in "printf '%s%s x' r m | /bin/sh" "printf '%s%s x' r m | /bin/bas[h]" "printf '%s%s x' r m | nohup bash" \
    "printf '%s%s x' r m | /usr/bin/sud[o] bash" "printf '%s%s x' r m 2>&1 | bash" "printf '%s%s x;' r m | bash"; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "a substitution in an unquoted heredoc body runs, so its rm is denied" {
  assert_rebuilt $'cat <<EOF\n$(rm -rf x)\nEOF' $'cat <<EOF\n$(trash x)\nEOF'
  assert_rebuilt $'cat <<EOF\n`rm -rf x`\nEOF' $'cat <<EOF\n`trash x`\nEOF'
}

@test "a redirection between rm and its options stays in the rebuilt command" {
  assert_rebuilt 'rm 2>/dev/null -f x' 'trash 2>/dev/null x'
}

@test "a {name} redirection before rm stays in the rebuilt command" {
  assert_rebuilt '{fd}>/tmp/l rm x' '{fd}>/tmp/l trash x'
}

@test "an rm or -delete spelled in \$'...' escapes is denied" {
  assert_rebuilt "\$'\\x72m' x" 'trash x'
  assert_rebuilt "\$'\\162\\155' -f x" 'trash x'
  assert_rebuilt "\$'r\\u006d' x" 'trash x'
  decide "\$'rm\\0y' x"
  [ "$DECISION" = DENY ]
  decide "find . \$'-\\x64elete'"
  [ "$DECISION" = DENY ]
}

@test "a script a shell or source reads from a process substitution is read" {
  assert_rebuilt $'bash <(cat <<\'EOF\'\nrm x\nEOF\n)' $'bash <(cat <<\'EOF\'\ntrash x\nEOF\n)'
  decide "bash <(echo 'rm x')"
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *$'\n  rm x (inside bash)\n'* ]]
  decide "source <(printf 'r%s x' m)"
  [ "$DECISION" = DENY ]
  decide ". <(echo 'rm x')"
  [ "$DECISION" = DENY ]
  decide "sh -x < <(echo 'rm x')"
  [ "$DECISION" = DENY ]
}

@test "what a cat heredoc, echo or printf writes into a \$( ) is read where it runs" {
  assert_rebuilt $'bash -c "$(cat <<\'EOF\'\nrm -rf x\nEOF\n)"' $'bash -c "$(cat <<\'EOF\'\ntrash x\nEOF\n)"'
  [[ "$TEXT" == *$'\n  rm -rf x (inside bash -c)\n'* ]]
  decide "ssh h \"\$(printf 'r%s x' m)\""
  [ "$DECISION" = DENY ]
  decide 'eval "$(echo rm x)"'
  [ "$DECISION" = DENY ]
  decide '$(echo rm) -f x'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *$'\n  rm -f x (from a substitution\'s output)\n'* ]]
  decide '`echo r`m x'
  [ "$DECISION" = DENY ]
  decide '"$(echo r)$(echo m)" x'
  [ "$DECISION" = DENY ]
  decide 'find . $(date) $(echo -de)lete'
  [ "$DECISION" = DENY ]
  decide "printf 'r\\x6d x' | bash"
  [ "$DECISION" = DENY ]
}

@test "an rm behind stdbuf, ionice, chrt, taskset, caffeinate, arch, doas, chronic or unbuffer is denied" {
  assert_rebuilt 'stdbuf -oL rm x' 'stdbuf -oL trash x'
  assert_rebuilt 'ionice -c 3 rm x' 'ionice -c 3 trash x'
  assert_rebuilt 'chrt -f 10 rm x && taskset -c 0 rm y' 'chrt -f 10 trash x && taskset -c 0 trash y'
  assert_rebuilt 'caffeinate -i rm x && arch -arm64 rm y' 'caffeinate -i trash x && arch -arm64 trash y'
  assert_rebuilt 'doas -u bob rm x && chronic rm y && unbuffer rm z' 'doas -u bob trash x && chronic trash y && unbuffer trash z'
}

@test "the command watch, su -c, runuser and an alias run is read as a script" {
  assert_rebuilt "watch -n 5 'rm x'" "watch -n 5 'trash x'"
  assert_rebuilt "su -c 'rm x' bob" "su -c 'trash x' bob"
  assert_rebuilt "runuser -u bob -- rm x" "runuser -u bob -- trash x"
  assert_rebuilt "alias d='rm -rf'" "alias d='trash'"
}

@test "the command git submodule foreach, rebase --exec, bisect run and an alias run is read" {
  assert_rebuilt "git submodule foreach --recursive 'rm -rf build'" "git submodule foreach --recursive 'trash build'"
  assert_rebuilt "git rebase -x 'rm x' main" "git rebase -x 'trash x' main"
  decide "git rebase --exec='rm x' main"
  [ "$DECISION" = DENY ]
  assert_rebuilt 'git bisect run rm x' 'git bisect run trash x'
  decide "git -c 'alias.x=!rm y' x"
  [ "$DECISION" = DENY ]
}

# ---------------------------------------------------------------------------
# Denied: the forms the deny rules cannot see
# ---------------------------------------------------------------------------

@test "xargs rm is denied" {
  assert_rebuilt 'fd -e pyc | xargs -0 rm -f' 'fd -e pyc | xargs -0 trash'
}

@test "find -exec rm is denied" {
  assert_rebuilt "find . -name '*.pyc' -exec rm -f {} +" "find . -name '*.pyc' -exec trash {} +"
}

@test "find -delete is denied and rebuilt as -exec trash" {
  assert_rebuilt "find . -name '*.pyc' -delete" "find . -name '*.pyc' -exec trash {} + -prune"
}

@test "command rm is denied" {
  assert_rebuilt 'command rm x' 'command trash x'
}

@test "a backslashed rm is denied" {
  assert_rebuilt '\rm -rf x' 'trash x'
}

@test "rm by its path is denied" {
  assert_rebuilt '/bin/rm x' 'trash x'
}

# ---------------------------------------------------------------------------
# Denied without a rebuilt command
# ---------------------------------------------------------------------------

@test "a command word whose brace or glob expansion can make rm is denied, to be edited by hand" {
  local c
  for c in 'r{m,} x' '/bin/r[m] x' '/bin/r? x' '/bin{/rm,} x' '/bin/r(m) x' '=rm x' '/bin/rm~x x' \
    'sudo r{m,} x' 'bash -c "r{m,} x"' 'echo $(/bin/r[m] x)' 'f() { r{m,} x; }' \
    '/bin/r?~x/y x' '/bin/r?~x/git x' '/bin/r?~x/sudo x' '/bin/r[[:IDENT:]] x' "/bin/r\$''? x" \
    '/bin/rx#m x' '/bin/rm^x x' '/bin/rm# x' '/bin/rm?(x) x' '/bin/rm?ir(:s/dir//) x' '/bin/{r..r}{m..m} x' \
    '/bin/[r-r][m-m] x' '/bin/[!n]m x' '/bin/r[m~] x' '/bin/r[~m] x' '/bin/r[!~] x' "/bin/r[m'~'] x" \
    '/tmp/a~/../../bin/r? x' '/bin/r[~m]~x/git x' '/usr/bin/sudo(:s/sudo/rm/) -rf x' \
    'nohup /usr/bin/env(:s/env/rm/) x' 'busybox(:s/busybox/rm/) x' "/bin/?\$''m x" "/bin/?\$\"\"m x"; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "a command word that a parameter expansion can make rm is denied, to be edited by hand" {
  local c
  for c in 'r${x}m x' 'x=m; r$x x' '/bin/r$x x' '${x}m x' 'sudo "r$x" x' 'x=m; r$~x x' 'x=m; /bin/r$~x x' \
    'x=m; r$=x x' 'x=r; $x"m" y' '"$x"m y' '$x\m y' "\$x''m y" '/bin/$x"m" y' "bash -c '\$x\"m\" y'" \
    'echo $($x"m" y)' 'sudo "$x"m y'; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "a command word whose expansion can make a name the guard reads a command through is denied, to be edited by hand" {
  local c
  for c in 'sud[o] rm x' 'gi[t] rm x' 'bas[h] -c "rm x"' '=sudo rm x' 'su{do,} rm x' '/usr/bin/sud? rm x' \
    'x=o; sud$x rm x' '/usr/bin/sudo~x rm x' 'nohup sud[o] rm x' 'ti[m]e rm x' 'xarg[s] rm <f' \
    'fin[d] . -exec rm {} +' 'ev[a]l "rm x"' '${x#*/}o rm x' '{a,b/}sudo rm x' '${x:-a/sud}o rm x'; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "a command word a substitution splits can make rm or a walked name, so it is denied" {
  local c
  for c in 'r$(:)m x' 'sud$(:)o rm x' 'r`:`m x' 'r$(echo $(:))m x' 's$(echo $(:))udo rm x' '$(echo "$(:)rm") x' \
    'echo "$(:)rm x" | bash' 'bash <(echo "$(:)rm x")' 'bash <<<"$(:)rm x"' 'r`echo \`:\``m x' 'sud`echo \`:\``o rm x' \
    'r$(echo - m) x' 'r$(echo -n - m) x' 'echo "`\"rm\" x`"' 'bash -c "`echo \"rm x\"`"' 'bash -c "`echo \"\`:\`rm x\"`"'; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
}

@test "a substitution's output that a pipe or a here-string hands a shell is read in place, so an rm in it is denied" {
  local c
  for c in 'echo "$(echo rm x)" | bash' 'bash <<<"$(echo rm x)"' 'sh <<<"$(echo rm x)"' 'bash <(echo "$(echo rm x)")' \
    'cat <<<"$(echo rm x)" | bash' "echo \"\$(printf '%s%s x' r m)\" | bash" 'bash <<< $(echo "$(:)rm x")' \
    'echo "`echo \"\`:\`rm x\"`" | bash' 'echo "$(echo rm)" x | bash'; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = DENY ]
    [[ "$TEXT" == *"edit it by hand."* ]]
  done
  for c in 'echo "$(echo ls x)" | bash' 'bash <<<"$(echo ls)"' 'echo "$(echo rm x)" | wc -c' 'echo "$(date)" | bash'; do
    decide "$c"
    echo "$c: decision=$DECISION"
    [ "$DECISION" = ALLOW ]
  done
}

@test "WALKED holds every name resolve(), check() and static_out() branch on, but rm and the grammar words" {
  local arms walked
  # bash prints each case arm on a line of its own, however the hook lays it out.
  arms=$(bash -c 'eval "$(sed -n "/^resolve() {/,/^}/p; /^check() {/,/^}/p; /^static_out() {/,/^}/p" "$1")"
    declare -f resolve check static_out' _ "$HOOK" |
    sed -nE 's/^ *([^ ()|]+( \| [^ ()|]+)*)\)$/\1/p' | sed 's/ | /|/g' | tr '|' '\n' | tr -d "'\"" | sed 's|^\*/||' |
    grep -vxE '\*|-.+|if|then|elif|else|do|while|until|!|\{|function|nocorrect|rm' | sort -u)
  walked=$(bash -c 'eval "$(awk "/^readonly -a WALKED=\\(/ { f = 1 } f { print } f && /\\)\$/ { exit }" "$1")"
    printf "%s\n" "${WALKED[@]}"' _ "$HOOK" | sort -u)
  echo "arms: $arms"
  echo "walked: $walked"
  [ -n "$walked" ]
  [ "$arms" = "$walked" ]
}

@test "git rm --cached and --dry-run are denied, sending the call to the user" {
  decide 'git rm --cached .env'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"next_step [ask-user]: git rm --cached and git rm --dry-run delete nothing on disk"* ]]
  [ -z "$(next_command)" ]
  decide 'git rm -rn dir'
  [[ "$TEXT" == *"next_step [ask-user]"* ]]
}

@test "git rm with --cached or --dry-run anywhere among its words sends the call to the user" {
  decide 'git rm x --cached'
  [[ "$TEXT" == *"next_step [ask-user]"* ]]
  decide 'git rm --dry-run x'
  [[ "$TEXT" == *"next_step [ask-user]"* ]]
}

@test "a deletion whose text cannot be mapped back is denied, to be edited by hand" {
  decide 'bash -c "rm \"$f\""'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"next_step [use-trash]: rerun it with trash in place of each deletion above; the command could not be rebuilt here, so edit it by hand."* ]]
  [ -z "$(next_command)" ]
  decide 'git -C sub rm x'
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *"edit it by hand."* ]]
}

@test "past a quote, substitution, or heredoc left open, an rm at a command start is denied" {
  decide "echo it's; rm -rf y"
  [ "$DECISION" = DENY ]
  [[ "$TEXT" == *$'\n  rm -rf y (past where the guard lost track of the quoting)\n'* ]]
  [[ "$TEXT" == *"edit it by hand."* ]]
  decide $'cat << -END\nx\n-END\nrm -rf y'
  [ "$DECISION" = DENY ]
  decide $'echo $[1<<2]\nrm -rf y'
  [ "$DECISION" = DENY ]
  decide 'x=$(echo a; rm -rf y'
  [ "$DECISION" = DENY ]
  [ "$(grep -c 'rm -rf y' <<<"$TEXT")" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Allowed: a mention of rm that the shell does not run
# ---------------------------------------------------------------------------

@test "trash passes" {
  decide 'trash x'
  [ "$DECISION" = ALLOW ]
}

@test "a search pattern holding rm passes" {
  decide "rg 'rm -f' ."
  [ "$DECISION" = ALLOW ]
}

@test "quoted text holding rm passes, in ssh's script too" {
  decide 'echo "rm -rf is denied"'
  [ "$DECISION" = ALLOW ]
  decide "ssh h \"echo 'rm -rf is denied'\""
  [ "$DECISION" = ALLOW ]
  decide 'gh pr create --draft --title "Deny rm in ssh scripts" --body-file /tmp/b.md'
  [ "$DECISION" = ALLOW ]
}

@test "a commit whose message mentions rm passes, from a file or a heredoc" {
  printf 'Replace rm -rf with trash\n' >"$BATS_TEST_TMPDIR/msg.md"
  decide "git commit --file $BATS_TEST_TMPDIR/msg.md"
  [ "$DECISION" = ALLOW ]
  decide $'git commit --file - <<\'EOF\'\nrm -rf the cache\nEOF'
  [ "$DECISION" = ALLOW ]
}

@test "a heredoc body holding rm passes" {
  decide $'cat >notes.md <<\'EOF\'\nrm -rf /tmp/x\nEOF\necho done'
  [ "$DECISION" = ALLOW ]
}

@test "an apostrophe in a heredoc inside a \$( ) leaves the quoted words after it as text" {
  decide $'printf "%s\\n" "$(cat <<EOF\nit\'s\nEOF\n)" "a" " ; rm -rf x"'
  [ "$DECISION" = ALLOW ]
}

@test "a comment holding rm passes" {
  decide $'# rm x\nls # rm y'
  [ "$DECISION" = ALLOW ]
}

@test "a command that only names rm or a delete option passes" {
  decide 'command -v rm && man rm'
  [ "$DECISION" = ALLOW ]
  decide 'docker run --rm img && rsync -a --delete a/ b/'
  [ "$DECISION" = ALLOW ]
}

@test "a brace or glob that cannot make rm a command passes" {
  local c
  for c in "[ -f x ] && [[ -d y ]] && echo 'rm'" "case \$x in r*) echo 'rm' ;; *) ;; esac" "f() { echo 'rm'; }" \
    'for f in r*; do echo "$f"; done' '/usr/{bin,lib}/tool r{m,} /bin/r?' "./build/*/tool 'rm' && ~/bin/tool 'rm'" \
    '"$RM" x && ${x}/tool r[m]' '"$EDITOR" f "rm" && $x x && ${dir}/$tool && python$ver x' \
    'exec {fd}>/tmp/l; man rm' "cat<(echo) x; echo 'rm'" 'REF=HEAD^ git show $REF; echo rm' \
    "URL='http://x/#frag' curl \"\$URL\"; echo rm" "if(true) then echo 'rm'; fi && time(ls)" \
    'echo rm; ~/bin/git status' '$SUDO rm x' '$(git rev-parse --show-toplevel)/bin/tool rm && $(command -v jq) . f'; do
    decide "$c"
    echo "$c: decision=$DECISION text=$TEXT"
    [ "$DECISION" = ALLOW ]
  done
}

@test "a word that only holds rm after a \$( ) passes" {
  decide 'cp $(mktemp) rm && ls $(pwd)/rm'
  [ "$DECISION" = ALLOW ]
}

@test "an array literal holding rm passes" {
  decide 'args=(rm -f x); echo "${args[@]}"'
  [ "$DECISION" = ALLOW ]
}

@test "a case pattern named rm passes" {
  decide 'case $op in mv|rm) echo x ;; esac'
  [ "$DECISION" = ALLOW ]
  decide $'case $op in\n  rm) echo removing ;;\nesac'
  [ "$DECISION" = ALLOW ]
}

@test "a function named rm, a find value spelled -delete, and a case pattern rm in any form pass" {
  decide 'rm() { echo; }'
  [ "$DECISION" = ALLOW ]
  decide 'find . -name -delete -print'
  [ "$DECISION" = ALLOW ]
  decide 'case $x in (rm) echo ;; esac'
  [ "$DECISION" = ALLOW ]
  decide $'case $op in\n  rm|mv) echo;;\nesac'
  [ "$DECISION" = ALLOW ]
  decide $'case $op in\n  a) echo;;\n  (b|rm) echo;;\nesac'
  [ "$DECISION" = ALLOW ]
}

@test "a substitution in a heredoc body passes when the delimiter is quoted or the \$ escaped" {
  decide $'cat <<\'EOF\'\n$(rm -rf x)\nEOF'
  [ "$DECISION" = ALLOW ]
  decide $'cat <<EOF\n\\$(rm -rf x)\nEOF'
  [ "$DECISION" = ALLOW ]
}

@test "a heredoc or echo that only feeds a program data passes" {
  decide $'cat <<\'EOF\' | grep x\nrm x\nEOF'
  [ "$DECISION" = ALLOW ]
  decide "echo 'rm x' | cat"
  [ "$DECISION" = ALLOW ]
  decide "printf '%s%s x' r m | wc -c"
  [ "$DECISION" = ALLOW ]
  decide $'bash x.sh <<\'EOF\'\nrm x\nEOF'
  [ "$DECISION" = ALLOW ]
  decide "bash -c 'cat' <<<'rm x'"
  [ "$DECISION" = ALLOW ]
}

@test "a (( )) that bash reads as arithmetic runs nothing, so a name in it passes" {
  decide '((cd x && rm y))'
  [ "$DECISION" = ALLOW ]
  decide 'echo ${x:-rm}'
  [ "$DECISION" = ALLOW ]
}

@test "an escape bash keeps as written, and output that runs no deletion, pass" {
  decide "\$'r\\m' x"
  [ "$DECISION" = ALLOW ]
  decide '$(echo ls) rm.txt'
  [ "$DECISION" = ALLOW ]
  decide $'bash -c "$(cat <<\'EOF\'\necho rm\nEOF\n)"'
  [ "$DECISION" = ALLOW ]
  decide "bash <(echo 'echo rm')"
  [ "$DECISION" = ALLOW ]
  decide 'find "$(pwd)" -name rm -print'
  [ "$DECISION" = ALLOW ]
  decide "alias rm='trash'"
  [ "$DECISION" = ALLOW ]
}

@test "an indented delimiter ends only a <<- heredoc, so a line under a << one stays body" {
  decide $'cat <<EOF\n  EOF\nrm -f x is text here\nEOF'
  [ "$DECISION" = ALLOW ]
}

# ---------------------------------------------------------------------------
# The fast path and the failure paths
# ---------------------------------------------------------------------------

@test "a payload without rm exits 0 with no output, before looking for a parser" {
  run --separate-stderr "$HOOK" <<<"$(bash_payload 'ls -la && git status')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  run_hook_with_parser none "$HOOK" "$(bash_payload 'ls -la && git status')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a payload that arrives on a socket is read, as Claude Code sends it" {
  # shellcheck disable=SC2016 # python source
  local on_socket='import os, socket, sys
a, b = socket.socketpair()
a.sendall(sys.stdin.buffer.read())
a.shutdown(socket.SHUT_WR)
os.dup2(b.fileno(), 0)
os.execv(sys.argv[1], sys.argv[1:2])'
  run --separate-stderr bash -c 'printf "%s" "$1" | python3 -I -B -c "$2" "$3"' x "$(bash_payload 'rm -f x')" "$on_socket" "$HOOK"
  echo "status=$status stdout=$output stderr=$stderr"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  jaq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$output" >/dev/null
  run --separate-stderr bash -c 'printf "%s" "$1" | python3 -I -B -c "$2" "$3"' x "$(bash_payload 'ls -la')" "$on_socket" "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "a 1.5 MB command is checked well inside the hook's 5 s timeout" {
  local start end
  {
    printf "git commit --file - <<'EOF'\n"
    printf 'rm -rf the cache, then rebuild it\n%.0s' $(seq 45000)
    printf 'EOF'
  } >"$BATS_TEST_TMPDIR/cmd.txt"
  [ "$(wc -c <"$BATS_TEST_TMPDIR/cmd.txt")" -gt 1500000 ]
  # shellcheck disable=SC2016 # $c is a jaq variable
  jaq -nc --rawfile c "$BATS_TEST_TMPDIR/cmd.txt" '{tool_name: "Bash", tool_input: {command: $c}}' >"$BATS_TEST_TMPDIR/payload.json"
  start=$(date +%s%N)
  run --separate-stderr "$HOOK" <"$BATS_TEST_TMPDIR/payload.json"
  end=$(date +%s%N)
  echo "status=$status took=$(((end - start) / 1000000)) ms stdout=$output stderr=$stderr"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ $(((end - start) / 1000000)) -lt 2500 ]
}

@test "a command over the 128 KiB a single argument may hold is denied as a deletion, with the guard's names exported" {
  {
    printf 'echo '
    head -c 140000 /dev/zero | tr '\0' x
    printf '; rm -f x'
  } >"$BATS_TEST_TMPDIR/cmd.txt"
  # shellcheck disable=SC2016 # $c is a jaq variable
  jaq -nc --rawfile c "$BATS_TEST_TMPDIR/cmd.txt" '{tool_name: "Bash", tool_input: {command: $c}}' >"$BATS_TEST_TMPDIR/payload.json"
  export INPUT=x CMD=sudo TX=x text=x
  run --separate-stderr "$HOOK" <"$BATS_TEST_TMPDIR/payload.json"
  echo "status=$status stdout=${output:0:300} stderr=$stderr"
  [ "$status" -eq 0 ]
  [ "$(jaq -r '.systemMessage' <<<"$output")" = 'rm-guard denied [permanent-delete]: rm -f x' ]
}

@test "a 48 KB command is checked inside 4 s of CPU time" {
  {
    printf 'echo '
    head -c 48000 /dev/zero | tr '\0' x
    printf '; rm -f x'
  } >"$BATS_TEST_TMPDIR/cmd.txt"
  timed_hook "$BATS_TEST_TMPDIR/cmd.txt"
  [ "$(jaq -r '.systemMessage' "$BATS_TEST_TMPDIR/out")" = 'rm-guard denied [permanent-delete]: rm -f x' ]
  [ "$CPU_MS" -lt 4000 ]
}

# Each of the first 224 statements is 61 bytes, so it starts one byte further
# along the 224 bytes the read window moves at a time than the one before it;
# the last 40 hold strings of 130 to 403 bytes, longer than the inner window.
@test "tokens at every offset of the read window are read as written" {
  local cmd="" k end
  for ((k = 0; k < 224; k++)); do
    end=':;'
    ((k % 4)) || end='rm -f x;'
    window_stmt "$k" $((k * 7 % 31)) "$end" 61
    cmd+=$STMT
  done
  for ((k = 0; k < 40; k++)); do
    window_stmt "$k" $((130 + k * 7)) 'rm -f x;' 0
    cmd+=$'\n'$STMT
  done
  assert_rebuilt "$cmd" "${cmd//'rm -f x;'/'trash x;'}"
}

@test "an empty script among the ones tokenized together leaves the others as written" {
  assert_rebuilt "bash -c ''; echo \$(rm -f x); rm -f y" "bash -c ''; echo \$(trash x); trash y"
}

@test "the scripts found at one depth are tokenized in one awk run" {
  local cmd="echo" k real
  for ((k = 0; k < 40; k++)); do cmd+=" \$(echo $k)"; done
  cmd+="; rm x"
  real=$(command -v awk)
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\necho run >>"%s"\nexec "%s" "$@"\n' "$BATS_TEST_TMPDIR/awk.log" "$real" >"$BATS_TEST_TMPDIR/bin/awk"
  chmod +x "$BATS_TEST_TMPDIR/bin/awk"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" decide "$cmd"
  echo "decision=$DECISION awk runs=$(wc -l <"$BATS_TEST_TMPDIR/awk.log")"
  [ "$DECISION" = DENY ]
  [ "$(wc -l <"$BATS_TEST_TMPDIR/awk.log")" -eq 2 ]
}

@test "with neither jaq nor jq, a call holding rm is blocked naming the fix" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'rm -f x')"
  assert_parser_block json-parser-missing
  [[ $REASON == "rm-guard blocked [json-parser-missing]: "* ]]
  [ "${REASON##*$'\n'}" = 'brew install jaq' ]
}

@test "with jq and no jaq, the guard denies as it does with jaq" {
  assert_same_deny_with_jq "$HOOK" "$(bash_payload "ssh h 'rm -f x'")"
}

@test "with a jaq that fails, the guard blocks naming its own failure" {
  run_hook_with_parser broken "$HOOK" "$(bash_payload 'rm -f x')"
  assert_parser_block guard-internal-error
  [[ $REASON == "rm-guard failed [guard-internal-error] at line "* ]]
}

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

@test "settings.json runs the guard on Bash right after pr-draft-guard, blocking when it fails" {
  run jaq -c '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]] as $h
    | ($h | map(.command) | index("~/.claude/pr-draft-guard.sh")) as $i
    | $h[$i + 1]' "$SETTINGS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = '{"type":"command","command":"~/.claude/rm-guard.sh","timeout":5,"onFailure":"block"}' ]
}

@test "the guard is registered once, and its file is executable" {
  run jaq '[.hooks.PreToolUse[] | .hooks[] | select(.command == "~/.claude/rm-guard.sh")] | length' "$SETTINGS"
  [ "$output" = "1" ]
  [ -x "$HOOK" ]
}
