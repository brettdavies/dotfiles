#!/usr/bin/env bats
# Tests for scripts/key-save-1p.sh, which saves one key to 1Password and checks
# the stored copy's fingerprint.
#
# Run: scripts/run-tests tests/key-save-1p.bats
#
# The keys are throwaway: ssh-keygen and gpg --homedir make them under
# BATS_FILE_TMPDIR. `op`, `date`, `ssh`, and `gpg` are stubs ahead of PATH:
# `op` records its argv, stdin, and environment under OP_LOG, answers `item
# create` with OP_STUB_CREATE_OUT or a fixed id, and answers `read` of
# op://secrets-dev/stubid/<label> with that field of the item it recorded, or
# with OP_STUB_READ_FILE when set; `date +%F` answers a fixed day; `ssh -Q key` answers a
# fixed list; `gpg` runs the real gpg with a per-test --homedir, so nothing
# reads ~/.gnupg.
# run-tests: parallel

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/key-save-1p.sh"

setup_file() {
  load lib/platform
  require_linux "key-save-1p.sh runs on Linux only"
  export FIX="$BATS_FILE_TMPDIR/fix" STUBS="$BATS_FILE_TMPDIR/stubs"
  mkdir -p "$FIX" "$STUBS"
  ssh-keygen -q -t rsa -b 2048 -N '' -C rsa-test -f "$FIX/rsa"
  ssh-keygen -q -t ed25519 -N '' -C ed-test -f "$FIX/ed"
  ssh-keygen -q -t rsa -b 2048 -N secret -C pw-test -f "$FIX/rsapw"
  printf '\0\0\0\023ssh-mldsa44-ed25519\0\0\0\040%s' 0123456789abcdef0123456789abcdef >"$FIX/mldsa.blob"
  printf '\0\0\0\023ssh-mldsa44-ed25519\0\0\0\040%s' fedcba9876543210fedcba9876543210 >"$FIX/mldsa2.blob"
  for k in mldsa mldsa2; do printf 'ssh-mldsa44-ed25519 %s\n' "$(base64 -w0 "$FIX/$k.blob")" >"$FIX/$k.pub"; done
  # An unencrypted openssh-key-v1 body around the mldsa blob, as an ML-DSA host key file lays it out.
  {
    printf 'openssh-key-v1\0\0\0\0\004none\0\0\0\004none\0\0\0\0\0\0\0\001\0\0\0\073'
    cat "$FIX/mldsa.blob"
    printf '\0\0\0\010%s' private!
  } | base64 -w 64 \
    | { echo '-----BEGIN OPENSSH PRIVATE KEY-----' && cat && echo '-----END OPENSSH PRIVATE KEY-----'; } >"$FIX/mldsa"
  # The same blob under aes256-ctr and bcrypt: the public blob stays in the clear header, so only the cipher shows it.
  {
    printf 'openssh-key-v1\0\0\0\0\012aes256-ctr\0\0\0\006bcrypt\0\0\0\030\0\0\0\020%s\0\0\0\020' 0123456789abcdef
    printf '\0\0\0\001\0\0\0\073'
    cat "$FIX/mldsa.blob"
    printf '\0\0\0\020%s' ciphertext-bytes
  } | base64 -w 64 \
    | { echo '-----BEGIN OPENSSH PRIVATE KEY-----' && cat && echo '-----END OPENSSH PRIVATE KEY-----'; } >"$FIX/mldsa-enc"
  printf '%s\n' '-----BEGIN OPENSSH PRIVATE KEY-----' 'bWxkc2Etbm90LXJlYWQtaGVyZQ==' \
    '-----END OPENSSH PRIVATE KEY-----' >"$FIX/mldsa-garbage"
  head -n 2 "$FIX/mldsa" >"$FIX/mldsa-short"
  head -n 1 "$FIX/mldsa" >"$FIX/mldsa-header"
  head -n 5 "$FIX/rsa" >"$FIX/rsa-short"
  printf '\n\n' | cat "$FIX/mldsa" - >"$FIX/mldsa-nl"
  printf '%s' "$(cat "$FIX/mldsa")" >"$FIX/mldsa-nonl"
  read -r RSA_PUB <"$FIX/rsa.pub"
  read -r ED_PUB <"$FIX/ed.pub"
  read -r MLDSA_PUB <"$FIX/mldsa.pub"
  read -r MLDSA2_PUB <"$FIX/mldsa2.pub"
  RSA_FPR=$(ssh-keygen -lf "$FIX/rsa.pub" | cut -d' ' -f2)
  ED_FPR=$(ssh-keygen -lf "$FIX/ed.pub" | cut -d' ' -f2)
  export RSA_PUB ED_PUB MLDSA_PUB MLDSA2_PUB RSA_FPR ED_FPR
  mkdir -m 700 "$FIX/gnupg"
  gpg --homedir "$FIX/gnupg" --batch --passphrase '' \
    --quick-gen-key 'Throwaway <throwaway@example.invalid>' ed25519 sign never 2>/dev/null
  GPG_FPR=$(gpg --homedir "$FIX/gnupg" --with-colons --list-secret-keys | awk -F: '$1=="fpr"{print $10; exit}')
  export GPG_FPR
  # An encryption subkey, as the real key has: a cut inside it still lets gpg print the primary's fingerprint.
  gpg --homedir "$FIX/gnupg" --batch --passphrase '' --quick-add-key "$GPG_FPR" cv25519 encr never 2>/dev/null
  gpg --homedir "$FIX/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --export-secret-keys --armor "$GPG_FPR" >"$FIX/gpg.asc"
  gpg --homedir "$FIX/gnupg" --armor --export "$GPG_FPR" >"$FIX/gpg-pub.asc"
  head -c 600 "$FIX/gpg.asc" >"$FIX/gpg-cut.asc"
  { cat "$FIX/gpg-cut.asc" && printf '\n%s\n' '-----END PGP PRIVATE KEY BLOCK-----'; } >"$FIX/gpg-cut-end.asc"

  stub_uname "$STUBS"
  stub op "$(cat <<'EOF'
printf '%s\n' "$*" >>"$OP_LOG/argv"
env >>"$OP_LOG/env"
if [ "$1 $2" = 'item create' ]; then
  cat >"$OP_LOG/stdin"
  [ -z "${OP_STUB_CREATE_FAIL:-}" ] || { echo "$OP_STUB_CREATE_FAIL" >&2; exit 1; }
  case " $* " in *' --dry-run '*) cat "$OP_LOG/stdin"; exit 0 ;; esac
  ok='{"id":"stubid"}'
  printf '%s\n' "${OP_STUB_CREATE_OUT:-$ok}"
