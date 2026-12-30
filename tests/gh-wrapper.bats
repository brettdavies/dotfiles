#!/usr/bin/env bats
# Tests for the gh CLI wrapper that blocks AI merges to main
#
# Run: bats tests/gh-wrapper.bats

WRAPPER="$BATS_TEST_DIRNAME/../stow/gh/dot-local/bin/gh"

# A PATH where the wrapper is reachable under a spelling other than
# $HOME/.local/bin/gh, followed by a fake real gh that records its invocation.
# HOME points at an empty dir so the host's own ~/.local/bin/gh cannot leak
# into the run.
#
# The alias, and the fake real gh each test puts behind it, are the same for every
# test and read-only, so they are written once: one-remote/ and two-remote/ are the
# checkouts a stack merge runs from, real/ records that it ran,
# real-prs/ is _fake_gh_with_prs's, real-stacks/ is _fake_gh_with_stacks's. Each test keeps its marker and PR bases under
# its own BATS_TEST_TMPDIR.
setup_file() {
  local d=$BATS_FILE_TMPDIR
  mkdir -p "$d/alias" "$d/real" "$d/real-prs" "$d/real-stacks" "$d/one-remote" "$d/two-remote"
  git -C "$d/one-remote" init -q
  git -C "$d/one-remote" remote add origin https://github.com/local/here.git
  git -C "$d/two-remote" init -q
  git -C "$d/two-remote" remote add origin https://github.com/local/here.git
  git -C "$d/two-remote" remote add upstream https://github.com/other/there.git
  ln -s "$WRAPPER" "$d/alias/gh"
  printf '%s\n' '#!/usr/bin/env bash' 'touch "${FAKE_GH_MARKER:?}"' 'echo "fake real gh"' >"$d/real/gh"
  _write_fake_gh_with_prs "$d/real-prs/gh"
  _write_fake_gh_with_stacks "$d/real-stacks/gh"
  chmod 555 "$d/real/gh" "$d/real-prs/gh" "$d/real-stacks/gh"
}

setup() {
  TMP=$BATS_TEST_TMPDIR
  ALIAS="$BATS_FILE_TMPDIR/alias"
  REAL="$BATS_FILE_TMPDIR/real"
  mkdir -p "$TMP/home"
  export FAKE_GH_MARKER="$TMP/fake-gh-ran"
  FAKE_PATH="$ALIAS:$REAL:/usr/bin:/bin"
  unset GH_REPO
  export CLAUDECODE=1
}

# Resolves an absolute path because every caller runs `timeout` under a
# constructed PATH that omits the Homebrew prefix. Probing the ambient PATH and
# then invoking the bare name passes the guard on macOS and still dies at 127,
# since GNU coreutils installs no /usr/bin/timeout there.
_require_timeout() {
  TIMEOUT_BIN="$(command -v timeout || true)"
  [ -n "$TIMEOUT_BIN" ] || skip "timeout not installed"
}

# ---------------------------------------------------------------------------
# Shellcheck
# ---------------------------------------------------------------------------

@test "gh wrapper passes shellcheck" {
  if ! command -v shellcheck >/dev/null 2>&1; then
    skip "shellcheck not installed"
  fi
  run shellcheck "$WRAPPER"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# find_real_gh
# ---------------------------------------------------------------------------

@test "gh wrapper finds real gh binary" {
  if ! command -v gh >/dev/null 2>&1; then
    skip "gh not installed"
  fi
  # Run a passthrough command — if find_real_gh fails, the wrapper exits 1
  run "$WRAPPER" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh version"* ]]
}

@test "gh wrapper skips itself when reachable under an alias path" {
  _require_timeout
  # The alias dir sits ahead of the fake real gh. A wrapper that fails to
  # recognise the alias as itself execs it and spins in place; timeout turns
  # that spin into exit 124 instead of a hung test.
  run env HOME="$TMP/home" PATH="$FAKE_PATH" "$TIMEOUT_BIN" 3 "$WRAPPER" --version
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 0 ]
  [ "$output" = "fake real gh" ]
  [ -e "$FAKE_GH_MARKER" ]
}

@test "gh wrapper skips a separate copy of itself on PATH" {
  _require_timeout
  # A second checkout (a worktree, a fleet scratch clone) puts another copy of
  # this wrapper on PATH: same content, different inode, so an identity check
  # alone hands it to exec and the guard fires. The real gh is a binary; a
  # candidate carrying the guard marker is a wrapper and must be skipped.
  mkdir -p "$TMP/copy"
  cp "$WRAPPER" "$TMP/copy/gh"
  chmod +x "$TMP/copy/gh"
  run env HOME="$TMP/home" PATH="$TMP/copy:$REAL:/usr/bin:/bin" "$TIMEOUT_BIN" 3 "$WRAPPER" --version
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 0 ]
  [ "$output" = "fake real gh" ]
  [ -e "$FAKE_GH_MARKER" ]
}

@test "gh wrapper refuses to run when it has already re-entered itself" {
  _require_timeout
  # exec keeps the PID, so a wrapper that execs itself arrives with its own
  # PID already in the marker. Reproduce that hop without the PATH walk.
  run env HOME="$TMP/home" PATH="$FAKE_PATH" "$TIMEOUT_BIN" 3 \
    bash -c 'export GH_MERGE_GUARD_PID=$$; exec "$1" --version' _ "$WRAPPER"
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FATAL:"* ]]
  [[ "$output" == *"$WRAPPER"* ]]
  [ ! -e "$FAKE_GH_MARKER" ]
}

@test "gh wrapper passes through when an ancestor set the marker" {
  _require_timeout
  # A gh extension or credential helper launched by the real gh calls gh by
  # name again. It inherits the ancestor's marker but runs under its own PID,
  # so the guard must not fire.
  run env HOME="$TMP/home" PATH="$FAKE_PATH" GH_MERGE_GUARD_PID=1 \
    "$TIMEOUT_BIN" 3 "$WRAPPER" --version
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 0 ]
  [ "$output" = "fake real gh" ]
}

# ---------------------------------------------------------------------------
# Merge guard
# ---------------------------------------------------------------------------

# A fake real gh that resolves `pr view` the way gh does: a PR URL names its own
# repository, else --repo, else GH_REPO, else the working directory's repository,
# here local/here. A base comes from $TMP/prs/<owner>/<repo>/<selector>, `current`
# standing for the current branch's PR, and a missing file is gh's "no pull
# requests found". It writes to stderr on every lookup, as gh's update notice
# does, so a guard that folds stderr into the base reads noise instead of `main`.
# It answers with the base, the PR's URL, which is
# https://github.com/<repo>/pull/<number> in the repository it resolved, that it is not
# from a fork, the merge state CLEAN and the head commit $HEAD_SHA.
# $TMP/prs/<repo>/<selector>.<url, fork, state or head> holds another answer for that
# field. The object holds only the --json fields asked for, and the --jq filter the
# wrapper passed is applied to it. Every other call only records its arguments: nothing
# in this suite can merge.
HEAD_SHA=0123456789abcdef0123456789abcdef01234567

_fake_gh_with_prs() {
  command -v jaq >/dev/null || command -v jq >/dev/null || skip "neither jaq nor jq installed"
  REAL="$BATS_FILE_TMPDIR/real-prs"
  export TMP HEAD_SHA
}

_write_fake_gh_with_prs() {
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-} ${2:-}" != "pr view" ]]; then
  printf '%s\n' "$*" >>"${FAKE_GH_MARKER:?}"
  exit 0
fi
shift 2
jq_bin=$(command -v jaq || command -v jq)
repo=${GH_REPO:-local/here}
selector=current
filter=. fields=''
while (($#)); do
  case $1 in
    --repo) repo=${2:-${GH_REPO:-local/here}}; shift 2 ;;
    --json) fields=${2:-}; shift 2 ;;
    --jq) filter=${2:-.}; shift 2 ;;
    --) shift ;;
    *) selector=$1; shift ;;
  esac
