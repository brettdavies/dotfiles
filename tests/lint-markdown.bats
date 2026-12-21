#!/usr/bin/env bats
# Tests for scripts/lint-markdown, the shared markdownlint dispatcher.
#
# .githooks/pre-commit, .githooks/pre-push, and the ShellCheck workflow all route
# through this script, so a gap here silently weakens every gate. Each test runs
# a copy of it in a scratch repo laid out like this one: the config is a symlink
# whose target sets `fix: true`, as the canonical config does.
#
# Run: bats tests/lint-markdown.bats
# run-tests: parallel

bats_require_minimum_version 1.5.0

SCRIPT="$BATS_TEST_DIRNAME/../scripts/lint-markdown"

setup_file() {
  local template="$BATS_FILE_TMPDIR/template"
  mkdir -p "$template/scripts" "$template/stow/claude"
  cp "$SCRIPT" "$template/scripts/"
  cat >"$template/stow/claude/dot-markdownlint-cli2.yaml" <<'CONFIG'
config:
  default: true
  MD004:
    style: dash
ignores:
  - "CHANGELOG.md"
  - "docs/solutions/**"
fix: true
CONFIG
  ln -s stow/claude/dot-markdownlint-cli2.yaml "$template/.markdownlint-cli2.yaml"
  git -C "$template" init -q
  git -C "$template" add -A
}

setup() {
  ROOT="$BATS_TEST_TMPDIR/repo"
  cp -R "$BATS_FILE_TMPDIR/template" "$ROOT"
  LINT="$ROOT/scripts/lint-markdown"
  cd "$ROOT"
}

_require_markdownlint() {
  command -v markdownlint-cli2 >/dev/null 2>&1 || skip "markdownlint-cli2 not installed"
}

# _doc <path> <body>: a markdown file in the scratch repo.
_doc() {
  mkdir -p "$ROOT/$(dirname "$1")"
  printf '%s\n' "$2" >"$ROOT/$1"
}

CLEAN=$'# Title\n\n- item'
# MD004 wants dashes, and its fix rewrites the marker, so a gate that lets the
# fix run reports nothing.
FIXABLE=$'# Title\n\n* item'
# A row with a cell too many, the way a split table row looks.
SPLIT_ROW=$'# Title\n\n| a | b |\n| - | - |\n| 1 | 2 | 3 |'

_path_without_markdownlint() {
  local dir out=''
  while IFS= read -r dir; do
    [ -x "$dir/markdownlint-cli2" ] || out+="${out:+:}$dir"
  done < <(tr ':' '\n' <<<"$1")
  printf '%s' "$out"
}

@test "lint-markdown is executable" {
  [ -x "$SCRIPT" ]
}

@test "no arguments is a usage error" {
  run "$LINT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}

@test "--all rejects extra arguments" {
  _require_markdownlint
  run "$LINT" --all README.md
  [ "$status" -eq 2 ]
}

@test "without markdownlint-cli2 the gate exits 3 and names the install" {
  _require_markdownlint
  PATH=$(_path_without_markdownlint "$PATH") run "$BASH" "$LINT" --all
  [ "$status" -eq 3 ]
  [[ "$output" == *"brew install markdownlint-cli2"* ]]
}

@test "a clean file passes and the count is the files given" {
  _require_markdownlint
  _doc ok.md "$CLEAN"
  run "$LINT" ok.md
  [ "$status" -eq 0 ]
  [[ "$output" == *"lint-markdown: 1 file(s) clean"* ]]
}

@test "a fixable finding fails the gate and the file is not rewritten" {
  _require_markdownlint
  _doc bad.md "$FIXABLE"
  cp "$ROOT/bad.md" "$BATS_TEST_TMPDIR/before.md"
  run "$LINT" bad.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"bad.md:3:1 error MD004"* ]]
  cmp "$ROOT/bad.md" "$BATS_TEST_TMPDIR/before.md"
  [ -L "$ROOT/.markdownlint-cli2.yaml" ]
  git -C "$ROOT" diff --exit-code --quiet
}