elif [ "$1" = read ]; then
  [ -z "${OP_STUB_READ_FAIL:-}" ] || { echo "$OP_STUB_READ_FAIL" >&2; exit 1; }
  [ -z "${OP_STUB_READ_FILE:-}" ] || exec cat "$OP_STUB_READ_FILE"
  case $2 in op://secrets-dev/stubid/*) ;; *) echo "op stub: no item at $2" >&2; exit 1 ;; esac
  jaq -r --arg l "${2#op://secrets-dev/stubid/}" '.fields[] | select(.label == $l) | .value' "$OP_LOG/stdin"
else
  echo "op stub: unexpected $*" >&2; exit 64
fi
EOF
  )"
  stub date "[ \"\$*\" = +%F ] && { echo 2026-12-07; exit 0; }
exec $(command -v date) \"\$@\""
  stub ssh "[ \"\$*\" = '-Q key' ] || { echo \"ssh stub: unexpected \$*\" >&2; exit 64; }
printf '%s\n' ssh-ed25519 ecdsa-sha2-nistp256 ssh-rsa"
  stub gpg "exec $(command -v gpg) --homedir \"\$GPG_SHOW_HOME\" \"\$@\""
}

teardown_file() {
  [ -d "${FIX:-}/gnupg" ] && gpgconf --homedir "$FIX/gnupg" --kill all
  return 0
}

setup() {
  export OP_LOG="$BATS_TEST_TMPDIR/op" GPG_SHOW_HOME="$BATS_TEST_TMPDIR/gnupg"
  mkdir -p "$OP_LOG"
  mkdir -m 700 "$GPG_SHOW_HOME"
  PATH="$STUBS:$PATH"
}