done
if [[ $selector =~ ^https://github\.com/([^/]+/[^/]+)/pull/([0-9]+)$ ]]; then
  repo=${BASH_REMATCH[1]}
  selector=${BASH_REMATCH[2]}
fi
echo "A new release of gh is available" >&2
dir=$TMP/prs/$repo
if [[ ! -e $dir/$selector ]]; then
  echo "no pull requests found" >&2
  exit 1
fi
base=$(<"$dir/$selector")
number=1
[[ $selector =~ ^[0-9]+$ ]] && number=$selector
url=https://github.com/$repo/pull/$number fork=false state=CLEAN head=$HEAD_SHA
for field in url fork state head; do
  [[ -e $dir/$selector.$field ]] && printf -v "$field" '%s' "$(<"$dir/$selector.$field")"
done
exec "$jq_bin" -n -r --arg base "$base" --arg url "$url" --arg fork "$fork" --arg state "$state" --arg head "$head" --arg fields "$fields" \
  "{baseRefName: \$base, url: \$url, isCrossRepository: \$fork, mergeStateStatus: \$state, headRefOid: \$head}
   | with_entries(select(.key as \$key | \$fields | split(\",\") | any(. == \$key))) | $filter"
EOF
}

_pr_base() {
  mkdir -p "$TMP/prs/$1"
  printf '%s\n' "$3" >"$TMP/prs/$1/$2"
}

# What GitHub answers for a field of the PR when it is not the default: its url,
# fork, state or head. The url may name another repository, host or shape than -R, GH_REPO or the
# working directory does.
_pr_answer() {
  mkdir -p "$TMP/prs/$1"
  printf '%s' "$4" >"$TMP/prs/$1/$2.$3"
}

# The body a test hands the wrapper on stdin: GH_STDIN_PIPE's text, or the file
# GH_STDIN_FILE names, through a pipe either way, since a pipe is what a caller's
# stdin usually is and a read of it cannot be repeated.
_gh_stdin() {
  if [[ -n ${GH_STDIN_PIPE+set} ]]; then
    printf '%s\n' "$GH_STDIN_PIPE"
  else
    cat "${GH_STDIN_FILE:-/dev/null}"
  fi
}

# Prepending the fake is enough: the wrapper stops at the first gh that is not
# itself, and a merge command line never reads the PR freeze file under HOME. gh's
# config directory is an empty one of the test's own, so the host's aliases never
# reach it.
_gh() {
  gh_status=0
  gh_output=$(cd "${GH_CWD:-$BATS_FILE_TMPDIR/one-remote}" && _gh_stdin | env PATH="${GH_PATH_PREFIX:+$GH_PATH_PREFIX:}$ALIAS:$REAL:$PATH" \
    GH_PR_FREEZE_FILE="${GH_PR_FREEZE_FILE:-$TMP/no-freeze.txt}" GH_CONFIG_DIR="${GH_CONFIG_DIR-$TMP/gh-config}" \
    "${GH_CMD:-$WRAPPER}" "$@" 2>&1) || gh_status=$?
  echo "${GH_CMD:-gh} $*: status=$gh_status output=$gh_output"
}

_assert_refused() {
  [ "$gh_status" -eq 1 ]
  [[ "$gh_output" == *"Blocked:"*"$1"* ]]
  [ ! -e "$FAKE_GH_MARKER" ]
}

_assert_forwarded_verbatim() {
  [ "$gh_status" -eq 0 ]
  [ "$(cat "$FAKE_GH_MARKER")" = "$*" ]
  rm -f "$FAKE_GH_MARKER"
}

# The arguments name PR 46 of other/there while the working directory's own #46
# has the opposite base. The first half is the fail-open: #46 here targets dev,
# #46 there targets main, and a guard that reads this directory lets it through.
_expect_guard_reads_other_there() {
  _fake_gh_with_prs
  _pr_base local/here 46 dev
  _pr_base other/there 46 main
  _gh "$@"
  _assert_refused "merging into main"
  _pr_base local/here 46 main
  _pr_base other/there 46 dev
  _gh "$@"
  _assert_forwarded_verbatim "$@"
}

# The arguments name PR 46 of the working directory's own repository.
_expect_guard_reads_46_here() {
  _fake_gh_with_prs
  _pr_base local/here 46 main
  _gh "$@"
  _assert_refused "merging into main"
  _pr_base local/here 46 dev
  _gh "$@"
  _assert_forwarded_verbatim "$@"
}

@test "merge guard reads the repository from -R x after the number" {
  _expect_guard_reads_other_there pr merge 46 -R other/there --squash
}

@test "merge guard reads the repository from -R x before the number" {
  _expect_guard_reads_other_there pr merge -R other/there 46 --squash
}

@test "merge guard reads the repository from -R=x" {
  _expect_guard_reads_other_there pr merge 46 -R=other/there --squash
}

@test "merge guard reads the repository from -Rx" {
  _expect_guard_reads_other_there pr merge 46 -Rother/there --squash
}

@test "merge guard reads the repository from --repo x after the number" {
  _expect_guard_reads_other_there pr merge 46 --repo other/there --squash
}

@test "merge guard reads the repository from --repo x before the number" {
  _expect_guard_reads_other_there pr merge --repo other/there 46 --squash
}

@test "merge guard reads the repository from --repo=x" {
  _expect_guard_reads_other_there pr merge 46 --repo=other/there --squash
}

@test "merge guard reads the repository from a bundle of short flags" {
  _expect_guard_reads_other_there pr merge -sdR other/there 46
}

@test "merge guard reads the repository from GH_REPO" {
  GH_REPO=other/there _expect_guard_reads_other_there pr merge 46 --squash
}

@test "merge guard lets -R win over GH_REPO, as gh does" {
  _pr_base wrong/repo 46 dev
  GH_REPO=wrong/repo _expect_guard_reads_other_there pr merge 46 -R other/there --squash
}

@test "merge guard reads the repository from a full PR URL" {
  _expect_guard_reads_other_there pr merge https://github.com/other/there/pull/46 --squash
}

@test "merge guard lets a PR URL win over -R, as gh does" {
  _pr_base wrong/repo 46 dev
  _expect_guard_reads_other_there pr merge -R wrong/repo https://github.com/other/there/pull/46 --squash
}

@test "merge guard sees -R given between pr and merge" {
  _expect_guard_reads_other_there pr -R other/there merge 46 --squash
}

@test "merge guard sees --repo=x given between pr and merge" {
  _expect_guard_reads_other_there pr --repo=other/there merge 46 --squash
}

@test "merge guard sees -R given before pr" {
  _expect_guard_reads_other_there -R other/there pr merge 46 --squash
}

@test "merge guard finds the number when a flag before merge swallows it" {
  _expect_guard_reads_46_here pr --squash 46 merge
}

@test "merge guard finds the number when a flag before pr swallows it" {
  _expect_guard_reads_46_here --squash 46 pr merge
}

@test "merge guard follows cobra past -h, which the walk reads as taking a value" {
  _expect_guard_reads_46_here pr -st -h 46 merge
  _expect_guard_reads_46_here pr -s -t -h 46 merge
  _expect_guard_reads_46_here -st -h 46 pr merge
}

@test "merge guard reads --version as taking a value below the root" {
  _expect_guard_reads_46_here pr -st --version 46 merge
  _expect_guard_reads_46_here -st --version pr 46 merge
}

@test "merge guard reads -= as taking no value" {
  _expect_guard_reads_46_here pr -st -= merge 46
  _expect_guard_reads_46_here -st pr -= merge 46
}

@test "merge guard counts a flag's length in bytes, under any locale" {
  export LC_ALL=C.UTF-8
  _expect_guard_reads_46_here pr -st -é merge 46
  _expect_guard_reads_46_here -st pr -é merge 46
}

@test "merge guard leaves --version before pr to gh, which reads merge as its value" {
  _fake_gh_with_prs
  _gh --version pr merge 46
  _assert_forwarded_verbatim --version pr merge 46
}

@test "merge guard does not read an explicit --help=false as help" {
  _fake_gh_with_prs
  _pr_base local/here 46 main
  _gh pr merge 46 --help=false
  _assert_refused "--help=false"
  _gh pr merge 46 --help --help=false
  _assert_refused "--help=false"
}

@test "merge guard does not take a flag's value for the PR" {
  local value_flags=(-t --subject -b --body -F --body-file -A --author-email --match-head-commit)
  local flag
  for flag in "${value_flags[@]}"; do
    _expect_guard_reads_46_here pr merge "$flag" hello 46 --squash
  done
}

@test "merge guard does not take an attached flag value for the PR" {
  _expect_guard_reads_46_here pr merge --subject=hello 46 --squash
  _expect_guard_reads_46_here pr merge -thello 46 --squash
  _expect_guard_reads_46_here pr merge -dt hello 46
}

@test "merge guard reads a PR named after --" {
  _expect_guard_reads_46_here pr merge --squash -- 46
}

@test "merge guard reads the current branch's PR when none is named" {
  _fake_gh_with_prs
  _pr_base local/here current main
  _gh pr merge --squash
  _assert_refused "merging into main"
  _pr_base local/here current dev
  _gh pr merge --squash
  _assert_forwarded_verbatim pr merge --squash
}

@test "merge guard refuses master as it refuses main" {
  _fake_gh_with_prs
  _pr_base other/there 46 master
  _gh pr merge 46 -R other/there
  _assert_refused "merging into master"
}

@test "merge guard fails closed when the PR cannot be found" {
  _fake_gh_with_prs
  _gh pr merge 46 -R other/there --squash
  _assert_refused "cannot determine"
}

@test "merge guard fails closed when the lookup answers with no base" {
  _fake_gh_with_prs
  _pr_base other/there 46 ''
  _gh pr merge 46 -R other/there --squash
  _assert_refused "cannot determine"
}

@test "merge guard fails closed on a flag it does not know" {
  _fake_gh_with_prs
  _pr_base local/here 46 dev
  _gh pr merge --flag-from-a-later-gh hello 46
  _assert_refused "--flag-from-a-later-gh"
}

@test "merge guard fails closed on more than one PR" {
  _fake_gh_with_prs
  _pr_base local/here 46 dev
  _pr_base local/here 47 main
  _gh pr merge 46 47
  _assert_refused "47"
}

@test "merge guard lets merge help through with no lookup" {
  _fake_gh_with_prs
  _gh pr merge --help
  _assert_forwarded_verbatim pr merge --help
  _gh pr merge 46 -h
  _assert_forwarded_verbatim pr merge 46 -h
}

@test "merge guard does not read --help as help when it is a flag's value" {
  _expect_guard_reads_46_here pr merge -t --help 46
}

@test "merge guard does not read --help as help after --" {
  _fake_gh_with_prs
  _pr_base local/here --help main
  _gh pr merge -- --help
  _assert_refused "merging into main"
}

@test "merge guard ignores a command line that only mentions pr merge" {
  _fake_gh_with_prs
  _gh issue comment 5 --body 'the pr merge failed'
  _assert_forwarded_verbatim issue comment 5 --body 'the pr merge failed'
  _gh search prs 'pr merge' --repo other/there
  _assert_forwarded_verbatim search prs 'pr merge' --repo other/there
}

@test "merge guard ignores a pr subcommand that has merge as a value" {
  _fake_gh_with_prs
  _gh pr comment 46 --body merge
  _assert_forwarded_verbatim pr comment 46 --body merge
  _gh pr --body merge comment 46
  _assert_forwarded_verbatim pr --body merge comment 46
}

# ---------------------------------------------------------------------------
# The one repository where a merge into main passes
# ---------------------------------------------------------------------------

# Pinned here in full, so moving the wrapper's constant fails this suite.
AD_ASTRA=brettdavies/ad-astra-tv

# The merge ran with the head commit the lookup read pinned ahead of the caller's words.
_assert_forwarded_pinned() {
  _assert_forwarded_verbatim "--match-head-commit=$HEAD_SHA" "$@"
}

@test "main merge: a PR GitHub places in the allowed repository is forwarded, into main or master" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  _gh pr merge 46 -R "$AD_ASTRA" --squash --delete-branch
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" --squash --delete-branch
  _pr_base "$AD_ASTRA" 46 master
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" --squash
}

@test "main merge: the allowed repository is found however the command names the PR" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  _pr_base "$AD_ASTRA" current main
  _gh pr merge 46 --repo="$AD_ASTRA" --squash
  _assert_forwarded_pinned pr merge 46 --repo="$AD_ASTRA" --squash
  GH_REPO=$AD_ASTRA _gh pr merge 46 --squash
  _assert_forwarded_pinned pr merge 46 --squash
  GH_REPO=$AD_ASTRA _gh pr merge --squash
  _assert_forwarded_pinned pr merge --squash
  _gh pr merge "https://github.com/$AD_ASTRA/pull/46" --squash
  _assert_forwarded_pinned pr merge "https://github.com/$AD_ASTRA/pull/46" --squash
}

@test "main merge: GitHub's answer decides, never the -R text or GH_REPO" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  _pr_answer "$AD_ASTRA" 46 url https://github.com/someone/ad-astra-tv/pull/46
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "merging into main"
  GH_REPO=$AD_ASTRA _gh pr merge 46 --squash
  _assert_refused "merging into main"
  # GitHub follows a renamed repository's old name to its current one, and the
  # answer then names the allowed repository.
  _pr_base other/renamed 46 main
  _pr_answer other/renamed 46 url "https://github.com/$AD_ASTRA/pull/46"
  _gh pr merge 46 -R other/renamed --squash
  _assert_forwarded_pinned pr merge 46 -R other/renamed --squash
}

@test "main merge: a fork, a similar or other name, case, host, scheme, URL shape or empty answer refuses" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  local answer
  for answer in \
    https://github.com/someone/ad-astra-tv/pull/46 \
    https://github.com/brettdavies/ad-astra-tv-fork/pull/46 \
    https://github.com/brettdavies/ad-astra/pull/46 \
    https://github.com/brettdavies/ad-astra-tv2/pull/46 \
    https://github.com/xbrettdavies/ad-astra-tv/pull/46 \
    https://github.com/Brettdavies/ad-astra-tv/pull/46 \
    https://github.com/brettdavies/Ad-Astra-TV/pull/46 \
    https://github.com/brettdavies/ad-astra-tv.git/pull/46 \
    https://ghe.example.com/brettdavies/ad-astra-tv/pull/46 \
    http://github.com/brettdavies/ad-astra-tv/pull/46 \
    https://github.com/brettdavies/ad-astra-tv/pull/46/files \
    https://github.com/brettdavies/ad-astra-tv/pull/46x \
    https://github.com/brettdavies/ad-astra-tv/pull/ \
    https://github.com/brettdavies/ad-astra-tv/issues/46 \
    https://github.com/brettdavies/ad-astra-tv \
    " https://github.com/brettdavies/ad-astra-tv/pull/46" \
    "https://github.com/brettdavies/ad-astra-tv/pull/46 " \
    46 \
    ''; do
    echo "answer=<$answer>"
    _pr_answer "$AD_ASTRA" 46 url "$answer"
    _gh pr merge 46 -R "$AD_ASTRA" --squash
    _assert_refused "merging into main"
  done
}

