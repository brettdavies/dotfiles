#!/usr/bin/env bash
# Save one key to 1Password as a Secure Note, then read the stored copy back and
# check its fingerprint. The key arrives on stdin and reaches `op` only through
# a pipe: never an argv, an environment variable, or a file.
#
# Linux only: ssh-keygen refuses a key read from a pipe on macOS, which reports
# a pipe as mode 0660 owned by the caller. A key on another machine reaches it
# over ssh from either end: ssh <host> 'sudo cat <path>' | scripts/key-save-1p.sh ...
# here, or sudo cat <path> | ssh <linux-server> '~/dotfiles/scripts/key-save-1p.sh ...'
# there.
#
# The key is held in an unexported variable and handed on with printf: bash
# before 5.1 writes a here-string or heredoc to a temporary file.
#
# Errors read "ERROR: <reason>: <message>", then "changed:" and "next:" lines.
# Exit codes: 0 saved, 1 a failed save or read-back, 2 bad usage, 3 refused.

set -Eeuo pipefail
set -f

VAULT=secrets-dev
CHANGED=nothing

usage() {
  printf '%s\n' \
    "usage: scripts/key-save-1p.sh --role <login|signing|host|machine|authorized> --machine <name> --path <path>" \
    "                              [--retired] [--public | --gpg] [--pubkey '<public key line>'] [--dry-run] < input" \
    "       scripts/key-save-1p.sh --help" \
    "Saves the key on stdin to the 1Password vault $VAULT as a Secure Note, reads the stored key back, checks its" \
    "fingerprint, and prints: saved: <fingerprint> <item id> <title>. Linux only; pipe a key in from elsewhere." \
    "  (default)  stdin is a private key ssh-keygen reads; stores it, its public line, and its fingerprint" \
    "  --public   stdin is one authorized_keys line, options allowed; stores the line, no private key" \
    "  --gpg      stdin is gpg --export-secret-keys --armor <fpr>; stores the block and its fingerprint" \
    "  --retired  title prefix 'RETIRED - ', tag retired, and a purge-after date six months on" \
    "  --pubkey   the .pub line beside the key, which must match it, also for a type this OpenSSH cannot read" \
    "  --dry-run  passes --dry-run to op item create and prints the item with the key redacted; --path names" \
    "             where the key lived (for --gpg, the keyring directory) and the item's title" \
    "example: ssh raspberry 'sudo cat /etc/ssh/ssh_host_rsa_key' | scripts/key-save-1p.sh --retired --role host \\" \
    "           --machine raspberry --path /etc/ssh/ssh_host_rsa_key" \
    "reasons: bad-usage (2), unsupported-platform (3), not-a-private-key (3), pubkey-mismatch (3)," \
    "         op-missing (3), op-save-failed (1), fingerprint-mismatch (1), internal (1)"
}

# die EXIT REASON MESSAGE NEXT
die() { printf 'ERROR: %s: %s\nchanged: %s\nnext: %s\n' "$2" "$3" "$CHANGED" "$4" >&2 && exit "$1"; }

usage_error() { printf 'ERROR: bad-usage: %s\nchanged: nothing\nnext: fix the arguments, as the usage below shows\n' "$1" >&2 && usage >&2 && exit 2; }

# A command substitution reports nothing itself: the main shell reports the
# assignment that ran it.
on_err() {
  local rc=$?
  [ "$BASH_SUBSHELL" -eq 0 ] || exit "$rc"
  trap - ERR && die 1 internal "$2 failed at line $1 (exit $rc)" "rerun the same command"
}
trap 'on_err "$LINENO" "$BASH_COMMAND"' ERR

need() { [ $# -ge 2 ] && [[ $2 != --* ]] || usage_error "$1 needs a value${2:+, got $2}"; }
one_mode() { [ "$MODE" = private ] || usage_error "--public and --gpg are two input modes; pass one"; }

ROLE="" MACHINE="" KEY_PATH="" PUBKEY="" MODE=private RETIRED=false DRY_RUN=false CHECKED_ELSEWHERE=false
while [ $# -gt 0 ]; do
  case $1 in
    --help | -h) usage && exit 0 ;;
    --role) need "$@" && ROLE=$2 && shift 2 ;;
    --machine) need "$@" && MACHINE=$2 && shift 2 ;;
    --path) need "$@" && KEY_PATH=$2 && shift 2 ;;
    --pubkey) need "$@" && PUBKEY=$2 && shift 2 ;;
    --public | --gpg) one_mode && MODE=${1#--} && shift ;;
    --retired) RETIRED=true && shift ;;
    --dry-run) DRY_RUN=true && shift ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done