teardown() {
  gpgconf --homedir "$GPG_SHOW_HOME" --kill all 2>/dev/null || true
}

# stub NAME BODY: a read-only executable NAME in STUBS.
stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$STUBS/$1"
  chmod 555 "$STUBS/$1"
}

# body FILE: a line from the middle of a key file, which no output may hold.
body() { sed -n 2p "$1"; }

# refute_grep ARGS...: fail when grep finds a match; a bare `! grep` never fails a test.
refute_grep() { if grep "$@"; then return 1; fi; }

# save ARGS... < stdin: run the script with stdout and stderr apart.
save() { run --separate-stderr "$SCRIPT" "$@"; }

login_args=(--role login --machine bigdaddy --path /home/u/.ssh/brett_auth_rsa)

field() { jaq -r --arg l "$1" '.fields[] | select(.label == $l) | '"$2" "$OP_LOG/stdin"; }

# without_op PATH: PATH with every directory that holds an op removed.
without_op() {
  local d out=""
  local IFS=:
  for d in $1; do [ -x "$d/op" ] || out=${out:+$out:}$d; done
  printf '%s' "$out"
}

@test "default mode: the key reaches op on stdin, never in its argv" {
  save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 0 ]
  refute_grep -qF -- "$(body "$FIX/rsa")" "$OP_LOG/argv"
  grep -qF -- "$(body "$FIX/rsa")" "$OP_LOG/stdin"
  grep -qx 'item create --vault secrets-dev --tags ssh,bigdaddy --format json -' "$OP_LOG/argv"
  grep -qx 'read op://secrets-dev/stubid/private key' "$OP_LOG/argv"
  [ "$(jaq -r .title "$OP_LOG/stdin")" = "SSH Key - login brett_auth_rsa (bigdaddy)" ]
  [ "$(jaq -r .category "$OP_LOG/stdin")" = SECURE_NOTE ]
  [ "$(field 'private key' .type)" = CONCEALED ]
  [ "$(field 'public key' .value)" = "$RSA_PUB" ]
  for label in 'public key' fingerprint 'key type' machine path; do
    [ "$(field "$label" .type)" = STRING ]
  done
  [ "$(field 'key type' .value)" = ssh-rsa ]
  [ "$(field machine .value)" = bigdaddy ]
  [ "$(field path .value)" = /home/u/.ssh/brett_auth_rsa ]
  [ "$output" = "saved: $RSA_FPR stubid SSH Key - login brett_auth_rsa (bigdaddy)" ]
}

@test "--retired: RETIRED prefix, retired tag, and a purge date six months on" {
  save --retired --role host --machine pool --path /etc/ssh/ssh_host_rsa_key <"$FIX/rsa"
  [ "$status" -eq 0 ]
  [ "$(jaq -r .title "$OP_LOG/stdin")" = "RETIRED - SSH Key - host ssh_host_rsa_key (pool)" ]
  grep -qF -- '--tags ssh,pool,retired ' "$OP_LOG/argv"
  field notesPlain .value | grep -qx 'Retired 2026-12-07. Purge after: 2027-06-07.'
}

@test "no error message holds the key's body" {
  local b
  b=$(body "$FIX/rsa")
  save "${login_args[@]}" --pubkey "$ED_PUB" <"$FIX/rsa"
  [ "$status" -eq 3 ]
  [[ $stderr != *"$b"* ]]
  OP_STUB_CREATE_FAIL='create refused' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr != *"$b"* ]]
  OP_STUB_READ_FAIL='read refused' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr != *"$b"* ]]
  OP_STUB_READ_FILE="$FIX/ed" save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr != *"$b"* ]]
  save "${login_args[@]}" <"$FIX/rsapw"
  [ "$status" -eq 3 ]
  [[ $stderr != *"$(body "$FIX/rsapw")"* ]]
  save "${login_args[@]}" --dry-run <"$FIX/rsa"
  [ "$status" -eq 0 ]
  [[ $output != *"$b"* ]]
  [[ $stderr != *"$b"* ]]
}

