#!/usr/bin/env bats
# Tests for the gh wrapper's PR freeze: no pull request or PR stack may be
# opened on a repository listed in the freeze file.
#
# Run: bats tests/gh-wrapper-pr-freeze.bats

WRAPPER="$BATS_TEST_DIRNAME/../stow/gh/dot-local/bin/gh"

# A fake real gh that records that it ran and echoes its stdin, sits right
# behind the wrapper at the front of PATH, so the wrapper's PATH walk stops
# there before the host's own gh; and the two checkouts whose remotes the
# wrapper reads. Built once and shared: no test writes to them, and the
# fake gh only touches the marker in its own BATS_TEST_TMPDIR.
setup_file() {
  local d=$BATS_FILE_TMPDIR
  mkdir -p "$d/alias" "$d/real"
  ln -s "$WRAPPER" "$d/alias/gh"
  printf '%s\n' '#!/usr/bin/env bash' 'touch "${FAKE_GH_MARKER:?}"' 'echo "fake real gh"' '[ -t 0 ] || cat' >"$d/real/gh"
  chmod 555 "$d/real/gh"
  git init -q "$d/fork-clone"
  git -C "$d/fork-clone" remote add origin https://github.com/brettdavies/qmd.git
  git -C "$d/fork-clone" remote add upstream git@github.com:tobi/qmd.git
  git init -q "$d/other-clone"
  git -C "$d/other-clone" remote add origin https://github.com/brettdavies/dotfiles.git
}

# GH_PR_FREEZE_FILE keeps the host's freeze file out of the run, and GH_CONFIG_DIR
# the host's gh aliases.
setup() {
  FORK="$BATS_FILE_TMPDIR/fork-clone"
  OTHER="$BATS_FILE_TMPDIR/other-clone"
  export FAKE_GH_MARKER="$BATS_TEST_TMPDIR/fake-gh-ran"
  export PATH="$BATS_FILE_TMPDIR/alias:$BATS_FILE_TMPDIR/real:$PATH"
  unset GH_REPO CLAUDECODE
  export GH_PR_FREEZE_FILE="$BATS_TEST_TMPDIR/freeze.txt"
  printf '%s\n' '# frozen upstreams' 'tobi/qmd  # vetted on the fork first' '# someone/else' >"$GH_PR_FREEZE_FILE"
  export GH_CONFIG_DIR="$BATS_TEST_TMPDIR/gh-config"
}

# Writes gh's config.yml with the alias lines given.
gh_aliases() {
  mkdir -p "$GH_CONFIG_DIR"
  printf '%s\n' 'version: "1"' 'aliases:' "$@" 'editor: vim' >"$GH_CONFIG_DIR/config.yml"
}

# Runs the wrapper from checkout $1 with the remaining args.
gh_in() {
  local dir=$1
  shift
  cd "$dir" && gh "$@" </dev/null
}

blocked() {
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Blocked:"*"PR freeze"* ]]
  [ ! -e "$FAKE_GH_MARKER" ]
}

passed() {
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 0 ]
  [ -e "$FAKE_GH_MARKER" ]
}

# ---------------------------------------------------------------------------
# Blocked: pull requests aimed at a frozen repo
# ---------------------------------------------------------------------------

@test "unqualified pr create in a checkout with a frozen remote is blocked" {
  run gh_in "$FORK" pr create --title t --body-file /tmp/b.md
  blocked
}

@test "pr create -R frozen from an unrelated checkout is blocked" {
  run gh_in "$OTHER" pr create -R tobi/qmd --title t
  blocked
}

@test "pr create --repo=frozen is blocked" {
  run gh_in "$OTHER" pr create --repo=tobi/qmd --title t
  blocked
}

@test "pr create --repo with a host prefix and mixed case is blocked" {
  run gh_in "$OTHER" pr create --repo github.com/Tobi/QMD --title t
  blocked
}

@test "GH_REPO=frozen pr create is blocked" {
  run env GH_REPO=tobi/qmd gh pr create --title t </dev/null
  blocked
}

@test "pr create -R=frozen is blocked" {
  run gh_in "$OTHER" pr create -R=tobi/qmd --title t
  blocked
}

@test "pr -R frozen create is blocked" {
  run gh_in "$OTHER" pr -R tobi/qmd create --title t
  blocked
}

@test "pr --repo=frozen create is blocked" {
  run gh_in "$OTHER" pr --repo=tobi/qmd create --title t
  blocked
}

@test "-R frozen pr create is blocked" {
  run gh_in "$OTHER" -R tobi/qmd pr create --title t
  blocked
}

@test "--help before pr create on a frozen repo passes, since gh only prints help" {
  run gh_in "$OTHER" --help pr create -R tobi/qmd
  passed
}

@test "pr -dt --help create on a frozen repo is blocked, since -t takes --help as the title" {
  run gh_in "$OTHER" pr -dt --help create -R tobi/qmd
  blocked
}

