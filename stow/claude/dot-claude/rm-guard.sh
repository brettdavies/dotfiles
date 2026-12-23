#!/usr/bin/env bash
# PreToolUse Bash hook: deny a command that deletes files for good, so they go
# to the trash instead, where they can be restored. The settings.json deny rules
# Bash(rm:*) and Bash(git rm:*) match the commands a call's line runs; a script
# that line hands to ssh or to another shell is one quoted word to them.
#
# Denied wherever the shell would run it as a command:
#   - rm, also written \rm, /bin/rm, r''m or $'\x72m', or run through command,
#     xargs, fd -x, or a wrapper (sudo, doas, env, timeout, gtimeout, nice,
#     nohup, exec, time, gtime, coproc, flock, setsid, noglob, busybox, stdbuf,
#     ionice, chrt, taskset, caffeinate, arch, chronic, unbuffer, runuser,
#     and zsh's nocorrect and -)
#   - a command word that a parameter expansion, a substitution whose output
#     the guard cannot work out, a brace group, a glob (zsh's included) or
#     zsh's =name can expand to rm or to a path ending in /rm: r$x, $x"m",
#     r${x}m, r$(:)m, r{m,}, /bin/r[m], /bin/r?, /bin/r(m), =rm; or to a name
#     in WALKED, a wrapper or command whose words the guard reads as a command,
#     or a cat, echo or printf whose output it reads: sud[o] rm x, gi[t] rm x,
#     bas[h] -c '...', =sudo rm x, ech[o] 'rm x' | bash. The guard does not
#     work out the expansion, so the command is not rebuilt.
#   - git rm
#   - find or gfind with -delete, or with -exec, -execdir, -ok or -okdir
#     running rm
# Read as commands too: the script of bash -c, sh -c, zsh -c and dash -c; the
# script one of those shells, or ssh, reads on stdin from a heredoc or a
# here-string, or from a cat heredoc, echo or printf piped into it; the script
# a shell or source reads from a process substitution; the remote command of
# ssh and its -o RemoteCommand; the arguments of eval; the string of env -S,
# flock -c, sg, su -c, runuser -c and watch; a trap's command; an alias's
# value; a function's body; the command git runs for submodule foreach,
# rebase --exec, bisect run and a ! alias; and the body of a $( ) or backtick
# substitution, quoted or not, inside ${...} and $(( )) as well, and in a
# heredoc body whose delimiter is unquoted. What a cat heredoc, echo or printf
# writes into a substitution is read in its place where it runs: as a
# command's name, among a find's words, or in a script handed on, as an
# argument, a here-string, or the output of a cat, echo or printf piped into a
# shell.
# Passed: trash, and text that only names rm: a quoted string, a search
# pattern, a heredoc body, a comment, a commit or PR body.
#
# Where the tokenizer loses track of the quoting, because a quote, a
# substitution, a ${...}, a (( )) or an array literal runs to the end of the
# text, or a heredoc's delimiter never comes, the rest of that text is searched
# as written for rm or git rm at the start of a command, and a hit is denied.
# A false deny costs the caller one rewrite to trash; a false pass is the
# failure the guard is here to stop.
#
# The guard reads the call's text and runs none of its programs, so these
# pass: a script a shell reads from a file (`bash x.sh`, `source x`), which the
# call can write before it runs it; what a program other than cat, echo or
# printf writes; a command word whose last part is only a value the shell
# takes as it runs (`$RM`, `${x:-rm}`, `$(<f)`), or whose value splits into
# words before the rest (`${x}foo` with x set to `rm `), since denying them
# would deny `"$EDITOR" f` and `$HOME/bin/tool`; and a program not named above
# that runs its arguments as a command (`parallel`, `tmux send-keys`,
# `docker exec`), since any program can.
# The parse starts only when the text holds rm or -delete, whole or in parts,
# or a lone r or m beside an expansion, so a command word that expands to rm
# with no such r or m passes unless the call holds rm elsewhere: a glob that
# stands for both letters (`/bin/??`, `/bin/[q-r][l-m]`), zsh's
# case-insensitive or approximate glob flags (`/bin/(#i)RM`), a glob
# qualifier's modifier (`/bin/rmdir(:s/dir//)`), and a glob read without case
# (zsh's NO_CASE_GLOB). So does a printf whose name is a glob, building rm
# from parts for a shell (`prin[t]f '%s%s x' r m | bash`).
#
# The tokenizer is pr-draft-guard.sh's, carried here so this guard deploys as
# one file. It differs in these ways:
#   - a $( ) or backtick body, quoted or not, comes out as an X token to scan,
#     and a quoted `)` inside it does not end it; there a \" does not end a
#     string, a quote with no partner is a literal, and a case pattern's `)`
#     does not end it
#   - a value keeps its newlines and tabs as \002 and \003, since a script word
#     needs them to split its commands
#   - a $'...' string is one quoted word with its escapes read as bash reads
#     them, and $"..." is a double-quoted one
#   - (( and $(( are arithmetic, with the substitutions in them scanned, unless
#     bash reads them as subshells; ${...} is read to its closing brace; and an
#     array literal stays inside its assignment word, with the substitutions in
#     it scanned
#   - a heredoc delimiter may be quoted in part or with a backslash, and only
#     <<- strips the tabs before the closing delimiter; each body comes out as
#     an H token, and a here-string's redirection carries its word
#   - each script is read as one record, since joining it line by line takes
#     seconds on a command of a megabyte, and the scripts found at one depth
#     share one awk run
#
# A deny names the reason (permanent-delete), each deletion, and a next_step:
# use-trash, with the command rebuilt with trash in place of each deletion when
# it can be, or ask-user for a git rm --cached or --dry-run, which deletes
# nothing on disk but is denied like every git rm.
#
# Protocol: exit 0 + JSON deny on stdout to block. Exit 0 + no output to allow.
# Exit 2 + JSON deny when the call cannot be checked: no JSON parser on PATH,
# or a failure inside this script.
if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  for b in /opt/homebrew/bin/bash /usr/local/bin/bash; do
    [ -x "$b" ] && exec "$b" "$0" "$@"
  done
  echo "ERROR: needs bash >= 4.4 (running $BASH_VERSION); install it with: brew install bash" >&2
  exit 1
fi
set -Eeuo pipefail

readonly GUARD=rm-guard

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

readonly REASON=permanent-delete
# shellcheck disable=SC2088  # shown to the agent as a path, never expanded
readonly DOCS='~/.claude/CLAUDE.md § "CLI tools"'
readonly BUILT="from a substitution's output"
# Stands in a script for a substitution's output the guard cannot work out;
# expands_to_walked reads it as any text.
readonly UNKNOWN='…'
# ssh's short options that take a value.
readonly SSH_VALUE=BbcDEeFIiJLlmOoPpQRSWw
# Every name the case arms in resolve(), check() and static_out() branch on,
# but rm and the grammar words no expansion can make (if, then, elif, else, do,
# while, until, !, {, function and zsh's nocorrect). tests/rm-guard.bats holds
# the two lists equal.
readonly -a WALKED=(builtin noglob busybox nohup setsid coproc flock command exec sudo env timeout gtimeout nice
  time gtime xargs stdbuf ionice chrt taskset caffeinate doas chronic unbuffer arch watch su runuser
  git bash sh zsh dash ssh eval trap sg source . alias find gfind fd fdfind cat echo printf -)
# A quote or backslash as the JSON payload writes it, and as the command does.
readonly QJ="('|\\\\\"|\\\\\\\\)" QC="[\"'\\\\]"
# An escape, in hex or octal, that spells one of the characters of rm and
# -delete; a printf whose output a substitution or any piped command reads,
# since the text cannot show whether that command is a shell, with the span to
# the pipe crossing ; and &, which a quoted format or a 2>&1 can hold; and a
# find with a substitution in it.
readonly ESCAPE='\\+([xuU]0*(7[24]|6[45cCdD]|2[dD])|0{0,2}(1(4[45]|5[45]|6[24])|55))'
readonly PRINTF_RUN='(\$\(|`|<\()[[:space:]]*printf|printf[^|]*\|'
readonly FIND_SUBST='find[^|;&]*(\$\(|`)'

