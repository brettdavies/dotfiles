#!/usr/bin/env bats
# Tests for scripts/hostkey-rotate.sh and the root side it streams to the target, scripts/hostkey-rotate/.
#
# Run: scripts/run-tests tests/hostkey-rotate.bats
#
# Nothing here reaches a real host, sudo, sshd, or ~/.ssh. setup_file copies the scripts into BATS_FILE_TMPDIR
# beside a stub key-save-1p.sh, makes throwaway keys with ssh-keygen, and builds a sandbox root per platform and
# state; each test copies the one it needs and points HOSTKEY_ROOT at it. Every other tool the scripts run is a
# stub ahead of PATH that appends its call to $LOG/calls:
# - sudo answers -v, drops -n and runs the rest, or refuses when SUDO_STUB_REFUSE is set;
# - ssh answers -G with the alias and port 22, and `id -u` with SSH_STUB_UID. It fails as SSH_STUB_FAIL says
#   (hostkey, refused, drop, or exit2 for the verb's own call), for SSH_STUB_FAIL_ALIAS alone when that is set,
#   answers the pubs verb with the file SSH_STUB_PUBS names, and otherwise runs the remote command here, with
#   ~/dotfiles/scripts/ meaning the copied scripts;
# - sshd -t fails when the root holds sshd-t-fail; sshd -T lists the HostKey line's key when the config has one,
#   else each default key, then the root's sshd-extra lines and port 22;
# - ssh-keyscan prints the .pub of each key sshd -T lists, or the root's keyscan file;
# - pgrep and ps report a tailscaled with TS_STUB_ARGS and TS_STUB_ETIMES when TS_STUB_ARGS is set;
# - trash-put, trash-list, and trash-rm keep one index in the test's TRASH, recording each path with its directory's
#   symlinks resolved as trash-cli does; trash-put fails when TRASH_STUB_FAIL is set, and trash-rm keeps every
#   entry when TRASH_STUB_KEEP is set; uvx, inside the
#   Unraid and macOS roots, runs what follows the pinned trash-cli;
# - systemctl (failing reload when SYSTEMCTL_STUB_FAIL is set), systemd-run (failing on a --unit it already made, as
#   systemd does while the timer stays loaded), setsid, hostname, and the Unraid
#   root's rc.sshd and rc.tailscale only record.
# run-tests: parallel

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup_file() {
  load lib/platform
  export FIX="$BATS_FILE_TMPDIR/fix" STUBS="$BATS_FILE_TMPDIR/stubs" SCRIPTS="$BATS_FILE_TMPDIR/scripts"
  mkdir -p "$FIX/keys" "$STUBS" "$SCRIPTS"
  cp -R "$REPO_ROOT/scripts/hostkey-rotate.sh" "$REPO_ROOT/scripts/hostkey-rotate" "$SCRIPTS/"
  stub_uname "$STUBS"
  local t
  for t in ecdsa ed25519; do ssh-keygen -q -t "$t" -N '' -C '' -f "$FIX/keys/ssh_host_${t}_key"; done
  ssh-keygen -q -t rsa -b 1024 -N '' -C '' -f "$FIX/keys/ssh_host_rsa_key"
  ssh-keygen -q -t rsa -b 4096 -N '' -C '' -f "$FIX/new"
  ssh-keygen -q -t ecdsa -N '' -C '' -f "$FIX/regen"
  NEW_FPR=$(fpr "$FIX/new.pub") OLD_RSA_FPR=$(fpr "$FIX/keys/ssh_host_rsa_key.pub")
  export NEW_FPR OLD_RSA_FPR
  write_stubs
  for t in debian unraid macos; do mkroot "$t" && mkstaged "$t"; done
  cp -Rp "$FIX/debian" "$FIX/debian-rotated"
  mv "$FIX/debian-rotated/etc/ssh/ssh_host_ecdsa_key" "$FIX/debian-rotated/etc/ssh/ssh_host_ed25519_key" "$FIX"
  cp -p "$FIX/new" "$FIX/debian-rotated/etc/ssh/ssh_host_rsa_key"
  cp -p "$FIX/new.pub" "$FIX/debian-rotated/etc/ssh/ssh_host_rsa_key.pub"
  echo 'HostKey /etc/ssh/ssh_host_rsa_key' >"$FIX/debian-rotated/etc/ssh/sshd_config.d/10-hostkey-rsa.conf"
}

setup() {
  export LOG="$BATS_TEST_TMPDIR/log" TRASH="$BATS_TEST_TMPDIR/trash" STUB_UNAME=Linux
  export HOSTKEY_KNOWN_HOSTS="$BATS_TEST_TMPDIR/known_hosts" HOSTKEY_STATE_DIR="$BATS_TEST_TMPDIR/state"
  mkdir -p "$LOG" "$TRASH"
  touch "$TRASH/index"
  PATH="$STUBS:$PATH"
}

# fpr FILE: the SHA256 fingerprint of a key or .pub file.
fpr() { ssh-keygen -lf "$1" | cut -d' ' -f2; }
# pub FILE: a .pub file's type and blob.
pub() { cut -d' ' -f1,2 "$1"; }

# stub NAME BODY: a read-only executable NAME in STUBS.
stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$STUBS/$1"
  chmod 555 "$STUBS/$1"
}

