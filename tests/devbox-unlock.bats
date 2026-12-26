#!/usr/bin/env bats
# run-tests: parallel
# Tests for stow/local/dot-local/bin/devbox-unlock, which sends mbp-devbox's FileVault password over the home network
# after a restart, and only to the machine that proves its host key.
#
# Stubs answer from files in $FIXTURE: tailscale fails unless `pong` exists; ssh prints the reply for its address in
# `offers.<address>` for the probe that asks which logins are on offer, and for a password login writes what
# SSH_ASKPASS gave it to `sent.<address>` and prints `login`; ssh-keyscan prints `scan`. ssh-keygen is real.
#
# Run: bats tests/devbox-unlock.bats

bats_require_minimum_version 1.5.0

UNLOCK="$BATS_TEST_DIRNAME/../stow/local/dot-local/bin/devbox-unlock"
# What macOS 26 answers to a probe, locked or not.
OFFERS='brett@host: Permission denied (publickey,password,keyboard-interactive).'

setup_file() {
  local stubs="$BATS_FILE_TMPDIR/stubs"
  mkdir -p "$stubs" "$BATS_FILE_TMPDIR/op"
  cat >"$stubs/tailscale" <<'EOF'
#!/bin/sh
cat "$FIXTURE/pong" 2>/dev/null
EOF
  cat >"$stubs/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FIXTURE/ssh.log"
for arg; do case "$arg" in brett@*) address=${arg#brett@} ;; esac; done
case "$*" in
  *PreferredAuthentications=none*) cat "$FIXTURE/offers.$address" 2>/dev/null || echo "ssh: connect to host: timed out" ;;
  *) "$SSH_ASKPASS" prompt >"$FIXTURE/sent.$address"; cat "$FIXTURE/login" 2>/dev/null
    [ ! -e "$FIXTURE/unlocked" ] || exit 0 ;;
esac
exit 255
EOF
  cat >"$stubs/ssh-keyscan" <<'EOF'
#!/bin/sh
echo scan >>"$FIXTURE/scans"
cat >/dev/null
cat "$FIXTURE/scan" 2>/dev/null
EOF
  cat >"$stubs/zsh" <<'EOF'
#!/bin/sh
shift 2
exec "$@"
EOF
  cat >"$stubs/systemd-notify" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FIXTURE/notify"
EOF
  cat >"$stubs/trash" <<'EOF'
#!/bin/sh
rm -f "$@"
EOF
  cat >"$BATS_FILE_TMPDIR/op/read_field.sh" <<'EOF'
