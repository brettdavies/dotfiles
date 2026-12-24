#!/usr/bin/env bats
# The Linux server's scheduled jobs: the GitHub stars sync, the daily brew and uv tool upgrades, the save of the
# operator's own Rex tabs, the daily NVIDIA check, the daily watch for the 620-server NVIDIA driver, and the weekly and
# post-release runs of the search presence monitor. They run as systemd user timers shipped in shared stow packages, so
# every unit carries ConditionHost=bigdaddy and does nothing on any other host that deploys them. stow-deploy restarts
# only the timers a host has enabled. scripts/host-jobs-enable.sh enables them on that host, all but the search presence
# monitor's two, and retires the crontab lines they replace. The same script enables the host's long-running user
# services: the Rex server that keeps the account's tabs up with no client connected, and Ad Astra's data job, which
# stays off until its settings file exists.
#
# Run: bats tests/host-scheduled-jobs.bats

REPO_ROOT="$BATS_TEST_DIRNAME/.."
OBS_UNITS="$REPO_ROOT/stow/obsidian/dot-config/systemd/user"
LOCAL_UNITS="$REPO_ROOT/stow/local/dot-config/systemd/user"
ENABLE="$REPO_ROOT/scripts/host-jobs-enable.sh"
REX_SERVER="$LOCAL_UNITS/rex-server.service"
JOB="$LOCAL_UNITS/ad-astra-job"
JOB_HEALTH="$LOCAL_UNITS/ad-astra-job-health"
JOB_CONFIG='%h/.config/ad-astra-job'

HOST_JOBS=(
  "$LOCAL_UNITS/github-stars"
  "$LOCAL_UNITS/github-stars-clone"
  "$LOCAL_UNITS/brew-upgrade"
  "$LOCAL_UNITS/uv-tools-upgrade"
  "$LOCAL_UNITS/skill-listing-refresh"
  "$LOCAL_UNITS/rexurrect-save"
  "$LOCAL_UNITS/nvidia-gpu-verify"
  "$LOCAL_UNITS/nvidia-lts-watch"
  "$LOCAL_UNITS/search-presence-weekly"
  "$LOCAL_UNITS/search-presence-release"
)
SAVE="$LOCAL_UNITS/rexurrect-save"

setup() {
  STUBS="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$STUBS"
  export SYSTEMCTL_LOG="$BATS_TEST_TMPDIR/systemctl.log"
  export CRON_FILE="$BATS_TEST_TMPDIR/crontab"
  export STUB_UNAME=Linux STUB_HOST=bigdaddy
  export OP_SKILL="$STUBS/op-skill" OP_LOG="$BATS_TEST_TMPDIR/op.log"
  export STARS_ENV="$BATS_TEST_TMPDIR/home/.config/github-stars/env"
  mkdir -p "$OP_SKILL"
  cat >"$OP_SKILL/read_field.sh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$OP_LOG"
[ "${STUB_OP_FAIL:-0}" = 1 ] && exit 1
printf 'stub-token'
EOF
  chmod +x "$OP_SKILL/read_field.sh"
  load lib/platform
  stub_uname "$STUBS"
  cat >"$STUBS/hostname" <<'EOF'
#!/bin/sh
printf '%s\n' "$STUB_HOST"
EOF
  cat >"$STUBS/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$SYSTEMCTL_LOG"
EOF
  cat >"$STUBS/crontab" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ]; then
  [ -f "$CRON_FILE" ] || { echo "no crontab for user" >&2; exit 1; }
  cat "$CRON_FILE"
elif [ "$1" = "-" ]; then
  cat >"$CRON_FILE"
fi
EOF
  chmod +x "$STUBS"/*
}

_enable() {
  run env PATH="$STUBS:$PATH" bash "$ENABLE"
}

# _unit_key FILE SECTION KEY: each value KEY takes in SECTION of the unit FILE, one per line.
_unit_key() {
  awk -v sec="[$2]" -v key="$3" '
    /^\[/ { in_sec = ($0 == sec); next }
    in_sec && index($0, key "=") == 1 { print substr($0, length(key) + 2) }
  ' "$1"
}

_crontab_fixture() {
  cat >"$CRON_FILE" <<'EOF'
# Keep: unrelated job
*/5 * * * * /usr/bin/true

