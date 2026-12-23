#!/usr/bin/env bash
# PreToolUse Bash hook: deny a command that submits a message file when its
# output is piped and a later step in the same command deletes or moves that
# file. The submissions are `git commit -F`, `sd-commit-doc <msg-file>`, and
# the gh pr, issue, and release subcommands that read a body or notes file.
#
# In `git commit --file f | tail -2 && trash f` the pipeline exits with tail's
# status, so trash runs even when the commit fails and the message is lost
# (docs/solutions/workflow-issues/chained-gate-and-commit-masks-failing-local-gate.md).
#
# The command is split the way the shell splits it, so quoted text, heredoc
# bodies, and comments never count. A submission is piped when its output
# reaches a `|` or `|&`, directly or through the group or command substitution
# around it. The later step is trash, trash-put, rm, or mv with an operand
# naming the submitted file, compared after quote removal, after expanding the
# variables the command assigns literally, and as a glob. `set -o pipefail`
# before the submission, with only `&&` from the pipe to that step, passes: its
# failure then reaches the step. A script inside `bash -c '...'` is one quoted
# word here and is not read.
#
# A deny names the reason (commit-status-masked-by-pipe), the piped submission,
# and a next_step (rerun-unpiped) carrying the command with the pipe removed.
#
# Protocol: exit 0 + JSON deny on stdout to block. Exit 0 + no output to allow.
# Exit 2 + JSON deny when the call cannot be checked: no JSON parser on PATH,
# or a failure inside this script.
set -euo pipefail

readonly GUARD=piped-commit-guard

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

readonly REASON=commit-status-masked-by-pipe
# shellcheck disable=SC2088  # shown to the agent as a path, never expanded
readonly DOCS='~/.claude/guides/git-and-github.md § "Authoring GitHub correspondence"'

INPUT=$(cat)

# Fast path: a denial needs both a submission and a pipe. `commit` is in the
# names git commit and sd-commit-doc, `gh` in gh's.
case "$INPUT" in *commit* | *gh*) ;; *) exit 0 ;; esac
case "$INPUT" in *'|'*) ;; *) exit 0 ;; esac
JQ=$(command -v jaq || command -v jq) \
  || block 'blocked [json-parser-missing]: neither jaq nor jq is on PATH, so this call could not be checked. It did not run; install jaq, then rerun it.\ndocs: ~/dotfiles/BOOTSTRAP.md § \"Install Packages from Brewfile\"\nnext_step [install-jaq]:\nbrew install jaq' \
    'blocked the call: neither jaq nor jq is installed (brew install jaq)'

CMD=$("$JQ" -r '.tool_input.command // ""' <<<"$INPUT")
[[ -n "$CMD" ]] || exit 0
CMD=$(printf '%s\n' "$CMD" | sed -e ':a' -e '/\\$/{N;s/\\\n//;ta' -e '}')