# Whether text $1, whose quotes and backslashes match $2, can run a deletion
# that no word in it spells whole: rm or -delete split by quotes (a $'' or $""
# too) or backslashes, or by the edges of a substitution, whose output joins
# the text around it; an escape; a printf piped into any command or read by a
# substitution; a find built by a substitution; a lone r or m between the edge
# of a word and a brace, glob or parameter expansion, which can make the rest
# of rm, or after a parameter's name and a quote ($x"m"); or an r or m opening
# a brace sequence or bracket range ({r..r}, [r-r]). In the JSON, a newline or
# tab before the word is \n or \t.
spelled() {
  local q="(\\\$?$2)"
  local split="(^|[^[:alnum:]_.-]|\\\\[nt])$q*(r$q*m|-$q*d$q*e$q*l$q*e$q*t$q*e)$q*([^[:alnum:]_.-]|$)"
  local edge_r="r$2*[)\`\$]" edge_m="m$2*[)\`]|[)\`]$2*m"
  local glob="(^|[^[:alnum:]_.\$-]|\\\\[nt])$q*[rm]$q*[][{}*?^#~()\$]|([][{}*?^#~()]|\\\$[0-9@!\$-])$q*[rm]$q*([^[:alnum:]_./-]|$)"
  glob+="|[{[]$q*[rm]$q*(\\.\\.|-)|\\\$[A-Za-z_][A-Za-z0-9_]*$q+[rm]$q*([^[:alnum:]_./-]|$)"
  [[ $1 =~ $split || $1 =~ $ESCAPE || $1 =~ $PRINTF_RUN || $1 =~ $FIND_SUBST || $1 =~ $glob ]] \
    || [[ $1 =~ $edge_r && $1 =~ $edge_m ]]
}

INPUT=$(cat)

# Fast path: a deletion needs the word rm, or find's -delete, in the payload,
# whole or spelled in parts.
case $INPUT in
  *[![:alnum:]_.-]rm[![:alnum:]_.-]* | *\\[nt]rm[![:alnum:]_.-]*) ;;
  *[![:alnum:]_.-]-delete[![:alnum:]_.-]* | *\\[nt]-delete[![:alnum:]_.-]*) ;;
  *) spelled "$INPUT" "$QJ" || exit 0 ;;
esac
# A name the caller exports stays exported when the guard assigns it, a local
# included, and Linux refuses jq or awk an environment string over 128 KiB
# (E2BIG); bats-core/bats-action exports CMD, for one. Neither needs the
# caller's environment.
# shellcheck disable=SC2046  # exported names hold no spaces or glob characters
export -n $(compgen -e)
export LC_ALL
JQ=$(command -v jaq || command -v jq) \
  || block 'blocked [json-parser-missing]: neither jaq nor jq is on PATH, so this call could not be checked. It did not run; install jaq, then rerun it.\ndocs: ~/dotfiles/BOOTSTRAP.md § \"Install Packages from Brewfile\"\nnext_step [install-jaq]:\nbrew install jaq' \
    'blocked the call: neither jaq nor jq is installed (brew install jaq)'

CMD=$("$JQ" -r '.tool_input.command // ""' <<<"$INPUT")
# The \n or \t before the word can also be an escape inside a $'...' script.
spelled "$CMD" "$QC" || exit 0

