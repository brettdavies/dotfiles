#!/usr/bin/env python3
"""Tests for md-align-tables.py.

md-align-tables.py imports wcwidth, so run this with that dependency available:

    uv run --no-project --with wcwidth python3 -B stow/claude/dot-claude/test_md_align_tables.py

Without it the module cannot load, so every case skips rather than fails; a bare
`python3 -B` run proves nothing. tests/md-align-tables.bats supplies wcwidth
through uv.
"""

from __future__ import annotations

import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
SCRIPT_PATH = SCRIPT_DIR / "md-align-tables.py"

try:
    spec = importlib.util.spec_from_file_location("md_align", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["md_align"] = mod
    spec.loader.exec_module(mod)
    IMPORT_ERROR: str | None = None
except ImportError as err:  # wcwidth absent
    mod = None  # type: ignore[assignment]
    IMPORT_ERROR = str(err)


def align(text: str, style: str = "aligned") -> str:
    """Run the script's own pipeline over `text` and return the result."""
    return "".join(mod.process(text.splitlines(keepends=True), style))


def md060_errors(text: str) -> int:
    """Count MD060 errors markdownlint reports for `text`, fixable ones included.

    The config enables MD060 alone at its default style, any, and the run starts
    in the temporary directory, so no config in the caller's working directory
    applies. Under `fix: true`, which the global and this repo's configs set,
    markdownlint-cli2 rewrites the file and reports only what it could not fix.
    """
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "t.md"
        path.write_text(text)
        config = Path(tmp) / ".markdownlint-cli2.yaml"
        config.write_text("config:\n  default: false\n  MD060: true\n")
        proc = subprocess.run(
            [
                "markdownlint-cli2",
                "--config",
                str(config),
                "--no-globs",
                str(path),
            ],
            capture_output=True,
            text=True,
            cwd=tmp,
        )
        return (proc.stdout + proc.stderr).count("MD060")


EMOJI_BODY = (
    "| Wave step | Before | After |\n"
    "| --- | --- | --- |\n"
    "| Step 4 | ⏳ pending | ✅ done |\n"
    "| Step 5 | plain | plain |\n"
)

CJK_BODY = "| Greeting | n |\n| --- | --- |\n| 你好 | 1 |\n"

ASCII_ALIGNED = (
    "| Head | Col |\n| ---- | --- |\n| a    | b   |\n| ccc  | d   |\n"
)

NO_TABLE = "# Title\n\nProse paragraph with a | pipe that is not a table.\n\n- bullet\n"

# A YAML block scalar holding table text: realigning it would strip the indent
# that keeps those lines inside the scalar and break the frontmatter.
FRONTMATTER_TABLE = (
    "---\n"
    "notes: |\n"
    "  | a | b |\n"
    "  |---|---|\n"
    "  | longer cell | x |\n"
    "---\n"
    "\n"
    "# Title\n"
)

# Tables MD060's `any` style already accepts as compact or tight, each paired
# with markdownlint's own verdict on it, so `--style any` must leave them alone.
UNPADDED_TABLES = {
    "compact": "| Heading | Holds |\n| --- | --- |\n| `Added` | a new contract surface |\n",
    "tight": "|Heading|Holds|\n|---|---|\n|`Added`|a new contract surface|\n",
    "compact empty cell": "| a | b |\n| --- | --- |\n| | d |\n",
    "tight empty cell": "|a|b|\n|---|---|\n|c||\n",
    "compact no outer pipes": "a | b\n--- | ---\nc | d\n",
    "compact escaped pipe": "| a \\| x | b |\n| --- | --- |\n| c | d |\n",
    "compact indented": "  | a | b |\n  | --- | --- |\n  | longer cell | d |\n",
}

# Tables that pass neither, so `--style any` still aligns them.
MIXED_TABLES = {
    "compact cells, tight delimiter": "| a | b |\n|---|---|\n| longer cell | x |\n",
    "two-space empty cell": "| a | b |\n| --- | --- |\n|  | d |\n",
    "one padded row": "| a | b |\n| --- | --- |\n| c   | d |\n",
}


@unittest.skipIf(mod is None, f"wcwidth unavailable: {IMPORT_ERROR}")
class DisplayWidthTest(unittest.TestCase):
    def test_wide_chars_measure_two_columns(self):
        self.assertEqual(2, mod.display_width("⏳"))
        self.assertEqual(4, mod.display_width("你好"))

    def test_ascii_collapses_to_len(self):
        for s in ("", "a", "Head", "a b c"):
            self.assertEqual(len(s), mod.display_width(s))

    def test_control_chars_fall_back_to_codepoints(self):
        """wcswidth returns -1 here; the fallback must never narrow a cell."""
        s = "a\x07b"
        self.assertEqual(len(s), mod.display_width(s))


@unittest.skipIf(mod is None, f"wcwidth unavailable: {IMPORT_ERROR}")
@unittest.skipIf(shutil.which("markdownlint-cli2") is None, "markdownlint-cli2 is unavailable")
class MD060AgreementTest(unittest.TestCase):
    """The point of the script: what it emits must satisfy the rule it exists for."""

    def test_emoji_body_cells_satisfy_md060(self):
        self.assertEqual(0, md060_errors(align(EMOJI_BODY)))

    def test_cjk_body_cells_satisfy_md060(self):
        self.assertEqual(0, md060_errors(align(CJK_BODY)))

    def test_every_row_renders_to_one_width(self):
        """Measured here, not via the script's own helper, so this fails on the
        behavior when the width function regresses rather than tracking it."""
        from wcwidth import wcswidth

        out = align(EMOJI_BODY)
        rows = [l for l in out.split("\n") if l.startswith("|")]
        widths = {wcswidth(r) for r in rows}
        self.assertEqual(
            1,
            len(widths),
            msg=f"rows disagree on rendered width {sorted(widths)}:\n{out}",
        )

    def test_tables_left_alone_under_any_already_satisfy_md060(self):
        for name, src in UNPADDED_TABLES.items():
            self.assertEqual(0, md060_errors(src), msg=f"markdownlint rejects {name!r}")

    def test_tables_aligned_under_any_fail_md060_as_written(self):
        for name, src in MIXED_TABLES.items():
            self.assertGreater(md060_errors(src), 0, msg=f"markdownlint accepts {name!r}")
            self.assertEqual(0, md060_errors(align(src, "any")), msg=name)


@unittest.skipIf(mod is None, f"wcwidth unavailable: {IMPORT_ERROR}")
class AnyStyleTest(unittest.TestCase):
    """MD060's default style accepts compact and tight tables, so they stay as written."""

    def test_compact_and_tight_tables_are_byte_identical(self):
        for name, src in UNPADDED_TABLES.items():
            doc = "# Title\n\n" + src + "\nProse after.\n"
            self.assertEqual(doc, align(doc, "any"), msg=name)

    def test_mixed_tables_are_aligned(self):
        for name, src in MIXED_TABLES.items():
            self.assertEqual(align(src), align(src, "any"), msg=name)
            self.assertNotEqual(src, align(src, "any"), msg=name)

    def test_aligned_style_still_aligns_a_compact_table(self):
        src = UNPADDED_TABLES["compact"]
        self.assertNotEqual(src, align(src, "aligned"))


@unittest.skipIf(mod is None, f"wcwidth unavailable: {IMPORT_ERROR}")
class NoRegressionTest(unittest.TestCase):
    def test_ascii_table_is_byte_identical(self):
        self.assertEqual(ASCII_ALIGNED, align(ASCII_ALIGNED))

    def test_file_without_a_table_is_byte_identical(self):
        self.assertEqual(NO_TABLE, align(NO_TABLE))

    def test_table_inside_frontmatter_is_byte_identical(self):
        self.assertEqual(FRONTMATTER_TABLE, align(FRONTMATTER_TABLE))

    def test_dashes_after_a_blank_first_line_open_no_frontmatter(self):
        body = "| a | b |\n|---|---|\n| longer cell | x |\n"
        self.assertEqual("\n---\n\n" + align(body), align("\n---\n\n" + body))

    def test_alignment_is_idempotent(self):
        for name, src in (
            ("emoji", EMOJI_BODY),
            ("cjk", CJK_BODY),
            ("ascii", ASCII_ALIGNED),
        ):
            once = align(src)
            self.assertEqual(once, align(once), msg=f"non-idempotent: {name}")


if __name__ == "__main__":
    unittest.main()
