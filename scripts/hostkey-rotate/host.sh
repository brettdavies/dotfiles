#!/usr/bin/env bash
# The root side of scripts/hostkey-rotate.sh, which streams this file, swap.sh, and platform.sh to `bash -s` on the
# target and calls main. macOS's sudo runs /bin/bash 3.2, so none of the three uses a bash 4 construct. Every
# absolute path is prefixed with $R, which is HOSTKEY_ROOT in the tests and empty on a real host.
# Errors read "ERROR: <reason>: <message>", then "changed:" and "next:" lines, as the controller's do.

set -Eeuo pipefail
umask 077

R=${HOSTKEY_ROOT:-}
E=$R/etc/ssh
RSA=/etc/ssh/ssh_host_rsa_key
NEW=$E/ssh_host_rsa_key.new
OLD=$E/ssh_host_rsa_key.retired
MARK=/etc/ssh/hostkey-rotate.saved
REC=/etc/ssh/hostkey-rotate.trashed
CHANGED=nothing VERB="" OP="" OS="" HOST="""" NAME="" PLATFORM="" PROBLEM="" HOSTKEYS="" SERVED=""
# Turns `ssh-keygen -l` lines into "<TYPE> <bits> <fingerprint>", joined by ", ".
# shellcheck disable=SC2016 # an awk program
DESC='{ t = $NF; gsub(/[()]/, "", t); printf "%s%s %s %s", sep, t, $1, $2; sep = ", " }'

die() { printf 'ERROR: %s: %s\nchanged: %s\nnext: %s\n' "$2" "$3" "$CHANGED" "$4" >&2 && exit "$1"; }
cmd() {
  printf 'scripts/hostkey-rotate.sh %s --host %s' "$1" "${2:-$HOST}"
  [ "$1/$PLATFORM" != stage/macos ] || printf ' --save-via <alias of the Linux server>'
}
on_err() {
  local rc=$?
  [ "$BASH_SUBSHELL" -eq 0 ] || exit "$rc"
  trap - ERR && die 1 internal "$NAME: $2 failed at line $1 (exit $rc)" "$(cmd "$OP"), which resumes from the state it finds"
}
trap 'on_err "$LINENO" "$BASH_COMMAND"' ERR

lp() { printf '%s' "${1#"$R"}"; }
problem() { [ -n "$PROBLEM" ] || PROBLEM=$1; }
changed() { if [ "$CHANGED" = nothing ]; then CHANGED=$1; else CHANGED="$CHANGED; $1"; fi; }
# desc FILE: a private key's "<TYPE> <bits> <fingerprint>", from the key itself: mid-swap its .pub can differ.
desc() { ssh-keygen -y -P '' -f "$1" 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk "$DESC"; }
fp() { local d && d=$(desc "$1") && [ -n "$d" ] && printf '%s' "${d##* }"; }
rsa4096() { local d && d=$(desc "$1") && [ "${d%% *}" = RSA ] && d=${d#RSA } && [ "${d%% *}" -ge 4096 ]; }
marked() { grep -qxF "$1" "$R$MARK" 2>/dev/null; }

# sshd_served: sshd -T lists one HostKey, the RSA-4096 key, and each port serves that key alone.
sshd_served() {
  local port scan want
  HOSTKEYS=$(sshd -T 2>/dev/null | awk '$1 == "hostkey" { printf "%s ", $2 }') || HOSTKEYS=""
  [ "$HOSTKEYS" = "$RSA " ] || problem "sshd -T lists HostKey ${HOSTKEYS:-none}"
  rsa4096 "$R$RSA" || problem "$RSA is not an RSA key of 4096 bits or more"
  want=$(desc "$R$RSA") || want=""
  SERVED=""
  for port in $(sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }'); do
    scan=$(ssh-keyscan -T 5 -p "$port" 127.0.0.1 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk "$DESC") || scan=""
    SERVED="${SERVED}served on $port (sshd): ${scan:-nothing}"$'\n'
    [ "$scan" = "$want" ] || problem "port $port serves ${scan:-nothing}, not ${want:-an RSA key}"
  done
  if [ "$PLATFORM" = unraid ]; then
    [ "$(fp "$R/boot/config/ssh/ssh_host_rsa_key")" = "$(fp "$R$RSA")" ] \
      || problem "the flash's /boot/config/ssh/ssh_host_rsa_key is not $RSA's key, so the next boot serves another"
    grep -qxF "HostKey $RSA" "$R/boot/config/ssh/sshd_config" 2>/dev/null \
      || problem "the flash's sshd_config has no HostKey $RSA line"
  fi
  [ -z "$PROBLEM" ]
}

# state: STATE from the files under /etc/ssh and the served test; PROBLEM says what fails that test.
state() {
  local served
  PROBLEM=""
  tailscale
  sshd_served || true
  served=$PROBLEM PROBLEM=""
  if [ -e "$R$REC" ]; then
    STATE=swapped PROBLEM=$served
    [ -z "$TS_OWN" ] || problem "tailscaled holds an RSA key of its own, $TS_OWN"
    [ "$TS_AFTER" != no ] || problem "tailscaled has not restarted since the swap"
  elif [ -e "$OLD" ]; then
    STATE=swapping
  elif [ -e "$NEW" ] && ! rsa4096 "$NEW"; then
    STATE=drift PROBLEM="$(lp "$NEW") is not an RSA key of 4096 bits or more"
  elif [ -e "$NEW.pub" ] && marked "new $(fp "$NEW")"; then
    STATE=staged
  elif [ ! -e "$NEW" ] && [ -z "$served" ] && [ -z "$TS_OWN" ]; then
    STATE=rotated
  else
    STATE=original
  fi
}
next_step() {
  case $STATE in
    original) cmd stage ;;
    staged) printf '%s on each client, then %s' "$(cmd pin "$NAME")" "$(cmd swap)" ;;
    swapping) printf '%s, which resumes' "$(cmd swap)" ;;
    swapped) if [ -z "$PROBLEM" ]; then printf '%s (ready: the served test passes)' "$(cmd empty)"; else
      printf '%s once the served test passes; %s shows it' "$(cmd empty)" "$(cmd check)"
      case $PROBLEM in *"tailscaled has not restarted"*)
        printf '; if tailscaled has not restarted a minute after the swap, %s again schedules it' "$(cmd swap)" ;;
      esac
    fi ;;
    rotated) printf none ;;
    drift) printf 'as root on %s: %s, then %s' "$NAME" "$(tc_cmd trash-put "$(lp "$NEW")")" "$(cmd stage)" ;;
  esac
}

do_check() {
  local f d ver
  platform && state
  ver=$(ssh -V 2>&1) || ver=unknown
  printf 'host: %s (%s, %s, %s)\n' "$NAME" "$OS" "$PLATFORM" "${ver%%[, ]*}"
  if [ "$HOSTKEYS" = "$RSA " ]; then
    printf 'hostkey: %s %s  (only HostKey in sshd -T)\n' "$RSA" "$(desc "$R$RSA")"
  else
    printf 'hostkey: %s (sshd -T)\n' "${HOSTKEYS:-none}"
  fi
  printf '%stailscale: %s\n' "$SERVED" "$TS"
  for f in "$E"/ssh_host_*_key; do
    [ ! -e "$f" ] || [[ " $HOSTKEYS" == *" $(lp "$f") "* ]] || {
      d=$(desc "$f") || d=""
      printf 'unserved: %s %s (not served; harmless)\n' "$(lp "$f")" "${d%% *}"
    }
  done
  if have_trash; then printf 'trash-cli: %s\n' "$(tc trash-put --version 2>/dev/null </dev/null | head -n 1)"; else
    printf 'trash-cli: missing (%s)\n' "$(trash_install)"
  fi
  case $STATE in drift | swapped) [ -z "$PROBLEM" ] || printf 'problem: %s\n' "$PROBLEM" ;; esac
  printf 'state: %s\nnext: %s\n' "$STATE" "$(next_step)"
  [ "$STATE" = rotated ] || exit 1
}

stage_ok() {
  platform && need_sshd && state && no_ts_key
  case $STATE in original | staged) ;; *) die 3 wrong-state "$NAME is in state $STATE, past staging" "$(next_step)" ;; esac
}

# do_keys: each host key file with its fingerprint, whether the marker holds it, and its public line.
do_keys() {
  local f l st k t b
  stage_ok
  for f in "$E"/ssh_host_*_key "$R"/boot/config/ssh/ssh_host_*_key; do
    [ -e "$f" ] || continue
    l=$(ssh-keygen -y -P '' -f "$f" 2>/dev/null) || die 1 save-failed "ssh-keygen -y cannot read $(lp "$f")" \
      "check $(lp "$f") on $NAME, then rerun $(cmd stage)"
    # shellcheck disable=SC2086 # the line's words: type, blob, comment
    set -f && set -- $l && set +f
    [ ! -e "$f.pub" ] || { read -r t b _ <"$f.pub" && [ "$t $b" = "$1 $2" ]; } || die 1 save-failed \
      "pubkey-mismatch: $(lp "$f").pub is not the public half of $(lp "$f")" \
      "as root on $NAME: ssh-keygen -y -f $(lp "$f") > $(lp "$f").pub, then rerun $(cmd stage)"
    k=$(fp "$f") st=unsaved
    ! grep -q "^saved $k " "$R$MARK" 2>/dev/null || st=saved
    ! marked "saved $k $(lp "$f")" || st=marked
    printf 'key %s %s %s %s %s\n' "$(lp "$f")" "$k" "$st" "$1" "$2"
  done
}

valid_path() {
  [[ $1 =~ ^(/etc/ssh|/boot/config/ssh)/ssh_host_[a-z0-9_]+_key$ ]] \
    || die 2 bad-usage "not a host key path: $1" "run host.sh through scripts/hostkey-rotate.sh"
}
do_cat() { valid_path "$1" && { cat "$R$1" || exit $?; }; }
do_mark() {
  valid_path "$2" && [[ $1 =~ ^SHA256:[A-Za-z0-9+/]+$ ]] || die 2 bad-usage "not a fingerprint: $1" "run host.sh through scripts/hostkey-rotate.sh"
  marked "saved $1 $2" || printf 'saved %s %s\n' "$1" "$2" >>"$R$MARK"
}

do_stage() {
  stage_ok
  if [ ! -e "$NEW" ]; then
    ssh-keygen -q -t rsa -b 4096 -N '' -C '' -f "$NEW"
    changed "generated $(lp "$NEW")"
  fi
  [ -e "$NEW.pub" ] || ssh-keygen -y -f "$NEW" >"$NEW.pub"
  # Under umask 077 the .pub is root's alone, and pin and prune read it as the ssh login.
  chmod 644 "$NEW.pub"
  marked "new $(fp "$NEW")" || printf 'new %s\n' "$(fp "$NEW")" >>"$R$MARK"
  printf 'new %s %s\n' "$(fp "$NEW")" "$(lp "$NEW")"
  [ "$CHANGED" = nothing ] || printf 'changed: %s\n' "$CHANGED"
}

# pub_line TAG FILE: "TAG <type> <blob>" from FILE, which a .pub the ssh login cannot read would leave out of pin.
pub_line() {
  local t b
  [ -r "$2" ] || die 1 host-output-invalid "$NAME: $(lp "$2") is not readable by $(id -un); nothing was written" \
    "as root on $NAME: chmod 644 $(lp "$2"), then $(cmd "$OP")"
  read -r t b _ <"$2" || true
  printf '%s %s %s\n' "$1" "$t" "$b"
}
do_pubs() {
  local f
  for f in "$E"/ssh_host_*_key.pub; do [ ! -e "$f" ] || pub_line pub "$f"; done
  [ ! -e "$R$RSA.pub" ] || pub_line cur "$R$RSA.pub"
  [ ! -e "$NEW.pub" ] || pub_line new "$NEW.pub"
}

main() {
  VERB=$1 OP=$2 HOST=$3 NAME=$4
  shift 4
  cd /
  case $VERB in
    check | keys | cat | mark | stage | swap | empty | pubs) "do_$VERB" ${@+"$@"} ;;
    *) die 2 bad-usage "host.sh has no verb $VERB" "run it through scripts/hostkey-rotate.sh" ;;
  esac
}
