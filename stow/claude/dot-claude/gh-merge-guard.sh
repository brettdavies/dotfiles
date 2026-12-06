#!/usr/bin/env bash
# PreToolUse Bash hook: deny a command whose text names a PR merge unless that
# command is one plain `gh` call, which the gh wrapper (stow/gh/dot-local/bin/gh)
# checks. The wrapper refuses a merge into main or master, and nothing else
# reaches it: a gh named by a path, a gh inside a script, a variable, or an ssh
# or `bash -c` body, and the gh-stack extension binary all skip it. A merge into
# main or master is Brett's, in the GitHub web UI.
#
# The whole command text is searched, quoted strings, nested scripts and URLs
# included. A match is:
#   - `pr` or `stack` followed by `merge`, or `gh-stack` followed by `merge`,
#     with only flags and their values between the two words
#   - an API merge: pulls/<n>/merge, merge-async or a repository's merges endpoint
#     in any endpoint or URL, or the mergePullRequest, enablePullRequestAutoMerge,
#     enqueuePullRequest or mergeBranch name, read as written and after decoding
#     \uXXXX escapes
# A match is denied unless the command has exactly this shape: one simple
# command, opening with the bare word gh, or with one GH_REPO=<owner>/<repo>
# assignment and then gh, and holding no ; & | $ ` ( ) < > or newline anywhere.
# Text that only mentions a merge (an rg pattern, an echo) is denied too, and
# costs one rewrite.
#
# A command word that is a gh named by a path, or the gh-stack binary, is denied
# whatever its subcommand. A word is a command word at the start, after a
# separator, after NAME=value, after a wrapper word (sudo, env, xargs, ...) with
# or without its flags, or directly after bash -c, command, bash, sh, zsh or dash.
# It is not one after any other word, so `git add .../bin/gh` and `bash -n
# .../bin/gh` pass. A wrapper that takes a value of its own (`timeout 60`, `sudo
# -u bob`) hides the gh behind it.
#
# A separator inside a quoted string counts as a separator, since a shell or a
# runner (bash -c, eval, ssh, xargs) may run that text. The one exception is a
# quoted argument of grep, egrep, fgrep or rg where that tool is the bare first
# word of a simple command outside any subshell, substitution or backticks:
# such a tool only searches its arguments, so its quoted strings end no command.
# The command is read as written, with no exception, when it holds a newline, a
# <, a $'...' string, a double-quoted $( or backtick, a quote with no partner,
# or rg's --pre or --hostname-bin, which run a program. The merge text is read
# as written either way.
#
# Protocol: exit 0 + JSON deny on stdout to block. Exit 0 + no output to allow.
# Exit 2 + JSON deny when the call cannot be checked: no JSON parser on PATH,
# or a failure inside this script.
set -euo pipefail

readonly GUARD=gh-merge-guard

# The deny is built from text already escaped for JSON, the guard's name, and a
# line number, so it needs no parser. Exit 2 blocks the call even where the
# harness does not read the JSON.
block() {
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s %s"},"systemMessage":"%s %s"}\n' \
    "$GUARD" "$1" "$GUARD" "$2"
  exit 2
}
trap 'block "failed [guard-internal-error] at line $LINENO, so this call did not run.\nnext_step [ask-user]: tell the user; bats tests/$GUARD.bats in the dotfiles repo shows what broke." "failed at line $LINENO and blocked the call"' ERR

export LC_ALL=C
# shellcheck disable=SC2088  # shown to the agent as a path, never expanded
readonly DOCS='~/.claude/guides/git-and-github.md § "Stacked PRs"'

readonly MERGE_ENDPOINT='(pulls/[^/[:space:]]+/merge(-async)?|(repos/[^/[:space:]]+/[^/[:space:]]+|repositories/[0-9]+)/merges)([^[:alnum:]_-]|$)'
readonly MERGE_MUTATION='mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest|mergeBranch'
readonly WRAPPER_WORDS=' sudo env doas nohup time nice setsid stdbuf xargs exec then do else elif if while until '
readonly SHELL_WORDS=' bash sh zsh dash '
readonly DIRECT_WORDS=" command${SHELL_WORDS}"
readonly READER_RE='^[[:space:]]*(grep|egrep|fgrep|rg)[[:space:]]'