write_stubs() {
  local rec='printf "%s %s\n" "${0##*/}" "$*" >>"$LOG/calls"'
  stub sudo "$rec"'
[ -z "${SUDO_STUB_REFUSE:-}" ] || { echo "sudo: a password is required" >&2; exit 1; }
[ "$1" != -v ] || exit 0
[ "$1" != -n ] || shift
exec "$@"'
  stub ssh "$rec"'
[ "$1" != -V ] || { echo "OpenSSH_9.6p1 Ubuntu-3ubuntu13, OpenSSL 3.0.13" >&2; exit 0; }
while [ "$1" = -o ]; do shift 2; done
[ "$1" != -G ] || { printf "hostname %s\nport 22\n" "$2"; exit 0; }
alias=$1 && shift
[ -z "${SSH_STUB_FAIL_ALIAS:-}" ] || [ "$alias" = "$SSH_STUB_FAIL_ALIAS" ] || SSH_STUB_FAIL=""
case ${SSH_STUB_FAIL:-}/$* in
  hostkey/*) echo "Host key verification failed." >&2; exit 255 ;;
  refused/*) echo "ssh: connect to host $alias port 22: Connection refused" >&2; exit 255 ;;
  drop/"id -u" | drop/"sudo -n true" | exit2/"id -u" | exit2/"sudo -n true") ;;
  drop/*) echo "Connection to $alias closed by remote host." >&2; exit 255 ;;
  exit2/*) echo "bash: line 1: syntax error near unexpected token" >&2; exit 2 ;;
esac
[ "$*" != "id -u" ] || { echo "${SSH_STUB_UID:-1000}"; exit 0; }
cmd=$*
case $cmd in *" pubs "*) [ -z "${SSH_STUB_PUBS:-}" ] || exec cat "$SSH_STUB_PUBS" ;; esac
exec bash -c "${cmd/#\~\/dotfiles\/scripts\//$SCRIPTS/}"'
  stub sshd "$rec"'
R=$HOSTKEY_ROOT
[ "$1" != -t ] || exec test ! -e "$R/sshd-t-fail"
if [ -e "$R/etc/ssh/sshd_config.d/10-hostkey-rsa.conf" ] || grep -qx "HostKey /etc/ssh/ssh_host_rsa_key" "$R/etc/ssh/sshd_config"; then
  echo "hostkey /etc/ssh/ssh_host_rsa_key"
else
  for t in rsa ecdsa ed25519; do [ ! -e "$R/etc/ssh/ssh_host_${t}_key" ] || echo "hostkey /etc/ssh/ssh_host_${t}_key"; done
fi
[ ! -e "$R/sshd-extra" ] || cat "$R/sshd-extra"
echo "port 22"'
  stub ssh-keyscan "$rec"'
[ ! -e "$HOSTKEY_ROOT/keyscan" ] || exec cat "$HOSTKEY_ROOT/keyscan"
sshd -T | while read -r k p; do [ "$k" != hostkey ] || printf "127.0.0.1 %s\n" "$(cut -d" " -f1,2 "$HOSTKEY_ROOT$p.pub")"; done'
  stub systemctl "$rec"'
[ "$1" != reload ] || [ -z "${SYSTEMCTL_STUB_FAIL:-}" ] || exit 1'
  stub systemd-run "$rec"'
u=$2 && touch "$LOG/units" && ! grep -qxF -- "$u" "$LOG/units" || { echo "Unit ${u#--unit=}.timer was already loaded" >&2; exit 1; }
echo "$u" >>"$LOG/units"'
  stub setsid "$rec"
  stub hostname 'echo TestBox'
  stub pgrep '[ -n "${TS_STUB_ARGS:-}" ] && echo 4242'
  stub ps "case \"\$*\" in
  '-o args= -p 4242') printf '%s\n' \"\$TS_STUB_ARGS\" ;;
  '-o etimes= -p 4242') echo \"\${TS_STUB_ETIMES:-0}\" ;;
  *) exec $(command -v ps) \"\$@\" ;;
esac"
  stub trash-put 'printf "trash-put %s (home %s)\n" "$*" "$HOME" >>"$LOG/calls"
[ "$1" != --version ] || { echo "trash-put 0.17.1.14"; exit 0; }
[ -z "${TRASH_STUB_FAIL:-}" ] || { echo "trash-put: cannot trash $1" >&2; exit 1; }
for p; do
  d=$(cd -P "${p%/*}" && pwd -P) && n=$(wc -l <"$TRASH/index") && mv "$p" "$TRASH/$n" \
    && printf "2026-12-07 00:00:00 %s/%s\n" "$d" "${p##*/}" >>"$TRASH/index"
done'
  stub trash-list 'cat "$TRASH/index"'
  stub trash-rm "$rec"'
[ -z "${TRASH_STUB_KEEP:-}" ] || exit 0
grep -vxF "2026-12-07 00:00:00 $1" "$TRASH/index" >"$TRASH/index.new" || true
mv "$TRASH/index.new" "$TRASH/index"'
  printf '#!/usr/bin/env bash\n%s\n%s\n' "$rec" '[ "$1 $2 $3" = "--no-config --from trash-cli==0.17.1.14" ] && shift 3 && exec "$@"' >"$FIX/uvx"
  printf '#!/usr/bin/env bash\n%s\n' "$rec" >"$FIX/rc"
  cat >"$SCRIPTS/key-save-1p.sh" <<'EOF'
#!/usr/bin/env bash
n=$(($(cat "$LOG/ks-n" 2>/dev/null || echo 0) + 1)) && echo "$n" >"$LOG/ks-n"
printf '%s\n' "$*" >>"$LOG/ks-argv"
cat >>"$LOG/ks-stdin"
if [ "$n" = "${KS_STUB_FAIL_AT:-0}" ]; then
  printf 'ERROR: op-save-failed: op item create failed\nchanged: nothing\nnext: rerun\n' >&2
  exit 1
fi
while [ $# -gt 0 ]; do case $1 in --pubkey) pk=$2 && shift 2 ;; --path) path=$2 && shift 2 ;; *) shift ;; esac; done
printf 'saved: %s id%s RETIRED - SSH Key - host %s\n' "$(printf '%s\n' "$pk" | ssh-keygen -lf - | cut -d' ' -f2)" "$n" "$path"
EOF
  chmod 555 "$FIX/uvx" "$FIX/rc" "$SCRIPTS/key-save-1p.sh"
}

