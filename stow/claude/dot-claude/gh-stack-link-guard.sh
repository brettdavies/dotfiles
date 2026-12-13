#!/usr/bin/env bash
# PreToolUse Bash hook: deny `gh stack link` with no --base. gh stack link then
# targets the bottom PR at the repository's default branch, which is not the
# trunk in a repo that integrates on another branch.
#
# A match is `gh stack link` where `gh` stands where a command word does: at the
# start, after a separator, after NAME=value, after a wrapper word (sudo, env,
# xargs, ...) with or without its flags, or directly after bash -c, command,
# bash, sh, zsh or dash. It is not one after any other word, so `rg 'gh stack
# link'` and an echo pass. A separator inside a quoted string counts, since a
# shell or a runner may run that text, so a quoted string with a separator ahead
# of the words is denied even when nothing runs it. A runner handed the words
# with no separator ahead of them (eval, ssh host) passes.
#
# A match is denied unless its own arguments, up to the next separator, hold -h,
# --help, --base <value> or --base=<value>.
#
# A gh named by a path, and the gh-stack binary, are gh-merge-guard's to deny.
#
# Protocol: exit 0 + JSON deny on stdout to block. Exit 0 + no output to allow.
# Exit 2 + JSON deny when the call cannot be checked: no JSON parser on PATH,
# or a failure inside this script.
set -Eeuo pipefail

readonly GUARD=gh-stack-link-guard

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

readonly WRAPPER_WORDS=' sudo env doas nohup time nice setsid stdbuf xargs exec then do else elif if while until '
readonly SHELL_WORDS=' bash sh zsh dash '
readonly DIRECT_WORDS=" command${SHELL_WORDS}"
# The three words with blanks or line continuations between them, neither end
# part of a longer word. Group 2 is the words.
readonly LINK_RE='(^|[^[:alnum:]_./=-])(gh[[:space:]\]+stack[[:space:]\]+link)($|[^[:alnum:]_-])'

INPUT=$(cat)

# Runs on the raw payload, before the parser lookup, so a host without a parser
# blocks only calls that could match.
case "$INPUT" in
  *gh*stack*link*) ;;
  *) exit 0 ;;
esac
JQ=$(command -v jaq || command -v jq) \
  || block 'blocked [json-parser-missing]: neither jaq nor jq is on PATH, so this call could not be checked. It did not run; install jaq, then rerun it.\ndocs: ~/dotfiles/BOOTSTRAP.md § \"Install Packages from Brewfile\"\nnext_step [install-jaq]:\nbrew install jaq' \
    'blocked the call: neither jaq nor jq is installed (brew install jaq)'

CMD=$("$JQ" -r '.tool_input.command // ""' <<<"$INPUT")
[[ -n "$CMD" ]] || exit 0

# Splits $1 into T: line continuations joined, quote characters dropped, and
# separators and the characters that open a command turned into a lone `;`.
split_words() {
  local words=${1//\\$'\n'/ }
  words=${words//[\'\"]/}
  words=${words//[';&|(){}`'$'\n']/ ; }
  words=${words//[^[:alnum:]_.\/=@:~+,%;\$\#-]/ }
  read -ra T <<<"$words"
  N=${#T[@]}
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
  ((! skipped)) && [[ $DIRECT_WORDS == *" $w "* ]]
}

# True when the arguments opening $1, up to the next separator or comment, give
# --base a value or ask for help.
has_base() {
  local i
  split_words "$1"
  for ((i = 0; i < N; i++)); do
    case ${T[i]} in
      \; | \#*) return 1 ;;
      -h | --help | --base=?*) return 0 ;;
      --base) [[ ${T[i + 1]-\;} == \; ]] || return 0 ;;
    esac
  done
  return 1
}

# Each `gh stack link` in CMD in turn, with --base dev added to every denied
# one. The added space gives each match a character after `link`, so the first
# copy of the matched text in rest is the match itself.
head="" rest="$CMD " denied=0
while [[ $rest =~ $LINK_RE ]]; do
  before=${rest%%"${BASH_REMATCH[0]}"*}${BASH_REMATCH[1]}
  words=${BASH_REMATCH[2]}
  head+=$before
  rest=${rest:${#before}+${#words}}
  split_words "$head"
  if command_word "$N" && ! has_base "$rest"; then
    denied=1
    words+=' --base dev'
  fi
  head+=$words
done
((denied)) || exit 0
fixed=$head$rest
fixed=${fixed% }

code=stack-link-without-base
why="the bottom PR would target the repository's default branch"
text="$GUARD denied [$code]: \`gh stack link\` has no --base, so $why.
next_step [rerun-with-base]: run your command with --base dev right after link:
$fixed
A repository with no dev branch takes its own trunk after --base.
docs: $DOCS"

# shellcheck disable=SC2016  # jaq filter syntax; $text and friends are jaq variables
"$JQ" -n --arg text "$text" --arg code "$code" --arg why "$why" '
  {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $text
    },
    systemMessage: "gh-stack-link-guard denied [\($code)]: \($why)"
  }'
