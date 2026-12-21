#!/usr/bin/env bats
# Tests for scripts/run-tests, the shared bats dispatcher.
#
# .githooks/pre-commit, .githooks/pre-push, and .github/workflows/bats.yml all
# route through this script, so a gap here silently weakens every gate.
#
# Nothing here invokes `--all`: this file is part of what `--all` runs, so doing
# so would recurse. The `--all` path is exercised by the gates themselves.
#
# The last section covers what the perf suite times. It runs here from a sandbox
# checkout, through the dispatcher that runs it everywhere.
#
# Run: bats tests/run-tests.bats

SCRIPT="$BATS_TEST_DIRNAME/../scripts/run-tests"
PROBE="$BATS_TEST_DIRNAME/.run-probe.bats"

load lib/processes
load lib/platform

teardown() {
  rm -f "$PROBE"
  [ -n "${SANDBOX:-}" ] && rm -rf "$SANDBOX"
  return 0
}

_require_bats() {
  command -v bats >/dev/null 2>&1 || skip "bats not installed"
}

# A throwaway repo with its own copy of the dispatcher and its own tests tree.
# The suite-wide modes glob `tests/*.bats`, which in this repository includes
# this file, so exercising them here directly would recurse. The script derives
# its root from its own location, so a copy parked in a sandbox drives the
# sandbox instead.
_sandbox() {
  _require_bats
  SANDBOX="$(mktemp -d)"
  mkdir -p "$SANDBOX/scripts" "$SANDBOX/tests/perf" "$SANDBOX/tests/lib"
  cp "$SCRIPT" "$SANDBOX/scripts/run-tests"
  cp "$BATS_TEST_DIRNAME/lib/processes.bash" "$SANDBOX/tests/lib/"
  cp "$BATS_TEST_DIRNAME/../scripts/test-cost-guard.sh" "$SANDBOX/scripts/"
  cp "$BATS_TEST_DIRNAME/lib/signing-guard" "$SANDBOX/tests/lib/"
}

# _probe <path> <name> <assertion>
_probe() {
  printf '%s\n' '#!/usr/bin/env bats' '' "@test \"$2\" {" "  $3" '}' >"$1"
}

# Line number of the first output line matching $1, or empty when absent.
_line_of() {
  printf '%s\n' "$output" | grep -n -- "$1" | head -1 | cut -d: -f1
}

# Prints the letters of the "<letter> probe" tests in $output, sorted and joined.
_probes_run() {
  printf '%s\n' "$output" | sed -n 's/^ok [0-9]* \([a-z]\) probe\( # in [0-9]* ms\)\{0,1\}$/\1/p' | sort | tr -d '\n'
}

@test "run-tests is executable" {
  [ -x "$SCRIPT" ]
}

@test "no arguments is a usage error" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}

@test "--all rejects extra arguments" {
  _require_bats
  run "$SCRIPT" --all tests/run-tests.bats
  [ "$status" -eq 2 ]
}

@test "--perf-only rejects extra arguments" {
  _require_bats
  run "$SCRIPT" --perf-only tests/run-tests.bats
  [ "$status" -eq 2 ]
}

@test "--no-perf rejects extra arguments" {
  _require_bats
  run "$SCRIPT" --no-perf tests/run-tests.bats
  [ "$status" -eq 2 ]
}

@test "non-bats paths are ignored" {
  _require_bats
  run "$SCRIPT" README.md scripts/lint-shell
  [ "$status" -eq 0 ]
}

# A sandbox whose suites name a path, load a helper that names one, or name nothing.
_affected_sandbox() {
  _sandbox
  printf '%s\n' 'HOOK="$BATS_TEST_DIRNAME/../stow/claude/guard.sh"' >"$SANDBOX/tests/names-path.bats"
  printf '%s\n' 'AGENTS="$BATS_TEST_DIRNAME/../stow/agents"' '"$AGENTS/com.example.job.plist"' >"$SANDBOX/tests/names-file.bats"
  printf '%s\n' 'load lib/fixture' >"$SANDBOX/tests/loads-lib.bats"
  printf '%s\n' 'TOOL="$BATS_TEST_DIRNAME/../scripts/tool"' >"$SANDBOX/tests/lib/fixture.bash"
  printf '%s\n' 'KIT="$BATS_TEST_DIRNAME/../scripts/kit/kit"' >"$SANDBOX/tests/names-dir.bats"
  printf '%s\n' 'true' >"$SANDBOX/tests/unrelated.bats"
  printf '%s\n' 'true' >"$SANDBOX/tests/perf/startup.bats"
}

@test "--affected-by lists the suites that name a path: itself, by path, through a helper, or through its tool's folder" {
  _affected_sandbox
  cd "$SANDBOX"
  run scripts/run-tests --affected-by stow/claude/guard.sh
  [ "$status" -eq 0 ]
  [ "$output" = tests/names-path.bats ]
  run scripts/run-tests --affected-by tests/unrelated.bats
  [ "$output" = tests/unrelated.bats ]
  run scripts/run-tests --affected-by scripts/tool
  [ "$output" = tests/loads-lib.bats ]
  run scripts/run-tests --affected-by tests/lib/fixture.bash
  [ "$output" = tests/loads-lib.bats ]
  run scripts/run-tests --affected-by stow/agents/sub/com.example.job.plist
  [ "$output" = tests/names-file.bats ]
  run scripts/run-tests --affected-by scripts/kit/lib/step
  [ "$output" = tests/names-dir.bats ]
}