@test "a split table row fails the gate" {
  _require_markdownlint
  _doc table.md "$SPLIT_ROW"
  run "$LINT" table.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"table.md:5"*"MD056"* ]]
}

@test "the ignores come from the repo's config and nowhere else" {
  _require_markdownlint
  _doc CHANGELOG.md "$FIXABLE"
  _doc docs/solutions/note.md "$FIXABLE"
  run "$LINT" CHANGELOG.md docs/solutions/note.md
  [ "$status" -eq 0 ]
  # Ignoring other paths instead makes the first two fail and the new one pass.
  sed -i.bak 's|CHANGELOG.md|drafts/**|; s|docs/solutions/\*\*|drafts-too/**|' "$ROOT/stow/claude/dot-markdownlint-cli2.yaml"
  _doc drafts/a.md "$FIXABLE"
  run "$LINT" CHANGELOG.md drafts/a.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"CHANGELOG.md:3:1 error MD004"* ]]
  [[ "$output" != *"drafts/a.md:"* ]]
}

@test "a tracked nested config's rules apply to the files under it" {
  _require_markdownlint
  mkdir -p "$ROOT/sub"
  printf 'config:\n  MD004: false\n' >"$ROOT/sub/.markdownlint-cli2.yaml"
  _doc sub/ok.md "$FIXABLE"
  _doc bad.md "$FIXABLE"
  git -C "$ROOT" add sub/.markdownlint-cli2.yaml
  run "$LINT" sub/ok.md
  [ "$status" -eq 0 ]
  run "$LINT" bad.md
  [ "$status" -eq 1 ]
}

@test "a nested config's own fix: true does not hide a finding" {
  _require_markdownlint
  mkdir -p "$ROOT/sub"
  printf 'config:\n  MD013: false\nfix: true\n' >"$ROOT/sub/.markdownlint-cli2.yaml"
  _doc sub/bad.md "$FIXABLE"
  git -C "$ROOT" add sub/.markdownlint-cli2.yaml
  run "$LINT" sub/bad.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"sub/bad.md:3:1 error MD004"* ]]
}

@test "a nested JSON config's own fix: true does not hide a finding" {
  _require_markdownlint
  mkdir -p "$ROOT/sub"
  printf '{\n  "config": { "MD013": false },\n  "fix": true\n}\n' >"$ROOT/sub/.markdownlint-cli2.jsonc"
  _doc sub/bad.md "$FIXABLE"
  git -C "$ROOT" add sub/.markdownlint-cli2.jsonc
  run "$LINT" sub/bad.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"sub/bad.md:3:1 error MD004"* ]]
}

@test "only the files named are linted, and a path that is not markdown or is gone is skipped" {
  _require_markdownlint
  _doc ok.md "$CLEAN"
  _doc bad.md "$FIXABLE"
  printf '%s\n' "$FIXABLE" >"$ROOT/notes.txt"
  run "$LINT" ok.md
  [ "$status" -eq 0 ]
  run "$LINT" notes.txt gone.md
  [ "$status" -eq 0 ]
  [[ "$output" == *"0 markdown file(s) to check"* ]]
}

@test "a name with glob characters is linted as the file it is" {
  _require_markdownlint
  # As a glob, `{a,b}.md` expands to two other names and matches nothing here, so
  # markdownlint-cli2 would skip the file and report no finding.
  _doc '{a,b}.md' "$FIXABLE"
  run "$LINT" '{a,b}.md'
  [ "$status" -eq 1 ]
  [[ "$output" == *"{a,b}.md:3:1 error MD004"* ]]
}

@test "--all lints the tracked files and not the untracked ones" {
  _require_markdownlint
  _doc ok.md "$CLEAN"
  _doc untracked.md "$FIXABLE"
  git -C "$ROOT" add ok.md
  run "$LINT" --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"lint-markdown: 1 file(s) clean"* ]]
  git -C "$ROOT" add untracked.md
  run "$LINT" --all
  [ "$status" -eq 1 ]
  [[ "$output" == *"untracked.md:3:1 error MD004"* ]]
}

