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

# --lines limits wrapping to the blocks that hold a listed line. Lines are
# 1-based; every other line stays byte for byte.
write_three_paragraphs() {
  cat > "$BATS_TEST_TMPDIR/in.md" <<'MD'
First paragraph wrapped by hand
and left short of the width.

Second paragraph wrapped by hand
and also left short of the width.

Third paragraph wrapped by hand
and again left short of the width.
MD
}

@test "md-wrap --lines rewraps only the paragraph holding a listed line" {
  write_three_paragraphs
  run python3 -B "$MD_WRAP" -w 120 --lines 5 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  [ "$output" = $'First paragraph wrapped by hand\nand left short of the width.\n\nSecond paragraph wrapped by hand and also left short of the width.\n\nThird paragraph wrapped by hand\nand again left short of the width.' ]
}

@test "md-wrap --lines takes a comma list and a repeated option alike" {
  write_three_paragraphs
  want=$'First paragraph wrapped by hand and left short of the width.\n\nSecond paragraph wrapped by hand\nand also left short of the width.\n\nThird paragraph wrapped by hand and again left short of the width.'
  run python3 -B "$MD_WRAP" -w 120 --lines 1-2,7 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  run python3 -B "$MD_WRAP" -w 120 --lines 1 --lines 8 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
}

@test "md-wrap --lines expands a listed line to its whole list item and no further" {
  printf '%s\n' '- first item wrapped by hand' '  and left short of the width' '- second item wrapped by hand' '  and also left short' > "$BATS_TEST_TMPDIR/in.md"
  run python3 -B "$MD_WRAP" -w 120 --lines 2 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  [ "$output" = $'- first item wrapped by hand and left short of the width\n- second item wrapped by hand\n  and also left short' ]
}

@test "md-wrap --lines leaves a hyphen-split line in an unlisted paragraph as written" {
  printf '%s\n' 'Untouched paragraph ending in language-' 'confusion stays split.' '' 'Listed paragraph wrapped' 'by hand.' > "$BATS_TEST_TMPDIR/in.md"
  run python3 -B "$MD_WRAP" -w 120 --lines 4 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  [ "$output" = $'Untouched paragraph ending in language-\nconfusion stays split.\n\nListed paragraph wrapped by hand.' ]
}

@test "md-wrap --lines on a line outside every paragraph changes nothing" {
  printf '%s\n' '# Heading' '' 'Paragraph wrapped' 'by hand.' > "$BATS_TEST_TMPDIR/in.md"
  run python3 -B "$MD_WRAP" -w 120 --lines 1-2 < "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  [ "$output" = $'# Heading\n\nParagraph wrapped\nby hand.' ]
}

@test "md-wrap --lines edits a file in place and --check reports only the listed blocks" {
  write_three_paragraphs
  run python3 -B "$MD_WRAP" -w 120 --check --lines 3 "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 0 ]
  run python3 -B "$MD_WRAP" -w 120 --check --lines 4 "$BATS_TEST_TMPDIR/in.md"
  [ "$status" -eq 1 ]
  python3 -B "$MD_WRAP" -w 120 -i --lines 4 "$BATS_TEST_TMPDIR/in.md"
  [ "$(sed -n 4p "$BATS_TEST_TMPDIR/in.md")" = 'Second paragraph wrapped by hand and also left short of the width.' ]
  [ "$(wc -l < "$BATS_TEST_TMPDIR/in.md")" -eq 7 ]
}

@test "md-wrap --lines refuses a range it cannot read" {
  run python3 -B "$MD_WRAP" -w 120 --lines 1 <<< 'text'
  [ "$status" -eq 0 ]
  for spec in 0 5-3 abc 1- -2 '' '1,,2' ٣; do
    run python3 -B "$MD_WRAP" -w 120 --lines "$spec" <<< 'text'
    [ "$status" -eq 2 ] || { echo "spec '$spec' exited $status"; return 1; }
  done
}

@test "md-wrap --lines names which mistake a range makes" {
  run python3 -B "$MD_WRAP" -w 120 --lines 0 <<< 'text'
  [ "$status" -eq 2 ]
  [[ "$output" == *"count from 1"* ]]
  run python3 -B "$MD_WRAP" -w 120 --lines 5-3 <<< 'text'
  [ "$status" -eq 2 ]
  [[ "$output" == *"ends before it starts"* ]]
}

@test "md-wrap --lines keeps the CRLF ending of every line, rewrapped or not" {
  printf 'Para one\r\nwrapped short.\r\n\r\nSecond para\r\nwrapped short.\r\n' > "$BATS_TEST_TMPDIR/in.md"
  cp "$BATS_TEST_TMPDIR/in.md" "$BATS_TEST_TMPDIR/stdin.md"
  printf 'Para one\r\nwrapped short.\r\n\r\nSecond para wrapped short.\r\n' > "$BATS_TEST_TMPDIR/want.md"
  python3 -B "$MD_WRAP" -w 120 -i --lines 4 "$BATS_TEST_TMPDIR/in.md"
  cmp "$BATS_TEST_TMPDIR/want.md" "$BATS_TEST_TMPDIR/in.md"
  python3 -B "$MD_WRAP" -w 120 --lines 4 < "$BATS_TEST_TMPDIR/stdin.md" > "$BATS_TEST_TMPDIR/got.md"
  cmp "$BATS_TEST_TMPDIR/want.md" "$BATS_TEST_TMPDIR/got.md"
}
