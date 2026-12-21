#!/usr/bin/env bats
# run-tests: parallel
# Tests for stow/local/dot-local/bin/search-presence-monitor, which runs the search-presence skill weekly and after
# each production release, with its keys from 1Password.
#
# gh, uv (and with it every skill script), flock, systemd-notify, and the 1password skill's read_field.sh are stubs.
# Each logs its arguments to $FIX/calls/<name>.argv and its environment to $FIX/calls/<name>.env, and answers from
# files under $FIX. A stub finds $FIX from its own path, because the monitor builds the skill scripts' environment.
#
# Run: bats tests/search-presence-monitor.bats

bats_require_minimum_version 1.5.0

load lib/platform

REPO_ROOT="$BATS_TEST_DIRNAME/.."
MON="$REPO_ROOT/stow/local/dot-local/bin/search-presence-monitor"
SHA=0123456789abcdef0123456789abcdef01234567
OPENSEO_HOST=openseo-stub.tailnet.example
OPENSEO_ITEM=2bqupun3dpn2jessasp55ylb24
BING_ITEM=qe5aznifmu2fbe4rbf3hxkj6mm
BRAVE_ITEM=iuaajenfk3ifzcyi7ycea4mawy
ANTHROPIC_ITEM=g6db544ogbatqdfpst3eszpu4i

setup_file() {
  require_linux "the monitor runs under systemd, with util-linux flock"
  local s="$BATS_FILE_TMPDIR/stubs" a="$BATS_FILE_TMPDIR/answers"
  mkdir -p "$s" "$a"

  cat >"$s/uv" <<'EOF'
#!/usr/bin/env bash
# uv run --script <skill>/scripts/<name>.py <args>
fix=${0%/*}/../fix
script=${3##*/}
name=${script%.py}
shift 3
[ "$name" != report ] || name=report-$1
printf '%s %s\n' "$name" "$*" >>"$fix/calls/skill.argv"
env >>"$fix/calls/skill.env"
# What systemd does at a unit's time limit: SIGTERM to the monitor and to the script it is waiting on.
[ ! -f "$fix/$name.kill" ] || kill -TERM "$PPID" "$$"
echo "stub stderr from $name" >&2
rc=0
[ ! -f "$fix/$name.rc" ] || rc=$(<"$fix/$name.rc")
if [ "$name" = fleet ] && [ "$rc" = 0 ]; then
  run="$fix/state/fleet/anc.dev/20261210T183015Z"
  mkdir -p "$run"
  cp "$fix/snapshot.json" "$run/snapshot.json"
  printf '{"sites":[{"site":"anc.dev","snapshot":"%s"}]}\n' "$run/snapshot.json"
  exit 0
fi
if [ "$name" = report-queue ]; then
  cat "$fix/../site/.context/search-presence/queue.tsv" >"$fix/queue.during" 2>/dev/null
fi
cat "$fix/$name.out" 2>/dev/null
exit "$rc"
EOF

  cat >"$s/gh" <<'EOF'
#!/usr/bin/env bash
fix=${0%/*}/../fix
printf '%s\n' "$*" >>"$fix/calls/gh.argv"
env >>"$fix/calls/gh.env"
[ ! -f "$fix/gh.rc" ] || exit "$(<"$fix/gh.rc")"
case $2 in
  */statuses*) cat "$fix/statuses.json" ;;
  *) cat "$fix/deployments.json" ;;
esac
EOF

  cat >"$s/flock" <<'EOF'
