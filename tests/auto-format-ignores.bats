#!/usr/bin/env bats
# The markdownlint config's `ignores` globs gate the whole auto-format hook.
#
# markdownlint-cli2 applies them itself, so step 3 always honored them. The
# prose wrapper and table aligner take a path and rewrite it, so an ignored
# file was still reformatted by steps 1 and 2. That reflowed the shared
# solutions repo and re-wrapped generated artifacts whose emitting tool owns
# their line breaks.

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_COMMON_DIR

  REPO_SRC="$BATS_TEST_DIRNAME/.."
  HOOK="$REPO_SRC/stow/claude/dot-claude/auto-format.sh"

  # The hook reads every config through yq, so without it `md_ignored()` returns
  # early and nothing here is being exercised. CI installs it (see
  # .github/actions/setup-yq); skip rather than report a false green elsewhere.
  command -v yq >/dev/null 2>&1 || skip "yq not installed"

  # Deliberately NOT under /tmp: the hook skips a scratch-path file outside a git
  # work tree before any formatting step, so a /tmp sandbox makes every
  # assertion here pass without the hook doing anything. TMPDIR is cleared for
  # the same reason.
  unset TMPDIR
  _sandbox_root="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles-tests"
  mkdir -p "$_sandbox_root"
  TMP=$(mktemp -d "$_sandbox_root/auto-format.XXXXXX")

  # A sandbox HOME so the hook resolves its helpers and global config here.
  export HOME="$TMP/home"
  mkdir -p "$HOME/.claude"
  cp "$REPO_SRC/stow/claude/dot-claude/md-wrap.py" "$HOME/.claude/md-wrap.py"
  cp "$REPO_SRC"/stow/claude/dot-claude/md_wrap_*.py "$HOME/.claude/"
  chmod +x "$HOME/.claude/md-wrap.py"
  cp "$REPO_SRC/stow/claude/dot-markdownlint-cli2.yaml" "$HOME/.markdownlint-cli2.yaml"

  export CLAUDE_PROJECT_DIR="$TMP/project"
  mkdir -p "$CLAUDE_PROJECT_DIR/docs/solutions"
}

teardown() {
  # setup skips before TMP is set when a tool is missing.
  if [ -n "${TMP:-}" ]; then
    rm -rf "$TMP"
  fi
}

LONG='This is a deliberately long prose line that runs past one hundred and twenty characters so any wrapper reaching it would split the line in two.'

# write_md PATH: a heading plus one over-length prose line.
write_md() {
  printf '# Heading\n\n%s\n' "$LONG" >"$CLAUDE_PROJECT_DIR/$1"
}

# run_hook PATH: feed the hook a PostToolUse payload for that file.
run_hook() {
  jq -n --arg f "$CLAUDE_PROJECT_DIR/$1" '{tool_input: {file_path: $f}}' \
    | bash "$HOOK" >/dev/null 2>&1 || true
}

line_count() {
  wc -l <"$CLAUDE_PROJECT_DIR/$1" | tr -d ' '
}

@test "an ignored generated artifact is left unwrapped" {
  write_md CHANGELOG.md
  run_hook CHANGELOG.md
  [ "$(line_count CHANGELOG.md)" -eq 3 ]
  grep -qF "$LONG" "$CLAUDE_PROJECT_DIR/CHANGELOG.md"
}

@test "an ignored directory is left unwrapped" {
  write_md docs/solutions/note.md
  run_hook docs/solutions/note.md
  [ "$(line_count docs/solutions/note.md)" -eq 3 ]
  grep -qF "$LONG" "$CLAUDE_PROJECT_DIR/docs/solutions/note.md"
}

@test "an ignored suffix glob is left unwrapped" {
  write_md bundle.min.md
  run_hook bundle.min.md
  [ "$(line_count bundle.min.md)" -eq 3 ]
}

@test "a normal file is still wrapped" {
  # The control: the gate must exclude the listed paths, not disable the hook.
  write_md README.md
  run_hook README.md
  [ "$(line_count README.md)" -gt 3 ]
}

@test "a repo-local ignores list is honored too" {
  printf 'ignores:\n  - "vendored/**"\n' >"$CLAUDE_PROJECT_DIR/.markdownlint-cli2.yaml"
  mkdir -p "$CLAUDE_PROJECT_DIR/vendored"
  write_md vendored/upstream.md
  run_hook vendored/upstream.md
  [ "$(line_count vendored/upstream.md)" -eq 3 ]
}

# An Edit or MultiEdit is wrapped only where it wrote text. The hook runs after
# the tool, so the file already holds each new_string; every other block keeps
# the wrapping it was committed with, however far it is from a greedy fill.

BAD=$'Untouched paragraph that someone wrapped by hand\nwell short of the width, so a greedy fill\nwould join it into one line.'
BAD_JOINED='Untouched paragraph that someone wrapped by hand well short of the width, so a greedy fill would join it into one line.'
PHRASE='is a replacement phrase long enough to push the paragraph holding it past the width of one hundred and twenty'
ALPHA="Alpha $PHRASE here."
BETA="Beta $PHRASE too, in the second block."

# doc_setup BODY...: README.md holding each BODY as a paragraph under a heading,
# and a markdownlint stub so the hook's last step leaves the file as wrapped.
doc_setup() {
  DOC="$CLAUDE_PROJECT_DIR/README.md"
  local body
  printf '# Heading\n' >"$DOC"
  for body in "$@"; do
    printf '\n%s\n' "$body" >>"$DOC"
  done
  cp "$DOC" "$TMP/before.md"
  mkdir -p "$TMP/stubs"
  printf '#!/bin/sh\nexit 0\n' >"$TMP/stubs/markdownlint-cli2"
  chmod +x "$TMP/stubs/markdownlint-cli2"
}