@test "main merge: only the merge state CLEAN passes" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  local state
  for state in UNKNOWN BLOCKED BEHIND DIRTY UNSTABLE HAS_HOOKS DRAFT clean null ''; do
    _pr_answer "$AD_ASTRA" 46 state "$state"
    _gh pr merge 46 -R "$AD_ASTRA" --squash
    _assert_refused "merge state '$state', not CLEAN"
    [[ "$gh_output" == *"run the same command again"* ]]
  done
  _pr_base "$AD_ASTRA" 46 master
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "not CLEAN"
}

@test "main merge: a PR from a fork, or an answer that does not say, refuses" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  local fork
  for fork in true null '' False 0; do
    _pr_answer "$AD_ASTRA" 46 fork "$fork"
    _gh pr merge 46 -R "$AD_ASTRA" --squash
    _assert_refused "comes from a fork"
    [[ "$gh_output" == *"A pull request from a fork is Brett's to merge."* ]]
  done
  _pr_base "$AD_ASTRA" 46 master
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "comes from a fork"
}

@test "main merge: the fork answer and merge state are read for no other base and no other repository" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 47 feat/x
  _pr_answer "$AD_ASTRA" 47 state UNKNOWN
  _pr_answer "$AD_ASTRA" 47 fork true
  _gh pr merge 47 -R "$AD_ASTRA" --squash
  _assert_forwarded_verbatim pr merge 47 -R "$AD_ASTRA" --squash
  _pr_base local/here 47 dev
  _pr_answer local/here 47 state UNKNOWN
  _pr_answer local/here 47 fork true
  _gh pr merge 47 --squash
  _assert_forwarded_verbatim pr merge 47 --squash
}

