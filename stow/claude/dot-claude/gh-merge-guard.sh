#!/usr/bin/env bash
# PreToolUse Bash hook: deny a command that runs a merge through a gh the gh
# wrapper cannot check. The wrapper (stow/gh/dot-local/bin/gh) refuses a merge
# into main or master from the first gh on PATH; a gh named by a path skips it,
# and the gh-stack extension binary merges by calling the merge API itself. A
# merge into main or master is Brett's, in the GitHub web UI.
#
# Denied, when the command word is a gh named by a path (it contains a `/` and its
# last component is gh, the wrapper's own path included):
#   - pr merge and stack merge
#   - api to a pulls/<n>/merge or merge-async endpoint with any method but GET
#     or HEAD, a GraphQL mergePullRequest, enablePullRequestAutoMerge or
#     enqueuePullRequest mutation, and a GraphQL call whose body comes from
#     --input or -F name=@file, which this hook cannot read
# Denied, when the command word is the extension binary gh-stack, by any path or
# none: any merge.
# Passed: plain gh, which the wrapper checks, every other command, and text that
# only names a merge (a quoted string, a heredoc body, a comment, a commit
# message). Only the typed command is read: a script that runs gh itself, a
# script inside `bash -c '...'`, a gh named by a variable or a `$( )`, and a
# wrapper that takes a value of its own (`timeout 60`, `sudo -u bob`, `env -C
# dir`) or `xargs` are each hidden here, as in pr-draft-guard.sh.
#
# The tokenizer, the command split and words_of are pr-draft-guard.sh's, carried
# here so this guard deploys as one file. resolve also exposes the command word
# as written. The subcommand words are not read as gh's flag parser reads them: a
# path gh is rare, so a `pr` word followed by a `merge` word anywhere in the
# command is a merge, and a false deny costs one rewrite with plain gh, where a
# false pass is the failure this guard is here to stop.
#
# A deny names the reason (path-gh-merge, gh-stack-binary-merge) and a
# next_step: the command rebuilt with plain gh in place of each path gh and
# `gh stack` in place of each gh-stack binary, so the wrapper checks the base.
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

# Byte offsets from awk index the command in bash substrings; both must count bytes.
export LC_ALL=C
# shellcheck disable=SC2088  # shown to the agent as a path, never expanded
readonly DOCS='~/.claude/guides/git-and-github.md § "Stacked PRs"'

readonly MERGE_MUTATIONS='mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest'

INPUT=$(cat)

# Fast path: a denied command runs gh or gh-stack and has merge or api in it
# (enqueuePullRequest has no merge in it, and runs through api). Both tests run
# on the raw payload, before the parser lookup, so a host without a parser blocks
# only calls that could match.
case "$INPUT" in *gh*) ;; *) exit 0 ;; esac
case "$INPUT" in *merge* | *api*) ;; *) exit 0 ;; esac
JQ=$(command -v jaq || command -v jq) \
  || block 'blocked [json-parser-missing]: neither jaq nor jq is on PATH, so this call could not be checked. It did not run; install jaq, then rerun it.\ndocs: ~/dotfiles/BOOTSTRAP.md § \"Install Packages from Brewfile\"\nnext_step [install-jaq]:\nbrew install jaq' \
    'blocked the call: neither jaq nor jq is installed (brew install jaq)'

CMD=$("$JQ" -r '.tool_input.command // ""' <<<"$INPUT")
[[ -n "$CMD" ]] || exit 0
case "$CMD" in *merge* | *api*) ;; *) exit 0 ;; esac