# edit_payload NEW_STRING [REPLACE_ALL]
edit_payload() {
  jq -n --arg f "$DOC" --arg ns "$1" --argjson all "${2:-false}" \
    '{tool_name: "Edit", tool_input: {file_path: $f, old_string: "old text", new_string: $ns, replace_all: $all}}'
}

# run_edit_hook: the payload on stdin goes to the hook.
run_edit_hook() {
  PATH="$TMP/stubs:$PATH" bash "$HOOK" >/dev/null 2>&1 || true
}

max_line_length() {
  awk '{ if (length > max) max = length } END { print max + 0 }' "$DOC"
}

@test "an Edit leaves a badly wrapped paragraph it did not touch as written" {
  doc_setup "$BAD" 'Edited sentence.'
  edit_payload 'Edited sentence.' | run_edit_hook
  diff -u "$TMP/before.md" "$DOC"
}

@test "an Edit wraps the new text that runs past the width and spares the paragraph above" {
  doc_setup "$BAD" "$LONG"
  edit_payload "$LONG" | run_edit_hook
  [ "$(sed -n 3,5p "$DOC")" = "$BAD" ]
  [ "$(max_line_length)" -le 120 ]
  [ "$(tail -n +7 "$DOC" | tr '\n' ' ')" = "$LONG " ]
}

@test "an Edit opening with a blank line does not reach the paragraph above it" {
  doc_setup "$BAD" 'New paragraph.'
  edit_payload $'\n\nNew paragraph.' | run_edit_hook
  diff -u "$TMP/before.md" "$DOC"
}

@test "an Edit with replace_all wraps every block holding the new text and no other" {
  doc_setup "$ALPHA" "$BAD" "$BETA"
  edit_payload "$PHRASE" true | run_edit_hook
  [ "$(max_line_length)" -le 120 ]
  [ "$(grep -cxF "$ALPHA" "$DOC")" -eq 0 ]
  [ "$(grep -cxF "$BETA" "$DOC")" -eq 0 ]
  [ "$(grep -cxF 'would join it into one line.' "$DOC")" -eq 1 ]
  [ "$(grep -cF "$BAD_JOINED" "$DOC")" -eq 0 ]
}

@test "a MultiEdit wraps the blocks each of its edits wrote and no other" {
  doc_setup "First $PHRASE here." "$BAD" "Second $PHRASE too." "$BAD"
  jq -n --arg f "$DOC" --arg a "First $PHRASE here." --arg b "Second $PHRASE too." \
    '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: [
      {old_string: "one", new_string: $a}, {old_string: "two", new_string: $b}]}}' | run_edit_hook
  [ "$(max_line_length)" -le 120 ]
  [ "$(grep -cxF 'would join it into one line.' "$DOC")" -eq 2 ]
  [ "$(grep -cF "$BAD_JOINED" "$DOC")" -eq 0 ]
}

@test "a Write wraps the whole file" {
  doc_setup "$BAD" "$LONG"
  jq -n --arg f "$DOC" --rawfile c "$DOC" \
    '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}' | run_edit_hook
  [ "$(grep -cxF "$BAD_JOINED" "$DOC")" -eq 1 ]
  [ "$(max_line_length)" -le 120 ]
}

@test "an Edit that deleted text wraps nothing" {
  doc_setup "$BAD" "$LONG"
  edit_payload '' | run_edit_hook
  diff -u "$TMP/before.md" "$DOC"
}

@test "an Edit whose new text the file no longer holds wraps nothing" {
  doc_setup "$BAD" "$LONG"
  edit_payload 'Text that is not in the file.' | run_edit_hook
  diff -u "$TMP/before.md" "$DOC"
}

@test "an Edit whose new text the file holds twice wraps nothing unless replace_all is set" {
  doc_setup "$ALPHA" "$BAD" "$BETA"
  edit_payload "$PHRASE" | run_edit_hook
  diff -u "$TMP/before.md" "$DOC"
}

@test "a MultiEdit wraps the entry it can place and skips one the file holds twice and one it lacks" {
  doc_setup "$ALPHA" "$BAD" "$BETA"
  jq -n --arg f "$DOC" --arg a "$ALPHA" --arg b "$PHRASE" --arg c 'Text that is not in the file.' \
    '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: [
      {old_string: "one", new_string: $a}, {old_string: "two", new_string: $b},
      {old_string: "three", new_string: $c}]}}' | run_edit_hook
  [ "$(grep -cxF "$ALPHA" "$DOC")" -eq 0 ]
  [ "$(grep -cxF "$BETA" "$DOC")" -eq 1 ]
  [ "$(grep -cxF "$BAD_JOINED" "$DOC")" -eq 0 ]
  [ "$(grep -cxF 'would join it into one line.' "$DOC")" -eq 1 ]
}

@test "a MultiEdit entry with its own replace_all wraps every copy of its new text" {
  doc_setup "$ALPHA" "$BAD" "$BETA"
  jq -n --arg f "$DOC" --arg a "$PHRASE" \
    '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: [
      {old_string: "one", new_string: $a, replace_all: true}]}}' | run_edit_hook
  [ "$(grep -cxF "$ALPHA" "$DOC")" -eq 0 ]
  [ "$(grep -cxF "$BETA" "$DOC")" -eq 0 ]
  [ "$(grep -cxF 'would join it into one line.' "$DOC")" -eq 1 ]
}

@test "a replace_all Edit over thousands of copies still wraps the block it wrote" {
  doc_setup "$LONG"
  awk 'BEGIN { for (i = 0; i < 800; i++) { s = "a"; for (j = 1; j < 25; j++) s = s " a"; print ""; print s } }' >>"$DOC"
  edit_payload a true | run_edit_hook
  [ "$(max_line_length)" -le 120 ]
}