@test "main merge: an answer whose head is no full commit refuses" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  local head
  for head in '' null "${HEAD_SHA%?}" "${HEAD_SHA}0" "${HEAD_SHA%?}g" "$HEAD_SHA"$'\n'"$HEAD_SHA"; do
    _pr_answer "$AD_ASTRA" 46 head "$head"
    _gh pr merge 46 -R "$AD_ASTRA" --squash
    _assert_refused "cannot read this pull request's head commit"
  done
}

@test "main merge: the caller's own --match-head-commit must name the head the lookup read" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  local other=${HEAD_SHA//0/f}
  _gh pr merge 46 -R "$AD_ASTRA" --match-head-commit "$HEAD_SHA"
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" --match-head-commit "$HEAD_SHA"
  _gh pr merge 46 -R "$AD_ASTRA" "--match-head-commit=$HEAD_SHA"
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" "--match-head-commit=$HEAD_SHA"
  _gh pr merge 46 -R "$AD_ASTRA" --match-head-commit "$other"
  _assert_refused "--match-head-commit names '$other'"
  _gh pr merge 46 -R "$AD_ASTRA" "--match-head-commit=$other"
  _assert_refused "--match-head-commit names '$other'"
  _gh pr merge 46 -R "$AD_ASTRA" --match-head-commit ''
  _assert_refused "--match-head-commit names ''"
  _gh pr merge 46 -R "$AD_ASTRA" --match-head-commit=
  _assert_refused "--match-head-commit names ''"
  _gh pr merge 46 -R "$AD_ASTRA" "--match-head-commit=$HEAD_SHA" --match-head-commit "$other"
  _assert_refused "--match-head-commit names '$other'"
}

@test "main merge: the pin stands where no flag can take it as a value and no -- can end it" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  _gh pr merge 46 -R "$AD_ASTRA" -t
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" -t
  _gh pr merge -R "$AD_ASTRA" --squash -- 46
  _assert_forwarded_pinned pr merge -R "$AD_ASTRA" --squash -- 46
}

@test "main merge: a failed lookup, an empty base and an answer with an extra line or no URL refuse" {
  _fake_gh_with_prs
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "cannot determine"
  _pr_base "$AD_ASTRA" 46 ''
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "cannot determine"
  _pr_base "$AD_ASTRA" 46 main
  _pr_answer "$AD_ASTRA" 46 url "https://github.com/$AD_ASTRA/pull/46"$'\n'"https://github.com/other/there/pull/9"
  _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "comes from a fork"
  mkdir -p "$TMP/bare"
  printf '%s\n' '#!/usr/bin/env bash' 'echo main' >"$TMP/bare/gh"
  chmod +x "$TMP/bare/gh"
  GH_PATH_PREFIX=$TMP/bare _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_refused "merging into main"
}

@test "main merge: --admin and --auto refuse in the allowed repository, wherever the flag stands" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  local flag
  for flag in --admin --auto; do
    _gh pr merge 46 -R "$AD_ASTRA" --squash "$flag"
    _assert_refused "$flag"
    _gh pr merge "$flag" 46 -R "$AD_ASTRA"
    _assert_refused "$flag"
    _gh pr "$flag" 46 merge -R "$AD_ASTRA"
    _assert_refused "$flag"
    _gh pr merge 46 "$flag=true" -R "$AD_ASTRA"
    _assert_refused "$flag=true"
  done
  _gh pr merge 46 -R "$AD_ASTRA" --admin --auto
  _assert_refused "--admin"
  [[ "$gh_output" == *"gh pr merge <number> -R $AD_ASTRA --squash"* ]]
}

@test "main merge: --admin and --auto refuse in the allowed repository on any base, and only there" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 47 feat/x
  _gh pr merge 47 -R "$AD_ASTRA" --squash
  _assert_forwarded_verbatim pr merge 47 -R "$AD_ASTRA" --squash
  _gh pr merge 47 -R "$AD_ASTRA" --squash --admin
  _assert_refused "--admin"
  _gh pr merge 47 -R "$AD_ASTRA" --squash --auto
  _assert_refused "--auto"
  _pr_base local/here 47 dev
  _gh pr merge 47 --squash --admin --auto
  _assert_forwarded_verbatim pr merge 47 --squash --admin --auto
}

@test "main merge: a flag value that reads --admin or --auto is no flag" {
  _fake_gh_with_prs
  _pr_base "$AD_ASTRA" 46 main
  _gh pr merge 46 -R "$AD_ASTRA" -t --admin
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" -t --admin
  _gh pr merge 46 -R "$AD_ASTRA" --subject --auto
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" --subject --auto
}

@test "main merge: a stack into main, an api merge and a merge in another repository stay refused" {
  _fake_gh_with_stacks
  _stack_by_number "$AD_ASTRA" 7 main
  GH_REPO=$AD_ASTRA _gh stack merge 7 --squash --yes
  _assert_refused "merging into main"
  _gh api -X PUT "repos/$AD_ASTRA/pulls/46/merge"
  _assert_refused "gh api"
  _gh api graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'
  _assert_refused "gh api"
  _fake_gh_with_prs
  _pr_base other/there 46 main
  _gh pr merge 46 -R other/there --squash
  _assert_refused "merging into main"
  _pr_base other/there 46 master
  _gh pr merge 46 -R other/there --squash
  _assert_refused "merging into master"
}

@test "main merge: the allowed repository is a constant no environment variable moves" {
  _fake_gh_with_prs
  _pr_base other/there 46 main
  MAIN_MERGE_REPO=other/there _gh pr merge 46 -R other/there --squash
  _assert_refused "merging into main"
  _pr_base "$AD_ASTRA" 46 main
  MAIN_MERGE_REPO=other/there _gh pr merge 46 -R "$AD_ASTRA" --squash
  _assert_forwarded_pinned pr merge 46 -R "$AD_ASTRA" --squash
}

# ---------------------------------------------------------------------------
# Outside Claude Code
# ---------------------------------------------------------------------------

@test "outside Claude Code: every merge route into main is forwarded untouched, with no lookup" {
  unset CLAUDECODE
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _gh_aliases '    pm: pr merge'
  _gh pr merge 46 --squash --admin
  _assert_forwarded_verbatim pr merge 46 --squash --admin
  _gh stack merge 7 --squash --yes
  _assert_forwarded_verbatim stack merge 7 --squash --yes
  _gh api -X PUT repos/o/r/pulls/5/merge
  _assert_forwarded_verbatim api -X PUT repos/o/r/pulls/5/merge
  _gh pm 46
  _assert_forwarded_verbatim pm 46
  _assert_no_lookups
}

# ---------------------------------------------------------------------------
# Refusal text
# ---------------------------------------------------------------------------

@test "merge refusals say that Brett merges into main or master in the GitHub web UI" {
  _fake_gh_with_prs
  _pr_base local/here 46 main
  _gh pr merge 46
  _assert_refused "merging into main"
  [[ "$gh_output" == *"Brett merges"*"GitHub web UI"* ]]
  [[ "$gh_output" == *"except in $AD_ASTRA and brettdavies/ad-astra-cloud, where gh pr merge without --admin or --auto merges one PR that is not from a fork and that GitHub reports CLEAN"* ]]
  [[ "$gh_output" != *"Ask the human"* ]]
  _gh pr merge --flag-from-a-later-gh 46
  _assert_refused "--flag-from-a-later-gh"
  [[ "$gh_output" == *"GitHub web UI"* ]]
  [[ "$gh_output" == *"gh pr merge <number> -R <owner>/<repo>"* ]]
  _gh pr merge 47
  _assert_refused "cannot determine"
  [[ "$gh_output" == *"GitHub web UI"* ]]
  [[ "$gh_output" != *"ask the human"* ]]
}

# ---------------------------------------------------------------------------
# Stack merge
# ---------------------------------------------------------------------------