case $ROLE in
  login) ROLE_TEXT="Login key: authenticates SSH logins and GitHub access." ;;
  signing) ROLE_TEXT="Signing key: signs git commits and tags." ;;
  host) ROLE_TEXT="sshd host key: identifies the host to SSH clients." ;;
  machine) ROLE_TEXT="Machine key: logs in from this machine to other hosts." ;;
  authorized) ROLE_TEXT="Authorized key: a line from an authorized_keys file; no private half is held." ;;
  "") usage_error "--role is required" ;;
  *) usage_error "unknown role: $ROLE (login, signing, host, machine, authorized)" ;;
esac
[ -n "$MACHINE" ] || usage_error "--machine is required"
[[ $MACHINE =~ ^[A-Za-z0-9._-]+$ ]] || usage_error "--machine '$MACHINE': letters, digits, '.', '_', '-' only"
[ -n "$KEY_PATH" ] || usage_error "--path is required"
[ -z "$PUBKEY" ] || [ "$MODE" = private ] || usage_error "--pubkey goes with the default mode only"
[[ $KEY_PATH$PUBKEY != *$'\xe2\x80\x94'* ]] || usage_error "an em dash in --path or --pubkey"
[ ! -t 0 ] || usage_error "stdin is a terminal; pipe the key in"

FLAGS="--role $ROLE --machine $MACHINE --path $KEY_PATH$([ "$RETIRED" = false ] || echo ' --retired')$([ "$MODE" = private ] || echo " --$MODE")"
[ "$(uname -s)" = Linux ] || die 3 unsupported-platform "this is $(uname -s); ssh-keygen reads a key from a pipe only on Linux" \
  "on this machine: sudo cat $KEY_PATH | ssh <linux-server> '~/dotfiles/scripts/key-save-1p.sh $FLAGS'"
command -v op >/dev/null || die 3 op-missing "no op on PATH" "brew install --cask 1password-cli, then rerun"

KEY=$(cat)