@test "the script writes no temporary file: no here-string, heredoc, or mktemp" {
  run grep -n -e '<<' -e mktemp "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "the fingerprint equals ssh-keygen -l for an RSA and an Ed25519 key" {
  save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 0 ]
  [[ $output == "saved: $RSA_FPR "* ]]
  save "${login_args[@]}" <"$FIX/ed"
  [ "$status" -eq 0 ]
  [[ $output == "saved: $ED_FPR "* ]]
}

@test "--public stores the full authorized_keys line and no private key" {
  local line
  line="from=\"10.0.0.1\",no-pty $ED_PUB"
  printf '%s\n' "$line" >"$BATS_TEST_TMPDIR/line"
  save --public --retired --role authorized --machine pool \
    --path /root/.ssh/authorized_keys <"$BATS_TEST_TMPDIR/line"
  [ "$status" -eq 0 ]
  [ "$(field 'public key' .value)" = "$line" ]
  [ -z "$(field 'private key' .value)" ]
  grep -qx 'read op://secrets-dev/stubid/public key' "$OP_LOG/argv"
  [[ $output == "saved: $ED_FPR stubid "* ]]
}

@test "--pubkey: a matching line passes" {
  save "${login_args[@]}" --pubkey "$RSA_PUB" <"$FIX/rsa"
  [ "$status" -eq 0 ]
}

@test "--pubkey: a different line is pubkey-mismatch, with no op call" {
  save "${login_args[@]}" --pubkey "$ED_PUB" <"$FIX/rsa"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: pubkey-mismatch: "* ]]
  [[ $stderr == *"changed: nothing"* ]]
  [ ! -e "$OP_LOG/argv" ]
}

@test "--pubkey of a type unknown here is stored with the checking machine named" {
  save --retired --role host --machine pool \
    --path /etc/ssh/ssh_host_mldsa44_ed25519_key --pubkey "$MLDSA_PUB" <"$FIX/mldsa"
  [ "$status" -eq 0 ]
  [ "$(field 'public key' .value)" = "$MLDSA_PUB" ]
  [ "$(field 'private key' .value)" = "$(<"$FIX/mldsa")" ]
  [ "$(field 'key type' .value)" = ssh-mldsa44-ed25519 ]
  field notesPlain .value | grep -q 'Pair checked on pool by its own ssh-keygen'
}

@test "not-a-private-key names --public for a public line" {
  save "${login_args[@]}" <"$FIX/ed.pub"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  [[ $stderr == *"next: "*"--public"* ]]
  [ ! -e "$OP_LOG/argv" ]
}

@test "not-a-private-key names --gpg for armored PGP" {
  save "${login_args[@]}" <"$FIX/gpg.asc"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  [[ $stderr == *"next: "*"--gpg"* ]]
}

@test "not-a-private-key for garbage and for a passphrase-protected key" {
  printf 'not a key\n' >"$BATS_TEST_TMPDIR/garbage"
  save "${login_args[@]}" <"$BATS_TEST_TMPDIR/garbage"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  save "${login_args[@]}" </dev/null
  [ "$status" -eq 3 ]
  save "${login_args[@]}" <"$FIX/rsapw"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  [ ! -e "$OP_LOG/argv" ]
}

@test "--gpg: fingerprint from gpg, GPG Key title, read-back through the private key" {
  save --gpg --retired --role signing --machine bigdaddy --path /home/u/.gnupg <"$FIX/gpg.asc"
  [ "$status" -eq 0 ]
  [ "$(field 'private key' .value)" = "$(<"$FIX/gpg.asc")" ]
  [ "$output" = "saved: $GPG_FPR stubid RETIRED - GPG Key - signing ${GPG_FPR: -16} (bigdaddy)" ]
  grep -qF -- '--tags gpg,bigdaddy,retired ' "$OP_LOG/argv"
  grep -qx "read op://secrets-dev/stubid/private key" "$OP_LOG/argv"
  [ "$(field fingerprint .value)" = "$GPG_FPR" ]
  [ "$(field 'key type' .value)" = 'openpgp ed25519/255' ]
  [ -z "$(field 'public key' .value)" ]
  OP_STUB_READ_FILE="$FIX/gpg-cut-end.asc" save --gpg --role signing --machine bigdaddy --path /home/u/.gnupg <"$FIX/gpg.asc"
  [ "$status" -eq 1 ]
  [[ $stderr == *"ERROR: fingerprint-mismatch: "* ]]
  [[ $stderr == *"changed: created item stubid"* ]]
}