# A fake real gh for the stack lookups, answering as gh does: `api
# repos/{owner}/{repo}/stacks...` reads a body from $TMP/api/<repo>/<key> and
# filters it with the --jq the wrapper passed, a missing body is GitHub's 404
# (the JSON body on stdout, `gh: Not Found (HTTP 404)` on stderr, status 1), and
# <key>.error is a 500. Each lookup is logged to $TMP/lookups and writes the
# update notice to stderr. Any other call is the command being guarded: it is
# recorded in the marker, with the stdin it was handed in $TMP/stdin-seen.
_write_fake_gh_with_stacks() {
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
jq_bin=$(command -v jaq || command -v jq)
if [[ ${1:-} == api && ${2:-} =~ ^repos/[^/]+/[^/]+/stacks ]]; then
  [[ $2 =~ ^repos/([^/]+/[^/]+)/(.+)$ ]] || exit 2
  repo=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]}
  [[ $repo == '{owner}/{repo}' ]] && repo=${GH_REPO:-local/here}
  dir=$TMP/api/${repo//\//_} key=${rest//[\/?=]/_}
  printf 'api %s\n' "$2" >>"$TMP/lookups"
  echo "A new release of gh is available" >&2
  if [[ -e $dir/$key.error ]]; then
    echo '{"message":"Server Error","status":"500"}'
    echo "gh: Server Error (HTTP 500)" >&2
    exit 1
  fi
  if [[ ! -e $dir/$key ]]; then
    echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest","status":"404"}'
    echo "gh: Not Found (HTTP 404)" >&2
    exit 1
  fi
  filter=''
  for ((i = 3; i < $#; i++)); do
    [[ ${!i} == --jq ]] && filter=${*:i+1:1}
  done
  exec "$jq_bin" -r "$filter" <"$dir/$key"
fi
printf '%s\n' "$*" >>"${FAKE_GH_MARKER:?}"
[ -t 0 ] || cat >"$TMP/stdin-seen"
exit 0
EOF
}

_fake_gh_with_stacks() {
  command -v jaq >/dev/null || command -v jq >/dev/null || skip "neither jaq nor jq installed"
  REAL="$BATS_FILE_TMPDIR/real-stacks"
  export TMP
}

# A body for repository $1 and key $2, where the key is the endpoint under
# repos/<owner>/<repo>/ with each / ? = written as _.
_stack_api() {
  mkdir -p "$TMP/api/${1//\//_}"
  printf '%s\n' "$3" >"$TMP/api/${1//\//_}/$2"
}

_stack_api_error() {
  mkdir -p "$TMP/api/${1//\//_}"
  : >"$TMP/api/${1//\//_}/$2.error"
}

_stack_by_number() {
  _stack_api "$1" "stacks_$2" "{\"number\":$2,\"base\":{\"ref\":\"$3\"},\"open\":true}"
}

_stacks_of_pr() {
  _stack_api "$1" "stacks_pull_request_$2" "[{\"number\":9,\"base\":{\"ref\":\"$3\"},\"open\":true}]"
}

_assert_lookups() {
  [ "$(cat "$TMP/lookups")" = "$1" ]
}

_assert_no_lookups() {
  [ ! -e "$TMP/lookups" ]
}

@test "stack merge into a dev stack is forwarded untouched after one lookup" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  _gh stack merge 7 --squash --yes
  _assert_forwarded_verbatim stack merge 7 --squash --yes
  _assert_lookups 'api repos/{owner}/{repo}/stacks/7'
}

@test "stack merge refuses a stack whose trunk is main" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _gh stack merge 7 --squash --yes
  _assert_refused "merging into main"
  [[ "$gh_output" == *"Brett merges"*"GitHub web UI"* ]]
}

@test "stack merge refuses a stack whose trunk is master" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 master
  _gh stack merge 7 --squash --yes
  _assert_refused "merging into master"
}

@test "stack merge reads a number as a pull request when no stack has it, and refuses main" {
  _fake_gh_with_stacks
  _stacks_of_pr local/here 42 main
  _gh stack merge 42 --squash --yes
  _assert_refused "merging into main"
  _assert_lookups $'api repos/{owner}/{repo}/stacks/42\napi repos/{owner}/{repo}/stacks?pull_request=42'
}

@test "stack merge reads a number as a pull request when no stack has it, and forwards dev" {
  _fake_gh_with_stacks
  _stacks_of_pr local/here 42 dev
  _gh stack merge 42 --squash --yes
  _assert_forwarded_verbatim stack merge 42 --squash --yes
  _assert_lookups $'api repos/{owner}/{repo}/stacks/42\napi repos/{owner}/{repo}/stacks?pull_request=42'
}

@test "stack merge takes the trunk from the stack, never from a mid-stack pull request's own base" {
  _fake_gh_with_stacks
  _pr_base local/here 42 feat/parent-branch
  _stacks_of_pr local/here 42 main
  _gh stack merge 42 --squash --yes
  _assert_refused "merging into main"
}

@test "stack merge reads a stack number before a pull request of the same number" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _stacks_of_pr local/here 7 dev
  _gh stack merge 7 --yes
  _assert_refused "merging into main"
  _assert_lookups 'api repos/{owner}/{repo}/stacks/7'
}

@test "stack merge fails closed on a server error for the stack, and never falls through to the pull request" {
  _fake_gh_with_stacks
  _stack_api_error local/here stacks_7
  _stacks_of_pr local/here 7 dev
  _gh stack merge 7 --squash --yes
  _assert_refused "cannot determine"
  [[ "$gh_output" == *"gh: Server Error (HTTP 500)"* ]]
  _assert_lookups 'api repos/{owner}/{repo}/stacks/7'
}

@test "stack merge fails closed on a server error for the pull request lookup" {
  _fake_gh_with_stacks
  _stack_api_error local/here stacks_pull_request_7
  _gh stack merge 7 --yes
  _assert_refused "cannot determine"
}

@test "stack merge fails closed when no stack and no pull request answers" {
  _fake_gh_with_stacks
  _gh stack merge 7 --yes
  _assert_refused "cannot determine"
}

@test "stack merge fails closed when the pull request lookup answers with no stack" {
  _fake_gh_with_stacks
  _stack_api local/here stacks_pull_request_7 '[]'
  _gh stack merge 7 --yes
  _assert_refused "cannot determine"
}

@test "stack merge refuses when any stack of the pull request is on main" {
  _fake_gh_with_stacks
  _stack_api local/here stacks_pull_request_7 '[{"number":3,"base":{"ref":"dev"}},{"number":4,"base":{"ref":"main"}}]'
  _gh stack merge 7 --yes
  _assert_refused "merging into main"
}

@test "stack merge reads the repository from GH_REPO" {
  _fake_gh_with_stacks
  _stack_by_number other/there 7 main
  _stack_by_number local/here 7 dev
  GH_REPO=other/there _gh stack merge 7 --squash --yes
  _assert_refused "merging into main"
  rm -f "$TMP/lookups"
  _stack_by_number other/there 7 dev
  _stack_by_number local/here 7 main
  GH_REPO=other/there _gh stack merge 7 --squash --yes
  _assert_forwarded_verbatim stack merge 7 --squash --yes
}

@test "stack merge with no number is refused, and asks for the top PR" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  _gh stack merge --squash --yes
  _assert_refused "names no stack or pull request"
  [[ "$gh_output" == *"GH_REPO=<owner>/<repo> gh stack merge <top-pr> --squash --yes"* ]]
  [[ "$gh_output" == *"GitHub web UI"* ]]
  _gh stack merge
  _assert_refused "names no stack or pull request"
  _assert_no_lookups
}

@test "stack merge with only flags and their values is read as no number" {
  _fake_gh_with_stacks
  _gh stack merge --merge-method squash -y
  _assert_refused "names no stack or pull request"
  _assert_no_lookups
}

@test "stack merge from a clone with more than one remote is refused while GH_REPO is unset" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  GH_CWD=$BATS_FILE_TMPDIR/two-remote _gh stack merge 7 --squash --yes
  _assert_refused "more than one remote"
  [[ "$gh_output" == *"GH_REPO=<owner>/<repo> gh stack merge <top-pr> --squash --yes"* ]]
  [[ "$gh_output" == *"GitHub web UI"* ]]
  _assert_no_lookups
}

@test "stack merge from a clone with more than one remote reads the repository from GH_REPO" {
  _fake_gh_with_stacks
  _stack_by_number other/there 7 main
  _stack_by_number local/here 7 dev
  GH_CWD=$BATS_FILE_TMPDIR/two-remote GH_REPO=other/there _gh stack merge 7 --squash --yes
  _assert_refused "merging into main"
  rm -f "$TMP/lookups"
  _stack_by_number other/there 7 dev
  GH_CWD=$BATS_FILE_TMPDIR/two-remote GH_REPO=other/there _gh stack merge 7 --squash --yes
  _assert_forwarded_verbatim stack merge 7 --squash --yes
}