@test "--affected-by with no path is a usage error" {
  _affected_sandbox
  run "$SANDBOX/scripts/run-tests" --affected-by
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: "*"--affected-by PATH..."* ]]
}

@test "--affected-by lists nothing for a path no suite names, and never the perf suite" {
  _affected_sandbox
  cd "$SANDBOX"
  run scripts/run-tests --affected-by stow/ghostty/config tests/perf/startup.bats README.md
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# The time limit is the first thing a test run checks, ahead of bats and perl, so a bad one shows the lookup comes first.
@test "--affected-by answers before the checks a test run makes, so it needs neither bats nor perl, from any directory" {
  _affected_sandbox
  cd "$SANDBOX/tests"
  run env BATS_TEST_TIMEOUT=0 RUN_TESTS_PERL=no-such-perl "$SANDBOX/scripts/run-tests" --affected-by stow/claude/guard.sh
  [ "$status" -eq 0 ]
  [ "$output" = tests/names-path.bats ]
}

@test "a passing test file exits 0" {
  _require_bats
  printf '%s\n' '#!/usr/bin/env bats' '' '@test "probe" {' '  [ 1 -eq 1 ]' '}' >"$PROBE"
  run "$SCRIPT" "tests/$(basename "$PROBE")"
  [ "$status" -eq 0 ]
}

@test "a failing test file exits 1" {
  _require_bats
  printf '%s\n' '#!/usr/bin/env bats' '' '@test "probe" {' '  [ 1 -eq 2 ]' '}' >"$PROBE"
  run "$SCRIPT" "tests/$(basename "$PROBE")"
  [ "$status" -eq 1 ]
}

@test "without perl the runner exits 3 naming it, before any suite runs" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_PERL=/nonexistent/perl "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 3 ]
  [[ "$output" == *"run-tests: perl not installed"* ]]
  [[ "$output" != *"alpha probe"* ]]
}

@test "the git environment is scrubbed for the test run" {
  _require_bats
  # git hands hooks an absolute GIT_DIR that outranks `git -C`, so a fixture
  # built with `git -C "$sandbox"` would drive this repository instead. The
  # dispatcher unsets it; a test spawned through it must see it gone.
  local vars="GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_NAMESPACE"
  printf '%s\n' '#!/usr/bin/env bats' '' '@test "probe" {' \
    "  for v in $vars; do [ -z \"\${!v:-}\" ] || { echo \"\$v leaked\"; false; }; done" '}' >"$PROBE"
  run env GIT_DIR=/nonexistent/git/dir GIT_WORK_TREE=/nonexistent GIT_INDEX_FILE=/nonexistent/index \
    GIT_COMMON_DIR=/nonexistent GIT_OBJECT_DIRECTORY=/nonexistent/objects \
    GIT_ALTERNATE_OBJECT_DIRECTORIES=/nonexistent/alt GIT_PREFIX=sub/ GIT_NAMESPACE=ns \
    "$SCRIPT" "tests/$(basename "$PROBE")"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Time limit
# ---------------------------------------------------------------------------

@test "a hung test fails at the default time limit, named, and leaves nothing running" {
  _sandbox
  # The sandbox copy's default comes down to 2 s, so the hang costs seconds.
  sed -i.orig 's/^DEFAULT_TEST_TIMEOUT=[0-9]*$/DEFAULT_TEST_TIMEOUT=2/' "$SANDBOX/scripts/run-tests"
  grep -qx 'DEFAULT_TEST_TIMEOUT=2' "$SANDBOX/scripts/run-tests"
  # A passthrough stub that finds itself first on PATH re-executes itself forever, all in one process.
  mkdir "$SANDBOX/stubs"
  printf '%s\n' '#!/usr/bin/env bash' 'exec /usr/bin/env mktemp "$@"' >"$SANDBOX/stubs/mktemp"
  chmod +x "$SANDBOX/stubs/mktemp"
  _probe "$SANDBOX/tests/hang.bats" "hang probe" "PATH=\"$SANDBOX/stubs:\$PATH\" mktemp"
  local started=$SECONDS
  HANG_PROBE=$BATS_TEST_TMPDIR run env -u BATS_TEST_TIMEOUT "$SANDBOX/scripts/run-tests" tests/hang.bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"not ok 1 hang probe # in "*" ms # timeout after 2 s"* ]]
  ((SECONDS - started < 15))
  [ -z "$(processes_with "HANG_PROBE=$BATS_TEST_TMPDIR")" ]
}

@test "a failing test does not hold the run for the rest of its time limit" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "false"
  local started=$SECONDS
  run env BATS_TEST_TIMEOUT=30 "$SANDBOX/scripts/run-tests" tests/a.bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"not ok 1 alpha probe"* ]]
  [[ "$output" != *"timeout"* ]]
  ((SECONDS - started < 20))
}

@test "a BATS_TEST_TIMEOUT that is not a whole number of seconds above 0 is a usage error" {
  local value
  for value in 0 010 -5 1.5 2s 'x+1'; do
    run env BATS_TEST_TIMEOUT="$value" "$SCRIPT" README.md
    [ "$status" -eq 2 ] || {
      echo "BATS_TEST_TIMEOUT='$value' exited $status"
      false
    }
    [[ "$output" == *"BATS_TEST_TIMEOUT"* ]]
  done
}

