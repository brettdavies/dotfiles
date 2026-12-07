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
SD=${HOSTKEY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/hostkey-rotate}
CHANGED=nothing VERB="" HOST="" NAME="" SAVE_VIA="" PRINT=false NEW_ONLY=false ROOT=""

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
    "  pin    adds '<alias> ssh-rsa' lines for the current and staged keys to known_hosts; --print only prints" \
    "         them; --new-only pins the staged key alone" \
    "  swap   serves the staged key alone, trashes the old key files as root, and restarts tailscaled" \
    "  empty  empties those files from root's trash once check's served test passes" \
    "  prune  drops the old keys' lines from known_hosts once the host has swapped" \
    "reasons: bad-usage (2), sudo-refused (3), host-key-unverified (3), unreachable (1), unsupported-platform (3)," \
    "         unsupported-sshd (3), tailscale-own-keys (3), wrong-state (3), not-staged (3), old-keys-not-saved (3)," \
    "         not-swapped (3), no-pin-cache (3), trash-missing (3), sshd-config-invalid (1), extra-hostkey (1)," \
    "         readback-mismatch (1), trash-not-empty (1), save-failed (1), internal (1)"
}

# die EXIT REASON MESSAGE NEXT
die() { printf 'ERROR: %s: %s\nchanged: %s\nnext: %s\n' "$2" "$3" "$CHANGED" "$4" >&2 && exit "$1"; }
usage_error() { printf 'ERROR: bad-usage: %s\nchanged: nothing\nnext: fix the arguments, as the usage below shows\n' "$1" >&2 && usage >&2 && exit 2; }
changed() { if [ "$CHANGED" = nothing ]; then CHANGED=$1; else CHANGED="$CHANGED; $1"; fi; }
again() { printf 'scripts/hostkey-rotate.sh %s --host %s' "${1:-$VERB}" "$HOST"; }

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
  *) usage_error "unknown verb: $1" ;;
esac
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
# shellcheck disable=SC2016 # main's "$@" is the target's
stream() { cat "$HERE/hostkey-rotate/host.sh" "$HERE/hostkey-rotate/swap.sh" "$HERE/hostkey-rotate/platform.sh" && echo 'main "$@" </dev/null'; }
rsh() { ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$@" 2>"$TMPD/err"; }

# host_out STATUS: replays the target's stderr, with what this side changed in its changed: line, and exits on a
# failure; ssh's 255 is a connection that failed.
host_out() {
  if [ "$1" -eq 255 ] && [ "$HOST" != local ]; then
    case $(<"$TMPD/err") in
      *"Host key verification failed"* | *"REMOTE HOST IDENTIFICATION HAS CHANGED"*)
        die 3 host-key-unverified "$HOST: this client does not trust the host's key yet" \
          "run $(again pin) --print on a client that trusts it, and append the output to $KH here"
        ;;
      *) die 1 unreachable "$HOST: ssh failed: $(tail -n 1 "$TMPD/err")" "check that ssh $HOST works, then $(again)" ;;
    esac
  fi
  if [ "$CHANGED" = nothing ]; then cat "$TMPD/err" >&2; else
    awk -v c="$CHANGED" '/^changed: / { $0 = ($0 == "changed: nothing") ? "changed: " c : "changed: " c "; " substr($0, 10) } 1' \
      "$TMPD/err" >&2
  fi
  [ "$1" -eq 0 ] || exit "$1"
}

# on_host [--user] VERB ARGS...: the root side's VERB on the target, as root (as the ssh login with --user).
on_host() {
  local pre=$ROOT verb
  [ "$1" != --user ] || { pre="" && shift; }
  verb=$1 && shift
  if [ "$HOST" = local ]; then
    # shellcheck disable=SC2086 # $pre is a command and its option, or nothing
    $pre bash -s -- "$verb" "$HOST" "$NAME" "$@" < <(stream) 2>"$TMPD/err"
  else
    rsh "$HOST" "$pre bash -s -- $(printf '%q ' "$verb" "$HOST" "$NAME" "$@")" < <(stream)
  fi
}