@test "a file the repo encrypts with git-crypt is skipped and counted" {
  _require_markdownlint
  _doc ok.md "$CLEAN"
  _doc secret/notes.md "$SPLIT_ROW"
  printf 'secret/*.md filter=git-crypt diff=git-crypt\n' >"$ROOT/.gitattributes"
  git -C "$ROOT" add ok.md secret/notes.md .gitattributes
  run "$LINT" --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"lint-markdown: 1 file(s) clean (1 git-crypt file(s) skipped)"* ]]
  run "$LINT" secret/notes.md
  [ "$status" -eq 0 ]
  [[ "$output" == *"0 markdown file(s) to check (1 git-crypt file(s) skipped)"* ]]
  : >"$ROOT/.gitattributes"
  run "$LINT" secret/notes.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"secret/notes.md:5:"*"MD056"* ]]
}

@test "a path outside the repo is an error and never a pass" {
  _require_markdownlint
  _doc ok.md "$CLEAN"
  printf '%s\n' "$FIXABLE" >"$BATS_TEST_TMPDIR/outside.md"
  run "$LINT" ok.md "$BATS_TEST_TMPDIR/outside.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"outside"* ]]
}

@test "an absolute path into the repo is linted as its copy and the file is not rewritten" {
  _require_markdownlint
  _doc bad.md "$FIXABLE"
  cp "$ROOT/bad.md" "$BATS_TEST_TMPDIR/before.md"
  run "$LINT" "$ROOT/bad.md"
  [ "$status" -eq 1 ]
  [[ "$output" == *"bad.md:3:1 error MD004"* ]]
  cmp "$ROOT/bad.md" "$BATS_TEST_TMPDIR/before.md"
}

@test "a relative path from a subdirectory is linted, not dropped" {
  _require_markdownlint
  _doc sub/bad.md "$FIXABLE"
  cp "$ROOT/sub/bad.md" "$BATS_TEST_TMPDIR/before.md"
  cd "$ROOT/sub"
  run "$LINT" bad.md
  [ "$status" -eq 1 ]
  [[ "$output" == *"sub/bad.md:3:1 error MD004"* ]]
  cmp "$ROOT/sub/bad.md" "$BATS_TEST_TMPDIR/before.md"
}

@test "a copy of the script outside any repo checks nothing and says so" {
  _require_markdownlint
  mkdir -p "$BATS_TEST_TMPDIR/norepo/scripts"
  cp "$SCRIPT" "$BATS_TEST_TMPDIR/norepo/scripts/"
  run "$BATS_TEST_TMPDIR/norepo/scripts/lint-markdown" --all
  [ "$status" -eq 2 ]
  [[ "$output" == *"git cannot read the work tree"* ]]
}

@test "a symlinked spelling of the repo is linted as its copy and the file is not rewritten" {
  _require_markdownlint
  _doc sub/bad.md "$FIXABLE"
  cp "$ROOT/sub/bad.md" "$BATS_TEST_TMPDIR/before.md"
  ln -s "$ROOT" "$BATS_TEST_TMPDIR/link"
  run "$LINT" "$BATS_TEST_TMPDIR/link/sub/bad.md"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sub/bad.md:3:1 error MD004"* ]]
  cmp "$ROOT/sub/bad.md" "$BATS_TEST_TMPDIR/before.md"
  run "$BATS_TEST_TMPDIR/link/scripts/lint-markdown" "$ROOT/sub/bad.md"
  [ "$status" -eq 1 ]
  cmp "$ROOT/sub/bad.md" "$BATS_TEST_TMPDIR/before.md"
  cd "$BATS_TEST_TMPDIR/link/sub"
  run "$LINT" bad.md
  [ "$status" -eq 1 ]
  cmp "$ROOT/sub/bad.md" "$BATS_TEST_TMPDIR/before.md"
}

@test "--all exits 2 when git cannot list the files, and never passes on an empty list" {
  _require_markdownlint
  _doc ok.md "$CLEAN"
  printf 'not an index\n' >"$ROOT/.git/index"
  run "$LINT" --all
  [ "$status" -eq 2 ]
  [[ "$output" == *"git ls-files failed"* ]]
}