# Sync workspace to pool (hourly)
0 * * * * /home/brett/obsidian-vault/scripts/sync-to-pool.sh
0 * * * * sleep $((RANDOM \% 120)) && /home/brett/obsidian-vault/areas/infrastructure/scripts/github-stars.sh -j 4 >> /home/brett/.openclaw/logs/github-stars.log 2>&1
15,30,45 * * * * sleep $((RANDOM \% 120)) && /home/brett/obsidian-vault/areas/infrastructure/scripts/github-stars.sh --clone-only -j 4 >> /home/brett/.openclaw/logs/github-stars.log 2>&1
5 * * * * /home/brett/obsidian-vault/scripts/pool-sync-check.sh >> /home/brett/.openclaw/logs/pool-sync-check.log 2>&1
# DISABLED: 0 * * * * /home/brett/obsidian-vault/scripts/sync-to-pool.sh
30 4 * * * /usr/local/bin/other-job
EOF
}

# --- unit shape -------------------------------------------------------------

@test "every host job ships a service and a timer" {
  for job in "${HOST_JOBS[@]}"; do
    [ -f "$job.service" ] || { echo "missing $job.service"; return 1; }
    [ -f "$job.timer" ] || { echo "missing $job.timer"; return 1; }
  done
}

@test "every host-job unit is gated to its host" {
  for job in "${HOST_JOBS[@]}"; do
    grep -qx 'ConditionHost=bigdaddy' "$job.service" || { echo "$job.service"; return 1; }
    grep -qx 'ConditionHost=bigdaddy' "$job.timer" || { echo "$job.timer"; return 1; }
  done
}

@test "every host-job service is a oneshot with Homebrew on PATH and no hardcoded home" {
  for job in "${HOST_JOBS[@]}"; do
    grep -qx 'Type=oneshot' "$job.service"
    grep -qE '^Environment=PATH=.*/home/linuxbrew/\.linuxbrew/bin' "$job.service"
    run grep -nE '^(ExecStart|StandardOutput|StandardError)=.*/home/[a-z]' "$job.service"
    [ "$status" -eq 1 ] || { echo "$job.service: $output"; return 1; }
  done
}

@test "every host-job timer catches up after downtime and installs into timers.target" {
  for job in "${HOST_JOBS[@]}"; do
    grep -qx 'Persistent=true' "$job.timer"
    grep -qx 'WantedBy=timers.target' "$job.timer"
  done
}

@test "stars sync runs hourly and the clone pass at quarter hours, both randomized" {
  grep -qx 'ExecStart=%h/.local/bin/github-stars -j 8' "$LOCAL_UNITS/github-stars.service"
  grep -qx 'ExecStart=%h/.local/bin/github-stars --clone-only -j 8' "$LOCAL_UNITS/github-stars-clone.service"
  grep -qx 'OnCalendar=\*-\*-\* \*:00:00' "$LOCAL_UNITS/github-stars.timer"
  grep -qx 'OnCalendar=\*-\*-\* \*:15,30,45:00' "$LOCAL_UNITS/github-stars-clone.timer"
  grep -qx 'RandomizedDelaySec=120' "$LOCAL_UNITS/github-stars.timer"
  grep -qx 'RandomizedDelaySec=120' "$LOCAL_UNITS/github-stars-clone.timer"
}

@test "stars sync logs to the journal" {
  for unit in github-stars github-stars-clone; do
    run grep -nE '^Standard(Output|Error)=' "$LOCAL_UNITS/$unit.service"
    [ "$status" -eq 1 ] || { echo "$unit.service: $output"; return 1; }
  done
}