# ---------------------------------------------------------------------------
# Suite selection
# ---------------------------------------------------------------------------

@test "--no-perf runs the main suite and leaves the perf suite alone" {
  _sandbox
  _probe "$SANDBOX/tests/main.bats" "main probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/perf/slow.bats" "perf probe" "[ 1 -eq 1 ]"
  run "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"main probe"* ]]
  [[ "$output" != *"perf probe"* ]]
}

@test "--perf-only runs the perf suite and leaves the main suite alone" {
  _sandbox
  _probe "$SANDBOX/tests/main.bats" "main probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/perf/slow.bats" "perf probe" "[ 1 -eq 1 ]"
  run "$SANDBOX/scripts/run-tests" --perf-only
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf probe"* ]]
  [[ "$output" != *"main probe"* ]]
}

@test "--all runs the perf suite before the main suite" {
  _sandbox
  _probe "$SANDBOX/tests/main.bats" "main probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/perf/slow.bats" "perf probe" "[ 1 -eq 1 ]"
  run "$SANDBOX/scripts/run-tests" --all
  [ "$status" -eq 0 ]
  [ "$(_line_of 'perf probe')" -lt "$(_line_of 'main probe')" ]
}

# ---------------------------------------------------------------------------
# Sharding
# ---------------------------------------------------------------------------

@test "--shard deals files largest first in a snake, so each file runs in exactly one shard" {
  _sandbox
  local f pad=0
  # a is the smallest file and e the largest, so the deal order is e d c b a: e to shard 1, d to 2, then back from
  # 2, c to 2 and b to 1, then a to 1.
  for f in a b c d e; do
    _probe "$SANDBOX/tests/$f.bats" "$f probe" "[ 1 -eq 1 ]"
    printf '# %*s\n' "$pad" '' >>"$SANDBOX/tests/$f.bats"
    pad=$((pad + 100))
  done
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf --shard 1/2
  [ "$status" -eq 0 ]
  [ "$(_probes_run)" = abe ]
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf --shard 2/2
  [ "$status" -eq 0 ]
  [ "$(_probes_run)" = cd ]
}

@test "only the first shard runs the perf suite" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "a probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "b probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/perf/slow.bats" "perf probe" "[ 1 -eq 1 ]"
  run "$SANDBOX/scripts/run-tests" --all --shard 1/2
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf probe"* ]]
  [ "$(_probes_run)" = a ]
  run "$SANDBOX/scripts/run-tests" --all --shard 2/2
  [ "$status" -eq 0 ]
  [[ "$output" != *"perf probe"* ]]
  [ "$(_probes_run)" = b ]
}

@test "a shard left with no files passes" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "a probe" "[ 1 -eq 1 ]"
  run "$SANDBOX/scripts/run-tests" --no-perf --shard 3/3
  [ "$status" -eq 0 ]
  [ -z "$(_probes_run)" ]
}

@test "a --shard that is not I/N with 1 <= I <= N is a usage error" {
  _require_bats
  local spec
  for spec in 0/2 3/2 1/0 2 x/2 1/x 1/2/3 ''; do
    run "$SCRIPT" --no-perf --shard "$spec"
    [ "$status" -eq 2 ] || {
      echo "--shard '$spec' exited $status"
      false
    }
    [[ "$output" == *"--shard"* ]]
  done
  run "$SCRIPT" --all --shard
  [ "$status" -eq 2 ]
}

@test "an option before the mode is a usage error, not a run of no files" {
  _require_bats
  run "$SCRIPT" --shard 1/2 --all
  [ "$status" -eq 2 ]
  [[ "$output" == *"--shard"* ]]
}

# ---------------------------------------------------------------------------
# Tests within a file in parallel
# ---------------------------------------------------------------------------

# _rendezvous <path> [marker [seconds]]: a two-test file whose tests each wait
# up to <seconds> (default 5) for the other to start, so it passes only when its
# tests run concurrently. A case that expects them to run one at a time fails
# at the deadline whatever its length, so it passes 1.
_rendezvous() {
  local wait='deadline=$((SECONDS + '"${3:-5}"')); until [ -e "$BATS_FILE_TMPDIR/$2" ]; do ((SECONDS < deadline)) || return 1; sleep 0.1; done'
  {
    printf '%s\n' '#!/usr/bin/env bats'
    [ -z "${2:-}" ] || printf '%s\n' "$2"
    printf '%s\n' "meet() { touch \"\$BATS_FILE_TMPDIR/\$1\"; $wait; }"
    printf '%s\n' '@test "first" { meet first second; }' '@test "second" { meet second first; }'
  } >"$1"
}

@test "a file that declares run-tests: parallel runs its tests concurrently" {
  _sandbox
  command -v flock >/dev/null 2>&1 || skip "flock not installed"
  _rendezvous "$SANDBOX/tests/a.bats" '# run-tests: parallel'
  _probe "$SANDBOX/tests/b.bats" "b probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 1 first"* ]]
  [[ "$output" == *"ok 2 second"* ]]
}

@test "a file without the declaration runs its tests one at a time" {
  _sandbox
  _rendezvous "$SANDBOX/tests/a.bats" '' 1
  _probe "$SANDBOX/tests/b.bats" "b probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 1 ]
  [[ "$output" == *"not ok 1 first"* ]]
}