# One token per line: kind, start, end (0-based, exclusive), value. Kinds: W word
# (value with quotes removed), R redirection with its target, P pipe, L list
# operator, O group or process substitution opener, C closer, X the body of a
# $( ) or backtick substitution. A word holding a substitution or an array
# literal gets \001 in its value, since its expansion is unknown here.
#
# The One True AWK measures the whole string a substr is given, so reading a
# long command a character at a time through substr(s, i, 1) costs the square of
# its length there. win_at(p, k) is substr(s, p, k) read through a 256-byte
# window inside a 16 KB window of s, win_find(p, ch) is index(substr(s, p), ch)
# read the same way, and dup_len(p) is the length of the match of
# /^([0-9]+-?|-)/ at p. Each script the run reads starts with the windows empty.
# shellcheck disable=SC2016  # awk program; $0 and friends are awk's
TOKENIZE='
function emit(k, st, en, v) { gsub(/\n/, "\002", v); gsub(/\t/, "\003", v); printf "%s\t%d\t%d\t%s\n", k, st - 1, en - 1, v }
function word() { if (!have) { have = 1; wstart = i } }
function flush() {
  if (have) { if (rpend) { emit("R", rstart, i, rhere ? "s" val : ""); rpend = 0; rhere = 0 } else emit("W", wstart, i, val) }
  have = 0; val = ""
}
function op(k, st, en, v) { flush(); if (rpend) { emit("R", rstart, ropend, ""); rpend = 0; rhere = 0 } emit(k, st, en, v) }
function lost(at) { if (!lostat || at < lostat) lostat = at }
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
# Reads the escape whose letter is at i in an ANSI-C quoted string as bash
# does, leaving i on its last character. A NUL ends the string. A character
# outside printable ASCII comes out as ?, since no name the guard looks for
# holds one.
function ansi(   ch, t, m) {
  ch = win_at(i, 1)
  if (ch == "n") return "\n"
  if (ch == "t") return "\t"
  if (ch == "\\" || ch == "\047" || ch == "\"" || ch == "?") return ch
  if (index("abeEfrv", ch)) return "?"
  if (ch == "c") { if (i < n) i++; return "?" }
  m = (ch == "x") ? 2 : ((ch == "u") ? 4 : ((ch == "U") ? 8 : 0))
  if (m) {
    if (!match(win_at(i + 1, m), /^[0-9A-Fa-f]+/)) return "\\" ch
    t = num(win_at(i + 1, RLENGTH), 16); i += RLENGTH
  } else if (ch ~ /[0-7]/) {
    match(win_at(i, 3), /^[0-7]+/); t = num(win_at(i, RLENGTH), 8); i += RLENGTH - 1
  } else return "\\" ch
  if (!t) cut = 1
  return (t > 31 && t < 127) ? sprintf("%c", t) : "?"
}
function num(d, b,   k, v) {
  for (k = 1; k <= length(d); k++) v = v * b + index("0123456789abcdef", tolower(substr(d, k, 1))) - 1
  return v
}
# The index of the ) that closes the ( before p, or 0.
function closing(p,   d, ch, j) {
  for (d = 1; p <= n; p++) {
    ch = win_at(p, 1)
    if (ch == "\\") { p++; continue }
    if ((ch == "\047" || ch == "\"") && (j = close_quote(p, ch))) { p = j; continue }
    if (ch == "(") d++
    else if (ch == ")" && --d == 0) return p
  }
  return 0
}
# Reads the (( at p as bash does: arithmetic when the ) closing its second (
# comes right before another ), with the substitutions in it scanned and i left
# on the last ); otherwise it opens a subshell, and 0 is returned with i unmoved.
function arith(p,   e) {
  e = closing(p + 2)
  if (!e) { lost(p); i = n; return 1 }
  if (win_at(e + 1, 1) != ")") return 0
  subs(p + 2, e, 1)
  i = e + 1
  return 1
}
# Emits the body of each substitution in s[a, b). Single quotes hide one only
# where q is set: a heredoc body has no quotes to bash.
function subs(a, b, q,   save, ch, j) {
  save = val
  for (i = a; i < b; i++) {
    ch = win_at(i, 1)
    if (ch == "\\") { i++; continue }
    if (q && ch == "\047" && (j = close_quote(i, ch))) { i = j; continue }
    if (ch == "`") { body(ch); continue }
    if (ch != "$") continue
    ch = win_at(i + 1, 1)
    if (ch == "(") { if (win_at(i + 2, 1) != "(" || !arith(i + 1)) body("$"); continue }
    if (ch == "{") brace()
  }
  val = save
}
# Reads the ${ at i to its }, emitting the substitutions in it, and adds its
# text to the word.
function brace(   st, d, dq, ch, j) {
  st = i
  for (i += 2; i <= n; i++) {
    ch = win_at(i, 1)
    if (ch == "\\") { i++; continue }
    if (ch == "\"") { dq = !dq; continue }
    if (!dq && ch == "\047" && (j = close_quote(i, ch))) { i = j; continue }
    if (ch == "`") { body(ch, dq); continue }
    if (ch == "$" && win_at(i + 1, 1) == "(") { if (win_at(i + 2, 1) != "(" || !arith(i + 1)) body("$"); continue }
    if (ch == "$" && win_at(i + 1, 1) == "{") { d++; i++; continue }
    if (!dq && ch == "}" && d-- == 0) break
  }
  if (i > n) { lost(st); i = n }
  val = val win_at(st, i - st + 1)
}
# An array literal holds words, so only the substitutions in it run.
function array_literal(   st, d, ch, j) {
  st = i
  for (d = 0; i <= n; i++) {
    ch = win_at(i, 1)
    if (ch == "\\") { i++; continue }
    if (ch == "\047" && (j = close_quote(i, ch))) { i = j; continue }
    if (ch == "`" || (ch == "$" && win_at(i + 1, 1) == "(" && win_at(i + 2, 1) != "(")) { body(ch); continue }
    if (ch == "(") d++
    if (ch == ")" && --d == 0) return
  }
  lost(st)
}
function close_quote(p, q,   ch) {
  for (p++; p <= n; p++) { ch = win_at(p, 1); if (ch == q) return p; if (ch == "\\" && q == "\"") p++ }
  return 0
}
# Whether the word at p starts a command in the body that starts at st.
function cmd_start(p, st,   k, c) {
  for (k = p - 1; k >= st && win_at(k, 1) ~ /[ \t]/; k--);
  if (k < st) return 1
  c = win_at(k, 1)
  if (c ~ /[;&|(\n{]/) return 1
  return (k - 3 >= st && win_at(k - 3, 4) ~ /^(then|else)$/) || (k - 1 >= st && win_at(k - 1, 2) == "do")
}
# A quote with no partner is taken as a literal: an apostrophe in a heredoc or
# comment inside the body is text to bash. The patterns of a case statement
# end in a ) that closes no (, so the body does not end there.
function body(open, dq,   st, j, d, ch, cs, win, pat, pd, ps) {
  val = val "\001"
  if (open == "`") {
    st = i + 1
    for (i = st; i <= n; i++) {
      ch = win_at(i, 1)
      if (ch == "\\") { i++; continue }
      if (ch == "`") break
    }
  }
  else {
    st = i + 2; d = 1
    for (i = st; i <= n; i++) {
      ch = win_at(i, 1)
      if (ch == "\\") { i++; continue }
      if (pat && ps) { if (ch ~ /[ \t\n]/) continue; ps = 0; if (ch == "(") continue }
      if ((ch == "\047" || ch == "\"") && (j = close_quote(i, ch))) { i = j; continue }
      if ((ch == "c" || ch == "e") && cmd_start(i, st)) {
        if (win_at(i, 5) ~ /^case[ \t\n]/) { cs++; win = 1; i += 3; continue }
        if (cs && win_at(i, 5) ~ /^esac([^A-Za-z0-9_]|$)/) { cs--; pat = 0; i += 3; continue }
      }
      if (win && ch == "i" && win_at(i - 1, 4) ~ /^[ \t\n]in[ \t\n]$/) { win = 0; pat = 1; ps = 1; pd = 0; i++; continue }
      if (pat) {
        if (ch == "(") pd++
        else if (ch == ")" && pd-- == 0) pat = 0
        continue
      }
      if (cs && ch == ";" && win_at(i + 1, 1) ~ /[;&]/) { i++; if (win_at(i + 1, 1) == "&") i++; pat = 1; ps = 1; pd = 0; continue }
      if (ch == "(") d++
      if (ch == ")" && --d == 0) break
    }
  }
  if (i > n) lost(st)
  emit("X", st, i, open == "`" ? unescape_bq(win_at(st, i - st), dq) : win_at(st, i - st))
}
# Reads backtick body b as the shell runs it: a backslash before $, ` or \, or
# before " when dq says the substitution sits in double quotes, is removed, so
# an escaped backtick opens a substitution nested in it.
function unescape_bq(b, dq,   k, c, v) {
  while ((k = index(b, "\\"))) {
    c = substr(b, k + 1, 1)
    v = v substr(b, 1, k - 1) (c == "`" || c == "$" || c == "\\" || (dq && c == "\"") ? c : "\\" c)
    b = substr(b, k + 2)
  }
  return v b
}
# Splits s from p at every character that can end or open a command, and emits
# a Z token for each piece that starts with rm or git rm.
function raw_scan(p,   m, k, F, seg, st) {
  m = split(substr(s, p), F, /[;&|({!`\n]/)
  for (k = 1; k <= m; k++) {
    if (F[k] ~ /^[ \t]*(\\|[^ \t<>]*\/)?(rm|git[ \t]+rm)([ \t]|$)/) {
      st = p + match(F[k], /[^ \t]/) - 1
      seg = F[k]; sub(/^[ \t]+/, "", seg); sub(/[ \t]+$/, "", seg)
      emit("Z", st, st + length(seg), seg)
    }
    p += length(F[k]) + 1
  }
}
# Emits an H token for each pending heredoc body, named as its << was, and the
# substitutions in a body whose delimiter is unquoted, which bash expands.
function heredoc_bodies(   k, m, p, L, line, st, bs, be, found, save) {
  st = i + 1
  m = split(substr(s, i + 1), L, "\n"); p = 1
  for (k = 1; k <= nhd; k++) {
    found = 0; bs = i + 1
    for (; p <= m; p++) {
      be = i + 1; i += length(L[p]) + 1; line = L[p]
      if (hs[k]) sub(/^\t+/, "", line)
      if (line == hd[k]) { p++; found = 1; break }
    }
    if (!found) { lost(st); be = n + 1 }
    emit("H", bs, be, "h" hn[k])
    if (!hq[k]) { save = i; subs(bs, be, 0); i = save }
  }
  if (i > n) i = n
  nhd = 0
}
# One record per script, each opened in the output by a line holding \004.
BEGIN { RS = "\004" }
{
  s = $0; n = length(s); have = 0; val = ""; rpend = 0; rhere = 0; nhd = 0; nh = 0; lostat = 0
  w_ib = 0; w_ie = 0; w_ob = 0; w_oe = 0
  print "\004"
  for (i = 1; i <= n; i++) {
    c = win_at(i, 1); nx = win_at(i + 1, 1)
    if (c == "\047") { word(); j = win_find(i + 1, "\047"); if (!j) { lost(i); j = n - i + 1 } val = val win_at(i + 1, j - 1); i += j; continue }
    if (c == "\"") {
      word(); qs = i
      for (i++; i <= n; i++) {
        c = win_at(i, 1)
        if (c == "\\" && i < n) { i++; val = val win_at(i, 1); continue }
        if (c == "\"") break
        if (c == "`" || (c == "$" && win_at(i + 1, 1) == "(" && win_at(i + 2, 1) != "(")) { body(c, 1); continue }
        val = val c
      }
      if (i > n) lost(qs)
      continue
    }
    if (c == "\\") { if (nx == "\n") { i++; continue } word(); if (i < n) { i++; val = val win_at(i, 1) } continue }
    if (c == "#" && !have) { while (i < n && win_at(i + 1, 1) != "\n") i++; continue }
    if (c == " " || c == "\t") { flush(); continue }
    if (c == "\n") { op("L", i, i + 1, "\n"); if (nhd) heredoc_bodies(); continue }
    if (c == ";") { op("L", i, i + 1, ";"); continue }
    if (c == "|") {
      if (nx == "|") op("L", i, i + 2, "||"); else op("P", i, i + (nx == "&" ? 2 : 1), "|")
      if (nx == "|" || nx == "&") i++
      continue
    }
    if (c == "&" && nx == "&") { op("L", i, i + 2, "&&"); i++; continue }
    if (c == "&" && nx == ">") { flush(); rstart = i; i++; if (win_at(i + 1, 1) == ">") i++; rpend = 1; ropend = i + 1; continue }
    if (c == "&") { op("L", i, i + 1, "&"); continue }
    if (c == "$" && nx == "\047") {
      word(); qs = i; cut = 0
      for (i += 2; i <= n; i++) {
        c = win_at(i, 1)
        if (c == "\\" && i < n) { i++; c = ansi(); if (!cut) val = val c; continue }
        if (c == "\047") break
        if (!cut) val = val c
      }
      if (i > n) lost(qs)
      continue
    }
    if (c == "$" && nx == "\"") continue
    if (c == "$" && nx == "{") { word(); brace(); continue }
    if (c == "$" && nx == "(" && win_at(i + 2, 1) == "(") { word(); val = val "\001"; if (!arith(i + 1)) body(c); continue }
    if (c == "$" && nx == "(") { word(); body(c); continue }
    if (c == "`") { word(); body(c); continue }
    if (c == "(" && have && val ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=$/) { val = val "\001"; array_literal(); continue }
    if (c == "(" && nx == "(") { flush(); if (arith(i)) { val = ""; continue } op("O", i, i + 1, "("); continue }
    if (c == "(") { op("O", i, i + 1, "("); continue }
    if (c == ")") { op("C", i, i + 1, ")"); continue }
    if ((c == "<" || c == ">") && nx == "(") { op("O", i, i + 2, "("); i++; continue }
    if (c == "<" || c == ">") {
      if (have && val ~ /^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})$/) { rstart = wstart; have = 0; val = "" } else { flush(); rstart = i }
      if (c == "<" && nx == "<" && win_at(i + 2, 1) != "<") {
        strip = win_at(i + 2, 1) == "-"
        for (i += 2; win_at(i, 1) ~ /[- \t]/; i++);
        d = ""; q = ""; dq = 0
        for (; i <= n; i++) {
          c = win_at(i, 1)
          if (q != "") { if (c == q) q = ""; else d = d c; continue }
          if (c == "\047" || c == "\"") { q = c; dq = 1; continue }
          if (c == "\\") { i++; d = d win_at(i, 1); dq = 1; continue }
          if (c ~ /[ \t\n;&|<>()]/) break
          d = d c
        }
        hd[++nhd] = d; hs[nhd] = strip; hq[nhd] = dq; hn[nhd] = ++nh; i--
        emit("R", rstart, i + 1, "h" nh); continue
      }
      here = c == "<" && nx == "<"
      while (win_at(i + 1, 1) ~ /[<>|]/) i++
      if (win_at(i + 1, 1) == "&") {
        i++
        if ((j = dup_len(i + 1))) { i += j; emit("R", rstart, i + 1, ""); continue }
      }
      rpend = 1; ropend = i + 1; rhere = here; continue
    }
    word(); val = val c
  }
  flush(); if (rpend) emit("R", rstart, ropend, "")
  if (lostat) raw_scan(lostat)
}'

# The scripts to scan: text, its offset in CMD (-1 when it is not a verbatim
# slice of CMD, so no edit can be placed in it), and where it runs.
QT=("$CMD") QB=(0) QX=("")
# For a queued substitution body whose output a shell reads: the text it runs,
# with \006 where the output goes, and where that text runs.
QO=() QL=()
# Each deletion: kind (rm, git-rm, find-delete, keep), its words, where it runs.
OK=() OT=() OX=()
# Each edit of CMD that puts trash in place of a deletion: start, end, text.
ES=() EE=() ER=()
UNBUILT=0
# The letter and value of each short option skip_opts passes over that takes one.
OPTL=() OPTV=()
# Offsets in CMD of the deletions found as written, so a text and a body inside
# it that both lose track report each one once.
RAW_AT=" "

# Queues text $1, found at offset $2 of the text being scanned, with context $3.
# A \001, where a substitution's output went in a word's value, becomes
# UNKNOWN, and the text is then no slice of CMD.
queue() {
  local text=${1//$'\002'/$'\n'} base=-1
  text=${text//$'\003'/$'\t'}
  if ((BASE >= 0 && $2 >= 0)); then base=$((BASE + $2)); fi
  if [[ $text == *$'\001'* ]]; then text=${text//$'\001'/$UNKNOWN} base=-1; fi
  QT+=("$text") QB+=("$base") QX+=("$3")
}

# Queues the words WD[$1..$2] as the script that $3 runs: one word as its value,
# several joined by spaces, as ssh and eval join them.
queue_words() {
  local k t1=${WT[$1]} t2=${WT[$2]} text="" raw from to
  for ((k = $1; k <= $2; k++)); do
    if ((k > $1)); then text+=" "; fi
    text+=${WD[k]}
  done
  text=${text//$'\002'/$'\n'} text=${text//$'\003'/$'\t'}
  raw=${TX:S[t1]:E[t2]-S[t1]}
  text_at "$text" "$raw" "${S[t1]}"
  queue "$text" "$HA" "${CTX:+$CTX, }inside $3"
  if [[ $text == *$'\001'* ]]; then
    from=${S[t1]} to=${E[t2]}
    if (($1 == $2)) && [[ $raw == \"*\" ]]; then from=$((from + 1)) to=$((to - 1)); fi
    splice "$t1" "$t2" "$from" "$to" "${CTX:+$CTX, }inside $3"
  fi
}

# Sets HA to the offset in TX of text $1, which raw text $2 at offset $3 spells
# as it is or inside one pair of quotes; -1 when it spells it any other way.
text_at() {
  HA=$3
  if [[ $2 == "'$1'" || $2 == "\"$1\"" ]]; then
    HA=$(($3 + 1))
  elif [[ $2 != "$1" ]]; then
    HA=-1
  fi
}

# Has the first substitution in word tokens $1..$2 queue, once its body is
# read, TX[$3..$4) with the substitution's output in its place, as the text
# that $5 names runs. The next substitution is read from that text in turn,
# so each one is spliced once.
splice() {
  local t=$1 a
  while ((t > 0)) && [[ ${K[t - 1]} == X ]]; do t=$((t - 1)); done
  for (( ; t <= $2; t++)); do
    if [[ ${K[t]} != X ]]; then continue; fi
    a=$((S[t] - 2))
    if [[ ${TX:S[t]-1:1} == '`' ]]; then a=$((S[t] - 1)); fi
    QO[XQ[t]]=${TX:$3:a-$3}$'\006'${TX:E[t]+1:$4-E[t]-1} QL[XQ[t]]=$5
    return 0
  done
}

# Queues template QO[$1] with what script $1 writes in place of its \006, or
# with UNKNOWN when that is not known here. A template that is the output
# alone, written by one command as a slice of TX, keeps its offset.
spliced() {
  local c out="" at=-1 tpl=${QO[$1]}
  for ((c = 0; c < ${#CF[@]}; c++)); do
    if ! static_out "$c"; then
      OA=-1 out=$UNKNOWN
      break
    fi
    out+=$OUT
  done
  if ((${#CF[@]} == 1)) && [[ $tpl == $'\006' ]]; then
    at=$OA
  else
    while [[ $out == *$'\n' ]]; do out=${out%$'\n'}; done
  fi
  queue "${tpl%%$'\006'*}$out${tpl#*$'\006'}" "$at" "${QL[$1]}"
}

# Sets BCTX to the context of a command read with a substitution's output in
# place, named once however many substitutions that took.
built_context() {
  BCTX=${CTX:+$CTX, }$BUILT
  if [[ $CTX == *"$BUILT" ]]; then BCTX=$CTX; fi
}

# Splits each queued script from $1 on into tokens in one awk run, and sets
# T_FROM and T_TO to the range of script p's tokens in TK, TS, TE and TV. A
# \004 in a script, which the run uses to part them, is read as \005.
tokenize_batch() {
  local p k st en v tokens input=""
  for ((p = $1; p < ${#QT[@]}; p++)); do
    if [[ ${QT[p]} == *$'\004'* ]]; then
      input+=${QT[p]//$'\004'/$'\005'}$'\004'
    else
      input+=${QT[p]}$'\004'
    fi
  done
  tokens=$(printf '%s' "$input" | awk "$TOKENIZE")
  p=$(($1 - 1))
  TK=() TS=() TE=() TV=() T_FROM=() T_TO=()
  while IFS=$'\t' read -r k st en v; do
    if [[ $k == $'\004' ]]; then
      p=$((p + 1))
      T_FROM[p]=${#TK[@]}
      T_TO[p]=${#TK[@]}
      continue
    fi
    TK+=("$k") TS+=("$st") TE+=("$en") TV+=("$v")
    T_TO[p]=${#TK[@]}
  done <<<"$tokens"
}

# Drops the last simple command found.
pop_command() {
  CF=("${CF[@]:0:${#CF[@]}-1}")
  CL=("${CL[@]:0:${#CF[@]}}")
  PF=("${PF[@]:0:${#CF[@]}}")
}

# Loads script $1's tokens into K, S, E and V, queues the substitution bodies
# in it with XQ holding each X token's place in the queue, and sets CF and CL to each simple command's first and last token, PF
# to the command piped into each one or -1, and HS and HE to where each
# heredoc body starts and ends. A case pattern, a `)` that closes no group,
# and a function's name are no command.
tokenize() {
  local k t from=${T_FROM[$1]} len=$((T_TO[$1] - T_FROM[$1])) open=0 at_start=1 depth=0 pipe=-1 incase=0 pat=0 ps=0 want=0 xat
  K=("${TK[@]:from:len}") S=("${TS[@]:from:len}") E=("${TE[@]:from:len}") V=("${TV[@]:from:len}")
  CF=() CL=() PF=() HS=() HE=() XQ=()
  for ((t = 0; t < ${#K[@]}; t++)); do
    k=${K[t]}
    case $k in
      X)
        XQ[t]=${#QT[@]} xat=${S[t]}
        # A backtick body the tokenizer unescaped is no longer a slice of TX.
        if ((${#V[t]} != E[t] - S[t])); then xat=-1; fi
        queue "${V[t]}" "$xat" "$CTX"
        continue
        ;;
      Z)
        raw_hit "$t"
        continue
        ;;
      H)
        HS[${V[t]#h}]=${S[t]}
        HE[${V[t]#h}]=${E[t]}
        continue
        ;;
    esac
    if ((pat)); then
      if [[ $k == W && ${V[t]} == "esac" && $ps == 1 ]]; then
        pat=0 incase=$((incase - 1)) at_start=0
      elif [[ $k == C ]]; then
        pat=0 at_start=1
      elif [[ $k != L ]]; then
        ps=0
      fi
      open=0 pipe=-1
      continue
    fi
    if [[ $k == W && $at_start == 1 && (${V[t]} == "{" || ${V[t]} == "}") ]]; then
      if [[ ${V[t]} == "{" ]]; then k=O; else k=C; fi
    fi
    K[t]=$k
    case $k in
      O)
        if [[ ${V[t]} == '(' && ${K[t + 1]:-} == C ]] && ((open)) && ((CF[${#CF[@]} - 1] == t - 1)); then
          pop_command
          t=$((t + 1)) open=0 at_start=1 pipe=-1
          continue
        fi
        depth=$((depth + 1)) open=0 at_start=1 pipe=-1
        ;;
      C)
        if ((depth > 0)); then
          depth=$((depth - 1))
        elif ((open)); then
          pop_command
        fi
        open=0 at_start=1 pipe=-1
        ;;
      W | R)
        if ((open == 0)); then
          CF+=("$t") PF+=("$pipe")
          open=1 pipe=-1
        fi
        CL[${#CF[@]} - 1]=$t
        if [[ $k == W ]]; then
          if [[ $at_start == 1 && ${V[t]} == case ]]; then
            incase=$((incase + 1)) want=2
          elif ((want == 2)); then
            want=1
          elif ((want == 1)); then
            want=0
            if [[ ${V[t]} == in ]]; then pat=1 ps=1 open=0; fi
          elif [[ $at_start == 1 && ${V[t]} == "esac" ]] && ((incase)); then
            incase=$((incase - 1))
          fi
          at_start=0
        fi
        ;;
      P)
        pipe=-1
        if ((open)); then pipe=$((${#CF[@]} - 1)); fi
        open=0 at_start=1
        ;;
      L)
        if ((incase)) && [[ ${V[t]} == ';' && ${K[t + 1]:-} == L && ${S[t + 1]:-} == "${E[t]}" && (${V[t + 1]:-} == ';' || ${V[t + 1]:-} == '&') ]]; then
          t=$((t + 1)) pat=1 ps=1
          if [[ ${V[t]} == ';' && ${K[t + 1]:-} == L && ${V[t + 1]:-} == '&' && ${S[t + 1]:-} == "${E[t]}" ]]; then t=$((t + 1)); fi
        fi
        open=0 at_start=1 pipe=-1
        ;;
      *) open=0 at_start=1 pipe=-1 ;;
    esac
  done
}

# Sets WD to the word values of command $1 and WT to their token indexes.
words_of() {
  local t
  WD=() WT=()
  for ((t = CF[$1]; t <= CL[$1]; t++)); do
    if [[ ${K[t]} == W ]]; then
      WD+=("${V[t]}")
      WT+=("$t")
    fi
  done
}

# Advances I past the options in WD[I..END): a long name listed in $1, or a
# bundle of short options ending on a letter in $2, takes the next word as its
# value. A -- is passed over and ends the options.
skip_opts() {
  local w rest c
  while ((I < END)); do
    w=${WD[I]}
    case $w in
      --)
        I=$((I + 1))
        return 0
        ;;
      --*=*) ;;
      --?*) if [[ $1 == *" $w "* ]]; then I=$((I + 1)); fi ;;
      -?*)
        rest=${w#-}
        while [[ -n $rest ]]; do
          c=${rest:0:1} rest=${rest:1}
          if [[ -n $2 && $2 == *"$c"* ]]; then
            if [[ -z $rest ]]; then
              I=$((I + 1))
              rest=${WD[I]:-}
            fi
            OPTL+=("$c") OPTV+=("$rest")
            break
          fi
        done
        ;;
      *) return 0 ;;
    esac
    I=$((I + 1))
  done
}

# Sets NI to the index of the command that WD[I..END) runs, past assignments,
# reserved words, and wrappers that run the words after them as a command; NI
# is END when it runs none, as for `command -v rm`.
resolve() {
  local w k
  NI=$END
  while ((I < END)); do
    w=${WD[I]}
    I=$((I + 1))
    # A reserved word before a ( opens a group in bash.
    if [[ ! $w =~ ^(if|then|elif|else|do|while|until|!|\{|time|coproc)$|^[A-Za-z_][A-Za-z0-9_]*\+?= ]] \
      && expands_to_walked $((I - 1)); then
      NI=$((I - 1))
      return 0
    fi
    case ${w##*/} in
      if | then | elif | else | do | while | until | '!' | '{' | builtin | noglob | busybox | nocorrect | -) ;;
      nohup | setsid) skip_opts '' '' ;;
      function) I=$((I + 1)) ;;
      coproc) if [[ ${WD[I + 1]:-} == '{' ]]; then I=$((I + 1)); fi ;;
      flock)
        skip_opts ' --timeout --wait --conflict-exit-code ' wE
        I=$((I + 1))
        case ${WD[I]:-} in
          -c | --command)
            if ((I + 1 < END)); then queue_words $((I + 1)) $((I + 1)) 'flock -c'; fi
            return 0
            ;;
        esac
        ;;
      command)
        for ((k = I; k < END; k++)); do
          case ${WD[k]} in
            -*[vV]*) return 0 ;;
            -?*) ;;
            *) break ;;
          esac
        done
        skip_opts '' ''
        ;;
      exec) skip_opts '' a ;;
      sudo) skip_opts ' --user --group --prompt --close-from --chdir --role --type --other-user --command-timeout ' ugpCDrRtTU ;;
      env)
        if env_split; then return 0; fi
        skip_opts ' --unset --chdir --split-string ' uCS
        ;;
      timeout | gtimeout)
        skip_opts ' --signal --kill-after ' sk
        I=$((I + 1))
        ;;
      nice) skip_opts ' --adjustment ' n ;;
      time | gtime) skip_opts ' --format --output ' fo ;;
      xargs) skip_opts ' --arg-file --delimiter --max-args --max-procs --max-chars --process-slot-var ' adEIJLnPRSs ;;
      stdbuf) skip_opts ' --input --output --error ' ioe ;;
      ionice) skip_opts ' --class --classdata --pid --pgid --uid ' cnpPu ;;
      chrt | taskset)
        skip_opts ' --sched-runtime --sched-period --sched-deadline ' TPD
        I=$((I + 1))
        ;;
      caffeinate) skip_opts '' tw ;;
      doas) skip_opts '' Cu ;;
      chronic | unbuffer) skip_opts '' '' ;;
      arch)
        while ((I < END)) && [[ ${WD[I]} == -?* ]]; do
          if [[ ${WD[I]} == -[ed] ]]; then I=$((I + 1)); fi
          I=$((I + 1))
        done
        ;;
      watch)
        skip_opts ' --interval --equexit ' nq
        if ((I < END)); then queue_words "$I" $((END - 1)) watch; fi
        return 0
        ;;
      su | runuser)
        if command_opt "${w##*/} -c" || [[ ${w##*/} == su ]]; then return 0; fi
        skip_opts ' --user --group --supp-group --shell --whitelist-environment ' ugGsw
        ;;
      *)
        if [[ ! $w =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]]; then
          NI=$((I - 1))
          return 0
        fi
        ;;
    esac
  done
}

# Queues the word after a -c or --command in WD[I..END) as the script $1 runs;
# returns 1 when there is none.
command_opt() {
  local k
  for ((k = I; k < END; k++)); do
    case ${WD[k]} in
      -c | --command)
        if ((k + 1 < END)); then queue_words $((k + 1)) $((k + 1)) "$1"; fi
        return 0
        ;;
      --command=*)
        queue "${WD[k]#*=}" -1 "${CTX:+$CTX, }inside $1"
        return 0
        ;;
    esac
  done
  return 1
}

# Records the rm or git rm that Z token $1 found as written; it is never rebuilt.
raw_hit() {
  local text=${TX:S[$1]:E[$1]-S[$1]} kind=rm
  if ((BASE >= 0)); then
    if [[ $RAW_AT == *" $((BASE + S[$1])) "* ]]; then return 0; fi
    RAW_AT+="$((BASE + S[$1])) "
  fi
  if [[ $text == git* ]]; then kind='git-rm'; fi
  OK+=("$kind") OT+=("$text") OX+=("${CTX:+$CTX, }past where the guard lost track of the quoting")
  UNBUILT=1
}

# Records a deletion of kind $1 shown as WD[$2..$3), and an edit putting $6 in
# place of WD[$4..$5] when $4 is given and TX is a verbatim slice of CMD.
offend() {
  local from=${WT[$2]} to=${WT[$3 - 1]}
  OK+=("$1") OT+=("${TX:S[from]:E[to]-S[from]}") OX+=("$CTX")
  if [[ $1 == keep ]]; then return 0; fi
  if [[ -n ${4:-} ]] && ((BASE >= 0)); then
    from=${WT[$4]} to=${WT[$5]}
    ES+=($((BASE + S[from]))) EE+=($((BASE + E[to]))) ER+=("$6")
  else
    UNBUILT=1
  fi
}

# Records the rm at WD[$1], whose arguments end before WD[$2]. The rebuild
# puts trash in place of rm and drops each option with the blank before it, so
# a redirection among them stays.
rm_at() {
  local j last=$1 from
  for ((j = $1 + 1; j < $2; j++)); do
    case ${WD[j]} in
      -?*) if [[ ${WD[j]} == -- ]]; then break; fi ;;
      *) break ;;
    esac
    last=$j
  done
  offend rm "$1" "$2" "$1" "$1" trash
  if ((BASE < 0)); then return 0; fi
  for ((j = $1 + 1; j <= last; j++)); do
    from=$((WT[j] - 1))
    while [[ ${K[from]} == X ]]; do from=$((from - 1)); done
    ES+=($((BASE + E[from]))) EE+=($((BASE + E[WT[j]]))) ER+=("")
  done
}

# Records a git rm in the git command at WD[$1..$2), and reads the commands
# git runs for it: an alias's shell command, and those git_script finds. git
# reads its options after the paths too. A git option before rm, such as -C,
# changes what its paths name, so that command is not rebuilt.
git_rm() {
  local i=$(($1 + 1)) j last global=0 keep=0 build=1 paths=0
  while ((i < $2)); do
    case ${WD[i]} in
      -c)
        if [[ ${WD[i + 1]:-} == alias.*=!* ]]; then queue "${WD[i + 1]#*=!}" -1 "${CTX:+$CTX, }inside a git alias"; fi
        i=$((i + 2))
        ;;
      -C | --git-dir | --work-tree | --namespace | --super-prefix | --config-env | --attr-source) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
    global=1
  done
  case ${WD[i]:-} in
    rm) ;;
    submodule | rebase | bisect)
      git_script "$i" "$2"
      return 0
      ;;
    *) return 0 ;;
  esac
  last=$i
  for ((j = i + 1; j < $2; j++)); do
    case ${WD[j]} in
      --) break ;;
      --cached | --dry-run) keep=1 ;;
      --pathspec-from-file*) build=0 ;;
      --?*) ;;
      -*n*) keep=1 ;;
      -?*) ;;
      *) paths=1 ;;
    esac
    if ((! paths)); then last=$j; fi
  done
  if ((keep)); then
    offend keep "$1" "$2"
  elif ((build && ! global)); then
    offend git-rm "$1" "$2" "$1" "$last" trash
  else
    offend git-rm "$1" "$2"
  fi
}

