# The host's env file: rendered from 1Password and OS_IMAGE, read back by key, never sourced and never printed.
# shellcheck disable=SC2034,SC2088 # the tilde stays literal; globals are shared through the script that sources this file

OS_STORAGE_ACCESS_KEY=openseo
# Compose expands $ in an unquoted value, so a value outside this class is refused rather than quoted.
OS_SAFE_RE='^[A-Za-z0-9+/=._:@-]+$'

# os_item ITEM TITLE FIELD VAR reads one 1Password field into VAR. The value reaches no output and no argument list.
os_item() {
  local out
  if ! out=$("$OP_SKILL/read_field.sh" "$1" "$3" 2>/dev/null) || [ -z "$out" ]; then
    os_fail item-unreadable "1Password item $1 ($2), field $3, could not be read; nothing changed; safe to rerun${OS_SKIP_VAR:+; to render without it, set $OS_SKIP_VAR to the empty string}" \
      "~/.claude/skills/1password/scripts/get_item.sh $1" "$1"
  fi
  if ! [[ $out =~ $OS_SAFE_RE ]]; then
    os_fail_input value-unsafe "1Password item $1 ($2), field $3, holds a character an env file cannot carry safely; nothing changed" \
      "change the field to letters, digits, and + / = . _ : @ - only" "$1"
  fi
  printf -v "$4" '%s' "$out"
}

# os_env_get FILE KEY prints the last value KEY has in FILE, or nothing.
os_env_get() {
  local line v=
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$2="*) v=${line#*=} ;; esac
  done <"$1"
  printf '%s' "$v"
}

# os_keep_storage KEY NEW: an existing env file keeps its storage credentials, because upstream restores a backup only
# into an installation with the same ones.
os_keep_storage() {
  local old
  old=$(os_env_get "$OS_LOCAL_ENV" "$1")
  [ -z "$old" ] || [ "$old" = "$2" ] || {
    os_fail_input storage-key-changed "$OS_LOCAL_ENV has a different $1 than 1Password item $OS_STORAGE_ITEM (OpenSEO - Storage Secret (openseo)); a restore needs the original storage credentials, so nothing was written" \
      "put the previous value back in the item from its 1Password history, or restore from a backup (docs/runbooks/openseo.md#storage-key-changed)" "$1"
  }
}

# os_optional ITEM TITLE FIELD VAR NOTE ENVVAR: like os_item, but an empty ITEM leaves VAR empty and says NOTE, and an
# unreadable item names ENVVAR as the way to skip it.
os_optional() {
  if [ -n "$1" ]; then OS_SKIP_VAR=$6 os_item "$1" "$2" "$3" "$4"; elif [ -n "${5:-}" ]; then os_note "$5"; fi
}

os_render() {
  local secret dfs='' gid='' gsec='' orkey='' ctxkey=''
  [ "$(uname -s)" = Linux ] || os_fail unsupported-host "only the Linux server runs OpenSEO; this host is $(os_mask "$(uname -s)")" "run $OS_DEPLOY on the Linux server" "$(uname -s)"
  os_need jq tailscale
  os_need_suffix
  os_item "$OS_STORAGE_ITEM" "OpenSEO - Storage Secret (openseo)" password secret
  os_optional "$OS_DATAFORSEO_ITEM" "DataForSEO API Key" credential dfs "DATAFORSEO_API_KEY renders empty: OPENSEO_DATAFORSEO_ITEM is empty, so only the crawl-only audit works" OPENSEO_DATAFORSEO_ITEM
  os_optional "$OS_GOOGLE_ITEM" "OpenSEO - Google OAuth Client (openseo)" client_id gid "GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET render empty: OPENSEO_GOOGLE_ITEM is empty, so Search Console cannot connect" OPENSEO_GOOGLE_ITEM
  os_optional "$OS_GOOGLE_ITEM" "OpenSEO - Google OAuth Client (openseo)" client_secret gsec '' OPENSEO_GOOGLE_ITEM
  os_optional "$OS_OPENROUTER_ITEM" "OpenRouter API Key - OpenSEO" credential orkey "OPENROUTER_API_KEY renders empty: OPENSEO_OPENROUTER_ITEM is empty, so OpenSEO makes no OpenRouter call" OPENSEO_OPENROUTER_ITEM
  os_optional "$OS_CONTEXT_ITEM" "Context.dev API Key" credential ctxkey "CONTEXT_API_KEY renders empty: OPENSEO_CONTEXT_ITEM is empty, so the site audit's Render JavaScript option and the web research tools are off" OPENSEO_CONTEXT_ITEM
  os_keep_storage STORAGE_ACCESS_KEY "$OS_STORAGE_ACCESS_KEY"
  os_keep_storage STORAGE_SECRET_KEY "$secret"
  mkdir -p "$OS_ENV_DIR"
  chmod 700 "$OS_ENV_DIR"
  OS_TMP=$(mktemp "$OS_ENV_DIR/.local.env.XXXXXX")
  {
    printf 'AUTH_MODE=password\nPORT=%s\n' "$OS_PORT"
    printf 'STORAGE_ACCESS_KEY=%s\nSTORAGE_SECRET_KEY=%s\n' "$OS_STORAGE_ACCESS_KEY" "$secret"
    printf 'BETTER_AUTH_URL=https://openseo.%s\nOPENSEO_IMAGE=%s\n' "$OS_SUFFIX" "$OS_IMAGE"
    printf 'DATAFORSEO_API_KEY=%s\nGOOGLE_CLIENT_ID=%s\nGOOGLE_CLIENT_SECRET=%s\n' "$dfs" "$gid" "$gsec"
    printf 'OPENROUTER_API_KEY=%s\nOPENROUTER_MODEL=%s\n' "$orkey" "$OS_OPENROUTER_MODEL"
    printf 'CONTEXT_API_KEY=%s\n' "$ctxkey"
  } >"$OS_TMP"
  mv -f "$OS_TMP" "$OS_LOCAL_ENV"
  echo "==> wrote $OS_ENV_SHOWN (mode 600; keys: $(sed -n 's/=.*//p' "$OS_LOCAL_ENV" | tr '\n' ' '))"
}

os_require_env() {
  [ -f "$OS_LOCAL_ENV" ] || os_fail env-missing "this host has no rendered config ($(os_mask "$OS_ENV_SHOWN")); nothing changed" "$OS_DEPLOY render" "$OS_ENV_SHOWN"
}