@test "the PDF converter is a host-gated oneshot that only a successful stars sync starts" {
  local unit="$LOCAL_UNITS/github-stars-pdf.service"
  grep -qx 'ConditionHost=bigdaddy' "$unit"
  grep -qx 'Type=oneshot' "$unit"
  grep -qx 'ExecStart=%h/.local/bin/github-stars-pdf' "$unit"
  grep -qx 'EnvironmentFile=-%h/.config/github-stars/env' "$unit"
  grep -qE '^Environment=PATH=.*/home/linuxbrew/\.linuxbrew/bin' "$unit"
  run grep -nE '^(ExecStart|StandardOutput|StandardError)=.*/home/[a-z]' "$unit"
  [ "$status" -eq 1 ]
  [ ! -e "$LOCAL_UNITS/github-stars-pdf.timer" ]
  run grep -n '^\[Install\]' "$unit"
  [ "$status" -eq 1 ]
  for svc in github-stars github-stars-clone; do
    grep -qx 'OnSuccess=github-stars-pdf.service' "$LOCAL_UNITS/$svc.service" || { echo "$svc.service"; return 1; }
  done
}

@test "both stars units load the read-only token file when it exists" {
  for unit in github-stars github-stars-clone; do
    grep -qx 'EnvironmentFile=-%h/.config/github-stars/env' "$LOCAL_UNITS/$unit.service" || { echo "$unit.service"; return 1; }
  done
}

@test "the NVIDIA check runs daily, is bounded, and may set its unit's status text for the failed-units notice" {
  local unit="$LOCAL_UNITS/nvidia-gpu-verify"
  [ "$(_unit_key "$unit.service" Service ExecStart)" = '%h/.local/bin/nvidia-gpu-verify' ]
  [ "$(_unit_key "$unit.service" Service NotifyAccess)" = all ]
  [ "$(_unit_key "$unit.service" Service TimeoutStartSec)" = 5min ]
  [ "$(_unit_key "$unit.timer" Timer OnCalendar)" = daily ]
}

@test "the NVIDIA LTS watch runs daily and may set its unit's status text for the failed-units notice" {
  local unit="$LOCAL_UNITS/nvidia-lts-watch"
  [ "$(_unit_key "$unit.service" Service ExecStart)" = '%h/.local/bin/nvidia-lts-watch' ]
  [ "$(_unit_key "$unit.service" Service NotifyAccess)" = all ]
  [ "$(_unit_key "$unit.timer" Timer OnCalendar)" = daily ]
}

@test "the search presence monitor runs weekly and per release, and may set its unit's status text for the notice" {
  local weekly="$LOCAL_UNITS/search-presence-weekly" release="$LOCAL_UNITS/search-presence-release"
  local run_monitor='%h/.local/bin/search-presence-monitor' site='--site-repo %h/dev/agentnative-site'
  [ "$(_unit_key "$weekly.service" Service ExecStart)" = "$run_monitor weekly $site" ]
  [[ "$(_unit_key "$release.service" Service ExecStart)" == \
    "$run_monitor release $site --repo brettdavies/agentnative-site --crawler-hints "@(on|off) ]]
  [ "$(_unit_key "$weekly.service" Service NotifyAccess)" = all ]
  [ "$(_unit_key "$release.service" Service NotifyAccess)" = all ]
  # SyslogLevel=err covers stdout too, so a summary line left there would read as an error every release tick.
  [ "$(_unit_key "$weekly.service" Service StandardOutput)" = null ]
  [ "$(_unit_key "$release.service" Service StandardOutput)" = null ]
  [ "$(_unit_key "$weekly.service" Service TimeoutStartSec)" = 3h ]
  [ "$(_unit_key "$release.service" Service TimeoutStartSec)" = 2h ]
  # 75 is a release run that found another run holding a lock; the next tick retries it.
  [ "$(_unit_key "$release.service" Service SuccessExitStatus)" = 75 ]
  [ "$(_unit_key "$weekly.timer" Timer OnCalendar)" = 'Mon *-*-* 09:30:00 UTC' ]
  [ "$(_unit_key "$release.timer" Timer OnCalendar)" = '*:0/30' ]
}

# --- the Rex server -----------------------------------------------------------

@test "the Rex server unit runs rex server run with no quit-when-empty, reporting ready to systemd, on its host" {
  [ "$(_unit_key "$REX_SERVER" Service ExecStart)" = '/usr/bin/rex server run' ]
  [ "$(_unit_key "$REX_SERVER" Service Type)" = notify ]
  [ "$(_unit_key "$REX_SERVER" Unit ConditionHost)" = bigdaddy ]
  [ "$(_unit_key "$REX_SERVER" Install WantedBy)" = default.target ]
}