# One token per line: kind, start, end (0-based, exclusive), value. Kinds: W word
# (value with quotes removed), R redirection with its target, P pipe, L list
# operator, O group or substitution opener, C closer. A word glued to a `$(` or
# a backtick gets \001 in its value, since its expansion is unknown here.
#
# The One True AWK measures the whole string a substr is given, so reading a
# long command a character at a time through substr(s, i, 1) costs the square of
# its length there. win_at(p, k) is substr(s, p, k) read through a 256-byte
# window inside a 16 KB window of s, win_find(p, ch) is index(substr(s, p), ch)
# read the same way, and dup_len(p) is the length of the match of
# /^([0-9]+-?|-)/ at p.
# shellcheck disable=SC2016  # awk program; $0 and friends are awk's
TOKENIZE='
function emit(k, st, en, v) { gsub(/[\t\n]/, " ", v); printf "%s\t%d\t%d\t%s\n", k, st - 1, en - 1, v }
function word() { if (!have) { have = 1; wstart = i } }
function flush() {
  if (have) { if (rpend) { emit("R", rstart, i, ""); rpend = 0 } else emit("W", wstart, i, val) }
  have = 0; val = ""
}
function op(k, st, en, v) { flush(); if (rpend) { emit("R", rstart, ropend, ""); rpend = 0 } emit(k, st, en, v) }
function win_at(p, k,   b, t) {
  if (p < 1 || k < 0) return substr(s, p, k)
  if (p >= w_ib && p + k <= w_ie) return substr(w_in, p - w_ib + 1, k)
  if (k > 128) {
    if (p >= w_ob && p + k <= w_oe) return substr(w_out, p - w_ob + 1, k)
    return substr(s, p, k)
  }
  b = p < w_ib ? p + k - 224 : p - 32
  if (b < 1) b = 1
  if (b < w_ob || b + 256 > w_oe) {
    t = p < w_ob ? b - 12288 : b - 2048
    if (t < 1) t = 1
    w_ob = t; w_out = substr(s, t, 16384)
    w_oe = length(w_out) < 16384 ? 2147483647 : t + 16384
  }
  w_in = substr(w_out, b - w_ob + 1, 256); w_ib = b
  w_ie = length(w_in) < 256 ? 2147483647 : b + 256
  return substr(w_in, p - b + 1, k)
}
function win_find(p, ch,   w, r) {
  for (w = 64; ; w *= 2) {
    if ((r = index(win_at(p, w), ch))) return r
    if (p + w > n) return 0
  }
}
function dup_len(p,   k) {
  for (k = p; win_at(k, 1) ~ /[0-9]/; k++);
  if (win_at(k, 1) == "-") k++
  return k - p
}
function heredoc_bodies(   k, e, line) {
  for (k = 1; k <= nhd; k++)
    while (i < n) {
      e = win_find(i + 1, "\n"); line = e ? win_at(i + 1, e - 1) : win_at(i + 1, n - i)
      i += e ? e : length(line); sub(/^[ \t]+/, "", line)
      if (line == hd[k] || !e) break
    }
  nhd = 0
}
{ s = (NR == 1 ? $0 : s "\n" $0) }
END {
  n = length(s)
  for (i = 1; i <= n; i++) {
    c = win_at(i, 1); nx = win_at(i + 1, 1)
    if (c == "\047") { word(); j = win_find(i + 1, "\047"); if (!j) j = n - i + 1; val = val win_at(i + 1, j - 1); i += j; continue }
    if (c == "\"") {
      word()
      for (i++; i <= n; i++) { c = win_at(i, 1); if (c == "\\" && i < n) { i++; val = val win_at(i, 1); continue } if (c == "\"") break; val = val c }
      continue
    }
    if (c == "\\") { word(); if (i < n) { i++; val = val win_at(i, 1) } continue }
    if (c == "#" && !have) { while (i < n && win_at(i + 1, 1) != "\n") i++; continue }
    if (c == " " || c == "\t") { flush(); continue }
    if (c == "\n") { op("L", i, i + 1, "\n"); heredoc_bodies(); continue }
    if (c == ";") { op("L", i, i + 1, ";"); continue }
    if (c == "|") {
      if (nx == "|") op("L", i, i + 2, "||"); else op("P", i, i + (nx == "&" ? 2 : 1), "|")
      if (nx == "|" || nx == "&") i++
      continue
    }
    if (c == "&" && nx == "&") { op("L", i, i + 2, "&&"); i++; continue }
    if (c == "&" && nx == ">") { flush(); rstart = i; i++; if (win_at(i + 1, 1) == ">") i++; rpend = 1; ropend = i + 1; continue }
    if (c == "&") { op("L", i, i + 1, "&"); continue }
    if (c == "$" && nx == "{") { word(); j = win_find(i, "}"); if (!j) j = n - i + 1; val = val win_at(i, j); i += j - 1; continue }
    if (c == "$" && nx == "(" && win_at(i + 2, 1) == "(") {
      word(); val = val "\001"
      for (d = 0; i <= n; i++) { c = win_at(i, 1); if (c == "(") d++; if (c == ")" && --d == 0) break }
      continue
    }
    if (c == "$" && nx == "(") { if (have) val = val "\001"; op("O", i, i + 2, "$("); i++; continue }
    if (c == "`") { word(); val = val "\001"; j = win_find(i + 1, "`"); i += j ? j : n - i; continue }
    if (c == "(") { op("O", i, i + 1, "("); continue }
    if (c == ")") { op("C", i, i + 1, ")"); continue }
    if ((c == "<" || c == ">") && nx == "(") { op("O", i, i + 2, "("); i++; continue }
    if (c == "<" || c == ">") {
      if (have && val ~ /^[0-9]+$/) { rstart = wstart; have = 0; val = "" } else { flush(); rstart = i }
      if (c == "<" && nx == "<" && win_at(i + 2, 1) != "<") {
        for (i += 2; win_at(i, 1) ~ /[- \t]/; i++);
        q = win_at(i, 1); if (q == "\047" || q == "\"") i++; else q = ""
        for (d = ""; i <= n && (c = win_at(i, 1)) !~ (q != "" ? q : "[ \t\n;&|<>()]"); i++) d = d c
        hd[++nhd] = d; if (q == "") i--
        emit("R", rstart, i + 1, ""); continue
      }
      while (win_at(i + 1, 1) ~ /[<>|]/) i++
      if (win_at(i + 1, 1) == "&") {
        i++
        if ((j = dup_len(i + 1))) { i += j; emit("R", rstart, i + 1, ""); continue }
      }
      rpend = 1; ropend = i + 1; continue
    }
    word(); val = val c
  }
  flush(); if (rpend) emit("R", rstart, ropend, "")
}'

