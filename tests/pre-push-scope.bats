#!/usr/bin/env bats
# Tests for .githooks/lib/push-scope.sh and the skip decision in
# .githooks/pre-push.
#
# Run: bats tests/pre-push-scope.bats

REPO="$BATS_TEST_DIRNAME/.."
LIB="$REPO/.githooks/lib/push-scope.sh"
ZERO=0000000000000000000000000000000000000000

bats_require_minimum_version 1.5.0

# A working repository with a bare origin whose dev holds one shell file, so
# a new ref has a base to compare against and a pushed sha exists on both
# sides. Built once; every test starts from its own copy.
#
# The stubs the hook tests install are written once too, read-only, and linked
# into each copy: a test that writes through a link would change every later
# test's stub.
setup_file() {
  local template="$BATS_FILE_TMPDIR/template" s t
  git init -q --bare "$template/origin.git"
  git init -q -b dev "$template/work"
  git -C "$template/work" config user.email test@example.com
  git -C "$template/work" config user.name test
  git -C "$template/work" config commit.gpgsign false
  git -C "$template/work" config tag.gpgsign false
  git -C "$template/work" config core.hooksPath /dev/null
  printf '#!/bin/sh\necho a\n' >"$template/work/a.sh"
  git -C "$template/work" add a.sh
  git -C "$template/work" commit -qm one
  git -C "$template/work" remote add origin "$template/origin.git"
  git -C "$template/work" push -q -u origin dev
  DEV_SHA=$(git -C "$template/work" rev-parse HEAD)

  # Gate stubs record each call in $STUB_FIX. The perf suite prints a TAP
  # stream; a perf-skip file in $STUB_FIX makes every test in it skip.
  GATE_STUBS="$BATS_FILE_TMPDIR/gate-stubs" STUB_BIN="$BATS_FILE_TMPDIR/bin"
  mkdir -p "$GATE_STUBS" "$STUB_BIN"
  for s in lint-shell lint-workflows lint-markdown run-tests core-env-guard.sh; do
    # shellcheck disable=SC2016 # expanded by the stub, from the test's STUB_FIX
    printf '#!/bin/sh\ntouch "$STUB_FIX/ran-%s"\nprintf "%%s %%s\\n" "%s" "$*" >>"$STUB_FIX/calls"\n' "$s" "$s" >"$GATE_STUBS/$s"
    # shellcheck disable=SC2016
    printf 'case "$*" in --perf-only) if [ -e "$STUB_FIX/perf-skip" ]; then echo "ok 1 probe # skip not deployed"; else echo "ok 1 probe"; fi ;; esac\n' >>"$GATE_STUBS/$s"
  done
  for t in shellcheck actionlint markdownlint-cli2 bats git-lfs; do printf '#!/bin/sh\nexit 0\n' >"$STUB_BIN/$t"; done
  chmod 555 "$GATE_STUBS"/* "$STUB_BIN"/*
  export DEV_SHA GATE_STUBS STUB_BIN
}

setup() {
  FIX="$BATS_TEST_TMPDIR/fix"
  WORK="$FIX/work"
  cp -R "$BATS_FILE_TMPDIR/template" "$FIX"
  git -C "$WORK" remote set-url origin "$FIX/origin.git"
  export STUB_FIX="$FIX"
}

commit_file() {
  mkdir -p "$(dirname "$WORK/$1")"
  printf '%s\n' "$2" >"$WORK/$1"
  git -C "$WORK" add "$1"
  git -C "$WORK" commit -qm "add $1"
  git -C "$WORK" rev-parse HEAD
}

# scope <line>...: feed the given ref-update lines to push_delivered_files
# from inside the fixture, as the hook does.
scope() {
  run bash -c '. "$1"; cd "$2"; shift 2; printf "%s\n" "$@" | push_delivered_files' _ "$LIB" "$WORK" "$@"
}

# ---------------------------------------------------------------------------
# push_delivered_files: what the push adds to the remote
# ---------------------------------------------------------------------------

@test "a ref delete delivers nothing" {
  scope "(delete) $ZERO refs/heads/feat/x $DEV_SHA"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "an up-to-date push (empty stdin) delivers nothing" {
  scope ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "an update to an existing ref delivers the files changed since the remote sha" {
  new=$(commit_file b.sh 'echo b')
  scope "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [ "$output" = "b.sh" ]
}

@test "an update whose remote sha is not in this repository is unknown" {
  new=$(commit_file b.sh 'echo b')
  scope "refs/heads/dev $new refs/heads/dev deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  [ "$status" -eq 2 ]
}

@test "a new branch delivers the files changed since its base on origin/dev" {
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file c.sh 'echo c')
  scope "refs/heads/feat/x $new refs/heads/feat/x $ZERO"
  [ "$status" -eq 0 ]
  [ "$output" = "c.sh" ]
}

@test "a new branch identical to origin/dev delivers nothing" {
  git -C "$WORK" switch -qc feat/x
  scope "refs/heads/feat/x $DEV_SHA refs/heads/feat/x $ZERO"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a new branch with no base to compare against is unknown" {
  git -C "$WORK" update-ref -d refs/remotes/origin/dev
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file c.sh 'echo c')
  scope "refs/heads/feat/x $new refs/heads/feat/x $ZERO"
  [ "$status" -eq 2 ]
}

@test "a new branch falls back to origin/main as its base" {
  git -C "$WORK" update-ref refs/remotes/origin/main "$DEV_SHA"
  git -C "$WORK" update-ref -d refs/remotes/origin/dev
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file c.sh 'echo c')
  scope "refs/heads/feat/x $new refs/heads/feat/x $ZERO"
  [ "$status" -eq 0 ]
  [ "$output" = "c.sh" ]
}

@test "an annotated tag on a pushed commit delivers nothing" {
  git -C "$WORK" tag -a v1 -m v1
  tag=$(git -C "$WORK" rev-parse v1)
  [ "$tag" != "$DEV_SHA" ]
  scope "refs/tags/v1 $tag refs/tags/v1 $ZERO"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "an annotated tag on an unpushed commit delivers its files" {
  commit_file b.sh 'echo b' >/dev/null
  git -C "$WORK" tag -a v1 -m v1
  tag=$(git -C "$WORK" rev-parse v1)
  scope "refs/tags/v1 $tag refs/tags/v1 $ZERO"
  [ "$status" -eq 0 ]
  [ "$output" = "b.sh" ]
}

@test "a history rewrite that keeps the tree delivers nothing" {
  git -C "$WORK" commit -q --amend -m "one, reworded"
  new=$(git -C "$WORK" rev-parse HEAD)
  [ "$new" != "$DEV_SHA" ]
  scope "+refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a file deleted by the push is delivered" {
  new=$(git -C "$WORK" rm -q a.sh && git -C "$WORK" commit -qm "drop a.sh" && git -C "$WORK" rev-parse HEAD)
  scope "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [ "$output" = "a.sh" ]
}

@test "a file moved by the push is delivered under both its old and new path" {
  mkdir -p "$WORK/config/shell"
  git -C "$WORK" mv a.sh config/shell/a.sh
  git -C "$WORK" commit -qm "move a.sh"
  new=$(git -C "$WORK" rev-parse HEAD)
  scope "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [ "$output" = $'a.sh\nconfig/shell/a.sh' ]
}

@test "a delete alongside a content push delivers only the content" {
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file c.sh 'echo c')
  scope "(delete) $ZERO refs/heads/feat/old $DEV_SHA" \
    "refs/heads/feat/x $new refs/heads/feat/x $ZERO"
  [ "$status" -eq 0 ]
  [ "$output" = "c.sh" ]
}

@test "one unknown ref makes the whole push unknown" {
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file c.sh 'echo c')
  scope "refs/heads/feat/x $new refs/heads/feat/x $ZERO" \
    "refs/heads/dev $new refs/heads/dev deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  [ "$status" -eq 2 ]
}

@test "files across refs are listed once each" {
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file c.sh 'echo c')
  scope "refs/heads/feat/x $new refs/heads/feat/x $ZERO" \
    "refs/heads/feat/y $new refs/heads/feat/y $ZERO"
  [ "$status" -eq 0 ]
  [ "$output" = "c.sh" ]
}

# ---------------------------------------------------------------------------
# push_files_gate_relevant: does any gate read what is delivered
# ---------------------------------------------------------------------------

@test "markdown alone is not gate-relevant" {
  run bash -c '. "$1"; printf "README.md\ndocs/a/b.md\n" | push_files_gate_relevant' _ "$LIB"
  [ "$status" -eq 1 ]
}

@test "one non-markdown path makes the delivery gate-relevant" {
  run bash -c '. "$1"; printf "README.md\nscripts/x\n" | push_files_gate_relevant' _ "$LIB"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# paths_read_by_shell_startup: can the change move shell-startup latency
# ---------------------------------------------------------------------------

# A here-string, not a pipe: the function returns at its first match, and printf
# writes each path separately, so a later write can reach the closed pipe and
# print "write error: Broken pipe" into run's output when SIGPIPE is ignored.
startup_paths() {
  run bash -c '. "$1"; shift; paths_read_by_shell_startup <<<"$(printf "%s\n" "$@")"' _ "$LIB" "$@"
}

@test "every file a suite shell sources from the checkout is startup-relevant" {
  startup_paths stow/shell/dot-profile
  [ "$status" -eq 0 ]
  startup_paths stow/zsh/dot-zshenv
  [ "$status" -eq 0 ]
  startup_paths stow/zsh/dot-p10k.zsh
  [ "$status" -eq 0 ]
  startup_paths stow/bash/dot-bash_aliases
  [ "$status" -eq 0 ]
  startup_paths stow/secrets/dot-secrets
  [ "$status" -eq 0 ]
  startup_paths config/shell/local-paths.sh
  [ "$status" -eq 0 ]
  startup_paths config/shell/shell-functions
  [ "$status" -eq 0 ]
}

@test "paths no suite shell reads are not startup-relevant" {
  startup_paths README.md scripts/run-tests tests/perf/shell-startup-perf.bats \
    stow/git/dot-gitconfig stow/secrets/dot-config/other stow/zshell/dot-x config/shell-other/a.sh
  [ "$status" -eq 1 ]
}

@test "one startup path among others is enough, and the first one is printed" {
  startup_paths README.md scripts/run-tests config/shell/telemetry.sh stow/zsh/dot-zshrc
  [ "$status" -eq 0 ]
  [ "$output" = "config/shell/telemetry.sh" ]
}

@test "no paths are not startup-relevant" {
  startup_paths
  [ "$status" -eq 1 ]
}

# The six commands tests/perf/shell-startup-perf.bats times. A file one of them
# sources but the list omits is a change the perf suite would measure and the
# hooks would never run it for, so this reads the real shells rather than the
# list: each starts under -x with a PS4 that names the file executing each
# command, and every file of this checkout that appears must be on the list.
PERF_SHAPES=("zsh -c exit" "bash -c exit" "zsh -i -c exit" "bash -i -c exit" "zsh -l -c exit" "bash -l -c exit")

# startup_reads <home> <shell> <flag>...: the files of this checkout the shell
# executes while starting up, repo-relative, one per line. A startup file the
# shell reads from <home> that is not the checkout's, though the checkout holds
# one of that name, is listed as the checkout's: the list left it out of the
# files linked into <home>, so the shell timed the installed copy.
startup_reads() {
  local home=$1 shell=$2 ps4 path real root name file
  shift 2
  root=$(readlink -f "$REPO")
  case $shell in
    bash) ps4='+${BASH_SOURCE[0]:-}> ' ;;
    *) ps4='+%x> ' ;;
  esac
  while IFS= read -r path; do
    [ -e "$path" ] || continue
    real=$(readlink -f "$path")
    case $real in
      "$root"/*) printf '%s\n' "${real#"$root"/}" ;;
      *)
        [ "${path%/*}" = "$home" ] || continue
        name=${path##*/}
        for file in "$root"/stow/*/dot-"${name#.}"; do
          [ ! -e "$file" ] || printf '%s\n' "${file#"$root"/}"
        done
        ;;
    esac
  done < <(
    HOME=$home ZDOTDIR=$home PS4=$ps4 "$shell" -x "$@" </dev/null 2>&1 >/dev/null |
      awk '/^\++[^>]*> / {
        line = $0; sub(/^\++/, "", line)
        split(line, parts, "> "); print parts[1]
        rest = substr(line, length(parts[1]) + 3)
        if (rest ~ /^(\.|source) [^ ]+/) { split(rest, words, " "); print words[2] }
      }' | sort -u
  ) | sort -u
}

@test "the list covers every file the perf suite's shells source from the checkout" {
  command -v zsh >/dev/null 2>&1 || skip "zsh is not installed"
  load lib/startup-home
  # An installed home that holds every top-level startup file of the checkout, so
  # a file the list leaves out is linked through and read from the checkout on any
  # host, deployed or not.
  local installed="$BATS_TEST_TMPDIR/installed" f
  mkdir -p "$installed"
  for f in "$REPO"/stow/*/dot-*; do
    [ -f "$f" ] || continue
    [ -e "$installed/.${f##*/dot-}" ] || ln -s "$f" "$installed/.${f##*/dot-}"
  done
  startup_home "$REPO" "$BATS_TEST_TMPDIR/home" "$installed"
  # shellcheck source=/dev/null
  . "$LIB"
  local shape reads file missing=''
  for shape in "${PERF_SHAPES[@]}"; do
    # Each shape is one the perf suite times, spelled the way it spells it.
    grep -qF "\"$shape\"" "$REPO/tests/perf/shell-startup-perf.bats"
    # shellcheck disable=SC2086 # the shape is a command line to split
    reads=$(startup_reads "$BATS_TEST_TMPDIR/home" ${shape%% *} ${shape#* })
    [ "$shape" = "bash -c exit" ] || grep -qx 'stow/shell/dot-profile' <<<"$reads"
    while IFS= read -r file; do
      [ -n "$file" ] || continue
      paths_read_by_shell_startup <<<"$file" || missing+="$shape reads $file"$'\n'
    done <<<"$reads"
  done
  # A file the shells look for by name, held by a package the list leaves out, is
  # read once it is deployed, though no shell started above reads it from here.
  local looked_for
  for looked_for in zshenv zprofile zshrc zlogin zlogout bash_profile bash_login profile bashrc bash_logout; do
    for file in "$REPO"/stow/*/dot-"$looked_for"; do
      [ -e "$file" ] || continue
      paths_read_by_shell_startup <<<"${file#"$REPO"/}" ||
        missing+="the shells look for .$looked_for, held at ${file#"$REPO"/}"$'\n'
    done
  done
  [ -z "$missing" ] || {
    printf 'not on SHELL_STARTUP_PATHS:\n%s' "$missing"
    false
  }
}

@test "no startup package holds a directory, which the test HOME would not link" {
  # startup_home links files only, so a shell started from a slot would read the
  # installed copy of anything under such a directory while the list ran the suite.
  local dir entry found=''
  # shellcheck source=/dev/null
  . "$LIB"
  for entry in "${SHELL_STARTUP_PATHS[@]}"; do
    case $entry in stow/*/) ;; *) continue ;; esac
    for dir in "$REPO/$entry"dot-*; do
      [ ! -d "$dir" ] || found+="${dir#"$REPO"/}"$'\n'
    done
  done
  [ -z "$found" ] || {
    printf 'directories startup_home does not link:\n%s' "$found"
    false
  }
}