#!/usr/bin/env bash
fix=${0%/*}/../fix
printf '%s\n' "$*" >>"$fix/calls/flock.argv"
env >>"$fix/calls/flock.env"
conflict=1
while :; do
  case $1 in
    -n) shift ;;
    -w) shift 2 ;;
    -E) conflict=$2 && shift 2 ;;
    *) break ;;
  esac
done
shift
[ ! -f "$fix/flock.busy" ] || exit "$conflict"
exec "$@"
EOF

  cat >"$s/systemd-notify" <<'EOF'
#!/usr/bin/env bash
fix=${0%/*}/../fix
printf '%s\n' "$*" >>"$fix/calls/notify.argv"
env >>"$fix/calls/notify.env"
EOF

  cat >"$s/read_field.sh" <<'EOF'
#!/usr/bin/env bash
fix=${0%/*}/../fix
printf '%s\n' "$*" >>"$fix/calls/read.argv"
env >>"$fix/calls/read.env"
[ ! -f "$fix/unreadable" ] || [ "$(<"$fix/unreadable")" != "$1 $2" ] || exit 1
case $2 in
  hostname) echo openseo-stub.tailnet.example ;;
  *) echo "stubsecret-$1-$2" ;;
esac
EOF
  chmod 555 "$s"/*

  printf 'export OP_SERVICE_ACCOUNT_TOKEN="sa-token-from-file"\n' >"$a/secrets"
  printf '[{"id": 101, "sha": "%s"}]\n' "$SHA" >"$a/deployments.json"
  echo '[{"state": "success", "created_at": "2026-12-10T18:02:11Z"}]' >"$a/statuses.json"
  cat >"$a/snapshot.json" <<'EOF'
{"schema": "search-presence-snapshot", "version": 1, "site": "anc.dev", "generated_at": "2026-12-10T18:30:15Z",
 "steps": {}, "findings": [],
 "request_indexing": {
   "deploy": {"requested": [{"url": "https://anc.dev/a"}], "fix_first": []},
   "backlog": {"requested": [{"url": "https://anc.dev/a"}, {"url": "https://anc.dev/b"}],
               "fix_first": [{"url": "https://anc.dev/c", "why": "noindex"}]}},
 "evidence": {"answers": {"inventory": {"brave": {"complete": true, "found": 3, "sitemap": 243}}}}}
EOF
  echo '{"rows": [{"id": "N2", "status": "pass", "detail": "212 URLs accepted"}],
    "summary": {"indexnow": {"send": 212, "skip:unchanged": 31}}}' >"$a/submit.out"
  printf 'rank\turl\n1\thttps://anc.dev/x\n2\thttps://anc.dev/y\n' >"$a/report-queue.out"
  echo '{"schema": "search-presence-worse", "version": 1, "worse": []}' >"$a/report-worse.out"
  printf '## Search presence: anc.dev\n\nRENDERED-BY-STUB\n' >"$a/report-render.out"
  echo '{"log": "requests.tsv", "updated": []}' >"$a/request_log.out"
}

setup() {
  BIN="$BATS_TEST_TMPDIR/bin" FIX="$BATS_TEST_TMPDIR/fix" SITE="$BATS_TEST_TMPDIR/site"
  OUT="$SITE/.context/search-presence"
  TODAY=$(date -u +%F)
  mkdir -p "$BIN" "$FIX/calls" "$OUT/state"
  ln -s "$BATS_FILE_TMPDIR"/stubs/* "$BIN/"
  cp "$BATS_FILE_TMPDIR"/answers/* "$FIX/"
  : >"$SITE/search-presence.toml"
  echo '{"deployment_id": 100}' >"$OUT/state/last-release.json"
}

monitor() {
  run --separate-stderr env PATH="$BIN:$PATH" OP_SKILL="$BIN" SPM_SECRETS_FILE="$FIX/secrets" NOTIFY_SOCKET=stub \
    "$MON" "$@"
}
release() { monitor release --site-repo "$SITE" --repo o/r --crawler-hints on "$@"; }
weekly() { monitor weekly --site-repo "$SITE" "$@"; }

USER_BUS='XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$UID}'

call_of() { grep "^$1 " "$FIX/calls/skill.argv"; }
never_called() { ! grep -q "^$1 " "$FIX/calls/skill.argv" 2>/dev/null; }
recorded() { [ "$(jq -r .deployment_id "$OUT/state/last-release.json")" = "$1" ]; }
field() { jq -r "$1" <<<"$output"; }

# child_fails NAME REASON [VALUE]: the skill script exits 2 with its error envelope.
child_fails() {
  echo 2 >"$FIX/$1.rc"
  jq -n --arg r "$2" --arg v "${3-}" '{error: ({reason: $r, exit_code: 2, message: "stub failure",
    next_step: {action: "set-credential", command: "", docs: ""}} + if $v == "" then {} else {value: $v} end)}' \
    >"$FIX/$1.out"
}

one_worse() {
  echo 1 >"$FIX/report-worse.rc"
  echo '{"schema": "search-presence-worse", "version": 1, "worse": [{"rule": "google", "id": "G7",
    "subject": "https://anc.dev/a", "before": {"value": "indexed", "at": "2026-12-03T09:30:00Z"},
    "after": {"value": "not-indexed", "at": "2026-12-10T09:30:00Z"}}]}' >"$FIX/report-worse.out"
}

# --- Arguments ---

@test "--help names the modes, the exit codes, the files, and the runbook, with or without a mode" {
  local mode
  for mode in "" weekly release; do
    monitor ${mode:+"$mode"} --help
    [ "$status" -eq 0 ]
    [[ $output == *"search-presence-monitor weekly"* && $output == *"search-presence-monitor release"* ]]
    [[ $output == *"Exit codes:"* && $output == *"  75 "* ]]
    [[ $output == *"queue.tsv"* && $output == *"docs/runbooks/search-presence-monitor.md"* ]]
  done
}

@test "a bad argument is a usage error naming it, as text and as JSON" {
  weekly --colour
  [ "$status" -eq 2 ]
  [[ $stderr == "ERROR: usage: "* && $stderr == *"fix: search-presence-monitor --help"* ]]
  monitor release --site-repo "$SITE" --repo o/r --crawler-hints maybe --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .exit_code, .value, .next_step.action, .next_step.command] | join("|")')" = \
    "usage|2|maybe|fix-input|search-presence-monitor --help" ]
  [[ $(field .next_step.docs) == */docs/runbooks/search-presence-monitor.md#usage ]]
  monitor release --site-repo "$SITE" --crawler-hints on --json
  [ "$(field '[.reason, .value] | join("|")')" = "usage|--repo" ]
  monitor monthly --json
  [ "$(field '[.reason, .value] | join("|")')" = "usage|monthly" ]
}