# parse_line LINE: sets L_TYPE and L_BLOB from a public key line, options allowed. The blob's base64
# shape is checked here: uutils base64 -d, the default from Ubuntu 26.04, decodes malformed input and exits 0.
parse_line() {
  local word prev=""
  [[ $1 != *$'\n'* ]] || return 1
  for word in $1; do
    [[ $prev =~ ^(ssh-|ecdsa-|sk-)[A-Za-z0-9@.-]+$ && $word =~ ^([A-Za-z0-9+/]{4})+([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$ ]] \
      && L_TYPE=$prev L_BLOB=$word && return 0
    prev=$word
  done
  return 1
}

# fingerprint BLOB: what ssh-keygen -l prints, for any key type.
fingerprint() {
  local fp
  fp=$(printf '%s' "$1" | base64 -d 2>/dev/null | openssl dgst -sha256 -binary | base64 -w0) || return 1
  printf 'SHA256:%s\n' "${fp%%=*}"
}

# gpg_sec: the "<fpr> <algo>/<bits>" of the first secret key in the armored block on stdin; prints nothing and
# fails when gpg cannot read all of it, since a truncated block can still yield the primary's fingerprint.
gpg_sec() {
  local sec && sec=$(gpg --batch --no-autostart --with-colons --show-keys 2>/dev/null | awk -F: '
    $1 == "sec" && !want { algo = $17 != "" ? $17 : ($4 <= 3 ? "rsa" : $4 == 17 ? "dsa" : $4); bits = $3; want = 1 }
    $1 == "fpr" && want == 1 { print $10, algo "/" bits; want = 2 }') && printf '%s\n' "$sec"
}

# hex: the bytes of the base64 on stdin as " xx xx ...", so a substring match stays byte-aligned.
hex() { base64 -d 2>/dev/null | od -An -v -tx1 | tr -d '\n'; }

mismatch() { die 3 pubkey-mismatch "--pubkey ($PK_TYPE) is not the public half of the key on stdin${1:+ ($1)}" \
  "re-read the .pub beside $KEY_PATH on $MACHINE and pass that line"; }

# encrypted: true for a PEM key marked ENCRYPTED or an OpenSSH key whose cipher is not "none".
encrypted() { [[ $KEY == *ENCRYPTED* || ($KEY == *$'\n'b3BlbnNzaC1rZXktdjEAAAAA* && $KEY != *$'\n'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ*) ]]; }

not_private() {
  ! parse_line "$KEY" || die 3 not-a-private-key "stdin holds a public key line ($L_TYPE)" "rerun with --public"
  [[ $KEY != *"-----BEGIN PGP"* ]] || die 3 not-a-private-key "stdin holds an armored OpenPGP block" "rerun with --gpg"
  ! encrypted || die 3 not-a-private-key "stdin is a passphrase-protected key; this script stores unencrypted keys only" \
    "ask the operator how this key should be saved"
  die 3 not-a-private-key "ssh-keygen -y cannot read stdin as a private key without a passphrase" \
    "pipe the private key file itself, or use --public or --gpg for that input"
}

case $MODE in
  private)
    [ -n "$KEY" ] || not_private
    if [ -n "$PUBKEY" ]; then
      parse_line "$PUBKEY" || usage_error "--pubkey is not a public key line"
      PK_TYPE=$L_TYPE PK_BLOB=$L_BLOB
      if [[ $'\n'$(ssh -Q key)$'\n' != *$'\n'$PK_TYPE$'\n'* ]]; then
        [[ $KEY == "-----BEGIN OPENSSH PRIVATE KEY-----"$'\n'b3BlbnNzaC1rZXktdjEA*$'\n'"-----END OPENSSH PRIVATE KEY-----" ]] || not_private
        ! encrypted || not_private
        BODY=$(printf '%s\n' "$KEY" | sed '1d;$d' | tr -d '\n' | hex) || not_private
        [[ $BODY == *"$(printf '%s' "$PK_BLOB" | hex)"* ]] || mismatch
        CHECKED_ELSEWHERE=true
      fi
    fi
    if [ "$CHECKED_ELSEWHERE" = true ]; then
      PUB_LINE=$PUBKEY
    else
      PUB_LINE=$(printf '%s\n' "$KEY" | ssh-keygen -y -P '' -f /dev/stdin 2>/dev/null) || not_private
      parse_line "$PUB_LINE" || not_private
      [ -z "$PUBKEY" ] || [ "$PK_TYPE $PK_BLOB" = "$L_TYPE $L_BLOB" ] || mismatch "$L_TYPE"
    fi
    parse_line "$PUB_LINE"
    KEY_TYPE=$L_TYPE
    FPR=$(fingerprint "$L_BLOB")
    ;;
  public)
    parse_line "$KEY" || die 3 not-a-private-key "stdin holds no single authorized_keys line" \
      "pipe one authorized_keys line, or drop --public for a private key"
    PUB_LINE=$KEY KEY_TYPE=$L_TYPE
    FPR=$(fingerprint "$L_BLOB") || die 3 not-a-private-key "the key in stdin's line is not valid base64" \
      "pipe the line exactly as authorized_keys holds it"
    ;;
  gpg)
    SEC=$(printf '%s\n' "$KEY" | gpg_sec) || SEC=""
    [[ -n $SEC && $KEY == *$'\n'"-----END PGP PRIVATE KEY BLOCK-----" ]] || die 3 not-a-private-key \
      "gpg finds no whole secret key on stdin" \
      "pipe gpg --export-secret-keys --armor <fpr>, or drop --gpg for an SSH key"
    FPR=${SEC%% *} KEY_TYPE="openpgp ${SEC#* }" PUB_LINE=""
    ;;
esac

TODAY=$(date +%F) BASE=${KEY_PATH%/}
TITLE="SSH Key - $ROLE ${BASE##*/} ($MACHINE)" TAGS="ssh,$MACHINE"
[ "$MODE" != gpg ] || TITLE="GPG Key - $ROLE ${FPR: -16} ($MACHINE)" TAGS="gpg,$MACHINE"
NOTES="$ROLE_TEXT"$'\n'"Installed at $KEY_PATH on $MACHINE."$'\n'"Saved $TODAY by scripts/key-save-1p.sh."
[ "$CHECKED_ELSEWHERE" = false ] \
  || NOTES+=$'\n'"Pair checked on $MACHINE by its own ssh-keygen; the OpenSSH that saved it cannot read $KEY_TYPE."
if [ "$RETIRED" = true ]; then
  TITLE="RETIRED - $TITLE" TAGS+=",retired"
  NOTES+=$'\n'"Retired $TODAY. Purge after: $(date -d "$TODAY +6 months" +%F)."
fi

