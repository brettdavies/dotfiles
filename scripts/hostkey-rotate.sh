#!/usr/bin/env bash
# Rotates one host's sshd host key to a single RSA-4096 key, one verb at a time. Every root action is in
# hostkey-rotate/, which this script streams to `bash -s` as root on the target; this side holds 1Password
# (through key-save-1p.sh), known_hosts, and the pin cache.
#
# Errors read "ERROR: <reason>: <message>", then "changed:" and "next:" lines.
# Exit codes: 0 done, 1 a failed action or drift, 2 bad usage, 3 a refused precondition.

set -Eeuo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KH=${HOSTKEY_KNOWN_HOSTS:-$HOME/.ssh/known_hosts}
# shellcheck disable=SC2034 # read by hostkey-rotate/client.sh
SD=${HOSTKEY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/hostkey-rotate}
CHANGED=nothing VERB="" HOST="" NAME="" SAVE_VIA="" PRINT=false NEW_ONLY=false ROOT="" CONNECTED=false

usage() {
  printf '%s\n' \
    "usage: scripts/hostkey-rotate.sh check --host <alias|local>" \
    "       scripts/hostkey-rotate.sh stage --host <alias|local> [--save-via <alias>]" \
    "       scripts/hostkey-rotate.sh pin   --host <alias> [--print] [--new-only]" \
    "       scripts/hostkey-rotate.sh swap  --host <alias|local>" \
    "       scripts/hostkey-rotate.sh empty --host <alias|local>" \
    "       scripts/hostkey-rotate.sh prune --host <alias>" \
    "       scripts/hostkey-rotate.sh --help" \
    "Rotates one host's sshd host key to a single RSA-4096 key. --host local is this machine; an alias is an ssh" \
    "host whose login is root or has passwordless sudo. Every verb resumes from the state it finds." \
    "  check  the host's key, what each port serves, tailscaled, trash-cli, state:, and next:; exit 0 once rotated" \
    "  stage  saves each old host key to 1Password through key-save-1p.sh, here or on --save-via's Linux host," \
    "         then makes ssh_host_rsa_key.new" \
    "  pin    adds '<alias> ssh-rsa' lines for the current and staged keys to known_hosts and caches the old keys in" \
    "         \${XDG_STATE_HOME:-~/.local/state}/hostkey-rotate/<alias>.old; --print only prints the lines;" \
    "         --new-only pins the staged key alone, or the current one when none is staged" \
    "  swap   serves the staged key alone, trashes the old key files as root, and restarts tailscaled" \
    "  empty  empties those files from root's trash once check's served test passes" \
    "  prune  drops the cached old keys' lines from known_hosts once the host has swapped" \
    "order: stage, pin on each client, swap, empty, then prune on each client" \
    "reasons: bad-usage (2), sudo-refused (3), host-key-unverified (3), unreachable (1), unsupported-platform (3)," \
    "         unsupported-sshd (3), tailscale-own-keys (3), wrong-state (3), not-staged (3), old-keys-not-saved (3)," \
    "         not-swapped (3), no-pin-cache (3), trash-missing (3), sshd-config-invalid (1), extra-hostkey (1)," \
    "         readback-mismatch (1), trash-not-empty (1), save-failed (1), host-output-invalid (1), internal (1)"
}

# die EXIT REASON MESSAGE NEXT
die() { printf 'ERROR: %s: %s\nchanged: %s\nnext: %s\n' "$2" "$3" "$CHANGED" "$4" >&2 && exit "$1"; }
usage_error() { printf 'ERROR: bad-usage: %s\nchanged: nothing\nnext: fix the arguments, as the usage below shows\n' "$1" >&2 && usage >&2 && exit 2; }
changed() { if [ "$CHANGED" = nothing ]; then CHANGED=$1; else CHANGED="$CHANGED; $1"; fi; }
again() {
  printf 'scripts/hostkey-rotate.sh %s --host %s' "${1:-$VERB}" "$HOST"
  [ "${1:-$VERB}" != stage ] || [ -z "$SAVE_VIA" ] || printf ' --save-via %s' "$SAVE_VIA"
}

# A command substitution reports nothing itself: the main shell reports the assignment that ran it.
on_err() {
  local rc=$?
  [ "$BASH_SUBSHELL" -eq 0 ] || exit "$rc"
  trap - ERR && die 1 internal "$2 failed at line $1 (exit $rc)" "$(again), which resumes from the state it finds"
}
trap 'on_err "$LINENO" "$BASH_COMMAND"' ERR

need() { [ $# -ge 2 ] && [[ $2 != --* ]] || usage_error "$1 needs a value${2:+, got $2}"; }
only() { [ "$VERB" = "$1" ] || usage_error "$2 goes with $1 only"; }

case ${1:-} in
  --help | -h) usage && exit 0 ;;
  check | stage | pin | swap | empty | prune) VERB=$1 && shift ;;
  "") usage_error "no verb" ;;
  -*) usage_error "the verb comes first, as in: scripts/hostkey-rotate.sh check --host <alias|local>" ;;
  *) usage_error "unknown verb: $1" ;;