@test "a shard left with one declared file still runs its tests concurrently" {
  _sandbox
  command -v flock >/dev/null 2>&1 || skip "flock not installed"
  _rendezvous "$SANDBOX/tests/a.bats" '# run-tests: parallel'
  _probe "$SANDBOX/tests/b.bats" "b probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf --shard 1/2
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 2 second"* ]]
}

@test "a suite that declares run-tests: parallel and interrupts the code under test resets the signal first" {
  # bats starts each concurrent test as a background job, and bash 5.3 starts those with SIGINT and SIGQUIT ignored,
  # so code under test that traps either must be started with the signal at its default, as perl's $SIG{...} = "DEFAULT"
  # does before an exec.
  local f bad=()
  for f in "$BATS_TEST_DIRNAME"/*.bats; do
    grep -qx '# run-tests: parallel' "$f" || continue
    grep -qE 'kill -(INT|QUIT|2|3)\b' "$f" || continue
    grep -qF '$SIG{' "$f" || bad+=("${f##*/}")
  done
  [ "${#bad[@]}" -eq 0 ] || {
    printf 'declares run-tests: parallel and sends SIGINT or SIGQUIT without resetting it: %s\n' "${bad[@]}"
    false
  }
}

@test "named files run one process each, behind their markers, as the main suite's do" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "a probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "b probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" tests/a.bats tests/b.bats
  [ "$status" -eq 0 ]
  [[ "$output" == *"# tests/a.bats ("* ]]
  [[ "$output" == *"# tests/b.bats ("* ]]
}

@test "a declared file named alone still runs its tests concurrently" {
  _sandbox
  command -v flock >/dev/null 2>&1 || skip "flock not installed"
  _rendezvous "$SANDBOX/tests/a.bats" '# run-tests: parallel'
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" tests/a.bats
  [ "$status" -eq 0 ]
}

@test "a mode still succeeds when the suite it names is empty" {
  _sandbox
  _probe "$SANDBOX/tests/main.bats" "main probe" "[ 1 -eq 1 ]"
  run "$SANDBOX/scripts/run-tests" --perf-only
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Parallel execution
# ---------------------------------------------------------------------------

@test "each file's output is replayed whole, in argument order, behind its name" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "bravo probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/c.bats" "charlie probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=3 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  # The marker precedes its own file's result and every later file's.
  [ "$(_line_of '# tests/a.bats')" -lt "$(_line_of 'alpha probe')" ]
  [ "$(_line_of 'alpha probe')" -lt "$(_line_of '# tests/b.bats')" ]
  [ "$(_line_of 'bravo probe')" -lt "$(_line_of '# tests/c.bats')" ]
}

@test "the largest files start first, and the output still follows argument order" {
  _sandbox
  # c and b take the two jobs and a starts once one of them is done. Each of c and b waits up to 5 s for the other to
  # have started, so both lines are written before a can start, however slowly either one starts.
  local seen='echo $1 >>"$BATS_TEST_DIRNAME/started"; d=$((SECONDS + 5)); until grep -qx "$2" "$BATS_TEST_DIRNAME/started"; do ((SECONDS < d)) || return 1; sleep 0.05; done'
  _probe "$SANDBOX/tests/a.bats" "a probe" "echo a >>\"\$BATS_TEST_DIRNAME/started\""
  _probe "$SANDBOX/tests/b.bats" "b probe" "seen() { $seen; }; seen b c"
  _probe "$SANDBOX/tests/c.bats" "c probe" "seen() { $seen; }; seen c b"
  head -c 4000 /dev/zero | tr '\0' '#' >>"$SANDBOX/tests/c.bats"
  head -c 2000 /dev/zero | tr '\0' '#' >>"$SANDBOX/tests/b.bats"
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$SANDBOX/tests/started")" = a ]
  [ "$(_line_of '# tests/a.bats')" -lt "$(_line_of '# tests/b.bats')" ]
  [ "$(_line_of '# tests/b.bats')" -lt "$(_line_of '# tests/c.bats')" ]
}

@test "each file's marker says how long that file ran" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "bravo probe" "sleep 0.3"
  run env RUN_TESTS_JOBS=2 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  local a b
  a=$(sed -n 's|^# tests/a\.bats (\([0-9]*\.[0-9]\) s)$|\1|p' <<<"$output")
  b=$(sed -n 's|^# tests/b\.bats (\([0-9]*\.[0-9]\) s)$|\1|p' <<<"$output")
  [ -n "$a" ]
  [ -n "$b" ]
  ((10#${b/./} >= 3))
}

@test "one failing file fails the run without suppressing the others" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "bravo probe" "[ 1 -eq 2 ]"
  _probe "$SANDBOX/tests/c.bats" "charlie probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=3 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 1 ]
  [[ "$output" == *"not ok 1 bravo probe"* ]]
  [[ "$output" == *"ok 1 alpha probe"* ]]
  [[ "$output" == *"ok 1 charlie probe"* ]]
}

@test "tests get a SIGINT and SIGQUIT they can trap even when run-tests starts in the background" {
  # The hooks start run-tests as a background job, which hands it SIGINT and
  # SIGQUIT ignored. A test that interrupts the code under test needs them
  # trappable, and a bash that starts with one ignored can neither trap nor reset it.
  _sandbox
  local sigint sigquit
  sigint="run bash -c 'trap \"exit 7\" INT; kill -INT \$\$; exit 0'; [ \"\$status\" -eq 7 ]"
  sigquit="run bash -c 'trap \"exit 8\" QUIT; kill -QUIT \$\$; exit 0'; [ \"\$status\" -eq 8 ]"
  _probe "$SANDBOX/tests/a.bats" "sigint probe" "$sigint"
  _probe "$SANDBOX/tests/b.bats" "sigquit probe" "$sigquit"
  run env RUN_TESTS_JOBS=2 bash -c '"$1" --no-perf & wait "$!"' _ "$SANDBOX/scripts/run-tests"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 1 sigint probe"* ]]
  [[ "$output" == *"ok 1 sigquit probe"* ]]
}