@test "the Rex server unit restarts always, every 10 s, with no start limit" {
  [ "$(_unit_key "$REX_SERVER" Service Restart)" = always ]
  [ "$(_unit_key "$REX_SERVER" Service RestartSec)" = 10s ]
  [ "$(_unit_key "$REX_SERVER" Unit StartLimitIntervalSec)" = 0 ]
}

@test "the Rex server unit stops and survives an OOM kill as the Rex package's own user unit does" {
  local pkg=/usr/lib/systemd/user/rex.service key
  [ "$(_unit_key "$REX_SERVER" Service KillMode)" = mixed ]
  [ "$(_unit_key "$REX_SERVER" Service OOMPolicy)" = continue ]
  [ "$(_unit_key "$REX_SERVER" Service Delegate)" = yes ]
  [ "$(_unit_key "$REX_SERVER" Service DelegateSubgroup)" = server ]
  [ "$(_unit_key "$REX_SERVER" Service Environment)" = REX_CGROUP_DELEGATED=1 ]
  [ -r "$pkg" ] || return 0
  for key in KillMode OOMPolicy Delegate DelegateSubgroup; do
    [ "$(_unit_key "$REX_SERVER" Service "$key")" = "$(_unit_key "$pkg" Service "$key")" ]
  done
  _unit_key "$pkg" Service Environment | grep -qx REX_CGROUP_DELEGATED=1
}