# One token per line: kind, start, end (0-based, exclusive), value. Kinds: W word
# (value with quotes removed), R redirection with its target, P pipe, L list
# operator, O group or substitution opener, C closer. A word glued to a `$(` or
# a backtick gets \001 in its value, since its expansion is unknown here.
# shellcheck disable=SC2016  # awk program; $0 and friends are awk's
TOKENIZE='
function emit(k, st, en, v) { gsub(/[\t\n]/, " ", v); printf "%s\t%d\t%d\t%s\n", k, st - 1, en - 1, v }
function word() { if (!have) { have = 1; wstart = i } }
function flush() {
  if (have) { if (rpend) { emit("R", rstart, i, ""); rpend = 0 } else emit("W", wstart, i, val) }
  have = 0; val = ""
}
function op(k, st, en, v) { flush(); if (rpend) { emit("R", rstart, ropend, ""); rpend = 0 } emit(k, st, en, v) }
function heredoc_bodies(   k, e, line) {
  for (k = 1; k <= nhd; k++)
    while (i < n) {
      e = index(substr(s, i + 1), "\n"); line = e ? substr(s, i + 1, e - 1) : substr(s, i + 1)
      i += e ? e : length(line); sub(/^[ \t]+/, "", line)
      if (line == hd[k] || !e) break
    }
  nhd = 0
}
{ s = (NR == 1 ? $0 : s "\n" $0) }
END {
  n = length(s)
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1); nx = substr(s, i + 1, 1)
    if (c == "\047") { word(); j = index(substr(s, i + 1), "\047"); if (!j) j = n - i + 1; val = val substr(s, i + 1, j - 1); i += j; continue }
    if (c == "\"") {
      word()
      for (i++; i <= n; i++) { c = substr(s, i, 1); if (c == "\\" && i < n) { i++; val = val substr(s, i, 1); continue } if (c == "\"") break; val = val c }
      continue
    }
    if (c == "\\") { if (nx == "\n") { i++; continue } word(); if (i < n) { i++; val = val substr(s, i, 1) } continue }
    if (c == "#" && !have) { while (i < n && substr(s, i + 1, 1) != "\n") i++; continue }
    if (c == " " || c == "\t") { flush(); continue }
    if (c == "\n") { op("L", i, i + 1, "\n"); heredoc_bodies(); continue }
    if (c == ";") { op("L", i, i + 1, ";"); continue }
    if (c == "|") {
      if (nx == "|") op("L", i, i + 2, "||"); else op("P", i, i + (nx == "&" ? 2 : 1), "|")
      if (nx == "|" || nx == "&") i++
      continue
    }
    if (c == "&" && nx == "&") { op("L", i, i + 2, "&&"); i++; continue }
    if (c == "&" && nx == ">") { flush(); rstart = i; i++; if (substr(s, i + 1, 1) == ">") i++; rpend = 1; ropend = i + 1; continue }
    if (c == "&") { op("L", i, i + 1, "&"); continue }
    if (c == "$" && nx == "{") { word(); j = index(substr(s, i), "}"); if (!j) j = n - i + 1; val = val substr(s, i, j); i += j - 1; continue }
    if (c == "$" && nx == "(" && substr(s, i + 2, 1) == "(") {
      word(); val = val "\001"
      for (d = 0; i <= n; i++) { c = substr(s, i, 1); if (c == "(") d++; if (c == ")" && --d == 0) break }
      continue
    }
    if (c == "$" && nx == "(") { if (have) val = val "\001"; op("O", i, i + 2, "$("); i++; continue }
    if (c == "`") { word(); val = val "\001"; j = index(substr(s, i + 1), "`"); i += j ? j : n - i; continue }
    if (c == "(") { op("O", i, i + 1, "("); continue }
    if (c == ")") { op("C", i, i + 1, ")"); continue }
    if ((c == "<" || c == ">") && nx == "(") { op("O", i, i + 2, "("); i++; continue }
    if (c == "<" || c == ">") {
      if (have && val ~ /^[0-9]+$/) { rstart = wstart; have = 0; val = "" } else { flush(); rstart = i }
      if (c == "<" && nx == "<" && substr(s, i + 2, 1) != "<") {
        for (i += 2; substr(s, i, 1) ~ /[- \t]/; i++);
        q = substr(s, i, 1); if (q == "\047" || q == "\"") i++; else q = ""
        for (d = ""; i <= n && (c = substr(s, i, 1)) !~ (q != "" ? q : "[ \t\n;&|<>()]"); i++) d = d c
        hd[++nhd] = d; if (q == "") i--
        emit("R", rstart, i + 1, ""); continue
      }
      while (substr(s, i + 1, 1) ~ /[<>|]/) i++
      if (substr(s, i + 1, 1) == "&") {
        i++
        if (match(substr(s, i + 1), /^([0-9]+-?|-)/)) { i += RLENGTH; emit("R", rstart, i + 1, ""); continue }
      }
      rpend = 1; ropend = i + 1; continue
    }
    word(); val = val c
  }
  flush(); if (rpend) emit("R", rstart, ropend, "")
}'

