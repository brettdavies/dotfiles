#!/usr/bin/env bash
# PreToolUse Bash hook: deny a command whose text names `op item` unless the
# command opens with `op item` as one plain call. permissions.ask holds
# `Bash(op item *)`, and Claude Code matches that rule against the first words
# of a command only. An `op item` behind anything else runs with no ask: a
# `bash -c` or `sh -c` body, an ssh command, a heredoc fed to a shell, a wrapper
# word (env, sudo, xargs), a global flag (`op --account a item`), a NAME=value
# prefix, or an op named by a path. An agent slot denies every ask, so each of
# those skips the one check the rule exists for.
#
# The whole command text is searched, quoted strings and nested scripts
# included. A match is a word op, in any case and with or without a directory
# or a NAME= before it, then the word item, with only flags and their values
# between the two. A match is denied unless the command has exactly this shape:
# the first two words are `op item`, and no ; & | $ ` ( ) < > or newline stands
# anywhere in it. Text that only mentions op item (an rg pattern, an echo) is
# denied too, and costs one rewrite; `op.item` is one word to this guard.
#
# A command that only runs a script that calls op item inside, such as the
# 1password skill's scripts, holds no `op item` text, so it passes.
#
# The aim is to catch drift, not an adversary. A spelling the text does not
# show passes: `o""p item`, `op i\tem`, an op held in a variable, a script or
# file body. tests/op-item-guard.bats lists each as a known residual.
#
# Each deny names one reason, op-item-text-not-plain-op, the matched words from
# op through item, and a next_step. The rest of the command is never repeated,
# since it may carry a secret on its way into an item.
#
# Protocol: exit 0 + JSON deny on stdout to block. Exit 0 + no output to allow.
# Exit 2 + JSON deny when the call cannot be checked: no JSON parser on PATH,
# or a failure inside this script.
set -euo pipefail

readonly GUARD=op-item-guard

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
readonly DOCS='~/.claude/skills/1password/SKILL.md'
readonly CODE=op-item-text-not-plain-op
readonly PLAIN_RE='^[[:space:]]*op item([[:space:]]|$)'

INPUT=$(cat)

# Every match has item in it, in the clear or behind a \u escape. The test runs
# on the raw payload, before the parser lookup, so a host without a parser
# blocks only calls that could match.
case "$INPUT" in
  *[Ii][Tt][Ee][Mm]* | *'\u'*) ;;
  *) exit 0 ;;
esac
JQ=$(command -v jaq || command -v jq) \
  || block 'blocked [json-parser-missing]: neither jaq nor jq is on PATH, so this call could not be checked. It did not run; install jaq, then rerun it.\ndocs: ~/dotfiles/BOOTSTRAP.md § \"Install Packages from Brewfile\"\nnext_step [install-jaq]:\nbrew install jaq' \
    'blocked the call: neither jaq nor jq is installed (brew install jaq)'

CMD=$("$JQ" -r '.tool_input.command // ""' <<<"$INPUT")
[[ -n "$CMD" ]] || exit 0

# True for the shape the ask rule reads: opens with `op item`, one simple command.
plain_op() {
  local s=$CMD
  s=${s%"${s##*[![:space:]]}"}
  [[ $s != *[';&|$`()<>']* && $s != *$'\n'* ]] || return 1
  [[ $s =~ $PLAIN_RE ]]
}

# Splits $1 into T, one word per token; separators and the characters that open
# a command become a lone `;`, and what no word is made of, a comma included,
# becomes a space.
split_words() {
  local words=${1//[';&|(){}`'$'\n']/ ; }
  words=${words//[^[:alnum:]_.\/=@:~+%;-]/ }
  read -ra T <<<"$words"
  N=${#T[@]}
}

# True when the words after T[$1] reach `item` through flags and their values: a
# flag with no = may take the next word, so that word is skipped. Sets ITEM_AT.
reaches_item() {
  local j value=0
  for ((j = $1 + 1; j < N; j++)); do
    case ${T[j]} in
      [Ii][Tt][Ee][Mm])
        ITEM_AT=$j
        return 0
        ;;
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

# A backslash-newline is a line continuation the shell removes.
split_words "${CMD//\\$'\n'/}"
offending=""
ITEM_AT=0
for ((i = 0; i < N; i++)); do
  w=${T[i]##*=}
  w=${w##*/}
  if [[ $w == [Oo][Pp] ]] && reaches_item "$i"; then
    offending="${T[*]:i:ITEM_AT-i+1}"
    break
  fi
done
[[ -n $offending ]] || exit 0
! plain_op || exit 0

why="this command names \`op item\` and does not open with it, so the ask rule for \`op item *\` never sees it"

text="$GUARD denied [$CODE]: $why. Claude Code reads the first words of a command only.
offending: $offending
next_step [rerun-as-plain-op]: run it as a command of its own that opens with \`op item\`, with none of ; & | \$ \` ( ) < > or a newline anywhere in it; put --account and --vault after the verb:
  op item get <item> --vault <vault> --format json
Text that only mentions op item (an rg pattern, an echo, a commit message) is denied too; a wrong deny costs one rewrite of the search, so keep the two words apart in it, such as op.item in an rg pattern.
The 1password skill's scripts (~/.claude/skills/1password/scripts/*.sh) run op item inside the script and are not denied.
docs: $DOCS"

# shellcheck disable=SC2016  # jaq filter syntax; $text and friends are jaq variables
"$JQ" -n --arg text "$text" --arg code "$CODE" --arg why "$why" '
  {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $text
    },
    systemMessage: "op-item-guard denied [\($code)]: \($why)"
  }'