@test "RUN_TESTS_JOBS=1 restores the single combined stream" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "bravo probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=1 "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"1..2"* ]]
  [[ "$output" == *"ok 2 bravo probe"* ]]
  [[ "$output" != *"# tests/a.bats"* ]]
}

@test "a RUN_TESTS_JOBS that is not a count falls back to one job" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "alpha probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/b.bats" "bravo probe" "[ 1 -eq 1 ]"
  run env RUN_TESTS_JOBS=banana "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"1..2"* ]]
}

@test "the perf suite is never parallelized" {
  _sandbox
  _probe "$SANDBOX/tests/perf/one.bats" "first perf probe" "[ 1 -eq 1 ]"
  _probe "$SANDBOX/tests/perf/two.bats" "second perf probe" "[ 1 -eq 1 ]"
  # Two files, jobs to spare: a parallelized perf run would emit a plan and a
  # marker per file. One combined plan and no markers is the proof it did not.
  run env RUN_TESTS_JOBS=4 "$SANDBOX/scripts/run-tests" --perf-only
  [ "$status" -eq 0 ]
  [[ "$output" == *"1..2"* ]]
  [[ "$output" != *"# tests/perf/"* ]]
}

# ---------------------------------------------------------------------------
# The perf suite times the startup files of the checkout it runs from
#
# The shells it starts read their startup files through $HOME, so a timing
# taken under the real $HOME measures whatever is installed there, never the
# change being made. tests/lib/startup-home.bash builds a HOME whose startup
# files are the checkout's; everything else in the real HOME is linked in, so
# the shells still find oh-my-zsh, the plugins, and the caches they time.
# ---------------------------------------------------------------------------

# A stow tree standing in for a checkout, and a home standing in for the
# installed one.
_startup_fixture() {
  CHECKOUT="$BATS_TEST_TMPDIR/checkout"
  FAKE_HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$CHECKOUT/stow/shell" "$CHECKOUT/stow/zsh" "$CHECKOUT/stow/bash" "$CHECKOUT/stow/secrets" \
    "$CHECKOUT/config/shell" "$CHECKOUT/.githooks/lib" "$FAKE_HOME/.oh-my-zsh" "$FAKE_HOME/.cargo"
  cp "$BATS_TEST_DIRNAME/../.githooks/lib/push-scope.sh" "$CHECKOUT/.githooks/lib/"
  printf 'checkout\n' | tee "$CHECKOUT/stow/shell/dot-profile" "$CHECKOUT/stow/zsh/dot-zshrc" \
    "$CHECKOUT/stow/bash/dot-bashrc" "$CHECKOUT/stow/secrets/dot-secrets" >/dev/null
  printf 'installed\n' | tee "$FAKE_HOME/.profile" "$FAKE_HOME/.zshrc" "$FAKE_HOME/.zlogin" >/dev/null
}

# _startup_home [<home>]: the shadow HOME for the fixture checkout, in $SHADOW.
_startup_home() {
  load lib/startup-home
  SHADOW="$BATS_TEST_TMPDIR/shadow"
  startup_home "$CHECKOUT" "$SHADOW" "${1:-$FAKE_HOME}"
}

@test "startup_home links each startup file from the checkout" {
  _startup_fixture
  _startup_home
  [ "$(readlink "$SHADOW/.profile")" = "$CHECKOUT/stow/shell/dot-profile" ]
  [ "$(readlink "$SHADOW/.zshrc")" = "$CHECKOUT/stow/zsh/dot-zshrc" ]
  [ "$(readlink "$SHADOW/.bashrc")" = "$CHECKOUT/stow/bash/dot-bashrc" ]
  [ "$(readlink "$SHADOW/.secrets")" = "$CHECKOUT/stow/secrets/dot-secrets" ]
}

@test "startup_home links the installed home's other entries through" {
  _startup_fixture
  _startup_home
  [ "$(readlink "$SHADOW/.oh-my-zsh")" = "$FAKE_HOME/.oh-my-zsh" ]
  [ "$(readlink "$SHADOW/.cargo")" = "$FAKE_HOME/.cargo" ]
  [ "$(readlink "$SHADOW/.zlogin")" = "$FAKE_HOME/.zlogin" ]
}

@test "startup_home takes a startup file the checkout adds over the installed one" {
  _startup_fixture
  printf 'checkout\n' >"$CHECKOUT/stow/zsh/dot-zlogin"
  _startup_home
  [ "$(readlink "$SHADOW/.zlogin")" = "$CHECKOUT/stow/zsh/dot-zlogin" ]
}

@test "startup_home leaves dotfiles out, so no startup file can stow into a checkout" {
  _startup_fixture
  mkdir "$FAKE_HOME/dotfiles"
  _startup_home
  [ ! -e "$SHADOW/dotfiles" ] && [ ! -L "$SHADOW/dotfiles" ]
}