@test "stack merge from a clone with one remote needs no GH_REPO" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  _gh stack merge 7 --squash --yes
  _assert_forwarded_verbatim stack merge 7 --squash --yes
}

@test "stack merge help runs from a clone with more than one remote" {
  _fake_gh_with_stacks
  GH_CWD=$BATS_FILE_TMPDIR/two-remote _gh stack merge --help
  _assert_forwarded_verbatim stack merge --help
  _assert_no_lookups
}

@test "stack merge is read when it runs through gh extension exec, ext exec, or extensions exec" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  local word
  for word in extension ext extensions; do
    _gh "$word" exec stack merge 7 --squash --yes
    _assert_refused "merging into main"
  done
  _gh extension exec stack merge --squash 7
  _assert_refused "merging into main"
  _gh extension exec stack merge --yes
  _assert_refused "names no stack or pull request"
  _stack_by_number local/here 7 dev
  _gh extension exec stack merge 7 --squash --yes
  _assert_forwarded_verbatim extension exec stack merge 7 --squash --yes
}

@test "stack merge through gh extension exec lets help, other subcommands, and other extensions through" {
  _fake_gh_with_stacks
  _gh extension exec stack merge --help
  _assert_forwarded_verbatim extension exec stack merge --help
  _gh extension exec stack view --short
  _assert_forwarded_verbatim extension exec stack view --short
  _gh extension exec other merge 7
  _assert_forwarded_verbatim extension exec other merge 7
  _gh extension install github/gh-stack
  _assert_forwarded_verbatim extension install github/gh-stack
  _gh extension list
  _assert_forwarded_verbatim extension list
  _assert_no_lookups
}

@test "stack merge is read when a stub alias runs gh stack" {
  _fake_gh_with_stacks
  mkdir -p "$TMP/stubs"
  printf '%s\n' '#!/bin/sh' 'exec gh stack "$@"' >"$TMP/stubs/land"
  chmod +x "$TMP/stubs/land"
  _stack_by_number local/here 7 main
  GH_PATH_PREFIX=$TMP/stubs GH_CMD=land _gh merge 7 --squash --yes
  _assert_refused "merging into main"
}

@test "stack merge lets help through with no lookup" {
  _fake_gh_with_stacks
  _gh stack merge --help
  _assert_forwarded_verbatim stack merge --help
  _gh stack merge 7 -h
  _assert_forwarded_verbatim stack merge 7 -h
  _gh stack merge -yh
  _assert_forwarded_verbatim stack merge -yh
  _assert_no_lookups
}

@test "stack merge does not read --help as help when it is the value of --merge-method" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _gh stack merge 7 --merge-method --help
  _assert_refused "merging into main"
}

@test "stack merge does not take the value of --merge-method for the number" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _gh stack merge --merge-method squash 7
  _assert_refused "merging into main"
  _gh stack merge --merge-method=squash 7
  _assert_refused "merging into main"
  _stack_by_number local/here 7 dev
  _gh stack merge --merge-method squash 7
  _assert_forwarded_verbatim stack merge --merge-method squash 7
}

@test "stack merge reads the number after flags and after --" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _gh stack merge --squash --yes 7
  _assert_refused "merging into main"
  _gh stack merge -y -- 7
  _assert_refused "merging into main"
}

@test "stack merge fails closed on a flag it does not know" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  _gh stack merge 7 --flag-from-a-later-gh
  _assert_refused "--flag-from-a-later-gh"
  [[ "$gh_output" == *"GH_REPO=<owner>/<repo> gh stack merge <top-pr> --squash --yes"* ]]
  _gh stack merge 7 -R other/there
  _assert_refused "-R"
  _gh stack merge 7 -yz
  _assert_refused "-yz"
  _assert_no_lookups
}

@test "stack merge fails closed on more than one number" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  _stack_by_number local/here 8 main
  _gh stack merge 7 8
  _assert_refused "8"
  _assert_no_lookups
}

@test "stack merge fails closed on a number it does not read as gh-stack does" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 dev
  local arg
  for arg in +7 007 abc 7x -7 0; do
    _gh stack merge -- "$arg"
    _assert_refused "$arg"
  done
  _assert_no_lookups
}

@test "stack merge finds the number when a flag before stack swallows it" {
  _fake_gh_with_stacks
  _stack_by_number local/here 7 main
  _gh --squash 7 stack merge
  _assert_refused "merging into main"
  _gh stack --squash 7 merge
  _assert_refused "merging into main"
}

@test "stack merge leaves --version before stack to gh, which reads stack as its value" {
  _fake_gh_with_stacks
  _gh --version stack merge 7
  _assert_forwarded_verbatim --version stack merge 7
  _assert_no_lookups
}

@test "stack merge ignores a stack subcommand that is not merge" {
  _fake_gh_with_stacks
  _gh stack view --short
  _assert_forwarded_verbatim stack view --short
  _gh stack submit --auto
  _assert_forwarded_verbatim stack submit --auto
  _gh stack sync
  _assert_forwarded_verbatim stack sync
  _assert_no_lookups
}

@test "stack merge ignores a command line that only mentions stack merge" {
  _fake_gh_with_stacks
  _gh issue comment 5 --body 'gh stack merge 7'
  _assert_forwarded_verbatim issue comment 5 --body 'gh stack merge 7'
  _gh pr comment 5 --body merge
  _assert_forwarded_verbatim pr comment 5 --body merge
  _assert_no_lookups
}

# ---------------------------------------------------------------------------
# gh api calls that merge
# ---------------------------------------------------------------------------

_expect_api_merge_refused() {
  _fake_gh_with_stacks
  _gh api "$@"
  _assert_refused "gh api"
  [[ "$gh_output" == *"Brett merges"*"GitHub web UI"* ]]
  [[ "$gh_output" == *"gh pr merge"* ]]
  _assert_no_lookups
}

_expect_api_forwarded() {
  _fake_gh_with_stacks
  _gh api "$@"
  _assert_forwarded_verbatim api "$@"
}

@test "api merge: PUT to a pull request's merge endpoint is refused whatever the base" {
  _expect_api_merge_refused -X PUT repos/o/r/pulls/5/merge
}

@test "api merge: the method may be --method, --method=, -X, or -XPUT" {
  _expect_api_merge_refused --method PUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused --method=PUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused repos/o/r/pulls/5/merge -X PUT
  _expect_api_merge_refused -XPUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused -X put repos/o/r/pulls/5/merge
}

@test "api merge: a field with no method is a POST, and so a merge" {
  _expect_api_merge_refused repos/o/r/pulls/5/merge -f merge_method=squash
  _expect_api_merge_refused repos/o/r/pulls/5/merge -F merge_method=squash
  _expect_api_merge_refused repos/o/r/pulls/5/merge --field merge_method=squash
  _expect_api_merge_refused repos/o/r/pulls/5/merge --input /dev/null
}

@test "api merge: the merge-async endpoint is refused" {
  _expect_api_merge_refused -X POST repos/o/r/pulls/5/merge-async
  _expect_api_merge_refused repos/o/r/pulls/5/merge-async -f merge_method=squash
}

@test "api merge: a leading slash, a full URL, a placeholder, a query, and a trailing slash are read as the endpoint" {
  _expect_api_merge_refused -X PUT /repos/o/r/pulls/5/merge
  _expect_api_merge_refused -X PUT https://api.github.com/repos/o/r/pulls/5/merge
  _expect_api_merge_refused -X PUT 'repos/{owner}/{repo}/pulls/5/merge'
  _expect_api_merge_refused -X PUT 'repos/o/r/pulls/5/merge?x=1'
  _expect_api_merge_refused -X PUT repos/o/r/pulls/5/merge/
}

@test "api merge: a read of the merge endpoint is forwarded" {
  _expect_api_forwarded repos/o/r/pulls/5/merge
  _expect_api_forwarded -X GET repos/o/r/pulls/5/merge
  _expect_api_forwarded --method=get repos/o/r/pulls/5/merge
  _expect_api_forwarded -X HEAD repos/o/r/pulls/5/merge
}