K=() S=() E=() V=()
while IFS=$'\t' read -r k st en v; do
  K+=("$k") S+=("$st") E+=("$en") V+=("$v")
done < <(printf '%s\n' "$CMD" | awk "$TOKENIZE")
T=${#K[@]}

# NK: token kinds with `{` and `}` in command position as O and C. AD: depth
# outside each token, so an opener and its closer share one depth. CF and CL
# hold each simple command's first and last token.
NK=() AD=() CF=() CL=()
depth=0 at_start=1 open=0
for ((t = 0; t < T; t++)); do
  k=${K[t]}
  if [[ $k == W && $at_start == 1 && (${V[t]} == "{" || ${V[t]} == "}") ]]; then
    if [[ ${V[t]} == "{" ]]; then k=O; else k=C; fi
  fi
  [[ $k == C ]] && depth=$((depth - 1))
  NK[t]=$k AD[t]=$depth
  [[ $k == O ]] && depth=$((depth + 1))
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

# Prints the index of the duration word of the timeout at WD[$1], past its
# options. -s and -k take their value from the next word unless it is attached.
timeout_duration() {
  local k=$(($1 + 1)) w rest c
  while ((k < ${#WD[@]})); do
    w=${WD[k]}
    case $w in
      --)
        k=$((k + 1))
        break
        ;;
      --signal | --kill-after) k=$((k + 1)) ;;
      --*) ;;
      -?*)
        rest=${w#-}
        while [[ -n $rest ]]; do
          c=${rest:0:1} rest=${rest:1}
          if [[ $c == [sk] ]]; then
            [[ -n $rest ]] || k=$((k + 1))
            break
          fi
        done
        ;;
      *) break ;;
    esac
    k=$((k + 1))
  done
  echo "$k"
}