@test "a site repo without its config is config-missing" {
  mv "$SITE/search-presence.toml" "$SITE/elsewhere.toml"
  weekly --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .value] | join("|")')" = "config-missing|$SITE/search-presence.toml" ]
  [[ $(field .next_step.command) == *"fleet.py validate --config $SITE/search-presence.toml" ]]
  [[ $(field .message) == *"is that checkout up to date"* ]]
}

@test "the commands it prints survive a site path with a space" {
  local site="$FIX/a site" command line
  mkdir "$site"
  monitor weekly --site-repo "$site" --json
  command=$(field .next_step.command)
  eval "set -- $command"
  [ "${!#}" = "$site/search-presence.toml" ] || { echo "$command"; return 1; }
  cp "$SITE/search-presence.toml" "$site/"
  one_worse
  monitor weekly --site-repo "$site"
  line=$(grep -F ' trash ' "$site/.context/search-presence/alert.md")
  eval "set -- ${line%% && *}"
  [ "$#" -eq 2 ] && [ "$2" = "$site/.context/search-presence/alert.md" ] || { echo "$line"; return 1; }
}

# --- Keys ---

@test "an unreadable item is item-unreadable, and no skill script runs" {
  echo "$OPENSEO_ITEM credential" >"$FIX/unreadable"
  release --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .value, .next_step.action, .next_step.command] | map(. // "null") | join("|")')" = \
    "item-unreadable|OpenSEO API Key - Claude Code (openseo)|set-credential|null" ]
  [ ! -e "$FIX/calls/skill.argv" ]
  recorded 100
  [[ $(field .message) != *OP_SERVICE_ACCOUNT_TOKEN* ]]
  : >"$FIX/secrets"
  weekly --json
  [[ $(field .message) == *"no OP_SERVICE_ACCOUNT_TOKEN in $FIX/secrets"* ]] || { echo "$output"; return 1; }
}