@test "api merge: other pull request endpoints are forwarded" {
  _expect_api_forwarded -X PATCH repos/o/r/pulls/5 -f state=closed
  _expect_api_forwarded -X POST repos/o/r/pulls/5/comments -f body=hello
  _expect_api_forwarded -X PUT repos/o/r/pulls/5/update-branch
  _expect_api_forwarded -X PUT repos/o/r/pulls/5/merge-requests-note
  _expect_api_forwarded repos/o/r/pulls/5/reviews
}

@test "api merge: text that only names the endpoint is forwarded" {
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments -f body=repos/o/r/pulls/5/merge
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments -f body='the PUT to pulls/5/merge failed'
}

@test "api merge: a GraphQL mergePullRequest mutation is refused" {
  _expect_api_merge_refused graphql -f query='mutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }'
}

@test "api merge: GraphQL auto-merge and enqueue mutations are refused" {
  _expect_api_merge_refused graphql -f query='mutation { enablePullRequestAutoMerge(input: {pullRequestId: "x"}) { clientMutationId } }'
  _expect_api_merge_refused graphql -f query='mutation { enqueuePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }'
}

@test "api merge: GraphQL is read from /graphql and a full URL too" {
  _expect_api_merge_refused /graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'
  _expect_api_merge_refused https://api.github.com/graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'
}

@test "api merge: a GraphQL mutation read from --input FILE is refused" {
  printf '%s\n' '{"query":"mutation { mergePullRequest(input: {}) { clientMutationId } }"}' >"$TMP/m.json"
  _expect_api_merge_refused graphql --input "$TMP/m.json"
  _expect_api_merge_refused graphql --input="$TMP/m.json"
}

@test "api merge: a GraphQL mutation read from -F query=@FILE is refused" {
  printf '%s\n' 'mutation { enqueuePullRequest(input: {}) { clientMutationId } }' >"$TMP/m.graphql"
  _expect_api_merge_refused graphql -F "query=@$TMP/m.graphql"
  _expect_api_merge_refused graphql -F "query=@$TMP/m.graphql" -f x=1
  _expect_api_merge_refused graphql --field "query=@$TMP/m.graphql"
  _expect_api_merge_refused graphql --field="query=@$TMP/m.graphql"
  _expect_api_merge_refused graphql "-Fquery=@$TMP/m.graphql"
}

@test "api merge: a GraphQL mutation read from stdin by --input - is refused" {
  printf '%s\n' '{"query":"mutation { mergePullRequest(input: {}) { clientMutationId } }"}' >"$TMP/stdin.json"
  GH_STDIN_FILE="$TMP/stdin.json" _expect_api_merge_refused graphql --input -
}

@test "api merge: a GraphQL mutation read from stdin by -F query=@- is refused" {
  printf '%s\n' 'mutation { enablePullRequestAutoMerge(input: {}) { clientMutationId } }' >"$TMP/stdin.graphql"
  GH_STDIN_FILE="$TMP/stdin.graphql" _expect_api_merge_refused graphql -F 'query=@-'
}

@test "api merge: a GraphQL query is forwarded, and stdin reaches gh intact" {
  _fake_gh_with_stacks
  printf '%s\n' '{"query":"query { viewer { login } }"}' >"$TMP/stdin.json"
  GH_STDIN_FILE="$TMP/stdin.json" _gh api graphql --input -
  _assert_forwarded_verbatim api graphql --input -
  [ "$(cat "$TMP/stdin-seen")" = "$(cat "$TMP/stdin.json")" ]
  _gh api graphql -f query='{ viewer { login } }'
  _assert_forwarded_verbatim api graphql -f query='{ viewer { login } }'
  printf '%s\n' 'query { viewer { login } }' >"$TMP/q.graphql"
  _gh api graphql -F "query=@$TMP/q.graphql"
  _assert_forwarded_verbatim api graphql -F "query=@$TMP/q.graphql"
}

@test "api merge: a GraphQL mutation name outside a GraphQL call is forwarded" {
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments -f body='mergePullRequest failed'
  printf '%s\n' 'mergePullRequest' >"$TMP/note.txt"
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments -F "body=@$TMP/note.txt"
}

@test "api merge: stdin of a call that is not GraphQL is handed on byte for byte" {
  _fake_gh_with_stacks
  printf 'a\0b\n\n\n' >"$TMP/stdin.bin"
  GH_STDIN_FILE="$TMP/stdin.bin" _gh api -X PUT repos/o/r/contents/x --input -
  _assert_forwarded_verbatim api -X PUT repos/o/r/contents/x --input -
  cmp "$TMP/stdin.bin" "$TMP/stdin-seen"
}

@test "api merge: a short-flag bundle that opens with -i hides neither the method nor the body file" {
  printf '%s\n' 'mutation { mergePullRequest(input: {}) { clientMutationId } }' >"$TMP/m.graphql"
  _expect_api_merge_refused -iXPUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused -iX PUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused -iiXPUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused graphql -iF "query=@$TMP/m.graphql"
  _expect_api_merge_refused graphql "-iFquery=@$TMP/m.graphql"
  _expect_api_forwarded -iX GET repos/o/r/pulls/5/merge
  _expect_api_forwarded -i repos/o/r/pulls/5/merge
}

@test "api merge: -X=METHOD and -F=name=@FILE are read as pflag reads them" {
  printf '%s\n' 'mutation { mergePullRequest(input: {}) { clientMutationId } }' >"$TMP/m.graphql"
  _expect_api_merge_refused -X=PUT repos/o/r/pulls/5/merge
  _expect_api_merge_refused graphql "-F=query=@$TMP/m.graphql"
  _expect_api_forwarded -X=GET repos/o/r/pulls/5/merge
}

@test "api merge: GraphQL is read from an endpoint with a query, a fragment, or a trailing slash" {
  printf '%s\n' 'mutation { mergePullRequest(input: {}) { clientMutationId } }' >"$TMP/m.graphql"
  local ep
  for ep in 'graphql?x=1' '/graphql#x' 'https://api.github.com/graphql?x=1' 'graphql/' 'graphql?x=1#y'; do
    _expect_api_merge_refused "$ep" -F "query=@$TMP/m.graphql"
  done
}

@test "api merge: repositories/<id>, a fragment, and a GHES prefix are read as the merge endpoint" {
  _expect_api_merge_refused -X PUT repositories/123/pulls/5/merge
  _expect_api_merge_refused -X PUT 'repos/o/r/pulls/5/merge#x'
  _expect_api_merge_refused -X PUT 'repos/o/r/pulls/5/merge?x=1#y'
  _expect_api_merge_refused -X PUT https://ghe.example.com/api/v3/repos/o/r/pulls/5/merge
  _expect_api_merge_refused -X PUT repositories/123/pulls/5/merge-async
}

@test "api merge: a URL that is only a field value is not the endpoint" {
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments -f body=https://api.github.com/repos/o/r/pulls/5/merge
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments --raw-field body=/repos/o/r/pulls/5/merge
  _expect_api_forwarded -X POST repos/o/r/issues/5/comments -H 'X-Note: /repos/o/r/pulls/5/merge' -f body=x
}

@test "api merge: a branch merge by REST or GraphQL is refused too" {
  _expect_api_merge_refused -X POST repos/o/r/merges -f base=main -f head=feat
  _expect_api_merge_refused repos/o/r/merges -f base=main -f head=feat
  _expect_api_merge_refused -X POST repositories/123/merges
  _expect_api_merge_refused graphql -f query='mutation { mergeBranch(input: {}) { clientMutationId } }'
  _expect_api_forwarded repos/o/r/compare/main...feat
  _expect_api_forwarded repos/o/r/branches/main
  _expect_api_forwarded repos/o/r/merge-base/main...feat
}

@test "api merge: a GraphQL body read from /dev/stdin reaches gh intact, and is read for a merge" {
  _fake_gh_with_stacks
  GH_STDIN_PIPE='{"query":"query { viewer { login } }"}' _gh api graphql --input /dev/stdin
  _assert_forwarded_verbatim api graphql --input /dev/stdin
  [ "$(cat "$TMP/stdin-seen")" = '{"query":"query { viewer { login } }"}' ]
  GH_STDIN_PIPE='query { viewer { login } }' _gh api graphql -F query=@/dev/stdin
  _assert_forwarded_verbatim api graphql -F query=@/dev/stdin
  [ "$(cat "$TMP/stdin-seen")" = 'query { viewer { login } }' ]
  GH_STDIN_PIPE='{"query":"mutation { mergePullRequest(input: {}) { x } }"}' _expect_api_merge_refused graphql --input /dev/stdin
  GH_STDIN_PIPE='{"query":"mutation { mergePullRequest(input: {}) { x } }"}' _expect_api_merge_refused graphql --input /dev/fd/0
}