# Sets NAME to the command's name and NI to its index in WD, past assignments,
# reserved words, and wrappers that run a later word as the command.
resolve() {
  local i=0 wrapped=0 w
  NAME="" NI=${#WD[@]}
  while ((i < ${#WD[@]})); do
    w=${WD[i]}
    case $w in
      if | then | elif | else | do | while | until | '!' | time | command | builtin | exec | nohup | sudo | env) wrapped=1 ;;
      timeout | gtimeout)
        wrapped=1
        i=$(timeout_duration "$i")
        ;;
      -*) ((wrapped)) || break ;;
      *)
        [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || break
        ;;
    esac
    i=$((i + 1))
  done
  ((i < ${#WD[@]})) || return 0
  NAME=${WD[i]##*/} NI=$i
}

AN=() AV=()
# Expands $NAME and ${NAME} from the literal assignments in AN/AV; an unknown
# variable stays as $NAME, so two spellings of one variable still compare equal.
expand() {
  local s=$1 out="" rest name val k
  while [[ $s == *'$'* ]]; do
    out+=${s%%\$*}
    rest=${s#*\$}
    if [[ $rest =~ ^\{([A-Za-z_][A-Za-z0-9_]*)\}(.*)$ || $rest =~ ^([A-Za-z_][A-Za-z0-9_]*)(.*)$ ]]; then
      name=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]} val="\$$name"
      for ((k = 0; k < ${#AN[@]}; k++)); do [[ ${AN[k]} == "$name" ]] && val=${AV[k]}; done
      out+=$val
    else
      out+='$'
    fi
    s=$rest
  done
  printf '%s' "$out$s"
}

# Prints the -F/--file path of a `git commit` whose arguments start at WD[$1].
message_file() {
  local i=$1 w rest c out=""
  while ((i < ${#WD[@]})); do
    w=${WD[i]}
    case $w in
      --) break ;;
      --file=*) out=${w#--file=} ;;
      --file)
        out=${WD[i + 1]:-}
        i=$((i + 1))
        ;;
      --message | --template | --author | --date | --reuse-message | --reedit-message | --fixup | --squash | --trailer | --cleanup | --pathspec-from-file) i=$((i + 1)) ;;
      --*) ;;
      -?*)
        rest=${w#-}
        while [[ -n $rest ]]; do
          c=${rest:0:1} rest=${rest:1}
          case $c in
            F)
              if [[ -n $rest ]]; then out=$rest; else
                out=${WD[i + 1]:-}
                i=$((i + 1))
              fi
              break
              ;;
            m | C | c | t)
              [[ -n $rest ]] || i=$((i + 1))
              break
              ;;
            S | u) break ;;
          esac
        done
        ;;
    esac
    i=$((i + 1))
  done
  [[ $out == - ]] || printf '%s' "$out"
}

# Prints the -F/--$2 path of a gh submission whose arguments start at WD[$1]:
# -F alone, with its value attached, or last in a bundle. No option value is
# skipped, since gh's -c is a flag where git's takes a commit.
body_file() {
  local i w out=""
  for ((i = $1; i < ${#WD[@]}; i++)); do
    w=${WD[i]}
    case $w in
      --) break ;;
      "--$2="*) out=${w#*=} ;;
      "--$2" | -F)
        out=${WD[i + 1]:-}
        i=$((i + 1))
        ;;
      -F=*) out=${w#-F=} ;;
      -F?*) out=${w#-F} ;;
      -[!-]*F)
        out=${WD[i + 1]:-}
        i=$((i + 1))
        ;;
    esac
  done
  [[ $out == - ]] || printf '%s' "$out"
}

# Sets MSG to the message file that command $1 submits, LABEL to what submits
# it, and NOUN to how the deny names its failure. Returns 1 when the command
# submits no file.
submission() {
  local i=$((NIS[$1] + 1)) ops=()
  MSG="" LABEL="" NOUN=""
  case ${NAMES[$1]} in
    git)
      while ((i < ${#WD[@]})); do
        case ${WD[i]} in
          -C | -c | --git-dir | --work-tree | --namespace | --super-prefix | --config-env) i=$((i + 2)) ;;
          -*) i=$((i + 1)) ;;
          *) break ;;
        esac
      done
      [[ ${WD[i]:-} == commit ]] || return 1
      MSG=$(message_file $((i + 1))) LABEL="git commit" NOUN="the commit"
      ;;
    sd-commit-doc)
      if [[ ${WD[i]:-} != -* ]]; then MSG=${WD[i]:-}; fi
      LABEL=sd-commit-doc
      ;;
    gh)
      while ((i < ${#WD[@]} && ${#ops[@]} < 2)); do
        case ${WD[i]} in
          -R | --repo) i=$((i + 1)) ;;
          -*) ;;
          *) ops+=("${WD[i]}") ;;
        esac
        i=$((i + 1))
      done
      LABEL="gh ${ops[*]:-}"
      case $LABEL in
        'gh pr create' | 'gh pr new' | 'gh pr edit' | 'gh pr comment' | 'gh pr review' | \
          'gh issue create' | 'gh issue new' | 'gh issue edit' | 'gh issue comment')
          MSG=$(body_file "$i" body-file)
          ;;
        'gh release create' | 'gh release new' | 'gh release edit') MSG=$(body_file "$i" notes-file) ;;
        *) return 1 ;;
      esac
      ;;
    *) return 1 ;;
  esac
  NOUN=${NOUN:-$LABEL}
  [[ -n $MSG ]]
}

# Prints the pipe that carries the output of the command ending at token $1:
# its own pipeline's, or that of a group or substitution enclosing it.
piped_at() {
  local t floor=${AD[$1]} ended=0
  for ((t = $1 + 1; t < T; t++)); do
    case ${NK[t]} in
      C) if ((AD[t] < floor)); then floor=${AD[t]} ended=0; fi ;;
      P) if ((AD[t] == floor && ended == 0)); then
        echo "$t"
        return 0
      fi ;;
      L) if ((AD[t] == floor)); then
        ((floor > 0)) || return 1
        ended=1
      fi ;;
    esac
  done
  return 1
}

# Prints the token that ends the pipeline holding pipe $1, or T at the end.
pipe_end() {
  local t
  for ((t = $1 + 1; t < T; t++)); do
    if [[ (${NK[t]} == C && ${AD[t]} -lt ${AD[$1]}) || (${NK[t]} == L && ${AD[t]} -eq ${AD[$1]}) ]]; then break; fi
  done
  echo "$t"
}

names_file() {
  [[ $1 == "$2" ]] && return 0
  [[ $1 != *$'\001'* && $2 != *$'\001'* ]] || return 1
  # shellcheck disable=SC2053  # the operand is a glob, as the shell would expand it
  [[ $2 == $1 ]]
}