@test "a stop of the Rex server saves the operator's tabs first, unless the user manager answers that it is stopping" {
  local line script home=$BATS_TEST_TMPDIR/home bin=$BATS_TEST_TMPDIR/bin saves=$BATS_TEST_TMPDIR/saves
  line=$(_unit_key "$REX_SERVER" Service ExecStop)
  [[ $line == "-/bin/sh -c '"*"'" ]]
  script=${line#"-/bin/sh -c '"}
  script=${script%"'"}
  script=${script//'$$'/'$'}
  script=${script//%h/$home}
  script=${script//\/usr\/bin\/systemctl/$bin/systemctl}
  script=${script//\/usr\/bin\/timeout/$bin/timeout}
  mkdir -p "$home/.local/bin" "$bin"
  mkdir -p "$home/dotfiles/scripts"
  printf '#!/bin/sh\necho "save $*" >>"%s"\n' "$saves" >"$home/dotfiles/scripts/rexurrect-save.sh"
  printf '#!/bin/sh\n[ "$*" = "--user is-system-running" ] && echo "$STUB_MANAGER_STATE"\n' >"$bin/systemctl"
  printf '#!/bin/sh\n[ -z "$STUB_TIMED_OUT" ] || exit 124\nshift\nexec "$@"\n' >"$bin/timeout"
  chmod 755 "$home/dotfiles/scripts/rexurrect-save.sh" "$bin/systemctl" "$bin/timeout"
  STUB_MANAGER_STATE=degraded sh -c "$script"
  [ "$(cat "$saves")" = "save " ]
  : >"$saves"
  STUB_MANAGER_STATE=stopping sh -c "$script"
  [ ! -s "$saves" ]
  STUB_MANAGER_STATE=stopping STUB_TIMED_OUT=1 sh -c "$script"
  [ "$(cat "$saves")" = "save " ]
}

@test "the save service gives up on a save that outlasts the timer's interval" {
  [ "$(_unit_key "$SAVE.service" Service TimeoutStartSec)" = 2min ]
}

@test "a timer save that would start while the Rex server stops waits for the stop to finish" {
  [ "$(_unit_key "$SAVE.service" Unit After)" = rex-server.service ]
}

@test "the Rex server unit sets no sandboxing, which every program its tabs run would inherit" {
  run grep -nE '^(PrivateTmp|ProtectHome|PrivateDevices|NoNewPrivileges)=' "$REX_SERVER"
  [ "$status" -eq 1 ]
}

@test "systemd accepts the Rex server unit" {
  command -v systemd-analyze >/dev/null 2>&1 || skip "systemd-analyze not installed"
  [ -x /usr/bin/rex ] || skip "rex not installed"
  local runtime=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
  [ -d "$runtime" ] || skip "no user runtime directory"
  run env XDG_RUNTIME_DIR="$runtime" systemd-analyze --user verify "$REX_SERVER"
  [ "$status" -eq 0 ]
  [[ $output != *"rex-server.service:"* ]]
}

@test "the save timer runs the gated rexurrect save every 2 minutes, with no sandboxing" {
  [ "$(_unit_key "$SAVE.service" Service ExecStart)" = '%h/dotfiles/scripts/rexurrect-save.sh' ]
  [ "$(_unit_key "$SAVE.timer" Timer OnCalendar)" = '*:0/2' ]
  run grep -nE '^(PrivateTmp|ProtectHome|PrivateDevices|NoNewPrivileges)=' "$SAVE.service"
  [ "$status" -eq 1 ]
}

@test "systemd accepts the save units" {
  command -v systemd-analyze >/dev/null 2>&1 || skip "systemd-analyze not installed"
  [ -x "$HOME/dotfiles/scripts/rexurrect-save.sh" ] || skip "rexurrect-save.sh not in ~/dotfiles"
  local runtime=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
  [ -d "$runtime" ] || skip "no user runtime directory"
  run env XDG_RUNTIME_DIR="$runtime" systemd-analyze --user verify "$SAVE.service" "$SAVE.timer"
  [ "$status" -eq 0 ]
  [[ $output != *"rexurrect-save."* ]]
}

# --- Ad Astra's data job ---------------------------------------------------------

@test "Ad Astra's data job units are gated to their host" {
  [ "$(_unit_key "$JOB.service" Unit ConditionHost)" = bigdaddy ]
  [ "$(_unit_key "$JOB_HEALTH.service" Unit ConditionHost)" = bigdaddy ]
  [ "$(_unit_key "$JOB_HEALTH.timer" Unit ConditionHost)" = bigdaddy ]
}

@test "the job and its health check start only once the secret settings file exists" {
  [ "$(_unit_key "$JOB.service" Unit ConditionPathExists)" = "$JOB_CONFIG/env" ]
  [ "$(_unit_key "$JOB_HEALTH.service" Unit ConditionPathExists)" = "$JOB_CONFIG/env" ]
}

@test "the job loads both settings files and the health check never loads the secret one" {
  [ "$(_unit_key "$JOB.service" Service EnvironmentFile)" = "$JOB_CONFIG/base.env"$'\n'"$JOB_CONFIG/env" ]
  [ "$(_unit_key "$JOB_HEALTH.service" Service EnvironmentFile)" = "$JOB_CONFIG/base.env" ]
}

@test "the job is a notify service on the checkout's venv that restarts for ever, except after a settings error" {
  [ "$(_unit_key "$JOB.service" Service Type)" = notify ]
  [ "$(_unit_key "$JOB.service" Service ExecStart)" = '%h/.local/share/ad-astra-job/venv/bin/ad-astra-job run' ]
  [ "$(_unit_key "$JOB.service" Service Restart)" = always ]
  [ "$(_unit_key "$JOB.service" Service RestartPreventExitStatus)" = 2 ]
  [ "$(_unit_key "$JOB.service" Unit StartLimitIntervalSec)" = 0 ]
  [ "$(_unit_key "$JOB.service" Install WantedBy)" = default.target ]
}

@test "the job sets all four resource limits" {
  [[ "$(_unit_key "$JOB.service" Service MemoryMax)" =~ ^[0-9]+[KMGT]$ ]]
  [[ "$(_unit_key "$JOB.service" Service TasksMax)" =~ ^[0-9]+$ ]]
  [[ "$(_unit_key "$JOB.service" Service CPUQuota)" =~ ^[0-9]+%$ ]]
  [[ "$(_unit_key "$JOB.service" Service LimitFSIZE)" =~ ^[0-9]+[KMGT]$ ]]
}

@test "the job and its health check cannot gain privileges" {
  [ "$(_unit_key "$JOB.service" Service NoNewPrivileges)" = true ]
  [ "$(_unit_key "$JOB_HEALTH.service" Service NoNewPrivileges)" = true ]
}

@test "the health check is a bounded oneshot that runs health every 2 minutes and is never enabled by itself" {
  [ "$(_unit_key "$JOB_HEALTH.service" Service Type)" = oneshot ]
  [[ "$(_unit_key "$JOB_HEALTH.service" Service ExecStart)" == *'/ad-astra-job health' ]]
  [ "$(_unit_key "$JOB_HEALTH.service" Service TimeoutStartSec)" = 90s ]
  run grep -n '^\[Install\]' "$JOB_HEALTH.service"
  [ "$status" -eq 1 ]
  [ "$(_unit_key "$JOB_HEALTH.timer" Timer OnCalendar)" = '*:0/2' ]
  [ "$(_unit_key "$JOB_HEALTH.timer" Timer Persistent)" = false ]
  [ "$(_unit_key "$JOB_HEALTH.timer" Install WantedBy)" = timers.target ]
}

@test "no Ad Astra unit hard-codes a home directory" {
  local unit hits
  for unit in "$JOB.service" "$JOB_HEALTH.service" "$JOB_HEALTH.timer"; do
    [ -f "$unit" ] || { echo "missing $unit"; return 1; }
    hits=$(grep -nE '/(home|Users)/' "$unit" | grep -v '/home/linuxbrew/' || true)
    [ -z "$hits" ] || { echo "$unit: $hits"; return 1; }
  done
}

@test "systemd accepts the Ad Astra units" {
  command -v systemd-analyze >/dev/null 2>&1 || skip "systemd-analyze not installed"
  local runtime=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} dir=$BATS_TEST_TMPDIR/units unit
  [ -d "$runtime" ] || skip "no user runtime directory"
  mkdir -p "$dir"
  for unit in ad-astra-job.service ad-astra-job-health.service ad-astra-job-health.timer; do
    [ -f "$LOCAL_UNITS/$unit" ] || { echo "missing $unit"; return 1; }
    sed 's|^ExecStart=.*|ExecStart=/bin/true|' "$LOCAL_UNITS/$unit" >"$dir/$unit"
  done
  run systemd-analyze --user verify "$dir/ad-astra-job.service" "$dir/ad-astra-job-health.service" "$dir/ad-astra-job-health.timer"
  [ "$status" -eq 0 ]
  [[ $output != *"ad-astra-job"* ]]
}

# --- enable script ------------------------------------------------------------

@test "enable script does nothing off Linux" {
  STUB_UNAME=Darwin _enable
  [ "$status" -eq 0 ]
  [[ "$output" == *"Linux-only"* ]]
  [ ! -e "$SYSTEMCTL_LOG" ]
}

@test "enable script does nothing on another host" {
  _crontab_fixture
  cp "$CRON_FILE" "$BATS_TEST_TMPDIR/before"
  STUB_HOST=server-01 _enable
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"* ]]
  [ ! -e "$SYSTEMCTL_LOG" ]
  [ ! -e "$STARS_ENV" ]
  cmp -s "$CRON_FILE" "$BATS_TEST_TMPDIR/before"
}

# GNU stat takes -c; the BSD stat on macOS takes -f.
_mode() {
  stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
}

@test "enable script writes the stars token file from 1Password when it is missing" {
  _enable
  [ "$status" -eq 0 ]
  [ "$(cat "$STARS_ENV")" = "GH_TOKEN=stub-token" ]
  [ "$(_mode "$STARS_ENV")" = "600" ]
  [ "$(_mode "${STARS_ENV%/*}")" = "700" ]
  grep -qx '6zqmvltmdtcsoxew2vgvnfrb2y credential' "$OP_LOG"
  [[ "$output" != *"stub-token"* ]]
}

@test "enable script keeps an existing stars token file" {
  mkdir -p "${STARS_ENV%/*}"
  printf 'GH_TOKEN=keep\n' >"$STARS_ENV"
  _enable
  [ "$status" -eq 0 ]
  [ "$(cat "$STARS_ENV")" = "GH_TOKEN=keep" ]
  [ ! -e "$OP_LOG" ]
}

@test "enable script falls back to the gh login when 1Password cannot be read" {
  STUB_OP_FAIL=1 _enable
  [ "$status" -eq 0 ]
  [ ! -e "$STARS_ENV" ]
  [[ "$output" == *"falls back to the gh login"* ]]
  grep -qx -- '--user enable --now github-stars.timer' "$SYSTEMCTL_LOG"
}

@test "enable script reloads systemd and enables every host-job timer but the search presence monitor's" {
  _enable
  [ "$status" -eq 0 ]
  grep -qx -- '--user daemon-reload' "$SYSTEMCTL_LOG"
  for job in "${HOST_JOBS[@]}"; do
    [[ "$job" == */search-presence-* ]] && continue
    grep -qx -- "--user enable --now $(basename "$job").timer" "$SYSTEMCTL_LOG" || { cat "$SYSTEMCTL_LOG"; return 1; }
  done
}

# Under set -e, `enable --now` of a unit no package ships fails the script on the host before the jobs after it.
@test "every unit the enable script names ships in a package" {
  local unit count=0
  while read -r unit; do
    count=$((count + 1))
    [ -f "$OBS_UNITS/$unit" ] || [ -f "$LOCAL_UNITS/$unit" ] || { echo "no package ships $unit"; return 1; }
  done < <(awk '/^(TIMERS|SERVICES)=\(/ { on = 1; next } on && /^\)/ { on = 0 } on { print $1 }' "$ENABLE")
  [ "$count" -gt 0 ]
}

@test "enable script enables the Rex server without waiting on its start, and lists it at the end" {
  # systemd fails a start that waits while the login server's own Rex server holds the account socket.
  cat >"$STUBS/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$SYSTEMCTL_LOG"
case "$*" in *--now*rex-server.service) case "$*" in *--no-block*) ;; *) exit 1 ;; esac ;; esac
EOF
  _enable
  [ "$status" -eq 0 ]
  grep -qx -- '--user enable --now --no-block rex-server.service' "$SYSTEMCTL_LOG"
  grep -qE -- '^--user list-units .*rex-server\.service' "$SYSTEMCTL_LOG"
}

@test "enable script enables the Ad Astra health timer and starts the job without waiting for its first turn" {
  _enable
  [ "$status" -eq 0 ]
  grep -qx -- '--user enable --now ad-astra-job-health.timer' "$SYSTEMCTL_LOG"
  grep -qx -- '--user enable --now --no-block ad-astra-job.service' "$SYSTEMCTL_LOG"
  grep -qE -- '^--user list-units .*ad-astra-job\.service' "$SYSTEMCTL_LOG"
}

@test "enable script retires exactly the crontab lines the timers replace" {
  _crontab_fixture
  _enable
  [ "$status" -eq 0 ]
  run grep -cE '^[^#]*(sync-to-pool|pool-sync-check|github-stars)\.sh' "$CRON_FILE"
  [ "$output" = "0" ]
  grep -qx '\*/5 \* \* \* \* /usr/bin/true' "$CRON_FILE"
  grep -qx '30 4 \* \* \* /usr/local/bin/other-job' "$CRON_FILE"
  grep -qx '# Keep: unrelated job' "$CRON_FILE"
  grep -qx '# DISABLED: 0 \* \* \* \* /home/brett/obsidian-vault/scripts/sync-to-pool.sh' "$CRON_FILE"
}

@test "enable script drops the comment heading a retired job" {
  _crontab_fixture
  _enable
  [ "$status" -eq 0 ]
  run grep -c 'Sync workspace to pool' "$CRON_FILE"
  [ "$output" = "0" ]
}

@test "enable script is idempotent and tolerates an empty crontab" {
  _crontab_fixture
  _enable
  cp "$CRON_FILE" "$BATS_TEST_TMPDIR/after-first"
  _enable
  [ "$status" -eq 0 ]
  cmp -s "$CRON_FILE" "$BATS_TEST_TMPDIR/after-first"
  rm -f "$CRON_FILE"
  _enable
  [ "$status" -eq 0 ]
}

@test "enable script passes shellcheck" {
  command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not installed"
  run shellcheck "$ENABLE"
  [ "$status" -eq 0 ]
}