@test "each key is read by item id and reaches the skill scripts in their environment" {
  release
  [ "$status" -eq 0 ]
  local line
  for line in "OPENSEO_API_KEY=stubsecret-$OPENSEO_ITEM-credential" "OPENSEO_URL=https://$OPENSEO_HOST/mcp" \
    "BING_WEBMASTER_API_KEY=stubsecret-$BING_ITEM-credential" \
    "BRAVE_SEARCH_API_KEY=stubsecret-$BRAVE_ITEM-credential" \
    "ANTHROPIC_API_KEY=stubsecret-$ANTHROPIC_ITEM-credential" \
    "ANTHROPIC_WORKSPACE_ID=stubsecret-$ANTHROPIC_ITEM-workspace_id"; do
    grep -qx "$line" "$FIX/calls/skill.env" || { echo "missing $line"; return 1; }
  done
}

@test "no key value or OpenSEO host reaches an argument list, the output, or a file the monitor writes" {
  one_worse
  release --json
  [ "$status" -eq 1 ]
  [[ $output$stderr != *stubsecret* && $output$stderr != *"$OPENSEO_HOST"* && $output$stderr != *sa-token* ]]
  run grep -rE "stubsecret|$OPENSEO_HOST|sa-token" "$OUT" "$FIX"/calls/*.argv
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
}

@test "the skill scripts get only the listed environment: no other lane's key, the caller's state directory kept" {
  PERPLEXITY_API_KEY=p EXA_API_KEY=e XAI_API_KEY=x OPENAI_API_KEY=o UNLISTED=u \
    SEARCH_PRESENCE_STATE_DIR="$FIX/own-state" release
  [ "$status" -eq 0 ]
  run grep -E '^(PERPLEXITY_API_KEY|EXA_API_KEY|XAI_API_KEY|OPENAI_API_KEY|UNLISTED|NOTIFY_SOCKET|OP_SKILL)=' \
    "$FIX/calls/skill.env"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  grep -qx "SEARCH_PRESENCE_STATE_DIR=$FIX/own-state" "$FIX/calls/skill.env"
  # Only the scripts' shebang sets this, and `uv run --script <path>` skips it.
  grep -qx PYTHONDONTWRITEBYTECODE=1 "$FIX/calls/skill.env"
}

@test "OP_SERVICE_ACCOUNT_TOKEN comes from the secrets file and reaches read_field.sh alone" {
  one_worse
  OP_SERVICE_ACCOUNT_TOKEN=sa-token-from-caller release
  [ "$status" -eq 1 ]
  grep -qx 'OP_SERVICE_ACCOUNT_TOKEN=sa-token-from-file' "$FIX/calls/read.env"
  [ -s "$FIX/calls/notify.env" ]
  run grep -l '^OP_SERVICE_ACCOUNT_TOKEN=' "$FIX"/calls/{skill,gh,flock,notify}.env
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
}

# --- Release detection ---

@test "release: no new deployment exits 0, reads no key, and runs no step" {
  echo '{"deployment_id": 101}' >"$OUT/state/last-release.json"
  release --json
  [ "$status" -eq 0 ]
  [ "$(jq -c .steps <<<"$output")" = '{}' ]
  [ ! -e "$FIX/calls/skill.argv" ] && [ ! -e "$FIX/calls/read.argv" ]
}

@test "release: a deployment still in progress exits 0 and records nothing" {
  echo '[{"state": "in_progress", "created_at": "2026-12-10T18:00:00Z"}]' >"$FIX/statuses.json"
  release
  [ "$status" -eq 0 ]
  [ ! -e "$FIX/calls/skill.argv" ]
  recorded 100
}

@test "release: with no record of a past release, it records the current one and runs nothing" {
  mv "$OUT/state/last-release.json" "$FIX/gone"
  release
  [ "$status" -eq 0 ]
  [ ! -e "$FIX/calls/skill.argv" ]
  recorded 101
}

@test "release: gh failing is release-check-failed, naming the repository" {
  echo 1 >"$FIX/gh.rc"
  release --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .value, .next_step.action] | join("|")')" = "release-check-failed|o/r|rerun" ]
  [ "$(field .next_step.command)" = "gh api 'repos/o/r/deployments?environment=production&per_page=1'" ]
}

# --- The runs ---

@test "release: a new successful deployment sends IndexNow, runs the fleet at release depth, and records it" {
  release --json
  [ "$status" -eq 0 ]
  [ "$(cut -d' ' -f1 "$FIX/calls/skill.argv" | paste -sd, -)" = \
    "submit,fleet,report-queue,report-worse,report-render" ]
  local cfg="$SITE/search-presence.toml" report="$OUT/submit/$TODAY-release-0123456.json"
  [ "$(call_of submit)" = \
    "submit --config $cfg --channel indexnow --crawler-hints on --hints-overlap send --apply --json" ]
  [ "$(call_of fleet)" = "fleet run --config $cfg --deployed-at 2026-12-10T18:02:11Z --submit-report $report\
 --answers presence --max 300 --queue-max 300 --json" ]
  [ "$(jq -r '[.deployment_id, .sha, .deployed_at] | join(" ")' "$OUT/state/last-release.json")" = \
    "101 $SHA 2026-12-10T18:02:11Z" ]
  [ "$(jq -c keys <<<"$output")" = '["alert","queue","release","report","steps","trigger","worse"]' ]
  [ "$(jq -c .steps <<<"$output")" = '{"submit":"ran","fleet":"ran","request_log":"skipped"}' ]
  [ "$(field '[.trigger, .release.sha, .release.deployed_at, .worse, .alert // "null"] | join(" ")')" = \
    "release $SHA 2026-12-10T18:02:11Z 0 null" ]
  [ "$(field .report)" = "$OUT/reports/$TODAY-release-0123456.md" ]
}

@test "release: with Crawler Hints off, submit gets no --hints-overlap" {
  monitor release --site-repo "$SITE" --repo o/r --crawler-hints off
  [ "$status" -eq 0 ]
  [[ $(call_of submit) == *"--crawler-hints off --apply --json" ]]
}

@test "weekly: a full-depth fleet run that never calls submit" {
  weekly --json
  [ "$status" -eq 0 ]
  never_called submit
  [ "$(call_of fleet)" = "fleet run --config $SITE/search-presence.toml --answers --max 300 --max-age 6 --json" ]
  [ "$(field '[.trigger, has("release"), .steps.submit] | map(tostring) | join(" ")')" = "weekly false skipped" ]
  [ ! -e "$FIX/calls/gh.argv" ]
}

@test "a request log adds --requested and the log update; without one, neither" {
  weekly
  never_called request_log
  [[ $(call_of fleet) != *--requested* ]]
  : >"$OUT/requests.tsv"
  : >"$FIX/calls/skill.argv"
  weekly
  [[ $(call_of fleet) == *"--requested $OUT/requests.tsv"* ]]
  [ "$(call_of request_log)" = \
    "request_log update --config $SITE/search-presence.toml --log $OUT/requests.tsv --json" ]
}

@test "a log update refused because the log is locked reads skipped, with no alert" {
  : >"$OUT/requests.tsv"
  child_fails request_log unsafe-change
  weekly --json
  [ "$status" -eq 0 ]
  [ "$(field .steps.request_log)" = skipped ]
  [ ! -e "$OUT/alert.md" ]
}

# --- The IndexNow step ---

@test "release: a refused send is a complete report: submit ran, and the fleet reads it" {
  echo 1 >"$FIX/submit.rc"
  echo '{"rows": [{"id": "N2", "status": "fail", "detail": "5 URLs refused"}],
    "summary": {"indexnow": {"send": 5}}}' >"$FIX/submit.out"
  release --json
  [ "$status" -eq 0 ]
  [ "$(field .steps.submit)" = ran ]
  [[ $(call_of fleet) == *--submit-report* ]]
  [ ! -e "$OUT/alert.md" ]
  grep -qF "5 to send, 0 unchanged; N2 fail: 5 URLs refused" "$OUT/reports/$TODAY-release-0123456.md"
}

@test "release: a failed send still runs the fleet without its report, records the release, and alerts" {
  child_fails submit fetch-failed
  release --json
  [ "$status" -eq 1 ]
  [ "$(field .steps.submit)" = failed ]
  [[ $(call_of fleet) != *--submit-report* ]]
  recorded 101
  grep -qx -- '- step-failed: submit: fetch-failed' "$OUT/alert.md"
  grep -qx -- '- IndexNow not sent: fetch-failed' "$OUT/reports/$TODAY-release-0123456.md"
}

@test "release: the first-run gate adds its own alert line, and the run goes on" {
  child_fails submit usage-error first-run
  release
  [ "$status" -eq 1 ]
  grep -qx -- '- indexnow-first-run: Q2 holds every URL; record the baseline with O1' "$OUT/alert.md"
  grep -q '^  Commands: https://.*/search-presence-monitor.md#record-the-indexnow-baseline$' "$OUT/alert.md"
  run grep 'step-failed' "$OUT/alert.md"
  [ "$status" -eq 1 ]
  call_of fleet
  recorded 101
}