@test "api merge: a GraphQL body in a pipe or a process substitution is refused unread" {
  _fake_gh_with_stacks
  mkfifo "$TMP/body.fifo"
  _gh api graphql --input "$TMP/body.fifo"
  _assert_refused "a pipe"
  [[ "$gh_output" == *"--input -"* ]]
  _gh api graphql --input <(printf '%s\n' '{"query":"query { viewer { login } }"}')
  _assert_refused "a pipe"
  _gh api graphql -F "query=@$TMP/body.fifo"
  _assert_refused "a pipe"
}

@test "api merge: flags before api, which gh hands to the api command, do not hide the call" {
  _fake_gh_with_stacks
  _gh -X PUT api repos/o/r/pulls/5/merge
  _assert_refused "gh api"
  _gh --method=PUT api repos/o/r/pulls/5/merge
  _assert_refused "gh api"
  _gh -f 'query=mutation { mergePullRequest(input: {}) { clientMutationId } }' api graphql
  _assert_refused "gh api"
  _gh -X GET api repos/o/r/pulls/5/merge
  _assert_forwarded_verbatim -X GET api repos/o/r/pulls/5/merge
}

@test "api merge: a body file named like a grep option is read, not taken for an option" {
  _fake_gh_with_stacks
  mkdir -p "$TMP/dashes"
  printf '%s\n' 'mutation { mergePullRequest(input: {}) { clientMutationId } }' >"$TMP/dashes/-v"
  GH_CWD="$TMP/dashes" _gh api graphql --input -v
  _assert_refused "gh api"
  GH_CWD="$TMP/dashes" _gh api graphql -F query=@-v
  _assert_refused "gh api"
}

# ---------------------------------------------------------------------------
# gh aliases
# ---------------------------------------------------------------------------

_gh_aliases() {
  mkdir -p "$TMP/gh-config"
  printf '%s\n' 'version: "1"' 'aliases:' "$@" 'editor: vim' >"$TMP/gh-config/config.yml"
}

@test "alias: a key whose expansion names no merge, api, shell, or placeholder runs as before" {
  _fake_gh_with_stacks
  _gh_aliases '    co: pr checkout'
  _gh co 5
  _assert_forwarded_verbatim co 5
  _gh_aliases "    co: 'pr checkout'" '    p: pr'
  _gh co 5 --force
  _assert_forwarded_verbatim co 5 --force
  _gh p view 5
  _assert_forwarded_verbatim p view 5
}

@test "alias: a call whose first word is no alias is untouched, and so is a missing config" {
  _fake_gh_with_stacks
  _gh_aliases '    pm: pr merge'
  _gh pr view 5
  _assert_forwarded_verbatim pr view 5
  rm -f "$TMP/gh-config/config.yml"
  _gh co 5
  _assert_forwarded_verbatim co 5
}

@test "alias: with no config.yml at all, every call passes" {
  _fake_gh_with_stacks
  [ ! -e "$TMP/gh-config" ]
  _gh pr view 5
  _assert_forwarded_verbatim pr view 5
  _gh co 5
  _assert_forwarded_verbatim co 5
  mkdir -p "$TMP/gh-config"
  _gh pr view 5
  _assert_forwarded_verbatim pr view 5
}

@test "alias: an expansion that is a merge is refused, naming the expansion and the plain command" {
  _fake_gh_with_stacks
  _gh_aliases '    pm: pr merge'
  _gh pm 46 -R o/r
  _assert_refused "alias pm"
  [[ "$gh_output" == *"pr merge"* && "$gh_output" == *"gh pr merge <number> -R <owner>/<repo>"* ]]
  [[ "$gh_output" == *"GitHub web UI"* ]]
  _gh_aliases "    sm: 'stack merge'"
  _gh sm 7
  _assert_refused "alias sm"
}

@test "alias: the call's own arguments are read with the expansion for merge" {
  _fake_gh_with_stacks
  _gh_aliases '    p: pr' '    s: stack'
  _gh p merge 5 -R o/r
  _assert_refused "alias p"
  _gh s merge 7
  _assert_refused "alias s"
}

@test "alias: a shell alias, a placeholder, an expansion naming api, and quoting are refused" {
  _fake_gh_with_stacks
  _gh_aliases "    sh: '!gh repo list'"
  _gh sh
  _assert_refused "alias sh"
  _gh_aliases '    v: pr view $1'
  _gh v 5
  _assert_refused "alias v"
  _gh_aliases '    a: api'
  _gh a -X PUT repos/o/r/pulls/5/merge
  _assert_refused "alias a"
  _gh_aliases '    q: pr mer""ge'
  _gh q 5
  _assert_refused "alias q"
}

@test "alias: gh's config directory is GH_CONFIG_DIR, then XDG_CONFIG_HOME/gh, then HOME/.config/gh" {
  _fake_gh_with_stacks
  mkdir -p "$TMP/xdg/gh" "$TMP/home/.config/gh"
  printf '%s\n' 'aliases:' '    pm: pr merge' >"$TMP/xdg/gh/config.yml"
  printf '%s\n' 'aliases:' '    hm: pr merge' >"$TMP/home/.config/gh/config.yml"
  GH_CONFIG_DIR='' XDG_CONFIG_HOME="$TMP/xdg" HOME="$TMP/home" _gh pm 5
  _assert_refused "alias pm"
  GH_CONFIG_DIR='' XDG_CONFIG_HOME='' HOME="$TMP/home" _gh hm 5
  _assert_refused "alias hm"
}

@test "alias: a config that cannot be read, or whose aliases are not a block, is refused" {
  _fake_gh_with_stacks
  _gh_aliases '    co: pr checkout'
  chmod 000 "$TMP/gh-config/config.yml"
  _gh co 5
  _assert_refused "cannot read"
  chmod 600 "$TMP/gh-config/config.yml"
  printf '%s\n' 'aliases: {co: pr checkout}' >"$TMP/gh-config/config.yml"
  _gh co 5
  _assert_refused "cannot read"
  printf '%s\n' 'aliases: {}' >"$TMP/gh-config/config.yml"
  _gh co 5
  _assert_forwarded_verbatim co 5
}

@test "alias: an alias is found after root flags, as gh finds it" {
  _fake_gh_with_stacks
  _gh_aliases '    pm: pr merge' '    co: pr checkout'
  _gh -R o/r pm 46
  _assert_refused "alias pm"
  _gh --repo=o/r pm 46
  _assert_refused "alias pm"
  _gh --repo o/r pm 46
  _assert_refused "alias pm"
  _gh -R o/r co 5
  _assert_forwarded_verbatim -R o/r co 5
  _gh -R o/r pr view 5
  _assert_forwarded_verbatim -R o/r pr view 5
}

@test "alias: a multi-word key is found under its parent command, bare or quoted, and after flags" {
  _fake_gh_with_stacks
  _gh_aliases '    pr mm: pr merge' "    'stack sm': stack merge" '    "pr ck": pr checkout'
  _gh pr mm 46 -R o/r
  _assert_refused "alias pr mm"
  _gh pr -R o/r mm 46
  _assert_refused "alias pr mm"
  _gh -R o/r pr mm 46
  _assert_refused "alias pr mm"
  _gh stack sm 7
  _assert_refused "alias stack sm"
  _gh pr ck 5
  _assert_forwarded_verbatim pr ck 5
  _gh pr view 5
  _assert_forwarded_verbatim pr view 5
  _gh stack view
  _assert_forwarded_verbatim stack view
}

@test "alias: a config that cannot be read refuses a call that opens with root flags, and passes one that is only flags" {
  _fake_gh_with_stacks
  _gh_aliases '    pm: pr merge'
  chmod 000 "$TMP/gh-config/config.yml"
  _gh -R o/r pm 46
  _assert_refused "cannot read"
  _gh --version
  _assert_forwarded_verbatim --version
}

@test "gh wrapper is executable" {
  [ -x "$WRAPPER" ]
}

@test "gh wrapper uses bash" {
  head -1 "$WRAPPER" | grep -q "bash"
}