@test "--gpg refuses a public-key export" {
  save --gpg --role signing --machine bigdaddy --path /home/u/.gnupg <"$FIX/gpg-pub.asc"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
}

@test "fingerprint-mismatch when the read-back returns another key" {
  OP_STUB_READ_FILE="$FIX/ed" save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"ERROR: fingerprint-mismatch: "*stubid* ]]
  [[ $stderr == *"changed: created item stubid"* ]]
  [[ $stderr == *"next: op item delete stubid --vault secrets-dev --archive"* ]]
}

@test "op-missing when no op is on PATH" {
  run --separate-stderr env PATH="$(without_op "$PATH")" "$SCRIPT" "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: op-missing: "* ]]
}

@test "op-save-failed carries op's message and changed: nothing" {
  OP_STUB_CREATE_FAIL='[ERROR] vault not found' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"[ERROR] vault not found"* ]]
  [[ $stderr == *"ERROR: op-save-failed: "* ]]
  [[ $stderr == *"changed: nothing"* ]]
}

@test "a failed read-back is op-save-failed with changed: created item" {
  OP_STUB_READ_FAIL='[ERROR] network' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"ERROR: op-save-failed: "* ]]
  [[ $stderr == *"changed: created item stubid"* ]]
}

@test "unsupported-platform on Darwin, before any op call" {
  STUB_UNAME=Darwin save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: unsupported-platform: "* ]]
  [ ! -e "$OP_LOG/argv" ]
}

@test "--dry-run redacts the key, passes --dry-run to op, and reads nothing back" {
  save "${login_args[@]}" --dry-run <"$FIX/rsa"
  [ "$status" -eq 0 ]
  grep -q -- '--dry-run' "$OP_LOG/argv"
  refute_grep -q '^read ' "$OP_LOG/argv"
  [[ $output == *'<redacted>'* ]]
  [[ $output == *"dry-run: $RSA_FPR SSH Key - login brett_auth_rsa (bigdaddy) (vault secrets-dev, tags ssh,bigdaddy)"* ]]
}

@test "bad-usage: a missing --role, two input modes, an unknown role" {
  save --machine bigdaddy --path /x <"$FIX/rsa"
  [ "$status" -eq 2 ]
  [[ $stderr == *"ERROR: bad-usage: "* ]]
  save --public --gpg --role login --machine bigdaddy --path /x <"$FIX/rsa"
  [ "$status" -eq 2 ]
  [[ $stderr == *"ERROR: bad-usage: "* ]]
  save --role admin --machine bigdaddy --path /x <"$FIX/rsa"
  [ "$status" -eq 2 ]
  [[ $stderr == *"ERROR: bad-usage: "* ]]
  save --public --pubkey "$ED_PUB" --role login --machine bigdaddy --path /x <"$FIX/ed.pub"
  [ "$status" -eq 2 ]
  [ ! -e "$OP_LOG/argv" ]
}

@test "--help prints the usage and exits 0" {
  save --help
  [ "$status" -eq 0 ]
  [[ $output == *"--role <login|signing|host|machine|authorized>"* ]]
  [[ $output == *"fingerprint-mismatch"* ]]
}

@test "the item JSON holds no em dash" {
  save --retired "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 0 ]
  refute_grep -q $'\xe2\x80\x94' "$OP_LOG/stdin"
}

@test "a truncated private key fails before any op call" {
  save "${login_args[@]}" <"$FIX/rsa-short"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  save "${login_args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa-short"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  save "${login_args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa-header"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  [ ! -e "$OP_LOG/argv" ]
}