@test "pr create -f is a boolean, so a -R after it still names the target" {
  run gh_in "$OTHER" pr create -f -R tobi/qmd
  blocked
  run gh_in "$OTHER" pr create -f --repo tobi/qmd
  blocked
  run gh_in "$OTHER" pr create -f --repo=tobi/qmd
  blocked
}

@test "pr create booleans bundled before -R still name the target" {
  local flags
  for flags in -fR -dR -fdR -wR; do
    run gh_in "$OTHER" pr create "$flags" tobi/qmd
    blocked
  done
  run gh_in "$OTHER" pr create -fRtobi/qmd
  blocked
}

@test "pr new, gh's alias of pr create, on a frozen repo is blocked" {
  run gh_in "$OTHER" pr new -R tobi/qmd --title t
  blocked
  run gh_in "$OTHER" pr -R tobi/qmd new --title t
  blocked
  run gh_in "$FORK" pr new --title t
  blocked
}

@test "pr create --attach takes the next argument as its value, so it hides no -R" {
  run gh_in "$OTHER" pr create -R tobi/qmd --attach --repo=brettdavies/qmd --title t
  blocked
  run gh_in "$OTHER" pr create -R tobi/qmd --attach -Rbrettdavies/qmd --title t
  blocked
}

@test "root flags before api do not hide a POST to a frozen repo's pulls" {
  run gh_in "$OTHER" -X POST api repos/tobi/qmd/pulls -f title=t -f head=a -f base=main
  blocked
}

@test "unqualified stack submit in a checkout with a frozen remote is blocked" {
  run gh_in "$FORK" stack submit --auto
  blocked
}

@test "unqualified stack link in a checkout with a frozen remote is blocked" {
  run gh_in "$FORK" stack link --base main stack/a stack/b
  blocked
}

@test "flags before stack or its subcommand do not hide stack submit or stack link" {
  run gh_in "$FORK" -R tobi/qmd stack submit --auto
  blocked
  run gh_in "$FORK" -R brettdavies/qmd stack link --base main stack/a stack/b
  blocked
  run gh_in "$FORK" stack -R brettdavies/qmd submit --auto
  blocked
}

@test "stack submit and stack link through gh extension exec, ext exec, or extensions exec are blocked" {
  local word
  for word in extension ext extensions; do
    run gh_in "$FORK" "$word" exec stack submit --auto
    blocked
    run gh_in "$FORK" "$word" exec stack link --base main stack/a stack/b
    blocked
  done
}

@test "stack submit with -R fork is still blocked, since gh-stack ignores -R" {
  run gh_in "$FORK" stack submit -R brettdavies/qmd
  blocked
}

@test "api POST to a frozen repo's pulls is blocked" {
  run gh_in "$OTHER" api -X POST repos/tobi/qmd/pulls -f title=t -f head=a -f base=main
  blocked
}

@test "api with fields (implicit POST) to a frozen repo's pulls is blocked" {
  run gh_in "$OTHER" api /repos/tobi/qmd/pulls -f title=t -f head=a -f base=main
  blocked
}

@test "api graphql createPullRequest in a field is blocked" {
  run gh_in "$OTHER" api graphql -f query='mutation { createPullRequest(input: {}) { pullRequest { url } } }'
  blocked
}

@test "api graphql createPullRequest on stdin is blocked" {
  run bash -c 'cd "$1" && printf "%s" "{\"query\": \"mutation { createPullRequest(input: {}) { clientMutationId } }\"}" | gh api graphql --input -' _ "$OTHER"
  blocked
}

@test "api graphql createPullRequest in -F query=@FILE is blocked" {
  printf '%s\n' 'mutation { createPullRequest(input: {}) { pullRequest { url } } }' >"$BATS_TEST_TMPDIR/m.graphql"
  run gh_in "$OTHER" api graphql -F "query=@$BATS_TEST_TMPDIR/m.graphql"
  blocked
}

# One read of stdin serves both checks: the freeze check finds no createPullRequest
# and hands the buffered text on, so the merge check must still see the mutation.
@test "api graphql mergePullRequest on stdin is refused while a freeze holds" {
  export CLAUDECODE=1
  run bash -c 'cd "$1" && printf "%s" "{\"query\": \"mutation { mergePullRequest(input: {}) { clientMutationId } }\"}" | gh api graphql --input -' _ "$OTHER"
  echo "status=$status"
  echo "output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Blocked:"*"gh api"* ]]
  [[ "$output" != *"PR freeze"* ]]
  [ ! -e "$FAKE_GH_MARKER" ]
}

@test "an alias that expands to pr create or pr new on a frozen repo is blocked" {
  gh_aliases '    pc: pr create' '    pn: pr new' '    p: pr'
  run gh_in "$OTHER" pc -R tobi/qmd --title t
  blocked
  run gh_in "$OTHER" -R tobi/qmd pc --title t
  blocked
  run gh_in "$OTHER" p create -R tobi/qmd --title t
  blocked
  run gh_in "$FORK" pc --title t
  blocked
  run gh_in "$FORK" pn --title t
  blocked
}