@test "startup_home keeps the installed secrets when the checkout's are still encrypted" {
  _startup_fixture
  printf '\0GITCRYPT\0ciphertext\n' >"$CHECKOUT/stow/secrets/dot-secrets"
  printf 'installed\n' >"$FAKE_HOME/.secrets"
  _startup_home
  [ "$(readlink "$SHADOW/.secrets")" = "$FAKE_HOME/.secrets" ]
}

# The six perf tests run under one fixture checkout whose profile leaves a
# marker file and an installed home whose profile leaves another. Which marker
# exists after the run says which profile the shells read, whatever the
# machine's load did to the timings.
_perf_markers() {
  _sandbox
  MARK="$BATS_TEST_TMPDIR/marks"
  FAKE_HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$MARK" "$FAKE_HOME" "$SANDBOX/.githooks/lib" "$SANDBOX/stow/shell" "$SANDBOX/stow/zsh" \
    "$SANDBOX/stow/bash" "$SANDBOX/stow/secrets" "$SANDBOX/config/shell"
  cp "$BATS_TEST_DIRNAME/perf/shell-startup-perf.bats" "$SANDBOX/tests/perf/"
  cp "$BATS_TEST_DIRNAME"/lib/*.bash "$SANDBOX/tests/lib/"
  cp "$BATS_TEST_DIRNAME/../.githooks/lib/push-scope.sh" "$SANDBOX/.githooks/lib/"
  printf ': >"%s/checkout"\n' "$MARK" >"$SANDBOX/stow/shell/dot-profile"
  printf '. "$HOME/.profile"\n' >"$SANDBOX/stow/bash/dot-bash_profile"
  : >"$SANDBOX/stow/zsh/dot-zshenv"
  : >"$SANDBOX/stow/zsh/dot-zshrc"
  printf ': >"%s/installed"\n' "$MARK" >"$BATS_TEST_TMPDIR/installed-profile"
  ln -s "$BATS_TEST_TMPDIR/installed-profile" "$FAKE_HOME/.profile"
  : >"$FAKE_HOME/.zshenv"
  : >"$FAKE_HOME/.zshrc"
}

@test "the perf suite times the checkout's startup files, not the installed ones" {
  _perf_markers
  run env HOME="$FAKE_HOME" SHELL_PERF_SAMPLES=1 "$SANDBOX/scripts/run-tests" --perf-only
  # The markers are the assertion; the budgets belong to the hooks, so a slow host
  # cannot fail this file.
  [ -e "$MARK/checkout" ]
  [ ! -e "$MARK/installed" ]
}

@test "the perf suite still skips on a host with no deployed dotfiles" {
  _perf_markers
  rm -f "$FAKE_HOME/.profile"
  run env HOME="$FAKE_HOME" SHELL_PERF_SAMPLES=1 "$SANDBOX/scripts/run-tests" --perf-only
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '# skip dotfiles not deployed')" -eq 6 ]
  [ ! -e "$MARK/checkout" ] && [ ! -e "$MARK/installed" ]
}

@test "startup_home gives the HOME its own completion cache, leaving the installed one alone" {
  _startup_fixture
  mkdir -p "$FAKE_HOME/.zsh/cache"
  printf 'installed dump\n' >"$FAKE_HOME/.zsh/cache/zcompdump"
  _startup_home
  [ -d "$SHADOW/.zsh/cache" ] && [ ! -L "$SHADOW/.zsh" ]
  [ ! -e "$SHADOW/.zsh/cache/zcompdump" ]
  [ "$(cat "$FAKE_HOME/.zsh/cache/zcompdump")" = "installed dump" ]
}

@test "startup_home drops an installed startup file the checkout no longer holds" {
  _startup_fixture
  ln -s "../dotfiles/stow/zsh/dot-zprofile" "$FAKE_HOME/.zprofile"
  _startup_home
  [ ! -e "$SHADOW/.zprofile" ] && [ ! -L "$SHADOW/.zprofile" ]
}

@test "startup_home keeps an installed link into a package the list does not name" {
  _startup_fixture
  ln -s "../dotfiles/stow/git/dot-gitconfig" "$FAKE_HOME/.gitconfig"
  _startup_home
  [ "$(readlink "$SHADOW/.gitconfig")" = "$FAKE_HOME/.gitconfig" ]
}

@test "startup_home links files only, so a directory in a startup package hides nothing" {
  _startup_fixture
  mkdir -p "$CHECKOUT/stow/zsh/dot-config" "$FAKE_HOME/.config"
  _startup_home
  [ "$(readlink "$SHADOW/.config")" = "$FAKE_HOME/.config" ]
}

@test "startup_home links the installed startup file in place of one still encrypted" {
  _startup_fixture
  printf '\0GITCRYPT\0ciphertext\n' >"$CHECKOUT/stow/secrets/dot-secrets"
  ln -s "../dotfiles/stow/secrets/dot-secrets" "$FAKE_HOME/.secrets"
  _startup_home
  [ "$(readlink "$SHADOW/.secrets")" = "$FAKE_HOME/.secrets" ]
}

@test "a perf failure prints the host's load and core count, and never rules contention out" {
  _perf_markers
  # Only bash reads the fixture profile, so one budget fails: login bash, over 500ms.
  printf 'sleep 0.7\n' >>"$SANDBOX/stow/shell/dot-profile"
  run env HOME="$FAKE_HOME" SHELL_PERF_SAMPLES=1 "$SANDBOX/scripts/run-tests" --perf-only
  [ "$status" -eq 1 ]
  [[ "$output" == *"login bash took"* ]]
  [[ "$output" != *"not contention"* ]]
  if [ -r /proc/loadavg ] || command -v sysctl >/dev/null 2>&1; then
    [[ "$output" =~ [0-9]+-core\ host,\ 1-minute\ load\ [0-9]+\.[0-9]+ ]]
  fi
}

# ---------------------------------------------------------------------------
# Test cost (scripts/test-cost-guard.sh holds the rules)
# ---------------------------------------------------------------------------

@test "each test over the time budget alone fails, named with its time" {
  _sandbox
  printf '%s\n' '@test "slow (one) probe" {' '  sleep 0.25' '}' '@test "slow|two probe" {' '  sleep 0.25' '}' \
    '@test "fast probe" {' '  :' '}' >"$SANDBOX/tests/a.bats"
  run env RUN_TESTS_BUDGET_MS=120 "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'run-tests: over-budget: tests/a.bats: "slow (one) probe" took '*' ms alone, over the 120 ms of RUN_TESTS_BUDGET_MS'* ]]
  [[ "$output" == *'run-tests: over-budget: tests/a.bats: "slow|two probe" took '* ]]
  [[ "$output" != *'"fast probe" took'* ]]
}

# Usage: _default_budget <ms>; sets the sandbox guard's default budget, so a probe can exceed it in a quarter second
# rather than sleep past 3000 ms twice.
_default_budget() {
  local guard="$SANDBOX/scripts/test-cost-guard.sh"
  sed "s/RUN_TESTS_BUDGET_MS:-3000}/RUN_TESTS_BUDGET_MS:-$1}/" "$guard" >"$guard.new"
  cat "$guard.new" >"$guard"
  grep -q "RUN_TESTS_BUDGET_MS:-$1}" "$guard"
}

@test "an over-budget test is reported without failing the run until RUN_TESTS_BUDGET_MS is set" {
  _sandbox
  _default_budget 120
  _probe "$SANDBOX/tests/a.bats" "slow probe" "sleep 0.25"
  run env -u RUN_TESTS_BUDGET_MS "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'run-tests: over-budget: tests/a.bats: "slow probe" took '*' ms alone, over the default 120 ms (reported only until RUN_TESTS_BUDGET_MS is set)'* ]]
  run env RUN_TESTS_BUDGET_MS=120 "$SANDBOX/scripts/run-tests" tests/a.bats
  [ "$status" -eq 1 ]
  [[ "$output" == *'"slow probe" took '*' ms alone, over the 120 ms of RUN_TESTS_BUDGET_MS'* ]]
}

@test "a test whose name the source escapes is still timed alone" {
  _sandbox
  printf '%s\n' '@test "reads \$HOME, \"q\", \` and \\ probe" {' '  sleep 0.25' '}' >"$SANDBOX/tests/a.bats"
  run env RUN_TESTS_BUDGET_MS=120 "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'run-tests: over-budget: tests/a.bats: "reads $HOME, "q", ` and \ probe" took '*' ms alone,'* ]]
}

@test "an over-budget test that fails alone is named with its time in the loaded run" {
  _sandbox
  printf '%s\n' '@test "seed" {' '  touch "$BATS_FILE_TMPDIR/seed"' '}' \
    '@test "slow user of seed" {' '  [ -e "$BATS_FILE_TMPDIR/seed" ]' '  sleep 0.25' '}' >"$SANDBOX/tests/a.bats"
  run env RUN_TESTS_BUDGET_MS=120 "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'run-tests: over-budget: tests/a.bats: "slow user of seed" took '*' ms in the loaded run and could not be timed alone, over the 120 ms of RUN_TESTS_BUDGET_MS'* ]]
}

@test "the time check covers a run of several files at once" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "fast probe" ":"
  _probe "$SANDBOX/tests/b.bats" "slow probe" "sleep 0.25"
  run env RUN_TESTS_JOBS=2 RUN_TESTS_BUDGET_MS=120 "$SANDBOX/scripts/run-tests" --no-perf
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'run-tests: over-budget: tests/b.bats: "slow probe" took '*' ms alone,'* ]]
}

@test "a process the alone rerun leaves running fails the run while the budget only reports" {
  require_linux "the leak scan reads /proc"
  _sandbox
  _default_budget 120
  _probe "$SANDBOX/tests/a.bats" "slow probe" \
    "if [ -e \"\$BATS_TEST_DIRNAME/.seen\" ]; then sleep 30 >/dev/null 2>&1 3>&- & fi; touch \"\$BATS_TEST_DIRNAME/.seen\"; sleep 0.25"
  run env -u RUN_TESTS_BUDGET_MS "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"processes tests/a.bats started were still running after bats exited"* ]]
  [[ "$output" == *'"slow probe" took '*' ms alone, over the default 120 ms (reported only'* ]]
}

@test "a test tests/slow-tests.tsv lists passes over the time budget" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "slow|one probe" "sleep 0.25"
  printf 'a.bats\tslow|one probe\tsleeps on purpose\n' >"$SANDBOX/tests/slow-tests.tsv"
  run env RUN_TESTS_BUDGET_MS=120 "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 1 slow|one probe # in "* ]]
}

@test "a test over the budget only in the loaded run passes on its run alone" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "once probe" \
    "[ -e \"\$BATS_TEST_DIRNAME/.seen\" ] || { touch \"\$BATS_TEST_DIRNAME/.seen\"; sleep 0.4; }"
  run env RUN_TESTS_BUDGET_MS=200 "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 0 ]
  [ -e "$SANDBOX/tests/.seen" ]
}

@test "the perf suite runs without a time budget" {
  _sandbox
  _probe "$SANDBOX/tests/perf/p.bats" "slow probe" "sleep 0.4"
  run env RUN_TESTS_BUDGET_MS=200 "$SANDBOX/scripts/run-tests" --perf-only
  [ "$status" -eq 0 ]
}

@test "a suite whose setup() builds a repository fails the run whether named or swept, and its tests still run" {
  _sandbox
  printf '%s\n' 'setup() {' '  true || fixture_repo "$BATS_TEST_TMPDIR/r"' '}' >"$SANDBOX/tests/a.bats"
  _probe "$SANDBOX/tests/b.bats" "b probe" "true"
  printf '%s\n' '@test "a probe" {' '  :' '}' >>"$SANDBOX/tests/a.bats"
  run "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tests/a.bats:2: true || fixture_repo"* ]]
  [[ "$output" == *"ok 1 a probe"* ]]
  run "$SANDBOX/scripts/run-tests" --no-perf
  [ "$status" -eq 1 ]
  [[ "$output" == *"tests/a.bats:2: true || fixture_repo"* ]]
  [[ "$output" == *"ok 1 b probe"* ]]
}

# ---------------------------------------------------------------------------
# Signing
# ---------------------------------------------------------------------------

# The probe's repository names a recorder as its signer, so a run without the
# guard signs through the recorder, never through the real key. The caller
# brings a GIT_CONFIG_COUNT of its own, which the guard is added to, not set over.
@test "a test that signs fails at the signing guard, past its repository's own signer and the caller's own GIT_CONFIG_COUNT" {
  _sandbox
  cat >"$SANDBOX/tests/a.bats" <<'EOF'
@test "signing probe" {
  d=$BATS_TEST_TMPDIR/r
  git init -q "$d"
  printf '#!/bin/sh\ntouch "$SIGNED"\n' >"$BATS_TEST_TMPDIR/recorder"
  chmod +x "$BATS_TEST_TMPDIR/recorder"
  git -C "$d" config gpg.format ssh
  git -C "$d" config gpg.ssh.program "$BATS_TEST_TMPDIR/recorder"
  git -C "$d" config user.signingkey "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGuardProbeKey"
  export SIGNED=$BATS_TEST_TMPDIR/signed
  [ "$(git config guard.caller)" = kept ]
  run git -C "$d" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -S -m x
  echo "$output"
  [[ "$output" == *"run-tests: a test tried to sign"* ]]
  [ ! -e "$SIGNED" ]
}
EOF
  # This suite's own run-tests passes its guard down in GIT_CONFIG_COUNT; the caller's entry replaces it, so the sandbox's guard is the one under test.
  run env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=guard.caller GIT_CONFIG_VALUE_0=kept "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 1 signing probe"* ]]
}

# git reads GIT_CONFIG_COUNT in base 10; bash arithmetic reads a leading 0 as octal, where 08 is no number.
@test "a caller's GIT_CONFIG_COUNT with a leading zero is read as git reads it, in base 10" {
  _sandbox
  _probe "$SANDBOX/tests/a.bats" "count probe" \
    '[ "$(git config guard.caller7)" = kept7 ] && [[ "$(git config gpg.ssh.program)" == */tests/lib/signing-guard ]]'
  local vars=(GIT_CONFIG_COUNT=08) i
  for i in 0 1 2 3 4 5 6 7; do vars+=("GIT_CONFIG_KEY_$i=guard.caller$i" "GIT_CONFIG_VALUE_$i=kept$i"); done
  run env "${vars[@]}" "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 1 count probe"* ]]
}