INPUT=$(cat)

# Every match has merge, Merge or enqueue in it, in the clear or behind a \u
# escape, and every command word that is a path has /gh or gh-stack in it. Both
# tests run on the raw payload, before the parser lookup, so a host without a
# parser blocks only calls that could match.
case "$INPUT" in
  *merge* | *Merge* | *enqueue* | *'\u'* | */gh* | *gh-stack*) ;;
  *) exit 0 ;;
esac
JQ=$(command -v jaq || command -v jq) \
  || block 'blocked [json-parser-missing]: neither jaq nor jq is on PATH, so this call could not be checked. It did not run; install jaq, then rerun it.\ndocs: ~/dotfiles/BOOTSTRAP.md § \"Install Packages from Brewfile\"\nnext_step [install-jaq]:\nbrew install jaq' \
    'blocked the call: neither jaq nor jq is installed (brew install jaq)'

CMD=$("$JQ" -r '.tool_input.command // ""' <<<"$INPUT")
[[ -n "$CMD" ]] || exit 0

# True for one plain gh call: the shape the wrapper checks.
plain_gh() {
  local s=$CMD
  s=${s%"${s##*[![:space:]]}"}
  [[ $s != *[';&|$`()<>']* && $s != *$'\n'* ]] || return 1
  [[ $s =~ ^[[:space:]]*(GH_REPO=[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+[[:space:]]+)?gh([[:space:]]|$) ]]
}

# Splits $1 into T, one word per token; separators and the characters that open
# a command become a lone `;`, and what no word is made of becomes a space.
split_words() {
  local words=${1//[';&|(){}`'$'\n']/ ; }
  words=${words//[^[:alnum:]_.\/=@:~+,%;-]/ }
  read -ra T <<<"$words"
  N=${#T[@]}
}

# Sets MASKED to CMD with the separators inside each quoted string turned to _,
# where the string is an argument of a reader that opens a simple command
# outside any subshell, substitution or backticks. MASKED is CMD as written when
# the scan could misread the quoting or the reader could run a program.
mask_reader_quotes() {
  local s=$CMD out='' c d inner i j n=${#CMD} cs=0 depth=0 bt=0
  MASKED=$CMD
  [[ $s != *[$'\n<']* && $s != *"\$'"* && $s != *--pre* && $s != *--hostname-bin* ]] || return 0
  for ((i = 0; i < n; i++)); do
    c=${s:i:1}
    if [[ $c == \\ ]]; then
      out+=${s:i:2}
      i=$((i + 1))
      continue
    fi
    if [[ $c == [\'\"] ]]; then
      for ((j = i + 1; j < n; j++)); do
        d=${s:j:1}
        [[ $d != "$c" ]] || break
        if [[ $c == \" && $d == \\ ]]; then j=$((j + 1)); fi
      done
      ((j < n)) || return 0
      inner=${s:i+1:j-i-1}
      # shellcheck disable=SC2016  # a literal $( or backtick in the quoted text, never expanded
      [[ $c == \' || ($inner != *'$('* && $inner != *'`'*) ]] || return 0
      if ((! depth && ! bt)) && [[ ${out:cs} =~ $READER_RE ]]; then
        inner=${inner//[';&|(){}`']/_}
      fi
      out+=$c$inner$c
      i=$j
      continue
    fi
    out+=$c
    case $c in
      '(') depth=$((depth + 1)) ;;
      ')') if ((depth)); then depth=$((depth - 1)); fi ;;
      '`') bt=$((! bt)) ;;
      [';&|']) if ((! depth && ! bt)); then cs=${#out}; fi ;;
    esac
  done
  MASKED=$out
}

# True when the words after T[$1] reach `merge` through flags and their values:
# a flag with no = may take the next word, so that word is skipped.
reaches_merge() {
  local j value=0
  for ((j = $1 + 1; j < N; j++)); do
    case ${T[j]} in
      merge) return 0 ;;
      \;) return 1 ;;
      -*=*) value=0 ;;
      -*) value=1 ;;
      *)
        ((value)) || return 1
        value=0
        ;;
    esac
  done
  return 1
}

# True when T[$1] stands where a command word does.
command_word() {
  local k=$(($1 - 1)) skipped=0 w
  ((k >= 0)) || return 0
  if [[ ${T[k]} == -*c && $k -ge 1 ]]; then
    w=${T[k - 1]##*/}
    [[ $SHELL_WORDS == *" $w "* ]] && return 0
  fi
  while ((k >= 0)) && [[ ${T[k]} == -* ]]; do
    k=$((k - 1))
    skipped=1
  done
  ((k >= 0)) || return 1
  w=${T[k]}
  [[ $w == \; || $w =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] && return 0
  w=${w##*/}
  [[ $WRAPPER_WORDS == *" $w "* ]] && return 0
  ((!skipped)) && [[ $DIRECT_WORDS == *" $w "* ]]
}

# Sets cw to the first word of T that is a gh named by a path, or the gh-stack
# binary, standing where a command word does.
find_command_word() {
  local i w base
  cw=""
  for ((i = 0; i < N; i++)); do
    w=${T[i]}
    base=${w##*/}
    if [[ ($w == */* && $base == gh) || $base == gh-stack ]] && command_word "$i"; then
      cw=$w
      return 0
    fi
  done
}

what=""
split_words "$CMD"
for ((i = 0; i < N; i++)); do
  wv=${T[i]##*=}
  if [[ $wv == pr || $wv == stack || ${wv##*/} == gh-stack ]] && reaches_merge "$i"; then
    what="\`${wv##*/} merge\`"
    break
  fi
done
find_command_word
if [[ -n $cw ]]; then
  mask_reader_quotes
  if [[ $MASKED != "$CMD" ]]; then
    split_words "$MASKED"
    find_command_word
  fi
fi

if [[ -z $what ]]; then
  decoded=$CMD
  re='\\u([0-9A-Fa-f]{4})'
  for ((i = 0; i < 100; i++)); do
    [[ $decoded =~ $re ]] || break
    hex=${BASH_REMATCH[1]}
    ch='?'
    [[ $hex == 00[2-7]? ]] && printf -v ch %b "\\x${hex:2:2}"
    decoded=${decoded/"${BASH_REMATCH[0]}"/"$ch"}
  done
  for text in "$CMD" "$decoded"; do
    if [[ $text =~ $MERGE_ENDPOINT ]]; then
      what='an endpoint that merges a pull request or a branch (pulls/<n>/merge, merge-async, or merges)'
    elif [[ $text =~ $MERGE_MUTATION ]]; then
      what="the ${BASH_REMATCH[0]} mutation"
    fi
    [[ -z $what ]] || break
  done
fi

if [[ -n $cw ]]; then
  code=gh-command-word-by-path
  why="\`$cw\` is a gh named by a path, or the gh-stack binary, and it skips the gh wrapper that refuses a merge into main or master${what:+; this command also names $what}"
elif [[ -n $what ]] && ! plain_gh; then
  code=merge-text-not-plain-gh
  why="this command names $what and is not one plain gh call, so the gh wrapper that refuses a merge into main or master cannot be the one to check it"
else
  exit 0
fi

text="gh-merge-guard denied [$code]: $why. A merge into main or master is Brett's: he merges it himself, in the GitHub web UI.
next_step [rerun-as-plain-gh]: run it as a command of its own, with the first word gh and nothing else in the call: no ; & | \$ \` ( ) < > or newline anywhere in it.
  a pull request: gh pr merge <n> -R <owner>/<repo>
  a stack:        GH_REPO=<owner>/<repo> gh stack merge <top-pr> --squash --yes
Name the repository with -R or GH_REPO: a cd, in this call or an earlier one, does not carry into the gh call.
Text that only mentions a merge (an rg pattern, an echo, a commit message) is denied too; a wrong deny costs one rewrite of the search, so leave pr or stack next to merge out of it.
docs: $DOCS"

# shellcheck disable=SC2016  # jaq filter syntax; $text and friends are jaq variables
"$JQ" -n --arg text "$text" --arg code "$code" --arg why "$why" '
  {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $text
    },
    systemMessage: "gh-merge-guard denied [\($code)]: \($why)"
  }'