# Queues or checks the command that git subcommand WD[$1], in the git command
# ending before WD[$2], runs: submodule foreach's, rebase --exec's, and bisect
# run's.
git_script() {
  local i=$(($1 + 1))
  case ${WD[$1]} in
    submodule)
      if [[ ${WD[i]:-} != foreach ]]; then return 0; fi
      for ((i++; i < $2; i++)); do
        if [[ ${WD[i]} != -* ]]; then break; fi
      done
      if ((i < $2)); then queue_words "$i" $(($2 - 1)) 'git submodule foreach'; fi
      ;;
    rebase)
      for (( ; i < $2; i++)); do
        case ${WD[i]} in
          -x | --exec) if ((i + 1 < $2)); then queue_words $((i + 1)) $((i + 1)) 'git rebase --exec'; fi ;;
          --exec=*) queue "${WD[i]#*=}" -1 "${CTX:+$CTX, }inside git rebase --exec" ;;
        esac
      done
      ;;
    bisect) if [[ ${WD[i]:-} == run ]] && ((i + 1 < $2)); then check $((i + 1)) "$2"; fi ;;
  esac
}

# Queues the script of the shell at WD[$1..$2): its -c script, or with -s or no
# script file, the one it reads on stdin.
shell_script() {
  local i=$(($1 + 1)) c=0 stdin=0 w
  while ((i < $2)); do
    w=${WD[i]}
    case $w in
      - | --)
        i=$((i + 1))
        break
        ;;
      --rcfile | --init-file) i=$((i + 1)) ;;
      --*) ;;
      [-+]?*)
        if [[ $w == ?*c* ]]; then c=1; fi
        if [[ $w == -*s* ]]; then stdin=1; fi
        if [[ $w == *[oO] ]]; then i=$((i + 1)); fi
        ;;
      *) break ;;
    esac
    i=$((i + 1))
  done
  if ((c)); then
    if ((i < $2)); then queue_words "$i" "$i" "${WD[$1]##*/} -c"; fi
  elif ((stdin || i >= $2)); then
    stdin_script "${WD[$1]##*/}"
  fi
}