TOKENS=$(printf '%s\n' "$CMD" | awk "$TOKENIZE")
K=() S=() E=() V=()
while IFS=$'\t' read -r k st en v; do
  K+=("$k") S+=("$st") E+=("$en") V+=("$v")
done <<<"$TOKENS"
T=${#K[@]}

# NK: token kinds with `{` and `}` in command position as O and C. CF and CL
# hold each simple command's first and last token.
NK=() CF=() CL=()
open=0 at_start=1
for ((t = 0; t < T; t++)); do
  k=${K[t]}
  if [[ $k == W && $at_start == 1 && (${V[t]} == "{" || ${V[t]} == "}") ]]; then
    if [[ ${V[t]} == "{" ]]; then k=O; else k=C; fi
  fi
  NK[t]=$k
  case $k in
    W | R)
      if ((open == 0)); then
        CF+=("$t")
        open=1
      fi
      CL[${#CF[@]} - 1]=$t
      [[ $k == W ]] && at_start=0
      ;;
    *) open=0 at_start=1 ;;
  esac
done
NC=${#CF[@]}
((NC > 0)) || exit 0

# Sets WD to the word values of command $1 and WT to their token indexes.
words_of() {
  local t
  WD=() WT=()
  for ((t = CF[$1]; t <= CL[$1]; t++)); do
    if [[ ${NK[t]} == W ]]; then
      WD+=("${V[t]}")
      WT+=("$t")
    fi
  done
}

# Sets NAME to the command's name, CW to the command word as written, and NI to
# its index in WD, past assignments, reserved words, and wrappers that run the
# next word as the command.
resolve() {
  local i=0 wrapped=0 w
  NAME="" CW="" NI=${#WD[@]}
  while ((i < ${#WD[@]})); do
    w=${WD[i]}
    case $w in
      if | then | elif | else | do | while | until | '!' | time | command | builtin | exec | nohup | sudo | env) wrapped=1 ;;
      -*) ((wrapped)) || break ;;
      *)
        [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || break
        ;;
    esac
    i=$((i + 1))
  done
  ((i < ${#WD[@]})) || return 0
  NAME=${WD[i]##*/} CW=${WD[i]} NI=$i
}

# Succeeds when a word after the command word is $1 and a later one is merge.
pair_merges() {
  local seen=0 i
  for ((i = NI + 1; i < ${#WD[@]}; i++)); do
    if ((seen)) && [[ ${WD[i]} == merge ]]; then return 0; fi
    [[ ${WD[i]} == "$1" ]] && seen=1
  done
  return 1
}

# Succeeds when a word after the command word is merge.
has_merge() {
  local i
  for ((i = NI + 1; i < ${#WD[@]}; i++)); do
    [[ ${WD[i]} == merge ]] && return 0
  done
  return 1
}

# Reads the words after the command word as gh api's arguments, as the wrapper's
# read_call_args does, and sets API_WHAT to what the call merges, else leaves it
# empty. A GraphQL call reading its body from a file or stdin cannot be read, so
# it counts as a merge.
api_merges() {
  local i w prev="" method="" fields=0 endpoint=0 graphql=0 mutation=0 unread=0
  API_WHAT=""
  for ((i = NI + 1; i < ${#WD[@]}; i++)); do
    w=${WD[i]}
    case $prev in -X | --method) method=$w ;; esac
    case $w in
      --method=*) method=${w#--method=} ;;
      -X?*) method=${w#-X} ;;
      -f | -F | --field | --raw-field | --input | -f?* | -F?* | --field=* | --raw-field=* | --input=*) fields=1 ;;
      graphql | */graphql) graphql=1 ;;
    esac
    [[ $w == --input || $w == --input=* ]] && unread=1
    [[ $prev == -F || $prev == --field ]] && [[ $w =~ ^[^=]+=@ ]] && unread=1
    [[ $w =~ ^(--field=|-F)[^=]+=@ ]] && unread=1
    [[ $w =~ $MERGE_MUTATIONS ]] && mutation=1
    [[ $w =~ (^|/)repos/[^/]+/[^/]+/pulls/[^/]+/merge(-async)?/?(\?.*)?$ ]] && endpoint=1
    prev=$w
  done
  if ((endpoint)); then
    method=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
    if [[ -z $method ]]; then
      if ((fields)); then method=POST; else method=GET; fi
    fi
    if [[ $method != GET && $method != HEAD ]]; then
      API_WHAT="\`$CW api\` sends a $method request to a pull request's merge endpoint"
      return 0
    fi
  fi
  if ((graphql && mutation)); then
    API_WHAT="\`$CW api graphql\` sends a mutation that merges, auto-merges or enqueues a pull request"
  elif ((graphql && unread)); then
    API_WHAT="\`$CW api graphql\` reads its body from a file or stdin, which this guard cannot read for a merge"
  fi
}

# Queues the replacement of the command word of the current command by $1.
queue_word() {
  local t=${WT[NI]}
  GS+=("${S[t]}") GE+=("${E[t]}") GR+=("$1")
}

GS=() GE=() GR=()
CODE="" WHAT=""
for ((j = 0; j < NC; j++)); do
  words_of "$j"
  resolve
  what="" code="" repl=""
  case $NAME in
    gh)
      [[ $CW == */* ]] || continue
      code=path-gh-merge repl=gh
      if pair_merges pr; then
        what="\`$CW pr merge\` merges through a gh named by a path"
      elif pair_merges stack; then
        what="\`$CW stack merge\` merges through a gh named by a path"
      else
        api_merges
        what=$API_WHAT
      fi
      ;;
    gh-stack)
      has_merge || continue
      code=gh-stack-binary-merge repl="gh stack"
      what="\`$CW merge\` runs the gh-stack extension's merge, which calls the merge API itself"
      ;;
    *) continue ;;
  esac
  [[ -n $what ]] || continue
  queue_word "$repl"
  [[ -n $CODE ]] || CODE=$code
  case "; $WHAT;" in *"; $what;"*) ;; *) WHAT="${WHAT:+$WHAT; }$what" ;; esac
done
[[ -n $CODE ]] || exit 0

# Apply the edits right to left, so each leaves the offsets before it valid.
out=$CMD
for ((e = ${#GS[@]} - 1; e >= 0; e--)); do
  out=${out:0:GS[e]}${GR[e]}${out:GE[e]}
done

text="gh-merge-guard denied [$CODE]: $WHAT. A gh named by a path can skip the gh wrapper, which refuses a merge into main or master, and the gh-stack binary merges by calling the API itself. A merge into main or master is Brett's: he merges it himself, in the GitHub web UI.
next_step [rerun-with-plain-gh]: rerun with plain gh, so the wrapper checks the base:
$out
docs: $DOCS"

# shellcheck disable=SC2016  # jaq filter syntax; $text and friends are jaq variables
"$JQ" -n --arg text "$text" --arg code "$CODE" --arg what "$WHAT" '
  {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $text
    },
    systemMessage: "gh-merge-guard denied [\($code)]: \($what)"
  }'