@test "no startup file turns shell tracing off, which the list test reads through" {
  run grep -rEn 'set \+x|set \+o xtrace|unsetopt +(xtrace|XTRACE)|setopt +no_?xtrace' \
    "$REPO/stow/shell" "$REPO/stow/zsh" "$REPO/stow/bash" "$REPO/config/shell"
  [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# pre-push end to end: does the gate run
# ---------------------------------------------------------------------------

# Link the real hook and lib into the fixture, with the stub gate scripts that
# record an invocation; STUB_BIN holds stub tools so every `command -v` succeeds.
# The hook finds its lib beside the link, not beside its target.
install_hook_with_stubs() {
  mkdir -p "$WORK/.githooks/lib" "$WORK/scripts"
  ln -s "$REPO/.githooks/pre-push" "$WORK/.githooks/pre-push"
  ln -s "$REPO"/.githooks/lib/*.sh "$WORK/.githooks/lib/"
  ln -s "$GATE_STUBS"/* "$WORK/scripts/"
}

# replace_gate <name> <script>: the fixture's gate script <name> becomes <script>,
# in place of the link to the shared stub.
replace_gate() {
  rm "$WORK/scripts/$1"
  printf '%s' "$2" >"$WORK/scripts/$1"
  chmod +x "$WORK/scripts/$1"
}

# hook <line>...: run the installed pre-push with the given stdin lines.
hook() {
  run env PATH="$STUB_BIN:$PATH" bash -c 'cd "$1"; url=$2; shift 2; printf "%s\n" "$@" | .githooks/pre-push origin "$url"' _ "$WORK" "$FIX/origin.git" "$@"
}

gate_ran() { [ -e "$FIX/ran-lint-shell" ] && [ -e "$FIX/ran-run-tests" ]; }

# The shell-startup timing suite is the one run-tests call the hook makes with
# --perf-only; every call the stubs received is in $FIX/calls, in start order.
perf_ran() { grep -qx 'run-tests --perf-only' "$FIX/calls"; }

@test "hook: a ref delete skips the gate" {
  install_hook_with_stubs
  hook "(delete) $ZERO refs/heads/feat/x $DEV_SHA"
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "hook: an up-to-date push skips the gate" {
  install_hook_with_stubs
  hook ""
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "hook: a tag on a pushed commit skips the gate" {
  install_hook_with_stubs
  git -C "$WORK" tag -a v1 -m v1
  hook "refs/tags/v1 $(git -C "$WORK" rev-parse v1) refs/tags/v1 $ZERO"
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "hook: a markdown-only push skips every check but the markdown lint" {
  install_hook_with_stubs
  new=$(commit_file README.md 'hello')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [ ! -e "$FIX/ran-lint-shell" ]
  [ ! -e "$FIX/ran-run-tests" ]
  [ ! -e "$FIX/ran-lint-workflows" ]
  [ ! -e "$FIX/ran-core-env-guard.sh" ]
  grep -qx 'lint-markdown --all' "$FIX/calls"
}

# path_without_markdownlint <path>: the directories of <path> that hold no markdownlint-cli2.
path_without_markdownlint() {
  local dir out=''
  while IFS= read -r dir; do
    [ -x "$dir/markdownlint-cli2" ] || out+="${out:+:}$dir"
  done < <(tr ':' '\n' <<<"$1")
  printf '%s' "$out"
}

@test "hook: a markdown-only push without markdownlint-cli2 runs nothing and does not say all checks passed" {
  install_hook_with_stubs
  new=$(commit_file README.md 'hello')
  local bin="$BATS_TEST_TMPDIR/bin-without-markdownlint"
  mkdir -p "$bin"
  cp "$STUB_BIN"/* "$bin"/
  rm "$bin/markdownlint-cli2"
  run env PATH="$bin:$(path_without_markdownlint "$PATH")" bash -c 'cd "$1"; url=$2; shift 2; printf "%s\n" "$@" | .githooks/pre-push origin "$url"' _ "$WORK" "$FIX/origin.git" "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [[ "$output" == *"markdownlint (install via"* ]]
  [[ "$output" != *"All checks passed"* ]]
  [ ! -e "$FIX/ran-lint-shell" ]
  [ ! -e "$FIX/calls" ] || ! grep -q '^lint-markdown' "$FIX/calls"
}

@test "hook: a failing markdown lint fails a push of markdown alone" {
  install_hook_with_stubs
  replace_gate lint-markdown $'#!/bin/sh\nexit 1\n'
  new=$(commit_file README.md 'hello')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 1 ]
}

@test "hook: a ref list larger than the pipe buffer still exits clean" {
  install_hook_with_stubs
  # `git lfs pre-push` exits without draining stdin. Fed through a pipe, the
  # producing side takes SIGPIPE as soon as the ref list outgrows the pipe
  # buffer; pipefail promotes that 141 to the pipeline's status and set -e
  # aborts the push. Deletes keep the scope decision at "delivers nothing", so
  # the only thing under test is the handoff to git-lfs.
  local -a refs=()
  local i
  for i in $(seq 1 1000); do
    refs+=("(delete) $ZERO refs/heads/feat/a-branch-name-long-enough-to-matter-$i $DEV_SHA")
  done
  hook "${refs[@]}"
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "hook: a shell change runs the gate" {
  install_hook_with_stubs
  new=$(commit_file b.sh 'echo b')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  gate_ran
}

@test "hook: a shell change runs the markdown lint as well" {
  install_hook_with_stubs
  new=$(commit_file b.sh 'echo b')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  grep -qx 'lint-markdown --all' "$FIX/calls"
}

@test "hook: an unknown scope runs the gate" {
  install_hook_with_stubs
  new=$(commit_file README.md 'hello')
  hook "refs/heads/dev $new refs/heads/dev deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  [ "$status" -eq 0 ]
  gate_ran
}

@test "hook: a push that changes no startup file does not run the perf suite" {
  install_hook_with_stubs
  new=$(commit_file b.sh 'echo b')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [[ "$output" == *"shell-startup timing"* ]]
  gate_ran
  run ! perf_ran
}

@test "hook: a push that changes a startup file runs the perf suite first and alone" {
  install_hook_with_stubs
  new=$(commit_file config/shell/fragment.sh 'echo f')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ shell-startup timing"* ]]
  [ "$(head -n 1 "$FIX/calls")" = "run-tests --perf-only" ]
  [ "$(grep -c -- '--perf-only' "$FIX/calls")" -eq 1 ]
}

@test "hook: a push that changes only the perf suite does not run it" {
  install_hook_with_stubs
  new=$(commit_file tests/perf/shell-startup-perf.bats '#!/usr/bin/env bats')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  gate_ran
  run ! perf_ran
}

@test "hook: a run names the pushed path that is on the list" {
  install_hook_with_stubs
  new=$(commit_file config/shell/fragment.sh 'echo f')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [[ "$output" == *"config/shell/fragment.sh is on SHELL_STARTUP_PATHS"* ]]
}

@test "hook: a perf suite whose every test skipped is reported as skipped, not passed" {
  install_hook_with_stubs
  : >"$FIX/perf-skip"
  new=$(commit_file config/shell/fragment.sh 'echo f')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 0 ]
  [[ "$output" == *"every test skipped"* ]]
  [[ "$output" != *"✓ shell-startup timing"* ]]
}

@test "hook: a push that deletes a startup file runs the perf suite" {
  install_hook_with_stubs
  old=$(commit_file config/shell/fragment.sh 'echo f')
  git -C "$WORK" push -q origin dev
  git -C "$WORK" rm -q config/shell/fragment.sh
  git -C "$WORK" commit -qm "drop the fragment"
  new=$(git -C "$WORK" rev-parse HEAD)
  hook "refs/heads/dev $new refs/heads/dev $old"
  [ "$status" -eq 0 ]
  perf_ran
}

@test "hook: a push that moves a startup file out of the startup tree runs the perf suite" {
  install_hook_with_stubs
  old=$(commit_file config/shell/fragment.sh 'echo f')
  git -C "$WORK" push -q origin dev
  mkdir -p "$WORK/scripts/lib"
  git -C "$WORK" mv config/shell/fragment.sh scripts/lib/fragment.sh
  git -C "$WORK" commit -qm "move the fragment"
  new=$(git -C "$WORK" rev-parse HEAD)
  hook "refs/heads/dev $new refs/heads/dev $old"
  [ "$status" -eq 0 ]
  perf_ran
}

@test "hook: a new branch is judged against its base, not the whole tree" {
  install_hook_with_stubs
  commit_file stow/zsh/dot-zshrc 'echo z' >/dev/null
  git -C "$WORK" push -q origin dev
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file b.sh 'echo b')
  hook "refs/heads/feat/x $new refs/heads/feat/x $ZERO"
  [ "$status" -eq 0 ]
  gate_ran
  run ! perf_ran
}

@test "hook: a new branch that changes a startup file runs the perf suite" {
  install_hook_with_stubs
  git -C "$WORK" switch -qc feat/x
  new=$(commit_file stow/bash/dot-bashrc 'echo b')
  hook "refs/heads/feat/x $new refs/heads/feat/x $ZERO"
  [ "$status" -eq 0 ]
  perf_ran
}

@test "hook: an unknown scope runs the perf suite" {
  install_hook_with_stubs
  new=$(commit_file b.sh 'echo b')
  hook "refs/heads/dev $new refs/heads/dev deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  [ "$status" -eq 0 ]
  [[ "$output" == *"push scope unknown, running it"* ]]
  perf_ran
}

@test "hook: a push that delivers nothing runs no gate and no perf suite" {
  install_hook_with_stubs
  hook ""
  [ "$status" -eq 0 ]
  [ ! -e "$FIX/calls" ]
}

@test "hook: a failing perf suite fails the push" {
  install_hook_with_stubs
  # Only the perf call fails, so the push fails on it or on nothing.
  replace_gate run-tests $'#!/bin/sh\ncase "$*" in --perf-only) exit 1 ;; esac\n'
  new=$(commit_file stow/zsh/dot-zshrc 'echo z')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 1 ]
}

@test "hook: a failing gate script fails the push" {
  install_hook_with_stubs
  replace_gate run-tests $'#!/bin/sh\nexit 1\n'
  new=$(commit_file b.sh 'echo b')
  hook "refs/heads/dev $new refs/heads/dev $DEV_SHA"
  [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# git push through the installed hook: the stdin shapes git really sends
# ---------------------------------------------------------------------------

# Activate the fixture's hook the way stow-deploy does for the real repo.
enable_hook() {
  install_hook_with_stubs
  git -C "$WORK" config core.hooksPath .githooks
}

@test "git push --delete skips the gate" {
  enable_hook
  git -C "$WORK" push -q origin dev:feat/x
  run env PATH="$STUB_BIN:$PATH" git -C "$WORK" push -q origin --delete feat/x
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "git push with everything up to date skips the gate" {
  enable_hook
  run env PATH="$STUB_BIN:$PATH" git -C "$WORK" push -q origin dev
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "git push of a tag on a pushed commit skips the gate" {
  enable_hook
  git -C "$WORK" tag -a v1 -m v1
  run env PATH="$STUB_BIN:$PATH" git -C "$WORK" push -q origin v1
  [ "$status" -eq 0 ]
  run ! gate_ran
}

@test "git push of a shell change runs the gate" {
  enable_hook
  commit_file b.sh 'echo b' >/dev/null
  run env PATH="$STUB_BIN:$PATH" git -C "$WORK" push -q origin dev
  [ "$status" -eq 0 ]
  gate_ran
}