@test "release: a busy submission lock leaves the release unseen: 75, or 1 with an alert waiting" {
  child_fails submit unsafe-change
  release --json
  [ "$status" -eq 75 ]
  [ "$(field .skipped)" = submission-lock ]
  never_called fleet
  recorded 100
  : >"$OUT/alert.md"
  release
  [ "$status" -eq 1 ]
}

# --- The monitor lock ---

@test "release: a busy monitor lock exits 75, or 1 with an alert waiting" {
  : >"$FIX/flock.busy"
  release --json
  [ "$status" -eq 75 ]
  [ "$(field .skipped)" = monitor-lock ]
  grep -q '^-n ' "$FIX/calls/flock.argv"
  [ ! -e "$FIX/calls/gh.argv" ]
  : >"$OUT/alert.md"
  release
  [ "$status" -eq 1 ]
}

@test "weekly waits two hours for the monitor lock, and timing out is step-failed" {
  : >"$FIX/flock.busy"
  weekly --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .value] | join("|")')" = "step-failed|monitor-lock" ]
  grep -q '^-w 7200 ' "$FIX/calls/flock.argv"
}

@test "with XDG_RUNTIME_DIR unset, the lock sits in the user's runtime directory" {
  : >"$FIX/flock.busy"
  run env -u XDG_RUNTIME_DIR PATH="$BIN:$PATH" "$MON" release --site-repo "$SITE" --repo o/r --crawler-hints on
  [ "$status" -eq 75 ]
  grep -qF " /run/user/$(id -u)/search-presence-monitor.lock " "$FIX/calls/flock.argv"
}

