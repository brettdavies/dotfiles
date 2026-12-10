# shellcheck shell=bash
# How a run ends: the summary, the error envelope with a reason from a closed set, and the unit's status text.
# The envelope keeps the flat shape of scripts/openseo/lib/errors.sh without sourcing it, because that one exits 1,
# which here means something got worse.
# shellcheck disable=SC2034,SC2153 # globals are shared with the script that sources this file

SPM_DOCS=https://github.com/brettdavies/dotfiles/blob/dev/docs/runbooks/search-presence-monitor.md
# Starts every systemctl --user command the monitor prints: a Claude session has no XDG_RUNTIME_DIR.
# shellcheck disable=SC2016 # expands in the shell that runs the printed command
SPM_USER_BUS='XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$UID}'

# spm_fail REASON MESSAGE VALUE: prints the envelope and exits 2. For step-failed, SPM_CAUSE holds the skill script's
# {reason, message, next_step} when it gave one, and its next step wins over this one.
spm_fail() {
  local reason=$1 message=$2 value=$3 action='' command='' theirs
  case $reason in
    usage) action=fix-input command='search-presence-monitor --help' ;;
    item-unreadable) action=set-credential ;;
    config-missing)
      action=fix-input
      printf -v command 'uv run --script %q validate --config %q' "$SPM_SKILL/scripts/fleet.py" "$SPM_CONFIG"
      ;;
    release-check-failed)
      action=rerun
      # The command reads GitHub, which helps only when the value is the repository, not a file that cannot be written.
      [ "$value" != "$SPM_REPO" ] || command="gh api 'repos/$SPM_REPO/deployments?environment=production&per_page=1'"
      ;;
    step-failed)
      action=rerun
      # A failed release run has recorded its deployment, so only the weekly unit runs the checks again.
      command="$SPM_USER_BUS systemctl --user start --no-block search-presence-weekly.service"
      if [ -n "$SPM_CAUSE" ]; then
        theirs=$(jq -r '.next_step.action // empty' <<<"$SPM_CAUSE")
        action=${theirs:-$action}
        theirs=$(jq -r '.next_step.command // empty' <<<"$SPM_CAUSE")
        command=${theirs:-$command}
      fi
      ;;
  esac
  if [ "$SPM_JSON" = 1 ]; then
    jq -n --arg reason "$reason" --arg message "$message" --arg value "$value" --arg action "$action" \
      --arg command "$command" --arg docs "$SPM_DOCS#$reason" --argjson cause "${SPM_CAUSE:-null}" '
      {reason: $reason, exit_code: 2, message: $message, value: $value,
       next_step: {action: $action, command: (if $command == "" then null else $command end), docs: $docs}}
      + (if $cause == null then {} else {cause: $cause} end)'
  else
    printf 'ERROR: %s: %s\n' "$reason" "$message" >&2
    printf 'fix: %s\n' "${command:-see $SPM_DOCS#$reason}" >&2
  fi
  spm_exit 2 "$reason: $value"
}

# spm_exit CODE [STATUS]: for 1 and 2, STATUS becomes the unit's status text, which the failed-units notice prints.
spm_exit() {
  [ "$1" != 1 ] && [ "$1" != 2 ] || spm_notify "$2"
  SPM_DONE=1
  exit "$1"
}

spm_notify() {
  [ -n "${NOTIFY_SOCKET:-}" ] || return 0
  local then_read="read ${SPM_LOG:-$SPM_DOCS}"
  [ ! -f "$SPM_ALERT_FILE" ] || then_read="read $SPM_ALERT_FILE; ack: trash it and reset-failed both units"
  # A status that cannot be sent leaves the exit code to speak for the run.
  systemd-notify --status="$1; $then_read" || :
}

# spm_summary [SKIPPED]: what the run did. SKIPPED names the busy lock when nothing ran.
spm_summary() {
  local alert=''
  [ ! -f "$SPM_ALERT_FILE" ] || alert=$SPM_ALERT_FILE
  if [ "$SPM_JSON" = 1 ]; then
    jq -n --arg trigger "$SPM_MODE" --arg sha "$SPM_SHA" --arg at "$SPM_AT" --arg report "$SPM_REPORT" \
      --arg queue "$SPM_QUEUE" --argjson worse "$SPM_WORSE" --arg alert "$alert" --arg skipped "${1-}" \
      --arg submit "$SPM_ST_SUBMIT" --arg fleet "$SPM_ST_FLEET" --arg log "$SPM_ST_REQUEST_LOG" '
      def given: if . == "" then null else . end;
      {trigger: $trigger}
      + (if $sha == "" then {} else {release: {sha: $sha, deployed_at: $at}} end)
      + {report: ($report | given), queue: ($queue | given), worse: $worse, alert: ($alert | given),
         steps: ({submit: $submit, fleet: $fleet, request_log: $log} | with_entries(select(.value != "")))}
      + (if $skipped == "" then {} else {skipped: $skipped} end)'
    return
  fi
  if [ -n "${1-}" ]; then
    echo "search-presence-monitor $SPM_MODE: skipped, another run holds the ${1%-lock} lock"
  elif [ -z "$SPM_REPORT" ]; then
    echo "search-presence-monitor $SPM_MODE: no new release"
  else
    echo "search-presence-monitor $SPM_MODE: $SPM_WORSE worse; report $SPM_REPORT"
  fi
  [ -z "$alert" ] || echo "ALERT: unacknowledged, read $alert" >&2
}

# spm_conclude: the end of a run that did not fail.
spm_conclude() {
  spm_summary
  [ -f "$SPM_ALERT_FILE" ] || spm_exit 0
  [ "$SPM_WORSE" -eq 0 ] || spm_exit 1 "$SPM_WORSE worse"
  spm_exit 1 'unacknowledged alert'
}

# spm_skip LOCK: nothing ran because LOCK was busy, so the next tick retries. A waiting alert keeps the unit failed.
spm_skip() {
  spm_summary "$1"
  [ ! -f "$SPM_ALERT_FILE" ] || spm_exit 1 'unacknowledged alert'
  spm_exit 75
}

spm_shown() {
  printf '%s' "${1/#"$HOME"/\~}"
}

# spm_quoted PATH: PATH as one shell word for a printed command, with ~ for the home directory.
spm_quoted() {
  if [[ $1 == "$HOME"/* ]]; then
    # shellcheck disable=SC2088 # the tilde is printed for the shell that runs the command
    printf '~/%q' "${1#"$HOME"/}"
  else
    printf '%q' "$1"
  fi
}