# Queues the remote command of the ssh at WD[$1..$2), the one an -o
# RemoteCommand sets, and the script the remote shell reads on stdin when ssh
# runs no command or a shell without -c. ssh reads options on both sides of
# the destination.
remote_command() {
  local k v shell='(^|[[:space:];&|/])(bash|sh|zsh|dash)([[:space:]]|$)'
  OPTL=() OPTV=()
  I=$(($1 + 1)) END=$2
  skip_opts '' "$SSH_VALUE"
  if ((I < END)); then
    I=$((I + 1))
    skip_opts '' "$SSH_VALUE"
  fi
  for ((k = 0; k < ${#OPTL[@]}; k++)); do
    v=${OPTV[k]}
    if [[ ${OPTL[k]} == o && $v == [Rr][Ee][Mm][Oo][Tt][Ee][Cc][Oo][Mm][Mm][Aa][Nn][Dd][=[:blank:]]* ]]; then
      v=${v:13}
      while [[ $v == [=[:blank:]]* ]]; do v=${v:1}; done
      queue "$v" -1 "${CTX:+$CTX, }inside ssh RemoteCommand"
    fi
  done
  if ((I >= END)); then
    stdin_script ssh
    return 0
  fi
  queue_words "$I" $((END - 1)) ssh
  v=${WD[*]:I:END-I}
  if [[ $v =~ $shell && ! $v =~ [[:space:]]-[[:alnum:]]*c ]]; then
    stdin_script ssh
  fi
}

# Records the -delete of the find at WD[$1..$2), and checks each command its
# -exec, -execdir, -ok and -okdir run. A primary that takes a value, such as
# -name, passes over it. A find that spells no deletion but holds a
# substitution is read again with its output in place.
find_actions() {
  local i j built=-1 found=${#OK[@]}
  for ((i = $1 + 1; i < $2; i++)); do
    if [[ ${WD[i]} == *$'\001'* ]] && ((built < 0)); then built=$i; fi
    case ${WD[i]} in
      -delete) offend find-delete "$1" "$2" "$i" "$i" '-exec trash {} + -prune' ;;
      -name | -iname | -path | -ipath | -wholename | -iwholename | -regex | -iregex | -lname | -ilname | \
        -type | -xtype | -user | -group | -uid | -gid | -perm | -size | -links | -inum | -samefile | \
        -newer | -anewer | -cnewer | -newer[aBcmt][aBcmt] | -mtime | -mmin | -atime | -amin | -ctime | \
        -cmin | -used | -maxdepth | -mindepth | -fstype | -context | -regextype | -files0-from | \
        -printf | -fprint | -fprint0 | -fls) i=$((i + 1)) ;;
      -fprintf) i=$((i + 2)) ;;
      -exec | -execdir | -ok | -okdir)
        for ((j = i + 1; j < $2; j++)); do
          if [[ ${WD[j]} == ';' || ${WD[j]} == + ]]; then break; fi
        done
        check $((i + 1)) "$j"
        i=$j
        ;;
    esac
  done
  if ((built >= 0 && ${#OK[@]} == found)); then
    built_context
    splice "${WT[built]}" "${WT[$2 - 1]}" "${S[WT[$1]]}" "${E[WT[$2 - 1]]}" "$BCTX"
  fi
}

# Checks each command the fd at WD[$1..$2) runs with -x, -X, --exec or
# --exec-batch, which take the words up to a `;` or the end.
fd_exec() {
  local i j
  for ((i = $1 + 1; i < $2; i++)); do
    case ${WD[i]} in
      -x | -X | --exec | --exec-batch)
        for ((j = i + 1; j < $2; j++)); do
          if [[ ${WD[j]} == ';' ]]; then break; fi
        done
        check $((i + 1)) "$j"
        i=$j
        ;;
    esac
  done
}

# Queues the command of the trap at WD[$1..$2); an option, an empty command, or
# `-` sets none.
trap_command() {
  local i=$(($1 + 1))
  if [[ ${WD[i]:-} == -- ]]; then i=$((i + 1)); fi
  case ${WD[i]:-} in
    '' | -*) return 0 ;;
  esac
  if ((i < $2)); then queue_words "$i" "$i" trap; fi
}

# Sets HT to the heredoc or here-string that redirection token $1 feeds to
# stdin, HA to its offset in TX or -1, and HW to where a here-string's word
# starts in TX; returns 1 when it feeds none.
here_text() {
  local raw=${TX:S[$1]:E[$1]-S[$1]} word id
  case $raw in
    '<<'* | '0<<'*) ;;
    *) return 1 ;;
  esac
  case ${V[$1]} in
    h*)
      id=${V[$1]#h}
      if [[ -z ${HS[id]:-} ]]; then return 1; fi
      HT=${TX:HS[id]:HE[id]-HS[id]} HA=${HS[id]}
      ;;
    s*)
      HT=${V[$1]#s} HT=${HT//$'\002'/$'\n'} HT=${HT//$'\003'/$'\t'}
      word=${raw#*<<<}
      while [[ $word == [[:blank:]]* ]]; do word=${word:1}; done
      HW=$((S[$1] + ${#raw} - ${#word}))
      text_at "$HT" "$word" "$HW"
      ;;
    *) return 1 ;;
  esac
}

# Queues the heredoc or here-string that redirection token $1 feeds to stdin
# as the script $2 reads, with a here-string's substitutions read in place as
# queue_words() reads them; returns 1 when it feeds none.
stdin_text() {
  local from to
  here_text "$1" || return 1
  queue "$HT" "$HA" "${CTX:+$CTX, }inside $2"
  if [[ ${V[$1]} == s* && $HT == *$'\001'* ]]; then
    from=$HW to=${E[$1]}
    if [[ ${TX:from:to-from} == \"*\" ]]; then from=$((from + 1)) to=$((to - 1)); fi
    splice "$1" "$1" "$from" "$to" "${CTX:+$CTX, }inside $2"
  fi
}

# Sets OUT to what command $1 writes, and OA to its offset in TX or -1, when
# that is known here: the heredoc or here-string a cat reads, or the words of
# an echo or a printf, formatted by bash's own printf, which runs nothing.
# Returns 1 for any other command.
static_out() {
  local t w=() k v
  for ((t = CF[$1]; t <= CL[$1]; t++)); do
    if [[ ${K[t]} == W ]]; then
      v=${V[t]//$'\002'/$'\n'}
      w+=("${v//$'\003'/$'\t'}")
    fi
  done
  OUT="" OA=-1
  case ${w[0]:-} in
    cat | */cat)
      for ((t = CF[$1]; t <= CL[$1]; t++)); do
        if [[ ${K[t]} == R ]] && here_text "$t"; then
          OUT=$HT OA=$HA
          return 0
        fi
      done
      return 1
      ;;
    echo | */echo)
      for ((k = 1; k < ${#w[@]}; k++)); do
        if [[ ! ${w[k]} =~ ^-[neE]+$ ]]; then break; fi
      done
      # zsh's echo ends its options at a lone - and does not print it. bash
      # prints it, which adds only a leading - that resolve() walks past, so
      # zsh's output is the one read.
      if [[ ${w[k]:-} == - ]]; then k=$((k + 1)); fi
      local IFS=' '
      printf -v OUT '%b\n' "${w[*]:k}"
      ;;
    printf | */printf)
      k=1
      if [[ ${w[k]:-} == -v ]]; then k=3; fi
      if [[ ${w[k]:-} == -- ]]; then k=$((k + 1)); fi
      # A width from an argument, or of five digits or more, could have
      # printf fill memory, so its output is left unknown.
      if ((k >= ${#w[@]})) || [[ ${w[k]} =~ %[^a-zA-Z%]*(\*|[0-9]{5}) ]]; then return 1; fi
      # shellcheck disable=SC2059  # the format is the call's, read as printf reads it
      printf -v OUT -- "${w[@]:k}" 2>/dev/null || true
      ;;
    *) return 1 ;;
  esac
}

# Queues as the script $2 reads what command $1 writes to a pipe or a process
# substitution.
piped_script() {
  if static_out "$1"; then
    queue "$OUT" "$OA" "${CTX:+$CTX, }inside $2"
    splice_out "$1" "${CTX:+$CTX, }inside $2"
  fi
}

# Has the substitution in command $1 queue OUT, what that command writes, with
# the substitution's output in place, as the text that $2 names runs. printf
# can repeat or reorder what its arguments hold, so OUT's \001 is matched to a
# substitution only when the command has one of each.
splice_out() {
  local t x=-1 rest=${OUT#*$'\001'}
  if [[ $OUT != *$'\001'* || $rest == *$'\001'* || $OUT == *$'\006'* ]]; then return 0; fi
  for ((t = CF[$1]; t <= CL[$1]; t++)); do
    if [[ ${K[t]} != X ]]; then continue; fi
    if ((x >= 0)); then return 0; fi
    x=$t
  done
  if ((x >= 0)); then QO[XQ[x]]=${OUT%%$'\001'*}$'\006'$rest QL[XQ[x]]=$2; fi
}

# Queues what each command in the process substitution that token $1 opens
# writes, as the script $2 reads; returns 1 when token $1 opens none.
procsub_script() {
  local t=$1 e d=0 c
  if [[ ${K[t]:-} != O || ${TX:S[t]:2} != '<(' ]]; then return 1; fi
  for ((e = t + 1; e < ${#K[@]}; e++)); do
    case ${K[e]} in
      O) d=$((d + 1)) ;;
      C)
        if ((d == 0)); then break; fi
        d=$((d - 1))
        ;;
    esac
  done
  for ((c = 0; c < ${#CF[@]}; c++)); do
    if ((CF[c] > t && CF[c] < e)); then piped_script "$c" "$2"; fi
  done
}

# Queues the script that command CUR reads on stdin as $1: a heredoc or
# here-string it is given, a process substitution after it, or what the
# command before a pipe writes.
stdin_script() {
  local t
  for ((t = CF[CUR]; t <= CL[CUR]; t++)); do
    if [[ ${K[t]} == R ]] && stdin_text "$t" "$1"; then return 0; fi
  done
  if procsub_script $((CL[CUR] + 1)) "$1"; then return 0; fi
  if ((PF[CUR] >= 0)); then piped_script "${PF[CUR]}" "$1"; fi
}

# Queues the string env -S splits, with the words after it, as the script the
# env at WD[I..END) runs; returns 1 when it has no -S.
env_split() {
  local k j w rest c v="" found=0 text
  for ((k = I; k < END; k++)); do
    w=${WD[k]}
    case $w in
      --split-string=*) v=${w#*=} found=1 ;;
      --split-string)
        k=$((k + 1))
        v=${WD[k]:-} found=1
        ;;
      --unset | --chdir) k=$((k + 1)) ;;
      --) return 1 ;;
      --*) ;;
      -?*)
        rest=${w#-}
        while [[ -n $rest ]]; do
          c=${rest:0:1} rest=${rest:1}
          if [[ $c == S ]]; then
            if [[ -z $rest ]]; then
              k=$((k + 1))
              rest=${WD[k]:-}
            fi
            v=$rest found=1
            break
          fi
          if [[ $c == [uC] ]]; then
            if [[ -z $rest ]]; then k=$((k + 1)); fi
            break
          fi
        done
        ;;
      *) return 1 ;;
    esac
    if ((found)); then
      text=$v
      for ((j = k + 1; j < END; j++)); do text+=" ${WD[j]}"; done
      queue "$text" -1 "${CTX:+$CTX, }inside env -S"
      return 0
    fi
  done
  return 1
}

# Queues the command the sg at WD[$1..$2) runs: sg [-] group [-c] command.
sg_script() {
  local i=$(($1 + 1))
  if [[ ${WD[i]:-} == - ]]; then i=$((i + 1)); fi
  i=$((i + 1))
  if [[ ${WD[i]:-} == -c ]]; then i=$((i + 1)); fi
  if ((i < $2)); then queue_words "$i" "$i" sg; fi
}

# Queues the value of each alias the alias at WD[$1..$2) defines as the script
# that alias runs.
alias_values() {
  local k t raw rest value
  for ((k = $1 + 1; k < $2; k++)); do
    if [[ ${WD[k]} != ?*=* ]]; then continue; fi
    t=${WT[k]} value=${WD[k]#*=}
    value=${value//$'\002'/$'\n'} value=${value//$'\003'/$'\t'}
    raw=${TX:S[t]:E[t]-S[t]}
    rest=${raw#*=}
    text_at "$value" "$rest" $((S[t] + ${#raw} - ${#rest}))
    queue "$value" "$HA" "${CTX:+$CTX, }inside alias"
  done
}

# Whether command word WD[$1] can expand to rm or a path ending in /rm, or to
# a name in WALKED that the case arms do not already see in it, by a
# parameter expansion, a brace group, a glob (zsh's extendedglob # ^ ~
# included), zsh's =name, which is name's path, or a ( right after it with no
# blank, which opens a glob group, in zsh always and in bash's extglob, whose
# qualifiers can rewrite the whole word. A parameter expansion, the UNKNOWN a
# substitution's output leaves, and the text a brace group makes are taken to
# be anything, a brace group's with a / when it holds one, and so is the rest
# of the word from a $ the guard cannot read.
# bash reads a ~ as a letter and zsh's ends the word, excluding what follows,
# so the word is read both ways; a cut that leaves a [ open, whose set held the
# ~, is taken to match. A last part made only of parameter expansions and
# UNKNOWN, as written, passes, since denying it would deny "$EDITOR" f.
expands_to_walked() {
  # shellcheck disable=SC2016  # a regex for the parameter expansions in the word
  local t=${WT[$1]} w=${WD[$1]} seen=${WD[$1]##*/} group any raw rest param='\$\{[^{}]*\}|\$([A-Za-z_][A-Za-z0-9_]*|[0-9@*#?$!-])|'$UNKNOWN
  if [[ ${K[t + 1]:-} == O && ${S[t + 1]} == "${E[t]}" && ${TX:S[t + 1]:1} == '(' ]]; then return 0; fi
  if [[ $w != *[][{}*?^#~\$]* && $w != =* && $w != *"$UNKNOWN"* ]]; then return 1; fi
  raw=${TX:S[t]:E[t]-S[t]}
  while [[ $raw =~ $param ]]; do
    raw=${raw/"${BASH_REMATCH[0]}"/$'\001'}
  done
  raw=${raw##*/}
  raw=${raw//[\"\'\\]/}
  if [[ -z ${raw//$'\001'/} ]]; then return 1; fi
  w=${w#=}
  while [[ $w =~ $param ]]; do
    w=${w/"${BASH_REMATCH[0]}"/$'\001'}
  done
  if [[ $w == *\$* ]]; then w=${w%%\$*}'*'; fi
  while [[ $w =~ \{[^{}]*\} ]]; do
    group=${BASH_REMATCH[0]} any='*'
    if [[ $group == */* ]]; then any='/*'; fi
    w=${w/"$group"/"$any"}
  done
  rest=${w:1}
  if walked_glob "$w" "$seen"; then return 0; fi
  if [[ $rest != *'~'* ]]; then return 1; fi
  w=${w:0:1}${rest%%\~*}
  w=${w##*/}
  [[ $w == *'['* && ${w##*\[} != *']'* ]] || walked_glob "$w" "$seen"
}

# Whether the last part of path pattern $1, with \001 for each parameter
# expansion, can match rm, or a name in WALKED other than $2, the last part
# the case arms see. One holding zsh's # or ^, or a [: class, which a bash
# pattern cannot read as zsh does, is taken to match.
walked_glob() {
  local w=${1##*/} any='*' name
  if [[ $w == *[#^]* || $w == *'[:'* ]]; then return 0; fi
  w=${w//$'\001'/"$any"}
  # shellcheck disable=SC2053  # $w is matched as the glob the shell expands
  if [[ "rm" == $w ]]; then return 0; fi
  for name in "${WALKED[@]}"; do
    # shellcheck disable=SC2053  # $w is matched as the glob the shell expands
    if [[ $name != "$2" && $name == $w ]]; then return 0; fi
  done
  return 1
}

# Records each deletion that WD[$1..$2) runs, and queues each script it hands on.
check() {
  local at end=$2 from
  I=$1 END=$2
  resolve
  if ((NI >= end)); then return 0; fi
  at=$NI
  if [[ ${WD[at]} == *$'\001'* ]]; then
    built_context
    splice "${WT[at]}" "${WT[at]}" "${S[WT[at]]}" "${E[WT[end - 1]]}" "$BCTX"
    return 0
  fi
  if expands_to_walked "$at"; then
    offend rm "$at" "$end"
    return 0
  fi
  case ${WD[at]##*/} in
    rm) rm_at "$at" "$end" ;;
    git) git_rm "$at" "$end" ;;
    bash | sh | zsh | dash) shell_script "$at" "$end" ;;
    ssh) remote_command "$at" "$end" ;;
    eval)
      from=$((at + 1))
      if [[ ${WD[from]:-} == -- ]]; then from=$((from + 1)); fi
      if ((from < end)); then queue_words "$from" $((end - 1)) eval; fi
      ;;
    trap) trap_command "$at" "$end" ;;
    sg) sg_script "$at" "$end" ;;
    source | .) procsub_script $((CL[CUR] + 1)) source || true ;;
    alias) alias_values "$at" "$end" ;;
    find | gfind) find_actions "$at" "$end" ;;
    fd | fdfind) fd_exec "$at" "$end" ;;
  esac
}

# The scripts each pass finds are scanned by the next, so one awk run serves
# every script at one depth.
q=0
while ((q < ${#QT[@]})); do
  stop=${#QT[@]}
  tokenize_batch "$q"
  for ((p = q; p < stop; p++)); do
    TX=${QT[p]} BASE=${QB[p]} CTX=${QX[p]}
    tokenize "$p"
    if [[ -n ${QO[p]:-} ]]; then spliced "$p"; fi
    for ((CUR = 0; CUR < ${#CF[@]}; CUR++)); do
      words_of "$CUR"
      check 0 ${#WD[@]}
    done
  done
  q=$stop
done
((${#OK[@]} > 0)) || exit 0

# A deletion found as written is often found again by the scan of the body it
# sits in, so each text is listed once.
list="" keep=0 git=0 shown=$'\001'
for ((k = 0; k < ${#OK[@]}; k++)); do
  case ${OK[k]} in
    keep) keep=1 ;;
    git-rm) git=1 ;;
  esac
  if [[ $shown == *$'\001'"${OT[k]}"$'\001'* ]]; then continue; fi
  shown+=${OT[k]}$'\001'
  list+=$'\n'"  ${OT[k]}${OX[k]:+ (${OX[k]})}"
done

# Apply the edits right to left, so each one leaves the offsets before it valid.
out=$CMD
for ((n = ${#ES[@]}; n > 0; n--)); do
  top=0
  for ((k = 1; k < n; k++)); do
    if ((ES[k] > ES[top])); then top=$k; fi
  done
  out=${out:0:ES[top]}${ER[top]}${out:EE[top]}
  last=$((n - 1))
  ES[top]=${ES[last]} EE[top]=${EE[last]} ER[top]=${ER[last]}
done

text="$GUARD denied [$REASON]: this command deletes for good, where trash would let the files be restored:$list"
if ((git)); then
  text+=$'\n'"git rm also stages the deletion; after trash, \`git add -- <path>\` stages it."
fi
if ((keep)); then
  text+=$'\n'"next_step [ask-user]: git rm --cached and git rm --dry-run delete nothing on disk, but every git rm is denied here, so ask the user to run the command."
elif ((UNBUILT)); then
  text+=$'\n'"next_step [use-trash]: rerun it with trash in place of each deletion above; the command could not be rebuilt here, so edit it by hand."
else
  text+=$'\n'"next_step [use-trash]: rerun it with trash in place of each deletion:"$'\n'"$out"
fi
text+=$'\n'"docs: $DOCS"

# The text carries the whole command, and Linux caps one argument at 128 KiB,
# so the long values go in as files.
# shellcheck disable=SC2016  # jaq filter syntax; $text and friends are jaq variables
"$JQ" -n --rawfile text <(printf '%s' "$text") --arg reason "$REASON" --rawfile offending <(printf '%s' "${OT[0]}") '
  {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $text
    },
    systemMessage: "rm-guard denied [\($reason)]: \($offending)"
  }'