# --- Worse, failures, and the alert ---

@test "worse writes the alert, which keeps every later run failing until it is removed" {
  one_worse
  weekly
  [ "$status" -eq 1 ]
  [[ $stderr == *"google: G7"* ]]
  grep -qx -- '- google: G7 https://anc.dev/a: indexed → not-indexed (since 2026-12-03)' "$OUT/alert.md"
  # A Claude session has no XDG_RUNTIME_DIR, so each systemctl line names the runtime directory itself.
  grep -qF "$USER_BUS systemctl --user show -p Result" "$OUT/alert.md"
  grep -qF "$USER_BUS systemctl --user reset-failed search-presence-weekly.service search-presence-release.service" \
    "$OUT/alert.md"
  grep -qF "reports/$TODAY-weekly.md" "$OUT/alert.md"
  cp "$BATS_FILE_TMPDIR/answers/report-worse.out" "$FIX/report-worse.out"
  echo 0 >"$FIX/report-worse.rc"
  weekly
  [ "$status" -eq 1 ]
  echo '{"deployment_id": 101}' >"$OUT/state/last-release.json"
  release
  [ "$status" -eq 1 ]
  mv "$OUT/alert.md" "$FIX/acknowledged"
  weekly
  [ "$status" -eq 0 ]
}

@test "release: a fleet with no snapshot is step-failed with the child's error, recorded and alerted" {
  child_fails fleet api-error
  release --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .value, .cause.reason, .cause.message, .next_step.action] | join("|")')" = \
    "step-failed|fleet|api-error|stub failure|set-credential" ]
  # The deployment is recorded, so the release unit would find nothing new: the weekly unit reruns the checks.
  [ "$(field .next_step.command)" = "$USER_BUS systemctl --user start --no-block search-presence-weekly.service" ]
  grep -qx -- '- step-failed: fleet: api-error' "$OUT/alert.md"
  recorded 101
  # The script's own next command wins over that one.
  jq '.error.next_step.command = "its-own-fix"' "$FIX/fleet.out" >"$FIX/fleet.new"
  mv -f "$FIX/fleet.new" "$FIX/fleet.out"
  echo '{"deployment_id": 100}' >"$OUT/state/last-release.json"
  release --json
  [ "$(field .next_step.command)" = its-own-fix ] || { echo "$output"; return 1; }
}