# Pass 1: name each command, and keep the literal assignments and the pipefail
# setting in force at each one.
NAMES=() NIS=() PF=()
pipefail=0
for ((j = 0; j < NC; j++)); do
  words_of "$j"
  resolve
  NAMES[j]=$NAME NIS[j]=$NI PF[j]=$pipefail
  if [[ -z $NAME || $NAME == export ]]; then
    for ((i = 0; i < ${#WD[@]}; i++)); do
      if [[ ${WD[i]} =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
        name=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
        val=$(expand "$val")
        AN+=("$name") AV+=("$val")
      fi
    done
  elif [[ $NAME == set ]]; then
    for ((i = NI + 1; i < ${#WD[@]}; i++)); do
      [[ ${WD[i + 1]:-} == pipefail ]] || continue
      [[ ${WD[i]} =~ ^-[a-zA-Z]*o$ ]] && pipefail=1
      [[ ${WD[i]} =~ ^\+[a-zA-Z]*o$ ]] && pipefail=0
    done
  fi
done

# Pass 2: find a piped submission and a later step that removes its file.
found=0
for ((j = 0; j < NC; j++)); do
  words_of "$j"
  submission "$j" || continue
  msg=$(expand "$MSG")
  submit_tok=${WT[NIS[j]]}
  p=$(piped_at "${CL[j]}") || continue
  q=$(pipe_end "$p")
  for ((d = j + 1; d < NC; d++)); do
    ((CF[d] > p)) || continue
    case ${NAMES[d]} in trash | trash-put | rm | mv) ;; *) continue ;; esac
    words_of "$d"
    for ((i = NIS[d] + 1; i < ${#WD[@]}; i++)); do
      names_file "$(expand "${WD[i]}")" "$msg" || continue
      found=1
      break 3
    done
  done
done
((found)) || exit 0

if ((PF[j])); then
  only_and=1
  for ((t = q; t < CF[d]; t++)); do
    if [[ ${NK[t]} == L && ${V[t]} != '&&' ]]; then only_and=0; fi
  done
  ((only_and == 0)) || exit 0
fi

# Rebuild right to left, so each edit leaves the offsets before it valid:
# connectors from the pipeline to the step become &&, the pipe stages go, and so
# does a 2>&1 on the submission that only fed the pipe.
out=$CMD
for ((t = CF[d] - 1; t >= q; t--)); do
  [[ ${NK[t]} == L && ${AD[t]} -le ${AD[p]} ]] || continue
  case ${V[t]} in
    ';') rep=' &&' ;;
    ' ') rep=$' &&\n' ;;
    '||') rep='&&' ;;
    *) continue ;;
  esac
  out=${out:0:S[t]}$rep${out:E[t]}
done
qs=${#CMD}
((q < T)) && qs=${S[q]}
left=${out:0:S[p]} right=${out:qs}
left=${left%"${left##*[![:space:]]}"}
right=${right#"${right%%[![:space:]]*}"}
if [[ -z $right || $right == ')'* ]]; then out=$left$right; else out="$left $right"; fi
for ((t = p - 1; t >= CF[j]; t--)); do
  [[ ${NK[t]} == R && ${CMD:S[t]:E[t]-S[t]} == '2>&1' ]] || continue
  left=${out:0:S[t]}
  out=${left%"${left##*[![:space:]]}"}${out:E[t]}
done

offending=${CMD:S[submit_tok]:qs-S[submit_tok]}
offending=${offending%"${offending##*[![:space:]]}"}
last=pipe
for ((k = 0; k < NC; k++)); do
  if ((CF[k] > p && CF[k] < q)) && [[ -n ${NAMES[k]} ]]; then last=${NAMES[k]}; fi
done
step_tok=${WT[NIS[d]]}
step=${CMD:S[step_tok]:E[CL[d]]-S[step_tok]}

text="piped-commit-guard denied [$REASON]: \`$offending\` exits with the status of \`$last\`, not of $LABEL, so \`$step\` runs even when $NOUN fails and the message file is lost.
next_step [rerun-unpiped]: rerun with the commit unpiped, so the step after it waits on the commit's own status:
$out
docs: $DOCS"

# shellcheck disable=SC2016  # jaq filter syntax; $text and friends are jaq variables
"$JQ" -n --arg text "$text" --arg reason "$REASON" --arg offending "$offending" '
  {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $text
    },
    systemMessage: "piped-commit-guard denied [\($reason)]: \($offending)"
  }'