# git runs gpg.ssh.program to verify a signature as well as to make one, with no key involved.
@test "the signing guard fails a signature and passes a verification through to ssh-keygen" {
  _sandbox
  command -v ssh-keygen >/dev/null 2>&1 || skip "ssh-keygen not installed"
  cat >"$SANDBOX/tests/a.bats" <<'PROBE'
@test "verify probe" {
  d=$BATS_TEST_TMPDIR/r
  git init -q "$d"
  ssh-keygen -q -t ed25519 -N '' -C probe -f "$BATS_TEST_TMPDIR/key"
  printf 'probe %s\n' "$(cut -d' ' -f1,2 "$BATS_TEST_TMPDIR/key.pub")" >"$BATS_TEST_TMPDIR/allowed"
  git -C "$d" config gpg.format ssh
  git -C "$d" config user.signingkey "$BATS_TEST_TMPDIR/key.pub"
  git -C "$d" config gpg.ssh.allowedSignersFile "$BATS_TEST_TMPDIR/allowed"
  git -C "$d" -c user.name=t -c user.email=t@example.com -c gpg.ssh.program=ssh-keygen commit -q --allow-empty -S -m x
  [ "$(git -C "$d" log -1 --format='%G?')" = G ]
  git -C "$d" verify-commit HEAD
  run git -C "$d" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -S -m y
  [[ "$output" == *"run-tests: a test tried to sign"* ]]
}
PROBE
  run env -u GIT_CONFIG_COUNT "$SANDBOX/scripts/run-tests" tests/a.bats
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok 1 verify probe"* ]]
}