# need_root: how on_host becomes root; check never waits on a password prompt (KTD12).
need_root() {
  local uid rc=0
  if [ "$HOST" = local ]; then
    ROOT=sudo
    [ "$VERB" = check ] || return 0
    ROOT="sudo -n"
    sudo -n true 2>/dev/null || die 3 sudo-refused "sudo on this machine asks for a password, and check never prompts" \
      "sudo -v, then $(again)"
    return 0
  fi
  uid=$(rsh "$HOST" id -u </dev/null) || host_out $?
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
  [ ! -s "$TMPD/cat-rc" ] || host_out "$(<"$TMPD/cat-rc")"
  msg=$(sed -n 's/^changed: //p' "$TMPD/u1")
  [ -z "$msg" ] || [ "$msg" = nothing ] || changed "key-save-1p.sh: $msg"
  msg=$(sed -n 's/^ERROR: //p' "$TMPD/u1" | head -n 1)
  [ "$rc" -eq 0 ] || die 1 save-failed "${msg:-$(tail -n 1 "$TMPD/u1")} (saving $1 from $NAME)" \
    "fix what key-save-1p.sh names, then $(again), which saves only the keys not yet marked"
  [[ $out == "saved: $2 "* ]] || die 1 save-failed "key-save-1p.sh saved ${out#saved: }, not $2 for $1" \
    "archive that item in secrets-dev, then $(again)"
  changed "saved $1 to 1Password ($(cut -d' ' -f3 <<<"$out"))"
}

do_stage() {
  local keys new tag path fpr st type blob saved=" "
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
  printf '%s\nnext: %s on each client, then %s\n' "${new/#new /new: }" "$(HOST=$NAME again pin)" "$(again swap)"
}

do_pin() {
  local pubs cur new line lines cache=$SD/$HOST.old
  pubs=$(on_host --user pubs) || host_out $?
  cur=$(sed -n 's/^cur //p' <<<"$pubs") new=$(sed -n 's/^new //p' <<<"$pubs")
  lines="${cur:+$HOST $cur}${new:+$'\n'$HOST $new}"
  if [ "$NEW_ONLY" = true ]; then
    line=${new:-$cur}
    [[ $line == ssh-rsa\ * ]] && [ "$(printf '%s\n' "$line" | ssh-keygen -lf - | cut -d' ' -f1)" -ge 4096 ] \
      || die 3 not-staged "$HOST has no staged RSA-4096 key, and its current key is not one" "$(again stage) first"
    lines="$HOST $line"
  fi
  [ -n "${lines#$'\n'}" ] || die 3 not-staged "$HOST has no RSA host key to pin" "$(again stage) first"
  if [ "$PRINT" = true ]; then printf '%s\n' "${lines#$'\n'}" && return 0; fi
  if [ ! -e "$cache" ]; then
    mkdir -p "$SD" && sed -n 's/^pub //p' <<<"$pubs" >"$cache" && changed "cached $HOST's old keys in $cache"
  fi
  while read -r line; do
    [ -z "$line" ] || grep -qxF "$line" "$KH" 2>/dev/null || { printf '%s\n' "$line" >>"$KH" && changed "pinned '$line'"; }
  done <<<"$lines"
  printf 'pinned: %s in %s\nchanged: %s\n' "$HOST" "$KH" "$CHANGED"
}

do_prune() {
  local pubs t b tmp cache=$SD/$HOST.old
  [ -e "$cache" ] || die 3 no-pin-cache "no pin cache for $HOST at $cache" \
    "nothing to prune by: $(again pin) caches the old keys, so it must run before $HOST swaps"
  pubs=$(on_host --user pubs) || host_out $?
  while read -r t b; do
    [[ $pubs$'\n' != *" $b"$'\n'* ]] || die 3 not-swapped "$HOST still has its $t key from the pin cache" \
      "$(again swap), then $(again)"
  done <"$cache"
  if [ -e "$KH" ]; then
    tmp=$(mktemp "$KH.XXXXXX") && cp -p "$KH" "$tmp"
    awk 'NR == FNR { drop[$2] = 1; next } !((($1 ~ /^@/) ? $4 : $3) in drop)' "$cache" "$KH" >"$tmp"
    mv "$tmp" "$KH" && changed "removed $HOST's old keys from $KH"
  fi
  rm -f "$cache" && changed "deleted $cache"
  printf 'pruned: %s\nchanged: %s\n' "$HOST" "$CHANGED"
}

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