esac
# shellcheck disable=SC2034 # PRINT and NEW_ONLY are read by hostkey-rotate/client.sh
while [ $# -gt 0 ]; do
  case $1 in
    --help | -h) usage && exit 0 ;;
    --host) need "$@" && HOST=$2 && shift 2 ;;
    --save-via) only stage "$1" && need "$@" && SAVE_VIA=$2 && shift 2 ;;
    --print) only pin "$1" && PRINT=true && shift ;;
    --new-only) only pin "$1" && NEW_ONLY=true && shift ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done
[ -n "$HOST" ] || usage_error "--host is required: an ssh alias, or local for this machine"
[[ $HOST =~ ^[A-Za-z0-9._-]+$ ]] || usage_error "--host '$HOST': letters, digits, '.', '_', '-' only"
case $VERB/$HOST in
  pin/local | prune/local) usage_error "$VERB acts on this machine's view of another host; pass that host's alias, not local" ;;
esac
NAME=$HOST
[ "$HOST" != local ] || NAME=$(hostname -s | tr '[:upper:]' '[:lower:]')

TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT
# The target can stop reading early (a refused or dropped ssh). Where SIGPIPE is ignored, as under a git hook, cat's
# "write error" would then reach the operator ahead of the ERROR: line; a stream cut short fails on the target instead.
# shellcheck disable=SC2016 # main's "$@" is the target's
stream() { { cat "$HERE/hostkey-rotate/host.sh" "$HERE/hostkey-rotate/swap.sh" "$HERE/hostkey-rotate/platform.sh" && echo 'main "$@" </dev/null'; } 2>/dev/null; }
rsh() { ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$@" 2>"$TMPD/err"; }

# conn_fail ALIAS ERRFILE: dies for an ssh to ALIAS that exited 255. Once a connection has worked, one that fails
# may have dropped part way through a verb, so what the target changed is unknown.
conn_fail() {
  case $(<"$2") in
    *"Host key verification failed"* | *"REMOTE HOST IDENTIFICATION HAS CHANGED"*)
      die 3 host-key-unverified "$1: this client does not trust the host's key yet" \
        "run scripts/hostkey-rotate.sh pin --host $1 --print on a client that trusts it, and append the output to $KH here"
      ;;
  esac
  case $CONNECTED/$VERB in true/stage | true/swap | true/empty) changed "unknown: the connection dropped while $VERB ran" ;; esac
  die 1 unreachable "$1: ssh failed: $(tail -n 1 "$2")" "check that ssh $1 works, then $(again check), then $(again)"
}

# host_out STATUS: replays the target's stderr, with what this side changed in its changed: line, and exits on a
# failure. A failure that printed no ERROR: line (a refused sudo, a shell error) is internal; check's exit 1 is a state.
host_out() {
  [ "$1" -ne 255 ] || [ "$HOST" = local ] || conn_fail "$HOST" "$TMPD/err"
  if [ "$CHANGED" = nothing ]; then cat "$TMPD/err" >&2; else
    awk -v c="$CHANGED" '/^changed: / { $0 = ($0 == "changed: nothing") ? "changed: " c : "changed: " c "; " substr($0, 10) } 1' \
      "$TMPD/err" >&2
  fi
  [ "$1" -eq 0 ] || grep -q '^ERROR: ' "$TMPD/err" || [ "$VERB/$1" = check/1 ] \
    || die 1 internal "$NAME: the root side exited $1: $(tail -n 1 "$TMPD/err")" "$(again check), then $(again)"
  [ "$1" -eq 0 ] || exit "$1"
}

# on_host [--user] VERB ARGS...: the root side's VERB on the target, as root (as the ssh login with --user).
on_host() {
  local pre=$ROOT verb q
  [ "$1" != --user ] || { pre="" && shift; }
  verb=$1 && shift
  if [ "$HOST" = local ]; then
    # shellcheck disable=SC2086 # $pre is a command and its option, or nothing
    $pre bash -s -- "$verb" "$VERB" "$HOST" "$NAME" "$@" < <(stream) 2>"$TMPD/err"
  else
    printf -v q '%q ' "$verb" "$VERB" "$HOST" "$NAME" "$@"
    rsh "$HOST" "$pre bash -s -- $q" < <(stream)
  fi
}