@test "weekly: a step that fails outright exits 2 and writes no alert" {
  local pair name step
  for pair in fleet:fleet report-queue:queue report-worse:worse report-render:render; do
    name=${pair%:*} step=${pair#*:}
    echo 2 >"$FIX/$name.rc"
    weekly --json
    [ "$status" -eq 2 ] || { echo "$name exited $status"; return 1; }
    [ "$(field '[.reason, .value] | join("|")')" = "step-failed|$step" ] || { echo "$output"; return 1; }
    echo 0 >"$FIX/$name.rc"
  done
  [ ! -e "$OUT/alert.md" ]
}

@test "a log update that fails for another reason is step-failed" {
  : >"$OUT/requests.tsv"
  child_fails request_log invalid-input
  weekly --json
  [ "$status" -eq 2 ]
  [ "$(field '[.value, .cause.reason] | join("|")')" = "request_log|invalid-input" ]
}

@test "release: a run stopped by SIGTERM still records the deployment and alerts" {
  : >"$FIX/fleet.kill"
  release --json
  [ "$status" -eq 2 ] || { echo "exited $status: $stderr"; return 1; }
  # One envelope: the process holding the lock adds none of its own.
  [ "$(jq -rs 'map(.value) | join(" ")' <<<"$output")" = fleet ] || { echo "$output"; return 1; }
  recorded 101
  grep -qx -- '- step-failed: fleet: stopped by a signal' "$OUT/alert.md"
}

@test "an unexpected failure while the report is written still prints its envelope on stdout" {
  local old="$FIX/state/fleet/anc.dev/20261203T000000Z"
  mkdir -p "$old"
  echo '{"cut off' >"$old/snapshot.json"
  jq '.evidence.answers.inventory.brave.complete = false' "$FIX/snapshot.json" >"$FIX/snapshot.new"
  mv -f "$FIX/snapshot.new" "$FIX/snapshot.json"
  weekly --json
  [ "$status" -eq 2 ]
  [ "$(field '[.reason, .value] | join("|")')" = "step-failed|render" ] || { echo "stdout: $output"; return 1; }
  run grep -c '"reason"' "$OUT/reports/$TODAY-weekly.md"
  [ "$output" = 0 ]
}

@test "release: a worsening is alerted even when the report or the release record then fails" {
  one_worse
  echo 2 >"$FIX/report-render.rc"
  release
  [ "$status" -eq 2 ]
  grep -q -- '^- google: G7 ' "$OUT/alert.md"
  grep -q -- '^- step-failed: render: ' "$OUT/alert.md"
  mv "$OUT/alert.md" "$FIX/first-alert.md"
  rm -f "$FIX/report-render.rc"
  echo '{"deployment_id": 100}' >"$OUT/state/last-release.json"
  # A directory where the record's temporary file goes makes the write fail.
  mkdir "$OUT/state/last-release.json.new"
  release --json
  # GitHub answered, so the error names the file it could not write and offers no command.
  [ "$(field '[.reason, .value, .next_step.action, .next_step.command] | map(. // "null") | join("|")')" = \
    "release-check-failed|$OUT/state/last-release.json|rerun|null" ] || { echo "$output"; return 1; }
  grep -q -- '^- google: G7 ' "$OUT/alert.md"
}

@test "weekly: a worsening is alerted even when the report then fails, with no step-failed line" {
  one_worse
  echo 2 >"$FIX/report-render.rc"
  weekly
  [ "$status" -eq 2 ]
  grep -q -- '^- google: G7 ' "$OUT/alert.md"
  grep -q '^Log: ' "$OUT/alert.md"
  run grep -c 'step-failed' "$OUT/alert.md"
  [ "$output" = 0 ]
}

@test "render exiting 1 on a blocking finding still makes the report" {
  echo 1 >"$FIX/report-render.rc"
  weekly
  [ "$status" -eq 0 ]
  grep -q RENDERED-BY-STUB "$OUT/reports/$TODAY-weekly.md"
}

@test "systemd-notify gets a status naming alert.md on exit 1, and the reason on exit 2" {
  one_worse
  weekly
  grep -qF -- "--status=1 worse; read $OUT/alert.md; ack: trash it and reset-failed both units" \
    "$FIX/calls/notify.argv"
  echo 2 >"$FIX/fleet.rc"
  weekly
  [ "$status" -eq 2 ]
  tail -n 1 "$FIX/calls/notify.argv" | grep -q -- '--status=step-failed: fleet'
}

# --- Files ---

@test "queue.tsv is replaced whole: its reader never sees a partial file" {
  printf 'OLD\n' >"$OUT/queue.tsv"
  weekly
  [ "$(<"$FIX/queue.during")" = OLD ]
  cmp "$FIX/report-queue.out" "$OUT/queue.tsv"
  echo 2 >"$FIX/report-queue.rc"
  echo partial >"$FIX/report-queue.out"
  weekly
  [ "$status" -eq 2 ]
  local first
  IFS= read -r first <"$OUT/queue.tsv"
  [ "$first" = $'rank\turl' ]
}

@test "reports are named by date and trigger, and a second run that day adds -2" {
  weekly
  weekly
  release
  local f
  for f in "reports/$TODAY-weekly.md" "reports/$TODAY-weekly.worse.json" "reports/$TODAY-weekly-2.md" \
    "logs/$TODAY-weekly-2.log" "reports/$TODAY-release-0123456.md" "submit/$TODAY-release-0123456.json"; do
    [ -f "$OUT/$f" ] || { echo "missing $f"; return 1; }
  done
}

@test "the report opens with the monitor's lines, counting each URL submitted to Brave once" {
  printf '%s\t%s\t%s\t%s\n' url date result note https://anc.dev/a 2026-12-09 submitted '' \
    https://anc.dev/a 2026-12-10 submitted '' https://anc.dev/b 2026-12-10 challenge captcha \
    >"$OUT/brave-submissions.tsv"
  release
  local report="$OUT/reports/$TODAY-release-0123456.md" line
  local first
  IFS= read -r first <"$report"
  [ "$first" = "# anc.dev search presence: release 0123456, $TODAY" ]
  for line in "- Trigger: release 0123456, deployed 2026-12-10T18:02:11Z" \
    "- IndexNow through OpenSEO: 212 sent, 0 refused, 31 unchanged (submit/$TODAY-release-0123456.json)" \
    "- Brave: found 3 of 243 sitemap URLs (E10, last weekly run, 2026-12-10); 1 submitted through the form (brave-submissions.tsv)" \
    "- Request indexing: 2 in queue.tsv, 2 requested and awaiting recrawl, 1 fix first" \
    "- Log: logs/$TODAY-release-0123456.log" "## Worse since the last observation" "Nothing got worse." \
    RENDERED-BY-STUB; do
    grep -qxF -- "$line" "$report" || { echo "missing: $line"; cat "$report"; return 1; }
  done
  grep -q -- "- Log requests .*request_log.py add --config .*search-presence.toml --log .*requests.tsv <url>\.\.\.$" \
    "$report"
}

@test "with no Brave submissions file, the report reads 0 submitted" {
  weekly
  grep -q '; 0 submitted through the form' "$OUT/reports/$TODAY-weekly.md"
}

@test "a skill script's output goes to the run's log and never to the monitor's" {
  weekly
  grep -q RENDERED-BY-STUB "$OUT/logs/$TODAY-weekly.log"
  grep -q 'stub stderr from fleet' "$OUT/logs/$TODAY-weekly.log"
  [[ $output$stderr != *RENDERED-BY-STUB* && $output$stderr != *"stub stderr"* ]]
}

@test "the monitor and its libraries pass shellcheck" {
  command -v shellcheck >/dev/null || skip "no shellcheck"
  run shellcheck -x "$MON" "$REPO_ROOT"/stow/local/dot-local/lib/search-presence-monitor/*.sh
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
