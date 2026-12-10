# shellcheck shell=bash
# The monitor's keys: read from 1Password into shell variables, and handed to a skill script only through the
# environment built for it, so no key is ever an argument or a file.
# shellcheck disable=SC2034,SC2153 # globals are shared with the script that sources this file

SPM_OPENSEO_ITEM=2bqupun3dpn2jessasp55ylb24   # "OpenSEO API Key - Claude Code (openseo)"
SPM_BING_ITEM=qe5aznifmu2fbe4rbf3hxkj6mm      # "Bing Webmaster API Key - Personal Account"
SPM_BRAVE_ITEM=iuaajenfk3ifzcyi7ycea4mawy     # "Brave Search API Key (Free)"
SPM_ANTHROPIC_ITEM=g6db544ogbatqdfpst3eszpu4i # "Anthropic API Key - Streams"

# None of these, as the caller exported them, reaches any command the monitor starts.
spm_scrub_env() {
  unset OP_SERVICE_ACCOUNT_TOKEN OPENSEO_API_KEY OPENSEO_URL BING_WEBMASTER_API_KEY BRAVE_SEARCH_API_KEY \
    ANTHROPIC_API_KEY ANTHROPIC_WORKSPACE_ID PERPLEXITY_API_KEY EXA_API_KEY XAI_API_KEY OPENAI_API_KEY
}

# The service account token, which the user manager's environment does not carry. The secrets file is read by key and
# never sourced.
spm_token() {
  local file=$1 line value=''
  [ -r "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#export }
    case $line in OP_SERVICE_ACCOUNT_TOKEN=*) value=${line#*=} ;; esac
  done <"$file"
  value=${value#[\"\']}
  printf '%s' "${value%[\"\']}"
}

# spm_item VAR ITEM TITLE FIELD: reads one field into VAR, with the caller's `token` from `secrets`.
spm_item() {
  local read_field="${OP_SKILL:-$HOME/.claude/skills/1password/scripts}/read_field.sh" out why=''
  if ! out=$(OP_SERVICE_ACCOUNT_TOKEN=$token "$read_field" "$2" "$4" 2>/dev/null) || [ -z "$out" ]; then
    [ -n "$token" ] || why=" (no OP_SERVICE_ACCOUNT_TOKEN in $(spm_shown "$secrets"))"
    spm_fail item-unreadable "1Password item \"$3\", field $4, could not be read; no step ran$why" "$3"
  fi
  printf -v "$1" '%s' "$out"
}

spm_load_keys() {
  local token host openseo='OpenSEO API Key - Claude Code (openseo)' anthropic='Anthropic API Key - Streams'
  local secrets=${SPM_SECRETS_FILE:-$HOME/.secrets}
  token=$(spm_token "$secrets")
  spm_item SPM_OPENSEO_KEY "$SPM_OPENSEO_ITEM" "$openseo" credential
  spm_item host "$SPM_OPENSEO_ITEM" "$openseo" hostname
  SPM_OPENSEO_URL="https://$host/mcp"
  spm_item SPM_BING_KEY "$SPM_BING_ITEM" 'Bing Webmaster API Key - Personal Account' credential
  spm_item SPM_BRAVE_KEY "$SPM_BRAVE_ITEM" 'Brave Search API Key (Free)' credential
  spm_item SPM_ANTHROPIC_KEY "$SPM_ANTHROPIC_ITEM" "$anthropic" credential
  spm_item SPM_ANTHROPIC_WORKSPACE "$SPM_ANTHROPIC_ITEM" "$anthropic" workspace_id
}

# spm_skill SCRIPT ARGS...: runs a skill script with the listed variables and the keys, and nothing else the monitor
# was started with. The answer-engine lanes that cost money stay off because their keys are never on this list.
spm_skill() {
  local script=$1 name
  shift
  (
    for name in $(compgen -e); do
      case $name in
        PATH | HOME | LANG | XDG_RUNTIME_DIR | XDG_STATE_HOME | XDG_CACHE_HOME) ;;
        SEARCH_PRESENCE_STATE_DIR | SEARCH_PRESENCE_CACHE_DIR) ;;
        *) export -n "${name?}" ;;
      esac
    done
    export OPENSEO_API_KEY="$SPM_OPENSEO_KEY" OPENSEO_URL="$SPM_OPENSEO_URL" \
      BING_WEBMASTER_API_KEY="$SPM_BING_KEY" BRAVE_SEARCH_API_KEY="$SPM_BRAVE_KEY" \
      ANTHROPIC_API_KEY="$SPM_ANTHROPIC_KEY" ANTHROPIC_WORKSPACE_ID="$SPM_ANTHROPIC_WORKSPACE"
    # The scripts set this in their shebang, which `uv run --script` skips; without it they write __pycache__ into
    # the skill tree.
    export PYTHONDONTWRITEBYTECODE=1
    exec uv run --script "$SPM_SKILL/scripts/$script" "$@"
  )
}