#!/bin/sh
[ ! -e "$FIXTURE/op-down" ] || exit 1
echo stub-password
EOF
  chmod 555 "$stubs"/* "$BATS_FILE_TMPDIR/op/read_field.sh"
}

setup() {
  export FIXTURE="$BATS_TEST_TMPDIR/fixture"
  export DEVBOX_UNLOCK_STATE="$BATS_TEST_TMPDIR/state" DEVBOX_UNLOCK_KNOWN_HOSTS="$BATS_TEST_TMPDIR/known_hosts"
  export OP_SKILL="$BATS_FILE_TMPDIR/op" NOTIFY_SOCKET="$BATS_TEST_TMPDIR/notify.sock"
  mkdir -p "$FIXTURE" "$DEVBOX_UNLOCK_STATE"
  echo 'mbp-devbox ssh-ed25519 AAAAdevbox' >"$DEVBOX_UNLOCK_KNOWN_HOSTS"
  echo 192.168.1.195 >"$DEVBOX_UNLOCK_STATE/address"
  PATH="$BATS_FILE_TMPDIR/stubs:$PATH"
}

@test "on the tailnet: records the home address, forgets the tries, and starts no ssh" {
  echo 'pong from mbp-devbox (100.64.0.9) via 192.168.1.77:59404 in 8ms' >"$FIXTURE/pong"
  echo 2 >"$DEVBOX_UNLOCK_STATE/tries"
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [ "$(cat "$DEVBOX_UNLOCK_STATE/address")" = 192.168.1.77 ]
  [ ! -e "$DEVBOX_UNLOCK_STATE/tries" ]
  [ ! -e "$FIXTURE/ssh.log" ]
}

@test "a relayed or public path to the tailnet leaves the recorded home address alone" {
  for via in 'DERP(ord)' '203.0.113.9:41641'; do
    echo "pong from mbp-devbox (100.64.0.9) via $via in 40ms" >"$FIXTURE/pong"
    run "$UNLOCK"
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVBOX_UNLOCK_STATE/address")" = 192.168.1.195 ]
  done
}

@test "off the tailnet at the recorded address: sends the password once, with the host key pinned, and never prints it" {
  echo "$OFFERS" >"$FIXTURE/offers.192.168.1.195"
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [ "$(cat "$FIXTURE/sent.192.168.1.195")" = stub-password ]
  [ "$(cat "$DEVBOX_UNLOCK_STATE/tries")" = 1 ]
  [[ "$output" != *stub-password* ]]
  run ! grep -q stub-password "$FIXTURE/ssh.log"
  [ "$(grep -c 'HostKeyAlias=mbp-devbox.*StrictHostKeyChecking=yes' "$FIXTURE/ssh.log")" = "$(wc -l <"$FIXTURE/ssh.log" | tr -d ' ')" ]
}

@test "an unlocked machine off the tailnet: says so, and the login counts as a try" {
  echo "$OFFERS" >"$FIXTURE/offers.192.168.1.195"
  touch "$FIXTURE/unlocked"
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"was already unlocked"* ]]
  [ "$(cat "$DEVBOX_UNLOCK_STATE/tries")" = 1 ]
}

@test "a host whose key does not match gets no password" {
  echo 'Host key verification failed.' >"$FIXTURE/offers.192.168.1.195"
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [ ! -e "$FIXTURE/sent.192.168.1.195" ]
}

@test "a changed address: finds the machine by its host key and sends nothing to the others" {
  printf '192.168.1.110 ssh-ed25519 AAAAother\n192.168.1.142 ssh-ed25519 AAAAdevbox\n' >"$FIXTURE/scan"
  echo "$OFFERS" | tee "$FIXTURE/offers.192.168.1.142" >"$FIXTURE/offers.192.168.1.110"
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [ -e "$FIXTURE/sent.192.168.1.142" ]
  [ ! -e "$FIXTURE/sent.192.168.1.110" ]
}

@test "off both networks: exits 0 and sweeps the subnet once in ten minutes" {
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"neither the tailnet nor the home network"* ]]
  run "$UNLOCK"
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$FIXTURE/scans" | tr -d ' ')" = 1 ]
}

@test "a refused password fails at once and is not sent again" {
  echo "$OFFERS" | tee "$FIXTURE/login" >"$FIXTURE/offers.192.168.1.195"
  run "$UNLOCK"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: password-refused:"*"next: "* ]]
  trash "$FIXTURE/sent.192.168.1.195"
  run "$UNLOCK"
  [ "$status" -eq 1 ]
  [ ! -e "$FIXTURE/sent.192.168.1.195" ]
}

@test "after three passwords with no return to the tailnet it stops and says so in the unit's status" {
  echo "$OFFERS" >"$FIXTURE/offers.192.168.1.195"
  for _ in 1 2 3; do
    run "$UNLOCK"
    [ "$status" -eq 0 ]
  done
  trash "$FIXTURE/sent.192.168.1.195"
  run "$UNLOCK"
  [ "$status" -eq 1 ]
  [ ! -e "$FIXTURE/sent.192.168.1.195" ]
  grep -q 'still-off-tailnet: .*next: ' "$FIXTURE/notify"
}

@test "1Password down: fails before any login and spends no try" {
  echo "$OFFERS" >"$FIXTURE/offers.192.168.1.195"
  touch "$FIXTURE/op-down"
  run "$UNLOCK"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: no-password:"* ]]
  [ ! -e "$FIXTURE/sent.192.168.1.195" ]
  [ ! -e "$DEVBOX_UNLOCK_STATE/tries" ]
}

@test "with no address recorded it asks for an unlock at the screen" {
  trash "$DEVBOX_UNLOCK_STATE/address"
  run "$UNLOCK"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: no-address:"* ]]
}

@test "--help exits 0 and any other argument exits 2" {
  run "$UNLOCK" --help
  [ "$status" -eq 0 ]
  run "$UNLOCK" now
  [ "$status" -eq 2 ]
  [ ! -e "$FIXTURE/ssh.log" ]
}
