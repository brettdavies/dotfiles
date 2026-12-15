#!/usr/bin/env bats
# Runs md-wrap's Python unit tests (stow/claude/dot-claude/test_md_wrap.py) and
# drives md-wrap.py through its command line.
#
# Run: bats tests/md-wrap.bats
#
# The markdown auto-format hook pipes every edited markdown file through
# md-wrap.py and discards its errors, so a regression there shows up only as
# quietly wrong reflow. A suite here puts those unit tests behind
# scripts/run-tests, which CI, pre-push, and pre-commit all run.

DOT_CLAUDE="$BATS_TEST_DIRNAME/../stow/claude/dot-claude"
TESTS="$DOT_CLAUDE/test_md_wrap.py"
MD_WRAP="$DOT_CLAUDE/md-wrap.py"

@test "md-wrap unit tests pass" {
  run python3 -B "$TESTS"
  if [ "$status" -ne 0 ]; then
    echo "$output"
    return 1
  fi
}

@test "md-wrap joins a line ending in a hyphenated word to the next with no space" {
  run python3 -B "$MD_WRAP" -w 120 <<< $'This line ends in a hyphenated language-\nconfusion word here.'
  [ "$status" -eq 0 ]
  [ "$output" = "This line ends in a hyphenated language-confusion word here." ]
}

@test "md-wrap joins a hyphenated word across a list item's continuation line with no space" {
  run python3 -B "$MD_WRAP" -w 120 <<< $'- an item ending in language-\n  confusion word'
  [ "$status" -eq 0 ]
  [ "$output" = "- an item ending in language-confusion word" ]
}

@test "md-wrap keeps the space after a standalone hyphen and the break after a hard line break" {
  run python3 -B "$MD_WRAP" -w 120 <<< $'a dash used as punctuation -\nthen the rest'
  [ "$status" -eq 0 ]
  [ "$output" = "a dash used as punctuation - then the rest" ]

  run python3 -B "$MD_WRAP" -w 120 <<< $'ends in language-  \nconfusion starts a new line'
  [ "$status" -eq 0 ]
  [ "$output" = $'ends in language-  \nconfusion starts a new line' ]
}

@test "md-wrap leaves every line from a canonical begin marker through its end marker unchanged" {
  cat > "$BATS_TEST_TMPDIR/in.md" <<'MD'
Intro line one
intro line two joins.

<!-- canonical:begin demo -->

Block paragraph line one
block paragraph line two stays split.

- bullet with a continuation
  that stays split

<!-- canonical:repo-begin region -->

None. A repo states its rule here
on two short lines.

<!-- canonical:repo-end -->

<!-- canonical:end demo -->

Outro line one
outro line two joins.
MD
  cat > "$BATS_TEST_TMPDIR/want.md" <<'MD'
Intro line one intro line two joins.

<!-- canonical:begin demo -->

Block paragraph line one
block paragraph line two stays split.

- bullet with a continuation
  that stays split

<!-- canonical:repo-begin region -->

None. A repo states its rule here
on two short lines.

<!-- canonical:repo-end -->

<!-- canonical:end demo -->

Outro line one outro line two joins.
MD
  run python3 -B "$MD_WRAP" -w 120 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" > "$BATS_TEST_TMPDIR/got.md"
  diff -u "$BATS_TEST_TMPDIR/want.md" "$BATS_TEST_TMPDIR/got.md"
}

@test "md-wrap leaves everything after a canonical begin marker unchanged when no matching end marker follows" {
  cat > "$BATS_TEST_TMPDIR/in.md" <<'MD'
Before line one
before line two joins.

<!-- canonical:begin demo -->

Block line one
block line two stays split.

<!-- canonical:end other -->

Tail line one
tail line two stays split.
MD
  cat > "$BATS_TEST_TMPDIR/want.md" <<'MD'
Before line one before line two joins.

<!-- canonical:begin demo -->

Block line one
block line two stays split.

<!-- canonical:end other -->

Tail line one
tail line two stays split.
MD
  run python3 -B "$MD_WRAP" -w 120 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" > "$BATS_TEST_TMPDIR/got.md"
  diff -u "$BATS_TEST_TMPDIR/want.md" "$BATS_TEST_TMPDIR/got.md"
}

@test "md-wrap never ends a wrapped line on a suspended hyphen, so a second run changes nothing" {
  printf '%s\n' 'The analysis covers both the short- and long-term effects of the change.' > "$BATS_TEST_TMPDIR/in.md"
  python3 -B "$MD_WRAP" -w 36 < "$BATS_TEST_TMPDIR/in.md" > "$BATS_TEST_TMPDIR/once.md"
  python3 -B "$MD_WRAP" -w 36 < "$BATS_TEST_TMPDIR/once.md" > "$BATS_TEST_TMPDIR/twice.md"
  grep -qF 'short- and' "$BATS_TEST_TMPDIR/once.md"
  diff -u "$BATS_TEST_TMPDIR/once.md" "$BATS_TEST_TMPDIR/twice.md"
}
