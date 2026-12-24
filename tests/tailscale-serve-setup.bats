#!/usr/bin/env bats
# scripts/tailscale-serve-setup.sh re-asserts this host's Tailscale Serve bindings. Its OpenSEO block binds svc:openseo
# only on the host that runs OpenSEO, and only through the bind gate in scripts/openseo/lib/gate.sh. Its last block binds
# svc:job-page, only on the host that runs Ad Astra's data job, and only once the job's page socket answers a request
# without an identity with 403. The suite stubs hostname, tailscale, and curl, so it binds nothing and calls no service.
#
# Run: bats tests/tailscale-serve-setup.bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/tailscale-serve-setup.sh"

setup_file() {
  load lib/platform
  require_linux "the setup script's OpenSEO block parses the gate's JSON with GNU tools and a Homebrew jq"
}

_stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$STUBS/$1"
  chmod +x "$STUBS/$1"
}

setup() {
  STUBS="$BATS_TEST_TMPDIR/stubs"
  BREW="$BATS_TEST_TMPDIR/brew"
  CALLS="$BATS_TEST_TMPDIR/calls.log"
  mkdir -p "$STUBS" "$BREW" "$BATS_TEST_TMPDIR/openseo"
  export OPENSEO_ENV_DIR="$BATS_TEST_TMPDIR/openseo" OPENSEO_BREW_BIN="$BREW" CALLS OPENSEO_ADVERTISE_WAIT=1
  export JOB_PAGE_ENV_DIR="$BATS_TEST_TMPDIR/job-env" JOB_PAGE_STATE_DIR="$BATS_TEST_TMPDIR/job-state" STUB_JOB=403
  mkdir -p "$JOB_PAGE_ENV_DIR"
  export STUB_HOST=bigdaddy STUB_OLLAMA=up STUB_CODEX=up STUB_HEALTH=ok STUB_FIRST=false STUB_BOUND=0 STUB_CAP=1
  export STUB_STATUS_FAIL=0 STUB_SERVE_FAIL=0 STUB_OFF_FAIL=0
  _stub hostname 'echo "$STUB_HOST"'
  _stub tailscale 'echo "tailscale $*" >>"$CALLS"
  if [ "$1 $2" = "serve status" ]; then
    [ "$STUB_STATUS_FAIL" != 1 ] || exit 1
    [ "$STUB_BOUND" = 1 ] && echo "{\"Services\":{\"svc:openseo\":{}}}"
  fi
  if [ "$1 $2" = "status --json" ]; then
    cap="[]"
    [ "$STUB_CAP" != 1 ] || cap="[{\"svc:openseo\":[\"100.64.0.9\"]}]"
    echo "{\"MagicDNSSuffix\":\"tail-test.ts.net\",\"Self\":{\"CapMap\":{\"service-host\":$cap}}}"
  fi
  case "$*" in
    *--yes*svc:openseo* | *svc:openseo*--yes*) [ "$STUB_SERVE_FAIL" != 1 ] || { echo "serve: refused" >&2; exit 1; } ;;
    *svc:openseo*" off") [ "$STUB_OFF_FAIL" != 1 ] || { echo "serve: cannot turn it off" >&2; exit 1; } ;;
  esac
  exit 0'
  _stub curl 'case "$*" in *--unix-socket*)
    echo "curl $*" >>"$CALLS"
    printf %s "$STUB_JOB"
    [ "$STUB_JOB" != 000 ] || exit 7
    exit 0 ;;
  esac
  echo "curl ${*: -1}" >>"$CALLS"
  case "${*: -1}" in
    *:11500/api/tags) [ "$STUB_OLLAMA" = up ] || exit 22 ;;
    *:8080/health) [ "$STUB_CODEX" = up ] || exit 22 ;;
    *:8946/api/health) [ "$STUB_HEALTH" != down ] || exit 22; echo "{\"status\":\"$STUB_HEALTH\"}" ;;
    *:8946/api/sign-up-status) echo "{\"firstAccount\":$STUB_FIRST}" ;;
  esac'
  _stub jq 'echo "stub-jq-ran" >>"$CALLS"; exit 127'
  printf '#!/usr/bin/env bash\necho "brew-jq" >>"$CALLS"\nexec %q "$@"\n' "$(command -v jq)" >"$BREW/jq"
  chmod +x "$BREW/jq"
  PATH="$STUBS:$PATH"
}

_run() { run bash "$SCRIPT"; }
_serves() { grep -o 'serve --service=svc:[a-z-]*' "$CALLS" | sed 's/.*=//' | tr '\n' ' '; }
_with_openseo() { : >"$OPENSEO_ENV_DIR/local.env"; }
_with_job() { : >"$JOB_PAGE_ENV_DIR/env"; }
_never() { ! grep -qE "$1" "$CALLS"; }

@test "a host other than the expected one exits 0 with a NOTE and binds nothing" {
  STUB_HOST=somewhere-else _run
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOTE: tailscale-serve-setup is bigdaddy's config; this host is somewhere-else"* ]]
  _never "tailscale serve"
}

