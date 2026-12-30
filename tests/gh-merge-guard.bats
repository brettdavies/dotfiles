#!/usr/bin/env bats
# Tests for the PreToolUse Bash hook that denies a command whose text names a PR
# merge unless it is one plain gh call, which the gh wrapper checks, and that
# denies a command word that is a gh named by a path or the gh-stack binary.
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

# The command is denied, and its deny names the reason code $2.
assert_denied() {
  local reason
  echo "command: $1"
  [ "$(classify "$1")" = "DENY" ]
  reason=$(bash_payload "$1" | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason')
  [[ $reason == "gh-merge-guard denied [$2]"* ]]
}

assert_merge_text_denied() { assert_denied "$1" merge-text-not-plain-gh; }
assert_command_word_denied() { assert_denied "$1" gh-command-word-by-path; }

assert_allowed() {
  echo "command: $1"
  [ "$(classify "$1")" = "ALLOW" ]
}

# ---------------------------------------------------------------------------
# A merge in the text of a command that is not one plain gh call
# ---------------------------------------------------------------------------

@test "pr merge or stack merge after another command, in a script, or over ssh → DENY" {
  assert_merge_text_denied 'cd /x/repo && gh pr merge 5'
  assert_merge_text_denied 'cd /x/repo; gh stack merge 7 --squash --yes'
  assert_merge_text_denied "bash -c 'gh pr merge 5'"
  assert_merge_text_denied 'sh -c "gh stack merge 7"'
  assert_merge_text_denied 'ssh host gh stack merge 7'
  assert_merge_text_denied "ssh host 'gh pr merge 5 -R o/r'"
  assert_merge_text_denied 'echo 5 | xargs gh pr merge'
  assert_merge_text_denied 'if true; then gh pr merge 5; fi'
  assert_merge_text_denied '{ gh pr merge 5; }'
}

@test "a merge through a variable, a substitution, or a pipe → DENY" {
  assert_merge_text_denied '"$GH" pr merge 5'
  assert_merge_text_denied '$GH stack merge 7'
  assert_merge_text_denied '$(command -v gh) pr merge 5'
  assert_merge_text_denied 'gh pr merge 5 | tee merge.log'
  assert_merge_text_denied 'gh pr merge 5 2>&1'
  assert_merge_text_denied 'gh pr merge 5 > out.txt'
  assert_merge_text_denied 'gh pr merge 5 --body "$(cat body.txt)"'
  assert_merge_text_denied 'gh pr merge 5 --body `cat body.txt`'
}

@test "a merge after env, command, a PATH assignment, or a second assignment → DENY" {
  assert_merge_text_denied 'env gh pr merge 5'
  assert_merge_text_denied 'command gh pr merge 5'
  assert_merge_text_denied 'PATH=/x:$PATH gh pr merge 5'
  assert_merge_text_denied 'FOO=1 gh pr merge 5'
  assert_merge_text_denied 'GH_REPO=o/r FOO=1 gh stack merge 7'
  assert_merge_text_denied 'FOO=1 GH_REPO=o/r gh stack merge 7'
}

@test "a GH_REPO value that is not a literal owner/repo → DENY" {
  assert_merge_text_denied 'GH_REPO="o/r" gh stack merge 7'
  assert_merge_text_denied "GH_REPO='o/r' gh stack merge 7"
  assert_merge_text_denied 'GH_REPO=$R gh stack merge 7'
  assert_merge_text_denied 'GH_REPO=o/r/x gh stack merge 7'
  assert_merge_text_denied 'GH_REPO=o gh stack merge 7'
  assert_merge_text_denied 'GH_REPO= gh stack merge 7'
}

@test "pr or stack reaches merge through flags and their values → DENY" {
  assert_merge_text_denied 'echo; gh -R o/r pr merge 5'
  assert_merge_text_denied 'echo; gh pr -R o/r merge 5'
  assert_merge_text_denied 'echo; gh pr --squash 5 merge'
  assert_merge_text_denied 'echo; gh pr --repo=o/r merge 5'
  assert_merge_text_denied 'echo; gh stack --yes merge 7'
  assert_merge_text_denied 'echo; gh pr -- merge 5'
}

@test "fail toward deny: merge as the value of a flag still reaches merge → DENY" {
  assert_merge_text_denied 'echo; gh pr --body merge comment 5'
}

@test "the gh-stack binary followed by merge, where it is not the command word → DENY" {
  assert_merge_text_denied 'ssh host gh-stack --yes merge 7'
  assert_merge_text_denied 'echo gh-stack merge 7'
}

@test "an API merge in any text → DENY" {
  assert_merge_text_denied 'curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge'
  assert_merge_text_denied 'curl -X PUT "https://api.github.com/repos/o/r/pulls/5/merge-async"'
  assert_merge_text_denied 'wget --method=PUT https://api.github.com/repos/o/r/pulls/5/merge'
  assert_merge_text_denied 'echo gh api -X PUT repos/o/r/pulls/5/merge'
  assert_merge_text_denied 'gh api -X PUT repos/{owner}/{repo}/pulls/$N/merge --silent'
  assert_merge_text_denied 'curl https://api.github.com/repos/o/r/pulls/5/merge?x=1'
  assert_merge_text_denied 'echo mergePullRequest'
  assert_merge_text_denied 'echo mergeBranch'
  assert_merge_text_denied 'curl -X POST https://api.github.com/repos/o/r/merges -d @b.json'
  assert_merge_text_denied 'curl -X POST https://api.github.com/repositories/123/merges'
  assert_merge_text_denied 'curl -X PUT https://api.github.com/repositories/123/pulls/5/merge#x'
  assert_merge_text_denied "gh api graphql -f query='mutation { mergePullRequest(input: {}) { x } }'"
  assert_merge_text_denied "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {}) { x } }'"
  assert_merge_text_denied "curl -d '{\"query\":\"mutation { enqueuePullRequest(input: {}) { x } }\"}' https://api.github.com/graphql"
}

@test "an API merge spelled with \\u escapes is read after decoding → DENY" {
  assert_merge_text_denied 'echo "\u006dergePullRequest"'
  assert_merge_text_denied 'echo "\u006DergePullRequest"'
  assert_merge_text_denied 'echo "\u0065nqueuePullRequest"'
  assert_merge_text_denied 'echo "\u0065nablePullRequestAutoMerge"'
  assert_merge_text_denied 'curl -X PUT https://api.github.com/repos/o/r/pulls/5/\u006derge'
  assert_merge_text_denied 'cat > body.json <<EOF
{"query":"mutation { \u006dergePullRequest(input: {}) { x } }"}
EOF
gh api graphql --input body.json'
}

@test "an escape that is not ASCII, or decodes to nothing, is not read as a merge → ALLOW" {
  assert_allowed 'echo "\u00e9clair \u0000 \u0041"'
}

@test "text that only mentions a merge is denied too: an rg pattern, an echo, a commit message" {
  assert_merge_text_denied 'rg "pr merge" stow'
  assert_merge_text_denied "rg -n 'stack merge' README.md"
  assert_merge_text_denied 'echo "run gh pr merge 5 yourself"'
  assert_merge_text_denied 'git commit -m "fix pr merge guard"'
  assert_merge_text_denied 'git log --grep="gh-stack merge"'
}

@test "one forbidden character anywhere in the command makes a merge not plain → DENY" {
  local c
  for c in ';' '&' '|' '$' '`' '(' ')' '<' '>' $'\n'; do
    assert_merge_text_denied "gh pr merge 5 --body \"a${c}b\""
  done
  assert_merge_text_denied $'gh pr merge 5\ngh pr view 6'
}

# ---------------------------------------------------------------------------
# One plain gh call passes: the wrapper decides
# ---------------------------------------------------------------------------

@test "one plain gh call that merges → ALLOW" {
  assert_allowed 'gh pr merge 5'
  assert_allowed 'gh pr merge 5 --squash --delete-branch'
  assert_allowed 'gh pr merge 5 -R o/r'
  assert_allowed 'gh -R o/r pr merge 5'
  assert_allowed 'gh pr --squash 5 merge'
  assert_allowed 'gh stack merge 7 --squash --yes'
  assert_allowed 'gh extension exec stack merge 7 --squash --yes'
  assert_allowed 'gh pr --body merge comment 5'
}

@test "one plain gh call that merges through the API → ALLOW" {
  assert_allowed 'gh api -X PUT repos/o/r/pulls/5/merge'
  assert_allowed 'gh api repos/{owner}/{repo}/pulls/5/merge-async --method PUT'
  assert_allowed 'gh api graphql --input body.json'
  assert_allowed "gh api graphql -f 'query=mutation { mergePullRequest }'"
}

@test "a plain gh call may open with one GH_REPO=<owner>/<repo> assignment → ALLOW" {
  assert_allowed 'GH_REPO=o/r gh stack merge 7 --squash --yes'
  assert_allowed 'GH_REPO=brettdavies/dotfiles gh stack merge 7 --squash --yes'
  assert_allowed 'GH_REPO=a-b_c.d/e-f_g.h gh stack merge 7 --yes'
}

@test "a plain gh call tolerates surrounding whitespace and quoted words → ALLOW" {
  assert_allowed '  gh pr merge 5  '
  assert_allowed $'gh pr merge 5\n'
  assert_allowed 'gh pr merge 5 --subject "fix: the guard" --body-file /tmp/body.md'
  assert_allowed "gh pr merge 5 --body 'two words'"
  assert_allowed $'gh\tpr merge 5'
}

@test "the templates a deny hands back pass the hook" {
  assert_allowed 'gh pr merge 5 -R o/r'
  assert_allowed 'GH_REPO=o/r gh stack merge 7 --squash --yes'
}

@test "commands that do not name a merge → ALLOW" {
  assert_allowed 'git status'
  assert_allowed 'ls -la'
  assert_allowed ''
  assert_allowed 'git merge dev'
  assert_allowed 'git merge --no-ff feat/x'
  assert_allowed 'gh pr view 5 --json mergeable'
  assert_allowed 'gh pr view 5 | cat'
  assert_allowed 'gh pr checks 5 && gh pr view 5'
  assert_allowed 'gh pr create --title "merge it" --body-file /tmp/body.md'
  assert_allowed 'gh pr comment 5 --body "pr is merged"'
  assert_allowed 'echo "the pr is ready; stack them"'
  assert_allowed 'rg merge stow'
  assert_allowed 'rg -n merge stow/gh/dot-local/bin/gh'
  assert_allowed 'gh api repos/o/r/pulls/5/merged'
  assert_allowed 'gh api repos/o/r/pulls/5/mergeable'
  assert_allowed 'curl https://api.github.com/repos/o/r/pulls/5/commits'
  assert_allowed 'curl https://api.github.com/repos/o/r/merge-base/main...feat'
  assert_allowed 'gh api graphql -f query="query { viewer { login } }"'
}

# ---------------------------------------------------------------------------
# A command word that is a gh named by a path, or the gh-stack binary
# ---------------------------------------------------------------------------

@test "a gh named by a path is denied whatever its subcommand" {
  assert_command_word_denied '/home/linuxbrew/.linuxbrew/bin/gh pr merge 5 --squash'
  assert_command_word_denied '/x/gh api graphql --input f'
  assert_command_word_denied '/x/gh pr view 5'
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_command_word_denied '~/.local/bin/gh pr view 5'
  assert_command_word_denied '$HOME/.local/bin/gh pr view 5'
  assert_command_word_denied '"$HOME/.local/bin/gh" pr view 5'
  assert_command_word_denied "'/usr/bin/gh' pr view 5"
  assert_command_word_denied './gh pr view 5'
  assert_command_word_denied '../bin/gh pr view 5'
}

@test "the gh-stack binary is denied whatever its subcommand" {
  assert_command_word_denied 'gh-stack view'
  assert_command_word_denied 'gh-stack merge 7'
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_command_word_denied '~/.local/share/gh/extensions/gh-stack/gh-stack submit'
  assert_command_word_denied '/home/linuxbrew/.linuxbrew/bin/gh-stack merge 7'
}

@test "a path gh after an assignment, a wrapper word, or a separator is a command word → DENY" {
  assert_command_word_denied 'sudo /x/gh api graphql --input f'
  assert_command_word_denied 'FOO=1 /x/gh api graphql --input f'
  assert_command_word_denied '/usr/bin/env /x/gh api graphql --input f'
  assert_command_word_denied 'env -0 /x/gh api graphql --input f'
  assert_command_word_denied 'xargs -n1 /x/gh api graphql --input f'
  assert_command_word_denied 'nohup /x/gh api graphql --input f'
  assert_command_word_denied 'exec /x/gh api graphql --input f'
  assert_command_word_denied 'command /x/gh api graphql --input f'
  assert_command_word_denied '( /x/gh api graphql --input f )'
  assert_command_word_denied '$(/x/gh api graphql --input f)'
  assert_command_word_denied '`/x/gh api graphql --input f`'
  assert_command_word_denied 'echo hi; /x/gh api graphql --input f'
  assert_command_word_denied 'echo hi && /x/gh api graphql --input f'
  assert_command_word_denied 'echo hi | /x/gh api graphql --input f'
  assert_command_word_denied 'if true; then /x/gh api graphql --input f; fi'
  assert_command_word_denied "bash -c '/x/gh api graphql --input f'"
  assert_command_word_denied 'bash /x/gh api graphql --input f'
  assert_command_word_denied "bash -lc '/x/gh api graphql --input f'"
  assert_command_word_denied "bash -c 'gh-stack merge 7'"
}

@test "a gh named by a path passes as the argument of another command" {
  assert_allowed 'git add stow/gh/dot-local/bin/gh'
  assert_allowed 'git add -- stow/gh/dot-local/bin/gh'
  assert_allowed 'git diff -- stow/gh/dot-local/bin/gh'
  assert_allowed 'git -C ~/dotfiles log -- stow/gh/dot-local/bin/gh'
  assert_allowed 'shellcheck stow/gh/dot-local/bin/gh'
  assert_allowed 'bash -n stow/gh/dot-local/bin/gh'
  assert_allowed 'bash -x stow/gh/dot-local/bin/gh --version'
  assert_allowed 'ls -l ~/.local/bin/gh'
  assert_allowed 'cat ~/.local/bin/gh'
  assert_allowed 'bat ~/.local/bin/gh'
  assert_allowed 'rg -n foo stow/gh/dot-local/bin/gh'
  assert_allowed 'readlink -f ~/.local/bin/gh'
  assert_allowed 'command -v /x/gh'
  assert_allowed 'file /usr/bin/gh'
  assert_allowed 'trash stow/gh/dot-local/bin/gh'
}

@test "a separator inside a quoted argument of a text tool does not make the next word a command word" {
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_allowed "grep -c 'check_alias()' ~/dotfiles/stow/gh/dot-local/bin/gh"
  # shellcheck disable=SC2088  # the hook is handed the typed text, where the tilde is not expanded
  assert_allowed "rg -n 'foo|bar' ~/.local/bin/gh"
  assert_allowed 'egrep "(a|b);" /x/gh'
  assert_allowed "fgrep -e '{x}' -n /x/gh"
  assert_allowed "rg -n 'cd x; /x/gh api' docs"
  assert_allowed "rg -n 'a\$b;' /x/gh"
  local c
  for c in ';' '&' '|' '(' ')' '{' '}' '`'; do
    assert_allowed "rg 'a${c}' /x/gh"
  done
}

@test "a path gh in quoted text that a shell or a runner runs is still a command word → DENY" {
  assert_command_word_denied "bash -c 'cd x; /x/gh api'"
  assert_command_word_denied 'sh -c "cd x; /x/gh api"'
  assert_command_word_denied "eval 'cd x; /x/gh api'"
  assert_command_word_denied "ssh host 'cd x; /x/gh api'"
  assert_command_word_denied "xargs sh -c 'x; /x/gh api'"
  assert_command_word_denied "eval 'cd x;' /x/gh api"
  assert_command_word_denied "xargs -d ';' /x/gh api"
  assert_command_word_denied "echo 'x; /x/gh api' > run.sh"
  assert_command_word_denied "for c in 'a(' /x/gh; do \"\$c\" api; done"
}

@test "a text tool's quotes are read as written when the command is more than one plain call of it → DENY" {
  assert_command_word_denied "grep 'a(' f; /x/gh api"
  assert_command_word_denied "grep 'a(' f | /x/gh api"
  assert_command_word_denied "grep 'a(' f || bash -c 'cd x; /x/gh api'"
  assert_command_word_denied "grep x f; bash -c 'cd x; /x/gh api'"
  assert_command_word_denied "grep x f& bash -c 'cd x; /x/gh api'"
  assert_command_word_denied $'grep x f\nbash -c \'cd x; /x/gh api\''
  assert_command_word_denied "grep x f | sh -c 'cd x; /x/gh api'"
  assert_command_word_denied "grep x \$(bash -c 'cd x; /x/gh api')"
  assert_command_word_denied "grep x \`bash -c 'cd x; /x/gh api'\`"
  assert_command_word_denied "grep x <(bash -c 'cd x; /x/gh api')"
  assert_command_word_denied "rg -r 'x; /x/gh api' x f > >(bash)"
  assert_command_word_denied "rg -r 'x; /x/gh api' x f | bash"
  assert_command_word_denied "cat f | grep 'a(' /x/gh"
  assert_command_word_denied "echo x | rg -r 'x; /x/gh api' x | bash"
  assert_command_word_denied "echo x | grep -H --label 'a; /x/gh api' x | bash"
  assert_command_word_denied "hash -p /bin/bash grep; grep -c 'true; /x/gh api'"
  assert_command_word_denied "grep() { bash -c \"\$1\"; }; grep 'true; /x/gh api'"
  assert_command_word_denied "bash -c 'cd x; /x/gh api' rg x"
  assert_command_word_denied "rgrun 'cd x; /x/gh api'"
  assert_command_word_denied "bash -c >& grep 'true; /x/gh api'"
  assert_command_word_denied "bash -c >| grep 'true; /x/gh api'"
  assert_command_word_denied "eval \${x#& grep } 'true; /x/gh api'"
}

@test "a text tool's quotes are read as written where the scan could misread them or rg could run a program → DENY" {
  local c
  for c in '<' '>' '$' '`' "\\"; do
    assert_command_word_denied "grep 'a(' ${c} /x/gh"
  done
  for c in '$' '`' "\\"; do
    assert_command_word_denied "grep \"a(${c}\" /x/gh"
  done
  assert_command_word_denied "grep -c 'check_alias() ~/dotfiles/stow/gh/dot-local/bin/gh"
  assert_command_word_denied $'grep x f # don\'t\ntrue; /x/gh api # \''
  assert_command_word_denied "grep '' <<< 'x; /x/gh api' | bash"
  assert_command_word_denied "grep \$'\\'' x; /x/gh api; echo \\'"
  assert_command_word_denied 'grep "$(true; /x/gh api)" f'
  assert_command_word_denied 'grep "`true; /x/gh api`" f'
  assert_command_word_denied 'grep "a\"" ; /x/gh api ; echo \"'
  assert_command_word_denied 'grep "a\" b" ; /x/gh api ; : \"'
  assert_command_word_denied "grep \\' ; /x/gh api ; echo \\'"
  assert_command_word_denied "grep \"\${x:-'\"'}\" f; /x/gh api; : \\'"
  assert_command_word_denied "grep \"\${x:-\"'\"}\" f; /x/gh api; : \\'"
  assert_command_word_denied "grep \"\${x#'\"'}\" f; /x/gh api; : \\'"
  assert_command_word_denied "rg \"\${x:-'\"'}\" f | /x/gh api; : \\'"
  assert_command_word_denied "grep \"\${x:-'\"'}\" f; gh-stack sync; : \\'"
  assert_command_word_denied "grep x \$(case a in a) bash -c 'cd /; /x/gh api';; esac) /dev/null"
  assert_command_word_denied ": \`'\` \\' ; \`; grep '\`; /x/gh api; : \\'"
  assert_command_word_denied "rg 'a()' --pre /x/gh f"
  assert_command_word_denied "rg 'a()' --hostname-bin /x/gh f"
  assert_command_word_denied "rg 'a()' --pr\"\"e=/x/gh f"
}

@test "a text tool's quotes are read as written where zsh or a glob could run code or spell an rg flag → DENY" {
  assert_command_word_denied "grep x =(bash -c 'true; /x/gh api')"
  assert_command_word_denied "grep x =(eval 'true; /x/gh api')"
  assert_command_word_denied "grep x *(e:'true; /x/gh api':)"
  assert_command_word_denied "grep x *(e['true; /x/gh api'])"
  assert_command_word_denied "rg x =(bash -c 'true; gh-stack sync')"
  assert_command_word_denied "rg --pr{e,e}=env 'a;' /x/gh"
  assert_command_word_denied "rg --p[r]e=env 'a;' /x/gh"
  assert_command_word_denied "rg --pr?=env 'a;' /x/gh"
  assert_command_word_denied "rg --pr*=env 'a;' /x/gh"
  assert_command_word_denied "rg --pr#e=env 'a;' /x/gh"
  assert_command_word_denied "rg --pr^x 'a;' /x/gh"
}

@test "a gh call in a command that names CLAUDECODE, which the gh wrapper's merge checks depend on → DENY" {
  local c
  for c in 'CLAUDECODE= gh pm 46' 'env -u CLAUDECODE gh pm 46' 'unset CLAUDECODE; gh pm 46' \
    $'export -n CLAUDECODE\ngh pm 46' 'CLAUDECODE= gh api graphql --input body.json' "CLAUDECODE= bash -c 'gh pm 46'"; do
    assert_denied "$c" claudecode-with-gh
  done
  for c in "unset CLAUDE''CODE; gh pm 46" 'env -u CLAUDE\CODE gh pm 46' "CLAUDECODE= g''h pm 46" 'CLAUDECODE= GH pm 46'; do
    assert_denied "$c" claudecode-with-gh
  done
  assert_allowed 'gh pr create --title "read CLAUDECODE in the wrapper" --body-file /tmp/b.md'
  assert_allowed 'unset CLAUDECODE; bats tests/gh-wrapper.bats'
  assert_allowed 'rg -n CLAUDECODE stow'
}

@test "a gh call in a command that empties the environment → DENY" {
  local c
  for c in 'env -i HOME=/h PATH=/p gh pm 46' '/usr/bin/env - gh pm 46' 'env -u X -i gh pm 46' \
    'env --ignore-environment gh pm 46' 'exec -c gh pm 46' "e''nv -i gh pm 46"; do
    assert_denied "$c" claudecode-with-gh
  done
  assert_allowed 'env -u GH_REPO gh pr list'
  assert_allowed 'env -i ls'
}

@test "a deny for CLAUDECODE says how to reword a command that runs no gh" {
  local reason
  reason=$(bash_payload 'qmd query "CLAUDECODE gh wrapper"' | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason')
  [[ $reason == *"leave CLAUDECODE or the word gh out"* ]]
  [[ $reason != *"leave pr or stack"* ]]
}

@test "known residual: a CLAUDECODE spelled at run time is not read" {
  assert_allowed 'v=CLAUDE; unset ${v}CODE; gh pm 46'
}

@test "an extension named gh-stack is not a command word when it is an argument" {
  assert_allowed 'gh extension install github/gh-stack'
  assert_allowed 'gh extension upgrade gh-stack'
  assert_allowed 'gh extension remove gh-stack'
  assert_allowed 'ls ~/.local/share/gh/extensions/gh-stack'
}

@test "a path gh that also names a merge is denied for the command word" {
  assert_command_word_denied '/x/gh pr merge 5'
  assert_command_word_denied 'sudo /x/gh stack merge 7'
}

# ---------------------------------------------------------------------------
# Residuals: what the text and the command-word reading do not reach
# ---------------------------------------------------------------------------

@test "known residual: a value-taking wrapper hides a path gh whose text names no merge" {
  assert_allowed 'timeout 60 /x/gh api graphql --input f'
  assert_allowed 'sudo -u bob /x/gh api graphql --input f'
  assert_allowed 'ssh host /x/gh api graphql --input f'
}

@test "known residual: a merge whose body is read from a file, or spelled to dodge the pattern, is not read" {
  assert_allowed 'curl -X POST -d @body.json https://api.github.com/graphql'
  assert_allowed "echo 'gh pr mer\"\"ge 5'"
  assert_allowed "bash -c 'gh pr mer\"\"ge 5'"
}

# ---------------------------------------------------------------------------
# The deny
# ---------------------------------------------------------------------------

@test "a deny for merge text names its reason, says main and master are Brett's, and gives the templates" {
  local out reason
  out=$(bash_payload 'cd /x && gh pr merge 5' | "$HOOK")
  reason=$(jaq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")
  echo "$reason"
  [[ $reason == "gh-merge-guard denied [merge-text-not-plain-gh]: this command names \`pr merge\` and is not one plain gh call"* ]]
  [[ $reason == *"A merge into main or master is Brett's: he merges it himself, in the GitHub web UI, except in the one repository the gh wrapper names, where a plain gh pr merge without --admin or --auto can pass it."* ]]
  [[ $reason == *"next_step [rerun-as-plain-gh]"* ]]
  [[ $reason == *"gh pr merge <n> -R <owner>/<repo>"* ]]
  [[ $reason == *"GH_REPO=<owner>/<repo> gh stack merge <top-pr> --squash --yes"* ]]
  [[ $reason == *"Name the repository with -R or GH_REPO: a cd"*"does not carry into the gh call."* ]]
  [[ $reason == *"Text that only mentions a merge"*"is denied too"*"one rewrite"* ]]
  [[ $reason == *'no ; & | $ ` ( ) < > or newline'* ]]
  [[ $reason == *'docs: ~/.claude/guides/git-and-github.md § "Stacked PRs"' ]]
  [ "$(jaq -r '.systemMessage' <<<"$out")" = "gh-merge-guard denied [merge-text-not-plain-gh]: this command names \`pr merge\` and is not one plain gh call, so the gh wrapper that refuses a merge into main or master, except in one repository, cannot be the one to check it" ]
}

@test "a deny for a command word names its reason, the word, and the same statement and templates" {
  local reason
  reason=$(bash_payload 'sudo /x/gh api graphql --input f' | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason')
  echo "$reason"
  [[ $reason == "gh-merge-guard denied [gh-command-word-by-path]: \`/x/gh\` is a gh named by a path, or the gh-stack binary"* ]]
  [[ $reason == *"A merge into main or master is Brett's"*"GitHub web UI, except in the one repository the gh wrapper names"* ]]
  [[ $reason == *"gh pr merge <n> -R <owner>/<repo>"* ]]
  [[ $reason == *"GH_REPO=<owner>/<repo> gh stack merge <top-pr> --squash --yes"* ]]
}

@test "a deny for a command word that also names a merge says so" {
  local reason
  reason=$(bash_payload '/x/gh pr merge 5' | "$HOOK" | jaq -r '.hookSpecificOutput.permissionDecisionReason')
  [[ $reason == *"this command also names \`pr merge\`"* ]]
}

# ---------------------------------------------------------------------------
# JSON parser
# ---------------------------------------------------------------------------

@test "with neither jaq nor jq, a call that could merge blocks and names the install" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'cd /x && gh pr merge 5')"
  assert_parser_block json-parser-missing
  # shellcheck disable=SC2153  # REASON is set by assert_parser_block
  [[ $REASON == *"install jaq"* ]]
}

@test "with neither jaq nor jq, a call with a path gh in it blocks too" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'sudo /x/gh pr view 5')"
  assert_parser_block json-parser-missing
}

@test "with neither jaq nor jq, calls that cannot merge still run" {
  run_hook_with_parser none "$HOOK" "$(bash_payload 'git status')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run_hook_with_parser none "$HOOK" "$(bash_payload 'gh pr view 12')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "with jq and no jaq, the guard denies as it does with jaq" {
  assert_same_deny_with_jq "$HOOK" "$(bash_payload 'git push && gh pr merge 5')"
}

@test "with a jaq that fails, the guard blocks naming its own failure" {
  run_hook_with_parser broken "$HOOK" "$(bash_payload 'cd /x && gh pr merge 5')"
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