# item_json: the item, with the key from stdin as its concealed private key field.
# shellcheck disable=SC2016 # $title and the rest are jaq variables
item_json() {
  jaq -n --rawfile k /dev/stdin --arg title "$TITLE" --arg notes "$NOTES" --arg pub "$PUB_LINE" \
    --arg fpr "$FPR" --arg type "$KEY_TYPE" --arg machine "$MACHINE" --arg path "$KEY_PATH" --arg mode "$MODE" '
    def text($id; $label; $v): {id: $id, type: "STRING", label: $label, value: $v};
    {title: $title, category: "SECURE_NOTE", fields: (
      [{id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain", value: $notes}]
      + (if $mode == "public" then [] else [{id: "private_key", type: "CONCEALED", label: "private key", value: $k}] end)
      + (if $pub == "" then [] else [text("public_key"; "public key"; $pub)] end)
      + [text("fingerprint"; "fingerprint"; $fpr), text("key_type"; "key type"; $type),
         text("machine"; "machine"; $machine), text("path"; "path"; $path)])}'
}

if [ "$DRY_RUN" = true ]; then
  printf '%s\n' "$KEY" | item_json | op item create --vault "$VAULT" --tags "$TAGS" --format json --dry-run - >/dev/null \
    || die 1 op-save-failed "op item create --dry-run failed; its message is above" "fix what op names, then rerun"
  printf '%s\n' "$KEY" | item_json | jaq '(.fields[] | select(.id == "private_key") | .value) = "<redacted>"'
  printf 'dry-run: %s %s (vault %s, tags %s)\n' "$FPR" "$TITLE" "$VAULT" "$TAGS"
  exit 0
fi

CREATED=$(printf '%s\n' "$KEY" | item_json | op item create --vault "$VAULT" --tags "$TAGS" --format json -) \
  || die 1 op-save-failed "op item create failed for $TITLE; its message is above" "fix what op names, then rerun"
CHANGED="an item titled '$TITLE' may exist in $VAULT"
ITEM_ID=$(printf '%s' "$CREATED" | jaq -r '.id // empty' 2>/dev/null) || ITEM_ID=""
[ -n "$ITEM_ID" ] || die 1 op-save-failed "op item create returned no item id for $TITLE" \
  "op item list --vault $VAULT --tags $TAGS, and archive any copy before rerunning"
CHANGED="created item $ITEM_ID"

# The stored key is read back only through a pipe. A key type this OpenSSH
# cannot read is compared byte for byte, ignoring the trailing newlines op adds
# or drops.
REF="op://$VAULT/$ITEM_ID/private key"
readback_failed() { die 1 op-save-failed "op read of $REF failed; expected $FPR" "op read '$REF' | $1"; }
BACK_FPR=""
case $MODE/$CHECKED_ELSEWHERE in
  gpg/*) BACK=$(op read "$REF" | { gpg_sec || true; }) || readback_failed "gpg --show-keys" && BACK_FPR=${BACK%% *} ;;
  public/*)
    REF="op://$VAULT/$ITEM_ID/public key"
    BACK=$(op read "$REF") || readback_failed "ssh-keygen -lf -"
    ! parse_line "$BACK" || BACK_FPR=$(fingerprint "$L_BLOB") || BACK_FPR=""
    ;;
  private/true)
    BACK=$(op read "$REF" | awk '{ l[NR] = $0 } END { n = NR; while (n > 0 && l[n] == "") n--; for (i = 1; i <= n; i++) print l[i] }' | sha256sum) \
      || readback_failed "sha256sum"
    [ "$BACK" != "$(printf '%s\n' "$KEY" | sha256sum)" ] || BACK_FPR=$FPR
    ;;
  *)
    BACK=$(op read "$REF" | { ssh-keygen -y -P '' -f /dev/stdin 2>/dev/null || true; }) \
      || readback_failed "ssh-keygen -y -P '' -f /dev/stdin | ssh-keygen -lf -"
    ! parse_line "$BACK" || BACK_FPR=$(fingerprint "$L_BLOB") || BACK_FPR=""
    ;;
esac
[ "$BACK_FPR" = "$FPR" ] || die 1 fingerprint-mismatch \
  "item $ITEM_ID reads back as ${BACK_FPR:-a different or unreadable key}, not $FPR" \
  "op item delete $ITEM_ID --vault $VAULT --archive, then rerun"

printf 'saved: %s %s %s\n' "$FPR" "$ITEM_ID" "$TITLE"