@test "with every upstream healthy and OpenSEO running, it binds ollama, codex-proxy, then openseo" {
  _with_openseo
  _run
  [ "$status" -eq 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy svc:openseo " ]
  grep -qF 'tailscale serve --service=svc:openseo --https=443 --yes http://127.0.0.1:8946' "$CALLS"
}

@test "without an OpenSEO env file it binds the first two, prints a NOTE, and exits 0" {
  _run
  [ "$status" -eq 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  [[ "$output" == *"NOTE:"*"does not run OpenSEO. Skipping svc:openseo"* ]]
  _never 8946
}

@test "with OpenSEO unhealthy the first two stay bound and it fails naming openseo-deploy.sh up" {
  _with_openseo
  STUB_HEALTH=issues _run
  [ "$status" -ne 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  [[ "$output" == *"ERROR:"*"openseo-deploy.sh up"* ]]
}

@test "with no account yet it binds the first two, prints the create-admin NOTE, and exits 0" {
  _with_openseo
  STUB_FIRST=true _run
  [ "$status" -eq 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  [[ "$output" == *"NOTE:"*"openseo-deploy.sh create-admin"* ]]
}

@test "with no account yet and a binding in place it turns the binding off" {
  _with_openseo
  STUB_FIRST=true STUB_BOUND=1 _run
  [ "$status" -eq 0 ]
  grep -qF 'tailscale serve --service=svc:openseo --https=443 off' "$CALLS"
}

@test "jq comes from the Homebrew directory the block puts on PATH" {
  _with_openseo
  _run
  [ "$status" -eq 0 ]
  grep -q '^brew-jq$' "$CALLS"
  _never "^stub-jq-ran$"
}

@test "an Ollama proxy that is down fails before any binding" {
  _with_openseo
  STUB_OLLAMA=down _run
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR:"*"not responding"* ]]
  _never "tailscale serve"
}

@test "a codex-proxy that is down fails after ollama is bound and before openseo" {
  _with_openseo
  STUB_CODEX=down _run
  [ "$status" -eq 1 ]
  [ "$(_serves)" = "svc:ollama " ]
}

@test "an Ollama proxy that is down still turns off an OpenSEO binding that has no account behind it" {
  _with_openseo
  STUB_OLLAMA=down STUB_FIRST=true STUB_BOUND=1 _run
  [ "$status" -eq 1 ]
  grep -qF 'tailscale serve --service=svc:openseo --https=443 off' "$CALLS"
  [[ "$output" == *"not responding"* ]]
}

@test "a binding that will not turn off fails with unbind-failed and binds nothing else" {
  _with_openseo
  STUB_FIRST=true STUB_BOUND=1 STUB_OFF_FAIL=1 _run
  [ "$status" -eq 1 ]
  [[ "$output" == *"OpenSEO has no account yet"*"serve --service=svc:openseo --https=443 off"* ]]
  _never "svc:ollama|svc:codex-proxy"
}

@test "a refused openseo binding fails with bind-failed" {
  _with_openseo
  STUB_SERVE_FAIL=1 _run
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR: svc:openseo did not bind"*"openseo-deploy.sh serve"* ]]
}

@test "a service the control plane never lists fails after the wait" {
  _with_openseo
  STUB_CAP=0 _run
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR:"*"control plane does not list this host"*"openseo-deploy.sh serve"* ]]
}

@test "a sign-up-status that gives no usable answer fails naming the endpoint" {
  _with_openseo
  STUB_FIRST=null _run
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR:"*"/api/sign-up-status"*"nothing usable"* ]]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
}

@test "without the job's settings file it skips job-page with a NOTE, exits 0, and never probes the socket" {
  _run
  [ "$status" -eq 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  [[ "$output" == *"NOTE:"*"does not run Ad Astra's data job. Skipping svc:job-page"* ]]
  _never "unix-socket"
}

@test "with the job's page answering 403 it binds job-page last, after ollama, codex-proxy, and openseo" {
  _with_openseo
  _with_job
  _run
  [ "$status" -eq 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy svc:openseo svc:job-page " ]
  grep -qF "tailscale serve --service=svc:job-page --https=443 --yes unix:$JOB_PAGE_STATE_DIR/page/page.sock" "$CALLS"
  _never "funnel"
}

@test "without OpenSEO the job's page still binds after ollama and codex-proxy" {
  _with_job
  _run
  [ "$status" -eq 0 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy svc:job-page " ]
  [[ "$output" == *"NOTE:"*"does not run OpenSEO. Skipping svc:openseo"* ]]
}

@test "the probe asks the page socket for a request without an identity" {
  _with_job
  _run
  [ "$status" -eq 0 ]
  grep -qE -- "^curl .*--unix-socket $JOB_PAGE_STATE_DIR/page/page.sock " "$CALLS"
  _never '[Tt]ailscale-[Uu]ser'
}

@test "a page that answers 200 to a request without an identity is never bound, and the earlier bindings stay" {
  _with_job
  STUB_JOB=200 _run
  [ "$status" -eq 1 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  [[ "$output" == *"ERROR:"*"page.sock answered '200' instead of 403"*"systemctl --user start ad-astra-job.service"* ]]
}

@test "a page socket that answers nothing fails the same way and binds nothing" {
  _with_job
  STUB_JOB=000 _run
  [ "$status" -eq 1 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  [[ "$output" == *"ERROR:"*"page.sock answered 'nothing' instead of 403"* ]]
}

@test "an unhealthy OpenSEO ends the run before the job's page is probed or bound" {
  _with_openseo
  _with_job
  STUB_HEALTH=issues _run
  [ "$status" -eq 1 ]
  [ "$(_serves)" = "svc:ollama svc:codex-proxy " ]
  _never "unix-socket"
}