@test "an unknown type's read-back compares bytes, across op's trailing newlines" {
  local args=(--retired --role host --machine pool --path /etc/ssh/ssh_host_mldsa44_ed25519_key)
  OP_STUB_READ_FILE="$FIX/mldsa-nl" save "${args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa"
  [ "$status" -eq 0 ]
  OP_STUB_READ_FILE="$FIX/mldsa-nonl" save "${args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa"
  [ "$status" -eq 0 ]
  grep -qx 'read op://secrets-dev/stubid/private key' "$OP_LOG/argv"
  OP_STUB_READ_FILE="$FIX/mldsa-short" save "${args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"ERROR: fingerprint-mismatch: "* ]]
  [[ $stderr == *"changed: created item stubid"* ]]
}

@test "the private key never reaches op's argv or environment, or any output" {
  local b
  b=$(body "$FIX/rsa")
  save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 0 ]
  refute_grep -qF -- "$b" "$OP_LOG/argv"
  refute_grep -qF -- "$b" "$OP_LOG/env"
  [[ $output != *"$b"* ]]
  [[ $stderr != *"$b"* ]]
}

@test "a create with no item id reports that an item may exist" {
  OP_STUB_CREATE_OUT='{}' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"ERROR: op-save-failed: "* ]]
  [[ $stderr == *"changed: an item titled 'SSH Key - login brett_auth_rsa (bigdaddy)' may exist in secrets-dev"* ]]
  OP_STUB_CREATE_OUT='not json' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"ERROR: op-save-failed: "* ]]
  [[ $stderr == *"may exist in secrets-dev"* ]]
}

@test "unsupported-platform's next: pipes the key from this machine to the Linux server" {
  STUB_UNAME=Darwin save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 3 ]
  [[ $stderr == *"next: "*"sudo cat /home/u/.ssh/brett_auth_rsa | ssh "*"key-save-1p.sh --role login --machine bigdaddy --path /home/u/.ssh/brett_auth_rsa"* ]]
}

@test "a passphrase-protected key is named as such" {
  save "${login_args[@]}" <"$FIX/rsapw"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "*passphrase-protected* ]]
}

@test "bad-usage names an invalid --machine and a flag taken as a value" {
  save --role login --machine 'my host' --path /x <"$FIX/rsa"
  [ "$status" -eq 2 ]
  [[ $stderr == *"--machine 'my host': "* ]]
  save --role --machine pool --path /x <"$FIX/rsa"
  [ "$status" -eq 2 ]
  [[ $stderr == *"--role needs a value, got --machine"* ]]
}

@test "a failed read-back names the fingerprint it expected" {
  OP_STUB_READ_FAIL='[ERROR] network' save "${login_args[@]}" <"$FIX/rsa"
  [ "$status" -eq 1 ]
  [[ $stderr == *"expected $RSA_FPR"* ]]
}

@test "--help says Linux only and shows an example" {
  save --help
  [ "$status" -eq 0 ]
  [[ $output == *"Linux only"* ]]
  [[ $output == *"example: "*"| scripts/key-save-1p.sh"* ]]
}

@test "an unknown type's key must be an OpenSSH key that holds the --pubkey blob" {
  local args=(--retired --role host --machine pool --path /etc/ssh/ssh_host_mldsa44_ed25519_key)
  save "${args[@]}" --pubkey "$MLDSA2_PUB" <"$FIX/mldsa"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: pubkey-mismatch: "* ]]
  save "${args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa-garbage"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  save "${args[@]}" --pubkey 'ssh-mldsa44-ed25519 abc' <"$FIX/mldsa"
  [ "$status" -eq 2 ]
  [[ $stderr == *"ERROR: bad-usage: --pubkey is not a public key line"* ]]
  save "${args[@]}" --pubkey "$MLDSA_PUB" <"$FIX/mldsa-enc"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: stdin is a passphrase-protected key"* ]]
  [ ! -e "$OP_LOG/argv" ]
}

@test "--gpg refuses a truncated export, with or without its END line" {
  save --gpg --role signing --machine bigdaddy --path /home/u/.gnupg <"$FIX/gpg-cut.asc"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  save --gpg --role signing --machine bigdaddy --path /home/u/.gnupg <"$FIX/gpg-cut-end.asc"
  [ "$status" -eq 3 ]
  [[ $stderr == *"ERROR: not-a-private-key: "* ]]
  [ ! -e "$OP_LOG/argv" ]
}
