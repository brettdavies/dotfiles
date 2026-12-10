# shellcheck shell=bash
# The dated report: the monitor's own lines, what got worse, then the skill's rendering of the snapshot.
# shellcheck disable=SC2034,SC2153 # globals are shared with the script that sources this file

spm_indexnow_line() {
  if [ "$SPM_MODE" = weekly ]; then
    echo '- IndexNow: nothing sent; only a release run sends'
  elif [ -z "$SPM_SUBMIT_REPORT" ]; then
    echo "- IndexNow not sent: $SPM_NOT_SENT"
  else
    # The send count is the plan's, so it reads as sent only when the send's own row passed.
    jq -r --arg file "submit/$SPM_STEM.json" '
      (.summary.indexnow.send // 0) as $send | (.summary.indexnow["skip:unchanged"] // 0) as $same
      | ([.rows[] | select(.id == "N2")] | first) as $n2
      | "- IndexNow through OpenSEO: "
        + (if ($n2.status // "pass") == "pass" then "\($send) sent, 0 refused, \($same) unchanged"
           else "\($send) to send, \($same) unchanged; N2 \($n2.status): \($n2.detail | gsub("\\s+"; " "))" end)
        + " (\($file))"' "$SPM_SUBMIT_REPORT"
  fi
}

# Brave's count comes from the newest kept snapshot whose inventory answered every query, since a release run asks
# none.
spm_brave_line() {
  local snapshots found='' submitted=0 i log="$SPM_OUT/brave-submissions.tsv"
  snapshots=("${SPM_SNAPSHOT%/*/*}"/*/snapshot.json)
  for ((i = ${#snapshots[@]} - 1; i >= 0; i--)); do
    found=$(jq -r 'select(.evidence.answers.inventory.brave.complete == true)
      | .evidence.answers.inventory.brave as $b
      | "found \($b.found) of \($b.sitemap) sitemap URLs (E10, last weekly run, \(.generated_at[0:10]))"' \
      "${snapshots[i]}")
    [ -z "$found" ] || break
  done
  [ ! -f "$log" ] \
    || submitted=$(awk -F'\t' 'NR > 1 && $3 == "submitted" && !seen[$1]++ { n++ } END { print n + 0 }' "$log")
  echo "- Brave: ${found:-no complete inventory yet (E10)}; $submitted submitted through the form (brave-submissions.tsv)"
}

spm_requests_line() {
  local queued counts
  queued=$(awk 'NR > 1 && NF { n++ } END { print n + 0 }' "$SPM_OUT/queue.tsv")
  counts=$(jq -r 'def urls(k): [.request_indexing.deploy, .request_indexing.backlog | (. // {})[k] // [] | .[]
      | if type == "object" then .url else . end] | unique | length;
    "\(urls("requested")) requested and awaiting recrawl, \(urls("fix_first")) fix first"' "$SPM_SNAPSHOT")
  echo "- Request indexing: $queued in queue.tsv, $counts"
}

# spm_write_report RENDERED: writes the run's report around the skill's rendering.
spm_write_report() {
  local report="$SPM_OUT/reports/$SPM_STEM.md" site trigger=$SPM_TRIGGER
  site=$(jq -r .site "$SPM_SNAPSHOT")
  [ "$SPM_MODE" = weekly ] || trigger="$SPM_TRIGGER, deployed $SPM_AT"
  {
    printf '# %s search presence: %s, %s\n\n' "$site" "$SPM_TRIGGER" "${SPM_STEM:0:10}"
    echo "- Trigger: $trigger"
    echo "- Snapshot: $(spm_shown "$SPM_SNAPSHOT")"
    spm_indexnow_line
    spm_brave_line
    spm_requests_line
    echo "- Log requests (one command takes a whole session's URLs): uv run --script" \
      "$(spm_shown "$SPM_SKILL")/scripts/request_log.py add --config $(spm_shown "$SPM_CONFIG")" \
      "--log $(spm_shown "$SPM_OUT/requests.tsv") <url>..."
    echo "- Log: logs/$SPM_STEM.log"
    printf '\n## Worse since the last observation\n\n'
    if [ "$SPM_WORSE" -eq 0 ]; then
      echo 'Nothing got worse.'
    else
      spm_worse_lines
    fi
    echo
    cat "$1"
  } >"$report"
  SPM_REPORT=$report
}