# mkroot PLATFORM: the sandbox root FIX/PLATFORM in state original, holding the old key set.
mkroot() {
  local r=$FIX/$1
  if [ "$1" = macos ]; then mkdir -p "$r/private/etc" && ln -s private/etc "$r/etc"; fi
  mkdir -p "$r/etc/ssh/sshd_config.d" "$r/root"
  cp -p "$FIX"/keys/* "$r/etc/ssh/"
  printf 'Include /etc/ssh/sshd_config.d/*.conf\nPort 22\n' >"$r/etc/ssh/sshd_config"
  case $1 in
    debian) printf 'ID=ubuntu\nID_LIKE=debian\n' >"$r/etc/os-release" ;;
    unraid)
      echo 'version="7.2.8"' >"$r/etc/unraid-version"
      mkdir -p "$r/boot/config/ssh" "$r/etc/rc.d" "$r/root/.local/bin"
      cp -p "$FIX"/keys/* "$r/boot/config/ssh/"
      printf 'Port 22\nMatch User nobody\n  X11Forwarding no\n' | tee "$r/boot/config/ssh/sshd_config" >"$r/etc/ssh/sshd_config"
      cp -p "$FIX/rc" "$r/etc/rc.d/rc.sshd" && cp -p "$FIX/rc" "$r/etc/rc.d/rc.tailscale"
      cp -p "$FIX/uvx" "$r/root/.local/bin/uvx"
      ;;
    macos) mkdir -p "$r/opt/homebrew/bin" "$r/var/root" && cp -p "$FIX/uvx" "$r/opt/homebrew/bin/uvx" ;;
  esac
}

# mkstaged PLATFORM: FIX/PLATFORM-staged, with the RSA-4096 key staged and the marker naming every old key file.
mkstaged() {
  local r=$FIX/$1-staged f
  cp -Rp "$FIX/$1" "$r"
  cp -p "$FIX/new" "$r/etc/ssh/ssh_host_rsa_key.new" && cp -p "$FIX/new.pub" "$r/etc/ssh/ssh_host_rsa_key.new.pub"
  for f in "$r"/etc/ssh/ssh_host_*_key "$r"/boot/config/ssh/ssh_host_*_key; do
    if [ -e "$f" ]; then printf 'saved %s %s\n' "$(fpr "$f.pub")" "${f#"$r"}"; fi
  done >"$r/etc/ssh/hostkey-rotate.saved"
  printf 'new %s\n' "$NEW_FPR" >>"$r/etc/ssh/hostkey-rotate.saved"
  chmod 600 "$r/etc/ssh/hostkey-rotate.saved"
}

# use LAYOUT [AS]: copies the sandbox root LAYOUT to this test's AS and points R and HOSTKEY_ROOT at it; RP is R
# with its symlinks resolved, as trash-cli records paths.
use() {
  R=$BATS_TEST_TMPDIR/${2:-$1}
  cp -Rp "$FIX/$1" "$R"
  RP=$(cd -P "$R" && pwd -P)
  export HOSTKEY_ROOT=$R
}

# swapping before|after: R's staged swap stopped after the copy to .retired, before or after the rename.
swapping() {
  local e=$R/etc/ssh
  cp -p "$e/ssh_host_rsa_key" "$e/ssh_host_rsa_key.retired"
  cp -p "$e/ssh_host_rsa_key.pub" "$e/ssh_host_rsa_key.retired.pub"
  if [ "$1" = after ]; then
    mv "$e/ssh_host_rsa_key.new.pub" "$e/ssh_host_rsa_key.pub" && mv "$e/ssh_host_rsa_key.new" "$e/ssh_host_rsa_key"
  fi
}

# logged PATTERN: waits up to 2 s for a line in LOG/calls, which a stub the script backgrounds writes late.
logged() {
  for _ in $(seq 20); do
    grep -q "$1" "$LOG/calls" && return 0
    sleep 0.1
  done
  return 1
}

hr() { run --separate-stderr "$SCRIPTS/hostkey-rotate.sh" "$@"; }

@test "check: each state's layout prints its state: and next:, and exits 0 only once rotated" {
  use debian
  hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\nstate: original\nnext: scripts/hostkey-rotate.sh stage --host local' ]]
  use debian-staged
  hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\nstate: staged\nnext: scripts/hostkey-rotate.sh pin --host testbox on each client, then scripts/hostkey-rotate.sh swap --host local' ]]
  use debian-staged swapping
  swapping before
  hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\nstate: swapping\nnext: scripts/hostkey-rotate.sh swap --host local, which resumes' ]]
  use debian-staged drift
  cp -p "$FIX/keys/ssh_host_rsa_key" "$R/etc/ssh/ssh_host_rsa_key.new"
  hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\nproblem: /etc/ssh/ssh_host_rsa_key.new is not an RSA key of 4096 bits or more\nstate: drift\nnext: as root on testbox: trash-put /etc/ssh/ssh_host_rsa_key.new, then scripts/hostkey-rotate.sh stage --host local' ]]
  use debian-rotated
  cp -p "$FIX/regen" "$R/etc/ssh/ssh_host_ecdsa_key"
  hr check --host local
  [ "$status" -eq 0 ]
  [[ $output == "host: testbox (Linux, debian, OpenSSH_9.6p1)"$'\n'* ]]
  [[ $output == *$'\nhostkey: /etc/ssh/ssh_host_rsa_key RSA 4096 '"$NEW_FPR"$'  (only HostKey in sshd -T)\n'* ]]
  [[ $output == *$'\nserved on 22 (sshd): RSA 4096 '"$NEW_FPR"$'\n'* ]]
  [[ $output == *$'\nunserved: /etc/ssh/ssh_host_ecdsa_key ECDSA (not served; harmless)\n'* ]]
  [[ $output == *$'\ntrash-cli: trash-put 0.17.1.14\n'* ]]
  [[ $output == *$'\nstate: rotated\nnext: none' ]]
}

@test "check: a tailscaled RSA key of its own fails the served test, under --state, -statedir, or the default" {
  use debian-rotated
  mkdir -p "$R/var/lib/tailscale/ssh" "$R/boot/config/plugins/tailscale/state/ssh" "$R/srv/ssh"
  cp -p "$FIX/keys/ssh_host_rsa_key" "$R/var/lib/tailscale/ssh/"
  TS_STUB_ARGS='/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state --port=41641' hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\ntailscale: var root /var/lib/tailscale, own RSA key: /var/lib/tailscale/ssh/ssh_host_rsa_key, started after swap: n/a\n'* ]]
  TS_STUB_ARGS='/usr/sbin/tailscaled' hr check --host local
  [ "$status" -eq 1 ]
  mv "$R/var/lib/tailscale/ssh/ssh_host_rsa_key" "$R/boot/config/plugins/tailscale/state/ssh/"
  TS_STUB_ARGS='/usr/local/sbin/tailscaled -statedir /boot/config/plugins/tailscale/state' hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *"own RSA key: /boot/config/plugins/tailscale/state/ssh/ssh_host_rsa_key,"* ]]
  mv "$R/boot/config/plugins/tailscale/state/ssh/ssh_host_rsa_key" "$R/srv/ssh/"
  TS_STUB_ARGS='tailscaled --state=/srv/ts.state' hr check --host local
  [ "$status" -eq 0 ]
  [[ $output == *$'\ntailscale: var root none (own-key test not applicable), own RSA key: none, started after swap: n/a\n'* ]]
  cp -p "$FIX/keys/ssh_host_ed25519_key" "$R/var/lib/tailscale/ssh/"
  TS_STUB_ARGS='/usr/sbin/tailscaled' hr check --host local
  [ "$status" -eq 0 ]
}

@test "check: sudo -n on every call; sudo-refused names sudo -v here and --host local remotely; a root login runs no sudo" {
  use debian-rotated
  hr check --host local
  [ "$status" -eq 0 ]
  grep '^sudo ' "$LOG/calls" >"$BATS_TEST_TMPDIR/sudo"
  [ -s "$BATS_TEST_TMPDIR/sudo" ]
  run ! grep -qv '^sudo -n ' "$BATS_TEST_TMPDIR/sudo"
  SUDO_STUB_REFUSE=1 hr check --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: sudo-refused: "* ]]
  [[ $stderr == *$'\nchanged: nothing\nnext: sudo -v, then scripts/hostkey-rotate.sh check --host local'* ]]
  SUDO_STUB_REFUSE=1 hr swap --host local
  [ "$status" -eq 3 ]
  [[ $stderr == *$'\nERROR: sudo-refused: sudo on this machine refused\nchanged: nothing\nnext: sudo -v, then scripts/hostkey-rotate.sh swap --host local' ]]
  SUDO_STUB_REFUSE=1 hr check --host pi
  [ "$status" -eq 3 ]
  [[ $stderr == *$'\nnext: on pi itself: scripts/hostkey-rotate.sh check --host local'* ]]
  : >"$LOG/calls"
  SSH_STUB_UID=0 hr check --host pi
  [ "$status" -eq 0 ]
  run ! grep -q '^sudo ' "$LOG/calls"
}

@test "transport: every ssh call carries both options; 255 is host-key-unverified or unreachable" {
  use debian-staged
  hr stage --host pi
  [ "$status" -eq 0 ]
  grep '^ssh ' "$LOG/calls" | grep -v '^ssh -V$' >"$BATS_TEST_TMPDIR/ssh"
  [ "$(wc -l <"$BATS_TEST_TMPDIR/ssh")" -ge 4 ]
  run ! grep -qv '^ssh -o BatchMode=yes -o StrictHostKeyChecking=yes pi ' "$BATS_TEST_TMPDIR/ssh"
  SSH_STUB_FAIL=hostkey hr check --host pi
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: host-key-unverified: "* ]]
  [[ $stderr == *$'\nnext: run scripts/hostkey-rotate.sh pin --host pi --print on a client that trusts it'* ]]
  SSH_STUB_FAIL=refused hr swap --host pi
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: unreachable: pi: ssh failed: ssh: connect to host pi port 22: Connection refused"$'\nchanged: nothing\n'* ]]
  SSH_STUB_FAIL=drop hr swap --host pi
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: unreachable: pi: ssh failed: Connection to pi closed by remote host."$'\nchanged: unknown: the connection dropped while swap ran\nnext: check that ssh pi works, then scripts/hostkey-rotate.sh check --host pi, then scripts/hostkey-rotate.sh swap --host pi' ]]
  SSH_STUB_FAIL=exit2 hr check --host pi
  [ "$status" -eq 1 ]
  [[ $stderr == *$'\nERROR: internal: pi: the root side exited 2: bash: line 1: syntax error near unexpected token\nchanged: nothing\n'* ]]
}

@test "stage: saves each old key once, on stdin, marks it, and makes an RSA-4096 key" {
  local t line new out err
  use debian
  hr stage --host pi
  [ "$status" -eq 0 ]
  out=$output err=$stderr
  [ "$(wc -l <"$LOG/ks-argv")" -eq 3 ]
  for t in ecdsa ed25519 rsa; do
    grep -qxF -- "--retired --role host --machine pi --path /etc/ssh/ssh_host_${t}_key --pubkey $(pub "$FIX/keys/ssh_host_${t}_key.pub")" "$LOG/ks-argv"
    line=$(sed -n 2p "$FIX/keys/ssh_host_${t}_key")
    grep -qxF -- "$line" "$LOG/ks-stdin"
    run ! grep -qF -- "$line" "$LOG/ks-argv" "$LOG/calls"
    [[ $out != *"$line"* && $err != *"$line"* ]]
    grep -qx "saved $(fpr "$FIX/keys/ssh_host_${t}_key.pub") /etc/ssh/ssh_host_${t}_key" "$R/etc/ssh/hostkey-rotate.saved"
    [[ $out == *"old: $(fpr "$FIX/keys/ssh_host_${t}_key.pub") /etc/ssh/ssh_host_${t}_key"$'\n'* ]]
  done
  new=$(fpr "$R/etc/ssh/ssh_host_rsa_key.new")
  [ "$(ssh-keygen -lf "$R/etc/ssh/ssh_host_rsa_key.new.pub" | awk '{ print $1, $NF }')" = '4096 (RSA)' ]
  grep -qx "new $new" "$R/etc/ssh/hostkey-rotate.saved"
  [ "$(grep -c '^saved: SHA256:[^ ]* id[0-9] RETIRED - SSH Key - host /etc/ssh/ssh_host_[a-z0-9]*_key (/etc/ssh/ssh_host_[a-z0-9]*_key)$' <<<"$out")" -eq 3 ]
  [[ $out == *$'\nnew: '"$new"$' /etc/ssh/ssh_host_rsa_key.new\nchanged: saved /etc/ssh/ssh_host_ecdsa_key to 1Password (id1); marked /etc/ssh/ssh_host_ecdsa_key; '* ]]
  [[ $out == *$'; generated /etc/ssh/ssh_host_rsa_key.new\nnext: scripts/hostkey-rotate.sh pin --host pi on each client, then scripts/hostkey-rotate.sh swap --host pi' ]]
  hr stage --host pi
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$LOG/ks-argv")" -eq 3 ]
  [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key.new")" = "$new" ]
  [[ $(ls -ld "$R/etc/ssh/ssh_host_rsa_key.new.pub") == -rw-r--r--* ]]
}

@test "stage: a key-save-1p.sh failure is save-failed with what was saved and marked, and the rerun finishes" {
  use debian
  cp -p "$FIX/new" "$R/etc/ssh/ssh_host_rsa_key.new" && cp -p "$FIX/new.pub" "$R/etc/ssh/ssh_host_rsa_key.new.pub"
  KS_STUB_FAIL_AT=2 hr stage --host local
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: save-failed: op-save-failed: op item create failed (saving /etc/ssh/ssh_host_ed25519_key from testbox)"$'\n'* ]]
  [[ $stderr == *$'\nchanged: saved /etc/ssh/ssh_host_ecdsa_key to 1Password (id1); marked /etc/ssh/ssh_host_ecdsa_key\n'* ]]
  hr stage --host local
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '--path /etc/ssh/ssh_host_ecdsa_key ' "$LOG/ks-argv")" -eq 1 ]
  [ "$(grep -c '^saved ' "$R/etc/ssh/hostkey-rotate.saved")" -eq 3 ]
  grep -qx "new $NEW_FPR" "$R/etc/ssh/hostkey-rotate.saved"
}

@test "stage on Unraid saves each fingerprint once and marks both copies" {
  use unraid
  cp -p "$FIX/new" "$R/etc/ssh/ssh_host_rsa_key.new" && cp -p "$FIX/new.pub" "$R/etc/ssh/ssh_host_rsa_key.new.pub"
  hr stage --host local
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$LOG/ks-argv")" -eq 3 ]
  grep -qx "saved $(fpr "$FIX/keys/ssh_host_ed25519_key.pub") /boot/config/ssh/ssh_host_ed25519_key" "$R/etc/ssh/hostkey-rotate.saved"
  [ "$(grep -c '^saved ' "$R/etc/ssh/hostkey-rotate.saved")" -eq 6 ]
}

@test "stage refuses Dropbear and a tailscaled RSA key of its own before saving anything" {
  use debian dropbear
  mv "$R/etc/ssh/sshd_config" "$R/etc/ssh/sshd_config.off" && mkdir "$R/etc/dropbear"
  hr stage --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: unsupported-sshd: "* ]]
  use debian ts
  mkdir -p "$R/var/lib/tailscale/ssh" && cp -p "$FIX/keys/ssh_host_rsa_key" "$R/var/lib/tailscale/ssh/"
  TS_STUB_ARGS='/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state' hr stage --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: tailscale-own-keys: "* ]]
  [[ $stderr == *$'\nnext: as root on testbox: trash-put /var/lib/tailscale/ssh/ssh_host_rsa_key, then systemctl restart tailscaled, then scripts/hostkey-rotate.sh stage --host local' ]]
  [ ! -e "$LOG/ks-argv" ]
}

@test "stage is wrong-state in swapping, swapped, rotated, and drift, each with its next:" {
  use debian-staged swapping
  swapping before
  hr stage --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: wrong-state: testbox is in state swapping, past staging"$'\n'* ]]
  [[ $stderr == *$'\nnext: scripts/hostkey-rotate.sh swap --host local, which resumes' ]]
  use debian-staged swapped
  hr swap --host local
  [ "$status" -eq 0 ]
  hr stage --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: wrong-state: testbox is in state swapped, past staging"$'\n'* ]]
  [[ $stderr == *$'\nnext: scripts/hostkey-rotate.sh empty --host local (ready: the served test passes)' ]]
  use debian-rotated
  hr stage --host local
  [ "$status" -eq 3 ]
  [[ $stderr == *$'state rotated, past staging\nchanged: nothing\nnext: none' ]]
  use debian-staged drift
  cp -p "$FIX/keys/ssh_host_rsa_key" "$R/etc/ssh/ssh_host_rsa_key.new"
  hr stage --host local
  [ "$status" -eq 3 ]
  [[ $stderr == *$'state drift, past staging\nchanged: nothing\nnext: as root on testbox: trash-put /etc/ssh/ssh_host_rsa_key.new, then scripts/hostkey-rotate.sh stage --host local' ]]
  [ ! -e "$LOG/ks-argv" ]
}

@test "stage on macOS needs --save-via, and with it each key goes through ssh to that host" {
  export STUB_UNAME=Darwin
  use macos
  cp -p "$FIX/new" "$R/etc/ssh/ssh_host_rsa_key.new" && cp -p "$FIX/new.pub" "$R/etc/ssh/ssh_host_rsa_key.new.pub"
  hr stage --host local
  [ "$status" -eq 2 ]
  [[ $stderr == "ERROR: bad-usage: stage on macOS needs --save-via"* ]]
  [ ! -e "$LOG/calls" ]
  hr check --host local
  [[ $output == *$'\nnext: scripts/hostkey-rotate.sh stage --host local --save-via <alias of the Linux server>' ]]
  KS_STUB_FAIL_AT=1 hr stage --host local --save-via bigdaddy
  [ "$status" -eq 1 ]
  [[ $stderr == *$'\nnext: fix what key-save-1p.sh names, then scripts/hostkey-rotate.sh stage --host local --save-via bigdaddy, which saves only the keys not yet marked' ]]
  # As under a git hook: with SIGPIPE ignored, the host side's cat fails with EPIPE once the ssh stub exits.
  trap '' PIPE
  SSH_STUB_FAIL=hostkey SSH_STUB_FAIL_ALIAS=bigdaddy hr stage --host local --save-via bigdaddy
  trap - PIPE
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: host-key-unverified: bigdaddy: this client does not trust the host's key yet"$'\n'* ]]
  : >"$LOG/calls"
  : >"$LOG/ks-argv"
  hr stage --host local --save-via bigdaddy
  [ "$status" -eq 0 ]
  [ "$(grep -c '^ssh -o BatchMode=yes -o StrictHostKeyChecking=yes bigdaddy ~/dotfiles/scripts/key-save-1p.sh --retired ' "$LOG/calls")" -eq 3 ]
  grep -q -- '--machine testbox --path /etc/ssh/ssh_host_ed25519_key --pubkey ssh-ed25519 ' "$LOG/ks-argv"
  [ "$(grep -c '^saved ' "$R/etc/ssh/hostkey-rotate.saved")" -eq 3 ]
}

@test "pin: alias lines for the current and staged keys once each, the cache written once; --print changes nothing" {
  local want
  use debian-staged
  cp -p "$FIX/regen.pub" "$R/etc/ssh/ssh_host_extra_key.pub"
  want="pi $(pub "$FIX/keys/ssh_host_rsa_key.pub")"$'\n'"pi $(pub "$FIX/new.pub")"
  hr pin --host pi --print
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ ! -e "$HOSTKEY_KNOWN_HOSTS" ]
  [ ! -e "$HOSTKEY_STATE_DIR" ]
  hr pin --host pi
  [ "$status" -eq 0 ]
  [ "$(<"$HOSTKEY_KNOWN_HOSTS")" = "$want" ]
  [ "$(<"$HOSTKEY_STATE_DIR/pi.old")" = "$(cat "$FIX"/keys/*.pub | cut -d' ' -f1,2)" ]
  echo 'ssh-ed25519 kept' >>"$HOSTKEY_STATE_DIR/pi.old"
  hr pin --host pi
  [ "$status" -eq 0 ]
  [ "$(<"$HOSTKEY_KNOWN_HOSTS")" = "$want" ]
  grep -qx 'ssh-ed25519 kept' "$HOSTKEY_STATE_DIR/pi.old"
  run ! grep -q '^sudo ' "$LOG/calls"
}

@test "pin --new-only writes only the staged key, and is not-staged when the current key is under 4096 bits" {
  use debian-staged
  hr pin --host pi --new-only
  [ "$status" -eq 0 ]
  [ "$(<"$HOSTKEY_KNOWN_HOSTS")" = "pi $(pub "$FIX/new.pub")" ]
  use debian
  hr pin --host pi --new-only
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: not-staged: "* ]]
}

@test "pin refuses host output that is not one ssh-rsa line, and a current key the host does not serve" {
  use debian-staged
  printf '%s\n' "cur $(pub "$FIX/keys/ssh_host_rsa_key.pub")" "cur * $(pub "$FIX/new.pub")" >"$BATS_TEST_TMPDIR/two-cur"
  SSH_STUB_PUBS="$BATS_TEST_TMPDIR/two-cur" hr pin --host pi
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: host-output-invalid: pi: its reply holds a cur or new line that is not one ssh-rsa key; nothing was written"$'\n'* ]]
  SSH_STUB_PUBS="$BATS_TEST_TMPDIR/two-cur" hr pin --host pi --print
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  printf '%s\n' "cur $(pub "$FIX/new.pub")" "pub $(pub "$FIX/new.pub")" >"$BATS_TEST_TMPDIR/unserved"
  SSH_STUB_PUBS="$BATS_TEST_TMPDIR/unserved" hr pin --host pi
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: host-output-invalid: pi: the current key it names is not one ssh-keyscan reads from it; nothing was written"$'\n'* ]]
  if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$R/etc/ssh/ssh_host_rsa_key.new.pub"
    hr pin --host pi
    [ "$status" -eq 1 ]
    [[ $stderr == "ERROR: host-output-invalid: pi: /etc/ssh/ssh_host_rsa_key.new.pub is not readable by "*"; nothing was written"$'\n'* ]]
    [[ $stderr == *$'\nnext: as root on pi: chmod 644 /etc/ssh/ssh_host_rsa_key.new.pub, then scripts/hostkey-rotate.sh pin --host pi' ]]
    chmod 644 "$R/etc/ssh/ssh_host_rsa_key.new.pub"
  fi
  [ ! -e "$HOSTKEY_KNOWN_HOSTS" ]
  [ ! -e "$HOSTKEY_STATE_DIR" ]
  : >"$R/keyscan"
  hr pin --host pi
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: unreachable: ssh-keyscan -p 22 pi returned no key for pi"$'\n'* ]]
  [ "$(grep -c '^ERROR: ' <<<"$stderr")" -eq 1 ]
}

@test "pin after the swap caches nothing, and prune without a cache names ssh-keygen -R" {
  use debian-rotated
  hr pin --host pi
  [ "$status" -eq 0 ]
  [ "$(<"$HOSTKEY_KNOWN_HOSTS")" = "pi $(pub "$FIX/new.pub")" ]
  [ ! -e "$HOSTKEY_STATE_DIR/pi.old" ]
  hr prune --host pi
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: no-pin-cache: "*$'\nnext: ssh-keygen -R pi -f '"$HOSTKEY_KNOWN_HOSTS"', which drops every pi line, then scripts/hostkey-rotate.sh pin --host pi' ]]
}

@test "swap on Debian: the drop-in, a reload, every old file recorded and trashed, and the tailscaled restart" {
  local t
  use debian-staged
  export TS_STUB_ARGS='/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state' TS_STUB_ETIMES=100
  hr swap --host local
  [ "$status" -eq 0 ]
  [ "$(<"$R/etc/ssh/sshd_config.d/10-hostkey-rsa.conf")" = 'HostKey /etc/ssh/ssh_host_rsa_key' ]
  [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key")" = "$NEW_FPR" ]
  [ ! -e "$R/etc/ssh/ssh_host_rsa_key.new" ]
  grep -qx 'systemctl reload ssh.service' "$LOG/calls"
  grep -qE '^systemd-run --on-active=5 --unit=hostkey-rotate-tailscaled-[0-9]+ systemctl restart tailscaled$' "$LOG/calls"
  for t in ecdsa_key ecdsa_key.pub ed25519_key ed25519_key.pub; do
    [ ! -e "$R/etc/ssh/ssh_host_$t" ]
    grep -qx "$(fpr "$FIX/keys/ssh_host_$t") /etc/ssh/ssh_host_$t" "$R/etc/ssh/hostkey-rotate.trashed"
    grep -qx "2026-12-07 00:00:00 $RP/etc/ssh/ssh_host_$t" "$TRASH/index"
  done
  grep -qx "$OLD_RSA_FPR /etc/ssh/ssh_host_rsa_key.retired" "$R/etc/ssh/hostkey-rotate.trashed"
  grep -qx -- '- /etc/ssh/hostkey-rotate.saved' "$R/etc/ssh/hostkey-rotate.trashed"
  [ ! -e "$R/etc/ssh/ssh_host_rsa_key.retired" ]
  [ ! -e "$R/etc/ssh/hostkey-rotate.saved" ]
  grep -qx "trash-put $R/etc/ssh/ssh_host_ecdsa_key (home $R/root)" "$LOG/calls"
  [[ $output == "swapped: testbox serves RSA 4096 $NEW_FPR"$'\n'* ]]
  [[ $output == *"; scheduled a tailscaled restart"$'\n'* ]]
  hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\nproblem: tailscaled has not restarted since the swap\nstate: swapped\n'* ]]
  hr swap --host local
  [ "$status" -eq 0 ]
  [ "$(grep -c '^systemd-run ' "$LOG/calls")" -eq 2 ]
}

@test "swap rolls back on sshd -t, on a second HostKey, and on a read-back mismatch" {
  local how reason
  for how in sshd-t-fail sshd-extra keyscan; do
    use debian-staged "$how"
    : >"$LOG/calls"
    case $how in
      sshd-t-fail) touch "$R/sshd-t-fail" && reason=sshd-config-invalid ;;
      sshd-extra) echo 'hostkey /etc/ssh/ssh_host_ed25519_key' >"$R/sshd-extra" && reason=extra-hostkey ;;
      keyscan) echo "127.0.0.1 $(pub "$FIX/keys/ssh_host_rsa_key.pub")" >"$R/keyscan" && reason=readback-mismatch ;;
    esac
    hr swap --host local
    [ "$status" -eq 1 ]
    [[ $stderr == "ERROR: $reason: "*$'\nchanged: nothing\nnext: '* ]]
    [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key")" = "$OLD_RSA_FPR" ]
    [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key.pub")" = "$OLD_RSA_FPR" ]
    [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key.new")" = "$NEW_FPR" ]
    [ ! -e "$R/etc/ssh/ssh_host_rsa_key.retired" ]
    [ ! -e "$R/etc/ssh/sshd_config.d/10-hostkey-rsa.conf" ]
    [ -e "$R/etc/ssh/ssh_host_ed25519_key" ]
    [ "$(grep -cx 'systemctl reload ssh.service' "$LOG/calls")" -eq "$([ "$how" = keyscan ] && echo 2 || echo 1)" ]
  done
}

@test "swap resumes from swapping on either side of the rename" {
  local side
  for side in before after; do
    use debian-staged "$side"
    swapping "$side"
    hr swap --host local
    [ "$status" -eq 0 ]
    [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key")" = "$NEW_FPR" ]
    [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key.pub")" = "$NEW_FPR" ]
    [ ! -e "$R/etc/ssh/ssh_host_rsa_key.new" ]
    grep -qx "$OLD_RSA_FPR /etc/ssh/ssh_host_rsa_key.retired" "$R/etc/ssh/hostkey-rotate.trashed"
  done
}

@test "swap's rerun trashes a recorded key that is back, and lists a regenerated one" {
  use debian-staged
  hr swap --host local
  [ "$status" -eq 0 ]
  cp "$FIX/keys/ssh_host_ed25519_key" "$R/etc/ssh/"
  cp "$FIX/regen" "$R/etc/ssh/ssh_host_ecdsa_key"
  hr swap --host local
  [ "$status" -eq 0 ]
  [ ! -e "$R/etc/ssh/ssh_host_ed25519_key" ]
  [ "$(fpr "$R/etc/ssh/ssh_host_ecdsa_key")" = "$(fpr "$FIX/regen.pub")" ]
  [[ $output == "regenerated: /etc/ssh/ssh_host_ecdsa_key (new keys the OS made; not served, harmless)"$'\n'* ]]
  [[ $output == *$'\nchanged: trashed /etc/ssh/ssh_host_ed25519_key\n'* ]]
}

@test "swap on Unraid: both configs get the HostKey line before the first Match, and the flash gets the pair" {
  use unraid-staged
  TS_STUB_ARGS='/usr/local/sbin/tailscaled -statedir /boot/config/plugins/tailscale/state' TS_STUB_ETIMES=100 \
    hr swap --host local
  [ "$status" -eq 0 ]
  [ "$(<"$R/boot/config/ssh/sshd_config")" = $'Port 22\nHostKey /etc/ssh/ssh_host_rsa_key\nMatch User nobody\n  X11Forwarding no' ]
  [ "$(<"$R/etc/ssh/sshd_config")" = "$(<"$R/boot/config/ssh/sshd_config")" ]
  [ "$(fpr "$R/boot/config/ssh/ssh_host_rsa_key")" = "$NEW_FPR" ]
  [ "$(fpr "$R/boot/config/ssh/ssh_host_rsa_key.pub")" = "$NEW_FPR" ]
  [ ! -e "$R/boot/config/ssh/ssh_host_ed25519_key" ]
  grep -q " /boot/config/ssh/ssh_host_ed25519_key$" "$R/etc/ssh/hostkey-rotate.trashed"
  grep -qx 'rc.sshd reload' "$LOG/calls"
  grep -qx "uvx --no-config --from trash-cli==0.17.1.14 trash-put $R/etc/ssh/ssh_host_ecdsa_key" "$LOG/calls"
  logged 'rc.tailscale restart'
}

@test "swap and empty on macOS: the drop-in, no reload or restart, trash through uvx, and /etc's real path" {
  export STUB_UNAME=Darwin
  use macos-staged
  hr swap --host local
  [ "$status" -eq 0 ]
  [ "$(<"$R/etc/ssh/sshd_config.d/10-hostkey-rsa.conf")" = 'HostKey /etc/ssh/ssh_host_rsa_key' ]
  run ! grep -qE '^(systemctl|systemd-run|setsid|rc\.)' "$LOG/calls"
  grep -qx "uvx --no-config --from trash-cli==0.17.1.14 trash-put $R/etc/ssh/ssh_host_ed25519_key" "$LOG/calls"
  grep -qx "trash-put $R/etc/ssh/ssh_host_ed25519_key (home $R/var/root)" "$LOG/calls"
  grep -qx "2026-12-07 00:00:00 $RP/private/etc/ssh/ssh_host_ed25519_key" "$TRASH/index"
  hr empty --host local
  [ "$status" -eq 0 ]
  [ ! -s "$TRASH/index" ]
}

@test "swap on Unraid stops on a failed flash copy, its rerun copies the pair, and check reads the flash" {
  [ "$(id -u)" -ne 0 ] || skip "root writes a file its mode makes read-only"
  use unraid-staged
  export TS_STUB_ARGS='/usr/local/sbin/tailscaled -statedir /boot/config/plugins/tailscale/state' TS_STUB_ETIMES=100
  chmod 400 "$R/boot/config/ssh/ssh_host_rsa_key"
  hr swap --host local
  [ "$status" -eq 1 ]
  [[ $stderr == *$'\nERROR: internal: testbox: cp -p '* ]]
  [[ $stderr == *$'\nchanged: copied the old RSA pair to /etc/ssh/ssh_host_rsa_key.retired; moved the staged key to /etc/ssh/ssh_host_rsa_key\n'* ]]
  [ ! -e "$R/etc/ssh/hostkey-rotate.trashed" ]
  chmod 600 "$R/boot/config/ssh/ssh_host_rsa_key"
  hr swap --host local
  [ "$status" -eq 0 ]
  [ "$(fpr "$R/boot/config/ssh/ssh_host_rsa_key")" = "$NEW_FPR" ]
  cp -p "$FIX/keys/ssh_host_rsa_key" "$R/boot/config/ssh/ssh_host_rsa_key"
  hr check --host local
  [ "$status" -eq 1 ]
  [[ $output == *$'\nproblem: the flash\'s /boot/config/ssh/ssh_host_rsa_key is not /etc/ssh/ssh_host_rsa_key\'s key, so the next boot serves another\nstate: swapped\n'* ]]
}

@test "swap stops on a failed copy to .retired or a failed trash-put, and its rerun finishes" {
  if [ "$(id -u)" -ne 0 ]; then
    use debian-staged retired
    touch "$R/etc/ssh/ssh_host_rsa_key.retired.pub" && chmod 444 "$R/etc/ssh/ssh_host_rsa_key.retired.pub"
    hr swap --host local
    [ "$status" -eq 1 ]
    [[ $stderr == *$'\nERROR: internal: testbox: cp -p '*$'\nchanged: nothing\n'* ]]
    [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key")" = "$OLD_RSA_FPR" ]
  fi
  use debian-staged trashfail
  TRASH_STUB_FAIL=1 hr swap --host local
  [ "$status" -eq 1 ]
  [[ $stderr == *$'\nERROR: internal: testbox: '* ]]
  [[ $output != *swapped:* ]]
  hr swap --host local
  [ "$status" -eq 0 ]
  [ ! -e "$R/etc/ssh/ssh_host_ed25519_key" ]
}

@test "swap refuses with no trash-cli, an unsaved key file, or nothing staged, and changes nothing" {
  use unraid-staged
  mv "$R/root/.local/bin/uvx" "$BATS_TEST_TMPDIR/uvx"
  hr swap --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: trash-missing: no trash-cli for root on testbox (unraid)"$'\nchanged: nothing\n'*", then scripts/hostkey-rotate.sh swap --host local" ]]
  [ ! -e "$R/etc/ssh/ssh_host_rsa_key.retired" ]
  run ! grep -qx 'HostKey /etc/ssh/ssh_host_rsa_key' "$R/etc/ssh/sshd_config"
  [ "$(fpr "$R/etc/ssh/ssh_host_rsa_key")" = "$OLD_RSA_FPR" ]
  use debian-staged unsaved
  cp -p "$FIX/regen" "$R/etc/ssh/ssh_host_extra_key"
  hr swap --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: old-keys-not-saved: /etc/ssh/ssh_host_extra_key ($(fpr "$FIX/regen.pub")) on testbox has no saved line"* ]]
  [ ! -e "$R/etc/ssh/ssh_host_rsa_key.retired" ]
  use debian
  hr swap --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: not-staged: "*$'\nnext: scripts/hostkey-rotate.sh stage --host local' ]]
}

@test "empty: refuses until the served test passes and tailscaled restarted, then leaves nothing and the host rotated" {
  use debian-staged
  export TS_STUB_ARGS='/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state' TS_STUB_ETIMES=100
  hr swap --host local
  [ "$status" -eq 0 ]
  echo "127.0.0.1 $(pub "$FIX/keys/ssh_host_rsa_key.pub")" >"$R/keyscan"
  hr empty --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: not-swapped: testbox is not ready to empty: state swapped, and port 22 serves RSA 1024 "* ]]
  mv "$R/keyscan" "$R/keyscan.off"
  hr empty --host local
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: not-swapped: testbox is not ready to empty: state swapped, and tailscaled has not restarted since the swap"$'\n'* ]]
  [[ $stderr == *"; if tailscaled has not restarted a minute after the swap, scripts/hostkey-rotate.sh swap --host local again schedules it" ]]
  export TS_STUB_ETIMES=0
  TRASH_STUB_KEEP=1 hr empty --host local
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: trash-not-empty: on testbox, still there: /etc/ssh/ssh_host_ecdsa_key (in the trash) "* ]]
  [[ $stderr == *$'\nnext: scripts/hostkey-rotate.sh empty --host local again; if it fails the same way, as root on testbox: trash-list' ]]
  hr empty --host local
  [ "$status" -eq 0 ]
  [[ $output == *$'emptied: testbox\nchanged: emptied every recorded path from root\'s trash; emptied /etc/ssh/hostkey-rotate.trashed\nnext: scripts/hostkey-rotate.sh prune --host testbox on each client' ]]
  [ ! -s "$TRASH/index" ]
  [ ! -e "$R/etc/ssh/hostkey-rotate.trashed" ]
  [ ! -e "$R/etc/ssh/ssh_host_ed25519_key" ]
  hr check --host local
  [ "$status" -eq 0 ]
  [[ $output == *$'\nstate: rotated\nnext: none' ]]
}

@test "empty passes a regenerated key at a recorded path and lists it, and fails on the old key restored there" {
  use debian-staged
  hr swap --host local
  [ "$status" -eq 0 ]
  cp "$FIX/regen" "$R/etc/ssh/ssh_host_ecdsa_key" && cp "$FIX/regen.pub" "$R/etc/ssh/ssh_host_ecdsa_key.pub"
  cp "$FIX/keys/ssh_host_ed25519_key" "$R/etc/ssh/"
  [ "$R/etc/ssh/ssh_host_ed25519_key" -nt "$R/etc/ssh/hostkey-rotate.trashed" ]
  hr empty --host local
  [ "$status" -eq 1 ]
  [[ $stderr == "ERROR: trash-not-empty: on testbox, still there: /etc/ssh/ssh_host_ed25519_key"$'\n'* ]]
  [[ $stderr == *$'\nnext: scripts/hostkey-rotate.sh swap --host local, which trashes each one still on disk, then scripts/hostkey-rotate.sh empty --host local' ]]
  mv "$R/etc/ssh/ssh_host_ed25519_key" "$BATS_TEST_TMPDIR/"
  hr empty --host local
  [ "$status" -eq 0 ]
  [[ $output == "regenerated: /etc/ssh/ssh_host_ecdsa_key /etc/ssh/ssh_host_ecdsa_key.pub (new keys the OS made; not served, harmless)"$'\n'* ]]
  [ "$(fpr "$R/etc/ssh/ssh_host_ecdsa_key")" = "$(fpr "$FIX/regen.pub")" ]
}

@test "prune: drops the alias's hashed and plain lines by key blob, and keeps other hosts', marker lines, and the new key" {
  local ed ec
  use debian-staged
  hr pin --host pi
  [ "$status" -eq 0 ]
  ed=$(pub "$FIX/keys/ssh_host_ed25519_key.pub") ec=$(pub "$FIX/keys/ssh_host_ecdsa_key.pub")
  echo "pi $ec" >"$BATS_TEST_TMPDIR/hashed" && ssh-keygen -q -H -f "$BATS_TEST_TMPDIR/hashed" >/dev/null 2>&1
  printf '%s\n' "pi $ed" "$(<"$BATS_TEST_TMPDIR/hashed")" "other $(pub "$FIX/regen.pub")" "other $ed" \
    "@cert-authority pi $ed" "@revoked pi $ec" >>"$HOSTKEY_KNOWN_HOSTS"
  hr prune --host pi
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: not-swapped: pi still has its "* ]]
  SSH_STUB_UID=0 hr swap --host pi
  [ "$status" -eq 0 ]
  hr prune --host pi
  [ "$status" -eq 0 ]
  [ "$(<"$HOSTKEY_KNOWN_HOSTS")" = "pi $(pub "$FIX/new.pub")"$'\n'"other $(pub "$FIX/regen.pub")"$'\n'"other $ed"$'\n'"@cert-authority pi $ed"$'\n'"@revoked pi $ec" ]
  [ ! -e "$HOSTKEY_STATE_DIR/pi.old" ]
  hr prune --host pi
  [ "$status" -eq 3 ]
  [[ $stderr == "ERROR: no-pin-cache: "* ]]
}

@test "usage: --host on every verb, local refused for pin and prune, an unknown verb or flag, and --help" {
  local v
  for v in check stage pin swap empty prune; do
    hr "$v"
    [ "$status" -eq 2 ]
    [[ $stderr == "ERROR: bad-usage: --host is required"* ]]
  done
  for v in pin prune; do
    hr "$v" --host local
    [ "$status" -eq 2 ]
    [[ $stderr == "ERROR: bad-usage: $v acts on this machine's view of another host"* ]]
  done
  hr rotate --host pi
  [ "$status" -eq 2 ]
  [[ $stderr == "ERROR: bad-usage: unknown verb: rotate"* ]]
  hr check --host pi --force
  [ "$status" -eq 2 ]
  [[ $stderr == "ERROR: bad-usage: unknown argument: --force"* ]]
  hr check --host pi --print
  [ "$status" -eq 2 ]
  hr --host pi check
  [ "$status" -eq 2 ]
  [[ $stderr == "ERROR: bad-usage: the verb comes first, as in: scripts/hostkey-rotate.sh check --host <alias|local>"$'\n'* ]]
  hr --help
  [ "$status" -eq 0 ]
  [[ $output == "usage: scripts/hostkey-rotate.sh check --host <alias|local>"* ]]
  [[ $output == *$'\norder: stage, pin on each client, swap, empty, then prune on each client\n'* ]]
  [ ! -e "$LOG/calls" ]
}

@test "internal: a stub failing outside a named check gives its line, changed:, and next:" {
  use debian-staged
  SYSTEMCTL_STUB_FAIL=1 hr swap --host local
  [ "$status" -eq 1 ]
  [[ $stderr =~ ^ERROR:\ internal:\ testbox:\ systemctl\ reload\ ssh\.service\ failed\ at\ line\ [0-9]+\ \(exit\ 1\) ]]
  [[ $stderr == *$'\nchanged: copied the old RSA pair to /etc/ssh/ssh_host_rsa_key.retired; moved the staged key to /etc/ssh/ssh_host_rsa_key; wrote the HostKey line\n'* ]]
  [[ $stderr == *$'\nnext: scripts/hostkey-rotate.sh swap --host local, which resumes from the state it finds' ]]
}
