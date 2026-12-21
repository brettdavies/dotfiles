# shellcheck shell=bash
# The run's steps, in order. Every skill script's output goes to the run's log, and none of it to the journal.
# shellcheck disable=SC2034,SC2153 # globals are shared with the script that sources this file

# spm_child OUT SCRIPT ARGS...: stdout to OUT, both streams to the log, the exit code to SPM_RC.
spm_child() {
  local out=$1
  shift
  SPM_RC=0
  spm_skill "$@" >"$out" 2>"$SPM_TMP/stderr" || SPM_RC=$?
  {
    printf '== %s: exit %s\n' "$*" "$SPM_RC"
    cat "$out" "$SPM_TMP/stderr"
  } >>"$SPM_LOG"
}

# spm_read_error OUT: the failed script's own error into SPM_CAUSE ({reason, message, next_step}, empty when it gave
# none) and SPM_WHY, from its --json envelope or the `error (<reason>): <message>` line it prints without --json.
spm_read_error() {
  local line
  SPM_CAUSE=$(jq -c 'select(.error.reason) | .error | {reason, message, next_step}' "$1" 2>/dev/null) || SPM_CAUSE=''
  if [ -z "$SPM_CAUSE" ]; then
    line=$(sed -n 's/^error (\([a-z-]*\)): /\1 /p' "$SPM_TMP/stderr")
    line=${line%%$'\n'*}
    [ -z "$line" ] \
      || SPM_CAUSE=$(jq -cn --arg r "${line%% *}" --arg m "${line#* }" '{reason: $r, message: $m, next_step: null}')
  fi
  SPM_WHY="exit $SPM_RC with no report"
  [ -z "$SPM_CAUSE" ] || SPM_WHY=$(jq -r .reason <<<"$SPM_CAUSE")
}

# spm_abort STEP: the step failed outright. What got worse is alerted now or never, because the next run compares
# against this run's snapshot. A release run also alerts the failure and records the deployment, because the next tick
# would otherwise clear the failed unit and run the release again.
spm_abort() {
  spm_alert_worse
  [ "$SPM_MODE" != release ] || spm_alert "- step-failed: $1: $SPM_WHY"
  spm_alert_close
  [ "$SPM_MODE" != release ] || spm_record_release
  spm_fail step-failed "the $1 step failed: $SPM_WHY; its output is in $SPM_LOG" "$1"
}

spm_step_failed() {
  spm_read_error "$2"
  spm_abort "$1"
}

spm_step_submit() {
  local out="$SPM_OUT/submit/$SPM_STEM.json" args=(--config "$SPM_CONFIG" --channel indexnow) value
  SPM_STEP=submit
  args+=(--crawler-hints "$SPM_HINTS")
  [ "$SPM_HINTS" = off ] || args+=(--hints-overlap send)
  spm_child "$out" submit.py "${args[@]}" --apply --json
  # Exit 1 is a complete report with a failing row. A crash also exits 1, and has no rows.
  if [[ $SPM_RC == [01] ]] && jq -e '.rows | arrays' "$out" >/dev/null 2>&1; then
    SPM_ST_SUBMIT=ran SPM_SUBMIT_REPORT=$out
    return 0
  fi
  spm_read_error "$out"
  SPM_CAUSE=''
  [ "$SPM_WHY" != unsafe-change ] || spm_skip submission-lock
  SPM_ST_SUBMIT=failed
  value=$(jq -r '.error.value // empty' "$out" 2>/dev/null) || value=''
  if [ "$SPM_WHY $value" = 'usage-error first-run' ]; then
    SPM_NOT_SENT='the first-run gate refused it'
    spm_alert "- indexnow-first-run: Q2 holds every URL; record the baseline with O1"$'\n'"  Commands: $SPM_DOCS#record-the-indexnow-baseline"
  else
    SPM_NOT_SENT=$SPM_WHY
    spm_alert "- step-failed: submit: $SPM_WHY"
  fi
}

spm_step_fleet() {
  local out="$SPM_TMP/fleet.json" args=(run --config "$SPM_CONFIG")
  SPM_STEP=fleet
  if [ "$SPM_MODE" = release ]; then
    args+=(--deployed-at "$SPM_AT")
    [ -z "$SPM_SUBMIT_REPORT" ] || args+=(--submit-report "$SPM_SUBMIT_REPORT")
    args+=(--answers presence)
  else
    args+=(--answers)
  fi
  [ ! -f "$SPM_OUT/requests.tsv" ] || args+=(--requested "$SPM_OUT/requests.tsv")
  args+=(--max 300)
  if [ "$SPM_MODE" = release ]; then
    args+=(--queue-max 300)
  else
    args+=(--max-age 6)
  fi
  spm_child "$out" fleet.py "${args[@]}" --json
  SPM_SNAPSHOT=$(jq -r '.sites[0].snapshot // empty' "$out" 2>/dev/null) || SPM_SNAPSHOT=''
  [ "$SPM_RC" -eq 0 ] && [ -f "$SPM_SNAPSHOT" ] || spm_step_failed fleet "$out"
  SPM_ST_FLEET=ran
}

spm_step_request_log() {
  local out="$SPM_TMP/request_log.json" log="$SPM_OUT/requests.tsv"
  SPM_STEP=request_log SPM_ST_REQUEST_LOG=skipped
  [ -f "$log" ] || return 0
  spm_child "$out" request_log.py update --config "$SPM_CONFIG" --log "$log" --json
  if [ "$SPM_RC" -eq 0 ]; then
    SPM_ST_REQUEST_LOG=ran
    return 0
  fi
  spm_read_error "$out"
  # A request being logged right now holds the file; the next run fills the cells.
  [ "$SPM_WHY" = unsafe-change ] || spm_abort request_log
  SPM_CAUSE=''
}

spm_step_queue() {
  SPM_STEP=queue
  # Written beside queue.tsv and renamed over it, so a reader sees the old queue or the new one.
  SPM_QUEUE_TMP="$SPM_OUT/.queue.tsv.$$"
  spm_child "$SPM_QUEUE_TMP" report.py queue "$SPM_SNAPSHOT" --config "$SPM_CONFIG"
  [ "$SPM_RC" -eq 0 ] && [ -s "$SPM_QUEUE_TMP" ] || spm_step_failed queue "$SPM_QUEUE_TMP"
  mv -f "$SPM_QUEUE_TMP" "$SPM_OUT/queue.tsv"
  SPM_QUEUE="$SPM_OUT/queue.tsv"
}

spm_step_worse() {
  local out="$SPM_OUT/reports/$SPM_STEM.worse.json" count
  SPM_STEP=worse
  spm_child "$out" report.py worse "$SPM_SNAPSHOT" --json
  if [[ $SPM_RC != [01] ]] || ! count=$(jq -e '.worse | arrays | length' "$out" 2>/dev/null); then
    spm_step_failed worse "$out"
  fi
  SPM_WORSE=$count
}

spm_step_report() {
  local out="$SPM_TMP/render.md"
  SPM_STEP=render
  spm_child "$out" report.py render "$SPM_SNAPSHOT" --config "$SPM_CONFIG"
  # Exit 1 means a finding blocks, which is ordinary: the markdown is still whole.
  [[ $SPM_RC == [01] ]] && [ -s "$out" ] || spm_step_failed render "$out"
  spm_write_report "$out"
}