# need_root: how on_host becomes root; check never waits on a password prompt (KTD12).
need_root() {
  local uid rc=0
  if [ "$HOST" = local ]; then
    ROOT=sudo
    if [ "$VERB" != check ]; then
      sudo -v || die 3 sudo-refused "sudo on this machine refused" "sudo -v, then $(again)"
      return 0
    fi
    ROOT="sudo -n"
    sudo -n true 2>/dev/null || die 3 sudo-refused "sudo on this machine asks for a password, and check never prompts" \
      "sudo -v, then $(again)"
    return 0
  fi
  uid=$(rsh "$HOST" id -u </dev/null) || host_out $?
  CONNECTED=true
  [ "$uid" != 0 ] || return 0
  rsh "$HOST" sudo -n true </dev/null || rc=$?
  [ "$rc" -ne 255 ] || host_out 255
  [ "$rc" -eq 0 ] || die 3 sudo-refused "$HOST: the login is not root, and its sudo asks for a password" \
    "on $HOST itself: scripts/hostkey-rotate.sh $VERB --host local"
  ROOT="sudo -n"
}

# shellcheck disable=SC2088 # the tilde is the remote shell's to expand
u1() {
  if [ -z "$SAVE_VIA" ]; then "$HERE/key-save-1p.sh" "$@"; else
    ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$SAVE_VIA" "~/dotfiles/scripts/key-save-1p.sh $(printf '%q ' "$@")"
  fi
}

# save_key PATH FINGERPRINT PUBLIC-LINE: streams one host key from the target into key-save-1p.sh.
save_key() {
  local out rc=0 msg
  rm -f "$TMPD/cat-rc"
  out=$({ on_host cat "$1" || echo "$?" >"$TMPD/cat-rc"; } \
    | u1 --retired --role host --machine "$NAME" --path "$1" --pubkey "$3" 2>"$TMPD/u1") || rc=$?
  [ "$rc" -ne 255 ] || [ -z "$SAVE_VIA" ] || conn_fail "$SAVE_VIA" "$TMPD/u1"
  # A cat stopped by a broken pipe (SIGPIPE, or EPIPE where a git hook ignores SIGPIPE) only shows that the reader
  # stopped first, so the reader's failure is the one to name.
  if [ -s "$TMPD/cat-rc" ] && ! { [ "$rc" -ne 0 ] && { [ "$(<"$TMPD/cat-rc")" -eq 141 ] || grep -q 'Broken pipe' "$TMPD/err"; }; }; then
    host_out "$(<"$TMPD/cat-rc")"
  fi
  msg=$(sed -n 's/^changed: //p' "$TMPD/u1")
  [ -z "$msg" ] || [ "$msg" = nothing ] || changed "key-save-1p.sh: $msg"
  msg=$(sed -n 's/^ERROR: //p' "$TMPD/u1" | head -n 1)
  [ "$rc" -eq 0 ] || die 1 save-failed "${msg:-$(tail -n 1 "$TMPD/u1")} (saving $1 from $NAME)" \
    "fix what key-save-1p.sh names, then $(again), which saves only the keys not yet marked"
  [[ $out == "saved: $2 "* ]] || die 1 save-failed "key-save-1p.sh saved ${out#saved: }, not $2 for $1" \
    "archive that item in secrets-dev, then $(again)"
  printf '%s (%s)\n' "$out" "$1"
  changed "saved $1 to 1Password ($(cut -d' ' -f3 <<<"$out"))"
}

do_stage() {
  local keys new tag path fpr st type blob msg saved=" "
  [ "$(uname -s)" != Darwin ] || [ -n "$SAVE_VIA" ] \
    || usage_error "stage on macOS needs --save-via <alias of the Linux server>: key-save-1p.sh runs on Linux only"
  need_root
  keys=$(on_host keys) || host_out $?
  while read -r tag path fpr st type blob; do
    [ "$tag" = key ] || continue
    [ "$st" != unsaved ] || [[ $saved == *" $fpr "* ]] || save_key "$path" "$fpr" "$type $blob"
    saved="$saved$fpr "
    if [ "$st" != marked ]; then
      on_host mark "$fpr" "$path" || host_out $?
      changed "marked $path"
    fi
    printf 'old: %s %s\n' "$fpr" "$path"
  done <<<"$keys"
  new=$(on_host stage) || host_out $?
  msg=$(sed -n 's/^changed: //p' <<<"$new")
  [ -z "$msg" ] || changed "$msg"
  printf '%s\nchanged: %s\nnext: %s on each client, then %s\n' "$(sed -n 's/^new /new: /p' <<<"$new")" "$CHANGED" "$(HOST=$NAME again pin)" \
    "$(again swap)"
}

# shellcheck source=/dev/null # lint-shell checks client.sh as a file of its own
. "$HERE/hostkey-rotate/client.sh"

case $VERB in
  check | swap | empty)
    need_root
    rc=0 && on_host "$VERB" || rc=$?
    host_out "$rc"
    ;;
  stage) do_stage ;;
  pin) do_pin ;;
  prune) do_prune ;;
esac
