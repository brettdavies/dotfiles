#!/usr/bin/env bash
# The client verbs of scripts/hostkey-rotate.sh, which sources this file: pin and prune change only this machine's
# known_hosts and the pin cache. The target host is the untrusted party here: a key it names reaches either file only
# in a line this side writes, and only when ssh-keyscan of the alias's own address returns it too. ssh-keyscan does not
# prove the host holds that key, so prune drops only the alias's own lines and never a marker line.
# shellcheck disable=SC2154 # HOST, KH, SD, NEW_ONLY, PRINT, and the helpers are the controller's

# rsa_bits LINE: the bit count of LINE, which must be one "ssh-rsa <base64>" key.
rsa_bits() {
  local b
  [[ $1 =~ ^ssh-rsa\ [A-Za-z0-9+/]+={0,2}$ ]] && b=$(printf '%s\n' "$1" | ssh-keygen -lf - 2>/dev/null | awk '$NF == "(RSA)" { print $1 }') \
    && [ -n "$b" ] && printf '%s' "$b"
}

# served: the "<type> <blob>" lines ssh-keyscan reads from the address and port ssh -G resolves the alias to.
served() {
  local g hn port keys
  g=$(rsh -G "$HOST" </dev/null) || host_out $?
  hn=$(awk '$1 == "hostname" { print $2 }' <<<"$g") port=$(awk '$1 == "port" { print $2 }' <<<"$g")
  keys=$(ssh-keyscan -T 5 -p "$port" "$hn" 2>/dev/null | cut -d' ' -f2,3) || keys=""
  [ -n "$keys" ] || die 1 unreachable "ssh-keyscan -p $port $hn returned no key for $HOST" "check that ssh $HOST works, then $(again)"
  printf '%s\n' "$keys"
}

bad_output() {
  die 1 host-output-invalid "$HOST: $1; nothing was written" \
    "$(again check) shows the key $HOST serves; its ssh_host_rsa_key .pub files must each hold one ssh-rsa line, then $(again)"
}

do_pin() {
  local pubs cur new line lines keys cache=$SD/$HOST.old
  pubs=$(on_host --user pubs) || host_out $?
  cur=$(sed -n 's/^cur //p' <<<"$pubs") new=$(sed -n 's/^new //p' <<<"$pubs")
  for line in "$cur" "$new"; do
    [ -z "$line" ] || rsa_bits "$line" >/dev/null || bad_output "its reply holds a cur or new line that is not one ssh-rsa key"
  done
  keys=$(served) || exit $?
  [ -z "$cur" ] || grep -qxF "$cur" <<<"$keys" || bad_output "the current key it names is not one ssh-keyscan reads from it"
  lines="${cur:+$HOST $cur}${new:+$'\n'$HOST $new}"
  if [ "$NEW_ONLY" = true ]; then
    line=${new:-$cur}
    [ "$(rsa_bits "$line" || echo 0)" -ge 4096 ] \
      || die 3 not-staged "$HOST has no staged RSA-4096 key, and its current key is not one" "$(again stage) first"
    lines="$HOST $line"
  fi
  [ -n "${lines#$'\n'}" ] || die 3 not-staged "$HOST has no RSA host key to pin" "$(again stage) first"
  if [ "$PRINT" = true ]; then printf '%s\n' "${lines#$'\n'}" && return 0; fi
  # Once the host serves its RSA-4096 key alone, its old keys are no longer there to cache.
  if [ ! -e "$cache" ] && { [ -n "$new" ] || [ "$(rsa_bits "$cur" || echo 0)" -lt 4096 ]; }; then
    mkdir -p "$SD"
    { sed -n 's/^pub //p' <<<"$pubs" | grep -xF -f <(printf '%s\n' "$keys") || true; } >"$cache"
    changed "cached $HOST's old keys in $cache"
  fi
  while read -r line; do
    [ -z "$line" ] || grep -qxF "$line" "$KH" 2>/dev/null || {
      printf '%s\n' "$line" >>"$KH"
      changed "pinned '$line'"
    }
  done <<<"$lines"
  printf 'pinned: %s in %s\nchanged: %s\n' "$HOST" "$KH" "$CHANGED"
}

do_prune() {
  local pubs t b tmp mine cache=$SD/$HOST.old
  [ -e "$cache" ] || die 3 no-pin-cache "no pin cache for $HOST at $cache, so its old keys are unknown here" \
    "ssh-keygen -R $HOST -f $KH, which drops every $HOST line, then $(again pin)"
  pubs=$(on_host --user pubs) || host_out $?
  while read -r t b; do
    [[ $pubs$'\n' != *" $b"$'\n'* ]] || die 3 not-swapped "$HOST still has its $t key from the pin cache" \
      "$(again swap), then $(again)"
  done <"$cache"
  if [ -e "$KH" ]; then
    # The numbers of $HOST's own lines, plain or hashed; a line another host shares a key with stays.
    mine=" $(ssh-keygen -F "$HOST" -f "$KH" 2>/dev/null | sed -n 's/^# Host .* found: line \([0-9]*\).*/\1/p' | tr '\n' ' ')" \
      || mine=" "
    tmp=$(mktemp "$KH.XXXXXX")
    cp -p "$KH" "$tmp"
    # FILENAME, not NR == FNR: an empty cache would make every known_hosts line a key to drop. A marker line stays,
    # since dropping @revoked would trust a revoked key again.
    awk -v mine="$mine" 'FILENAME == ARGV[1] { drop[$2] = 1; next }
      !(index(mine, " " FNR " ") && $1 !~ /^@/ && $3 in drop)' "$cache" "$KH" >"$tmp"
    mv "$tmp" "$KH"
    changed "removed $HOST's old keys from $KH"
  fi
  rm -f "$cache"
  changed "deleted $cache"
  printf 'pruned: %s\nchanged: %s\n' "$HOST" "$CHANGED"
}