@test "an alias that expands to stack submit or stack link, directly or through extension exec, is blocked in a checkout with a frozen remote" {
  gh_aliases '    ss: stack submit' '    sl: stack link' '    xs: extension exec stack submit'
  run gh_in "$FORK" ss --auto
  blocked
  run gh_in "$FORK" sl --base main stack/a stack/b
  blocked
  run gh_in "$FORK" xs --auto
  blocked
}

# gh drops a key's or an expansion's words from the first one that opens with #,
# and YAML folds a more-indented line into the value above it.
@test "an alias's comment or folded line does not hide pr create on a frozen repo" {
  gh_aliases '    p: pr  # shorthand'
  run gh_in "$FORK" p create --title t
  blocked
  gh_aliases '    pc: "pr create # -R brettdavies/qmd"'
  run gh_in "$FORK" pc --title t
  blocked
  gh_aliases '    pc: pr' '        create'
  run gh_in "$OTHER" pc -R tobi/qmd --title t
  blocked
  gh_aliases '    pc:  # note' '        pr create'
  run gh_in "$OTHER" pc -R tobi/qmd --title t
  blocked
  gh_aliases "    'p # x': pr create"
  run gh_in "$OTHER" p -R tobi/qmd --title t
  blocked
  gh_aliases '    pc: pr create' $'    ic:\t-R brettdavies/qmd'
  run gh_in "$FORK" pc --title t
  blocked
}

@test "every alias key the call matches is checked, so a key gh ignores hides no pr create" {
  gh_aliases '    pr: issue list' '    pr pc: pr create'
  run gh_in "$OTHER" pr pc -R tobi/qmd --title t
  blocked
}

# ---------------------------------------------------------------------------
# Passed: the fork, reads, comments, and repos the list does not name
# ---------------------------------------------------------------------------

@test "pr create -R fork in a checkout with a frozen remote passes" {
  run gh_in "$FORK" pr create -R brettdavies/qmd --base main --title t --draft
  passed
}

@test "pr create -f -R fork in a checkout with a frozen remote passes" {
  run gh_in "$FORK" pr create -f -R brettdavies/qmd
  passed
  run gh_in "$FORK" pr create -dR brettdavies/qmd
  passed
}

@test "GH_REPO=fork stack submit in a checkout with a frozen remote passes" {
  run bash -c 'cd "$1" && GH_REPO=brettdavies/qmd gh stack submit --auto </dev/null' _ "$FORK"
  passed
}

@test "other stack subcommands in a checkout with a frozen remote pass, directly and through ext exec" {
  run gh_in "$FORK" stack view --short
  passed
  rm -f "$FAKE_GH_MARKER"
  run gh_in "$FORK" ext exec stack view --short
  passed
}

@test "an alias whose expansion opens no pull request on a frozen repo passes in a frozen checkout" {
  gh_aliases '    co: pr checkout' '    pc: pr create'
  run gh_in "$FORK" co 5
  passed
  rm -f "$FAKE_GH_MARKER"
  run gh_in "$FORK" pc -R brettdavies/qmd --title t
  passed
}

@test "unqualified pr create in a checkout with no frozen remote passes" {
  run gh_in "$OTHER" pr create --title t
  passed
}

@test "reads and comments on a frozen repo pass" {
  run gh_in "$FORK" pr view 983 -R tobi/qmd --json state
  passed
  rm -f "$FAKE_GH_MARKER"
  run gh_in "$FORK" issue comment 952 -R tobi/qmd --body-file /tmp/c.md
  passed
  rm -f "$FAKE_GH_MARKER"
  run gh_in "$FORK" pr comment 983 -R tobi/qmd --body-file /tmp/c.md
  passed
}

@test "api GET on a frozen repo's pulls passes" {
  run gh_in "$OTHER" api repos/tobi/qmd/pulls --jq '.[].number'
  passed
  rm -f "$FAKE_GH_MARKER"
  run gh_in "$OTHER" api -X GET repos/tobi/qmd/pulls -f state=open
  passed
}

@test "api POST to a PR's review comments on a frozen repo passes" {
  run gh_in "$OTHER" api repos/tobi/qmd/pulls/983/comments -f body=x
  passed
}

@test "api graphql query without createPullRequest passes stdin through" {
  run bash -c 'cd "$1" && printf "%s" "{\"query\": \"{ viewer { login } }\"}" | gh api graphql --input -' _ "$OTHER"
  passed
  [[ "$output" == *"viewer { login }"* ]]
}

@test "a repo named only in a comment line is not frozen" {
  run gh_in "$OTHER" pr create -R someone/else --title t
  passed
}

@test "an empty freeze file freezes nothing" {
  printf '# nothing frozen\n' >"$GH_PR_FREEZE_FILE"
  run gh_in "$FORK" pr create -R tobi/qmd --title t
  passed
}

@test "a missing freeze file freezes nothing" {
  rm -f "$GH_PR_FREEZE_FILE"
  run gh_in "$FORK" pr create -R tobi/qmd --title t
  passed
}
