# shellcheck shell=bash
# alert.md holds what got worse or failed until a person removes it. While it exists, every run of either unit fails.
# shellcheck disable=SC2034,SC2153 # globals are shared with the script that sources this file

# spm_alert LINE: appends LINE under this run's section, creating the file with how to acknowledge it.
spm_alert() {
  local quoted
  quoted=$(spm_quoted "$SPM_ALERT_FILE")
  if [ ! -f "$SPM_ALERT_FILE" ]; then
    cat >"$SPM_ALERT_FILE" <<EOF
# Search presence alert

Both units fail while this file exists. To acknowledge it, read their state first, because the reset clears a weekly
run's own failure:

    $SPM_USER_BUS systemctl --user show -p Result -p StatusText search-presence-weekly.service search-presence-release.service

Then:

    trash $quoted && $SPM_USER_BUS systemctl --user reset-failed search-presence-weekly.service search-presence-release.service
EOF
  fi
  if [ -z "$SPM_ALERT_OPEN" ]; then
    printf '\n## %s %s\n\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SPM_TRIGGER" >>"$SPM_ALERT_FILE"
    SPM_ALERT_OPEN=1
  fi
  printf '%s\n' "$1" >>"$SPM_ALERT_FILE"
  printf 'ALERT: %s\n' "${1#- }" >&2
}

# spm_alert_close: ends this run's section, when it has one, with where to read more.
spm_alert_close() {
  [ -n "$SPM_ALERT_OPEN" ] || return 0
  if [ -n "$SPM_REPORT" ]; then
    printf '\nReport: %s\n' "$(spm_shown "$SPM_REPORT")" >>"$SPM_ALERT_FILE"
  else
    printf '\nLog: %s\n' "$(spm_shown "$SPM_LOG")" >>"$SPM_ALERT_FILE"
  fi
  SPM_ALERT_OPEN=''
}

# spm_worse_lines: one line per worsening in this run's worse.json.
spm_worse_lines() {
  jq -r '.worse[]
    | "- \(.rule): \(.id)\(if (.subject // "") == "" then "" else " \(.subject)" end): "
      + "\(.before.status // .before.value) → \(.after.status // .after.value) "
      + "(since \((.before.at // "")[0:10]))"' "$SPM_OUT/reports/$SPM_STEM.worse.json"
}

spm_alert_worse() {
  local line lines
  [ "$SPM_WORSE" -gt 0 ] || return 0
  lines=$(spm_worse_lines)
  while IFS= read -r line; do
    spm_alert "$line"
  done <<<"$lines"
}
