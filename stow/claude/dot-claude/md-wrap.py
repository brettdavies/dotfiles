#!/usr/bin/env python3
"""Markdown-aware line wrapper.

Reflows prose paragraphs and list items to a target line width while
preserving:
- YAML frontmatter
- Fenced code blocks
- Tables, headings, blockquotes
- HTML blocks, horizontal rules
- Blank lines (paragraph boundaries)
- Canonical blocks, every line from `<!-- canonical:begin NAME -->` through
  `<!-- canonical:end NAME -->`: other repos copy them byte for byte and check
  them for drift. A begin marker with no matching end marker passes the rest
  of the file through unchanged, as an unclosed code fence does
- Inline code spans, kept whole on one line with their bytes unchanged; a
  line break already inside a span joins as the one space CommonMark renders

`--lines` limits the reflow to the paragraphs and list items that hold a listed
line; every other line is emitted as written.
"""

import argparse
import re
import sys
from pathlib import Path

from md_wrap_fill import flush

# Patterns
HEADING_RE = re.compile(r"^#{1,6}\s")
ULIST_RE = re.compile(r"^(\s*[-*+]\s|\s*\[[ xX]\]\s)")
OLIST_RE = re.compile(r"^(\s*\d+[.)]\s)")
HRULE_RE = re.compile(r"^([-*_])\s*\1\s*\1[\s\-*_]*$")
HTML_RE = re.compile(r"^</?[a-zA-Z]")
COMMENT_RE = re.compile(r"^\s*<!--")
FENCE_OPEN_RE = re.compile(r"^(\s*)(```+|~~~+)")
LINK_DEF_RE = re.compile(r"^\[.+\]:\s")
HYPHEN_END_RE = re.compile(r"\w-$")
CANONICAL_BEGIN_RE = re.compile(r"^\s*<!--\s*canonical:begin\s+(\S+)\s*-->\s*$")
RANGE_RE = re.compile(r"(\d+)(?:-(\d+))?")

Range = tuple[int, int]


def list_indent(line: str) -> str | None:
    """If line is a list item, return the continuation indent string."""
    for pat in (ULIST_RE, OLIST_RE):
        m = pat.match(line)
        if m:
            return " " * len(m.group(1))
    return None



def parse_ranges(spec: str) -> list[Range]:
    """Parse `N[-M][,N[-M]...]` into 1-based, inclusive line ranges."""
    ranges: list[Range] = []
    for part in spec.split(","):
        m = RANGE_RE.fullmatch(part)
        if not m:
            raise argparse.ArgumentTypeError(f"cannot read line range {part!r}: expected N or N-M")
        first = int(m.group(1))
        last = int(m.group(2) or first)
        if first < 1 or last < first:
            raise argparse.ArgumentTypeError(f"bad line range {part!r}: lines count from 1 and a range runs forward")
        ranges.append((first, last))
    return ranges


def touches(ranges: list[Range], first: int, last: int) -> bool:
    """Return True if any range overlaps the lines `first` through `last`."""
    return any(lo <= last and first <= hi for lo, hi in ranges)


def add_line(buf: list[str], line: str) -> None:
    """Append `line` to the paragraph buffer.

    A line that ends inside a hyphenated word (`language-`) takes its next line
    with no space, which the paragraph join would otherwise put after the hyphen.
    """
    if buf and HYPHEN_END_RE.search(buf[-1]):
        buf[-1] += line.lstrip()
    else:
        buf.append(line)


def is_structure(line: str) -> bool:
    """Return True if the line is markdown structure (not wrappable)."""
    s = line.rstrip()
    if not s:
        return True
    if s.startswith("|") or s.startswith(">"):
        return True
    return bool(
        HEADING_RE.match(s)
        or HRULE_RE.match(s)
        or HTML_RE.match(s)
        or COMMENT_RE.match(s)
        or LINK_DEF_RE.match(s)
    )



def wrap_markdown(content: str, width: int = 120, ranges: list[Range] | None = None) -> str:
    """Wrap prose paragraphs and list items to the target width.

    With `ranges`, a paragraph or list item is rewrapped only when one of its
    lines falls in a range; the rest is emitted exactly as written.
    """
    lines = content.split("\n")
    out: list[str] = []
    buf: list[str] = []
    buf_src: list[tuple[int, str]] = []  # (line number, line as written) behind buf
    buf_indent = ""  # continuation indent for current buffer
    state = "normal"  # normal | frontmatter | code | canonical
    fence_re: re.Pattern | None = None
    canonical_end_re: re.Pattern | None = None
    at_start = True

    def drain():
        nonlocal buf_indent
        if buf:
            if ranges is None or touches(ranges, buf_src[0][0], buf_src[-1][0]):
                out.append(flush(buf, width, buf_indent))
            else:
                out.extend(written for _, written in buf_src)
        buf.clear()
        buf_src.clear()
        buf_indent = ""

    for lineno, raw in enumerate(lines, 1):
        line = raw.rstrip("\r")

        # --- frontmatter ---
        if state == "frontmatter":
            out.append(line)
            if line.strip() == "---":
                state = "normal"
                at_start = False
            continue

        # --- canonical block ---
        if state == "canonical":
            out.append(line)
            if canonical_end_re and canonical_end_re.match(line):
                state = "normal"
                canonical_end_re = None
            continue

        # --- fenced code block ---
        if state == "code":
            out.append(line)
            if fence_re and fence_re.match(line.strip()):
                state = "normal"
                fence_re = None
            continue

        # frontmatter opener (first non-empty content in file)
        if at_start and line.strip() == "---":
            drain()
            state = "frontmatter"
            out.append(line)
            continue

        at_start = False

        # canonical block opener
        m = CANONICAL_BEGIN_RE.match(line)
        if m:
            drain()
            state = "canonical"
            canonical_end_re = re.compile(
                rf"^\s*<!--\s*canonical:end\s+{re.escape(m.group(1))}\s*-->\s*$"
            )
            out.append(line)
            continue

        # code fence opener
        m = FENCE_OPEN_RE.match(line)
        if m:
            drain()
            state = "code"
            ch = m.group(2)[0]
            n = len(m.group(2))
            fence_re = re.compile(rf"^{re.escape(ch)}{{{n},}}\s*$")
            out.append(line)
            continue

        # blank line
        if not line.strip():
            drain()
            out.append(line)
            continue

        # structural markdown (tables, headings, HRs, HTML, link defs)
        if is_structure(line):
            drain()
            out.append(line)
            continue

        # list item — starts a new buffer with continuation indent
        li = list_indent(line)
        if li is not None:
            drain()
            buf_indent = li
            buf.append(line)
            buf_src.append((lineno, line))
            continue

        # indented line while accumulating a list item — continuation
        if buf and buf_indent and line[0] == " ":
            add_line(buf, line)
            buf_src.append((lineno, line))
            continue

        # indented line with no active list buffer — pass through
        # (indented code block or other structure)
        if line[0] in (" ", "\t") and not buf:
            out.append(line)
            continue

        # prose — accumulate (flush any prior list buffer first)
        if buf and buf_indent:
            drain()
            buf_indent = ""
        add_line(buf, line)
        buf_src.append((lineno, line))

    drain()
    return "\n".join(out)


def main() -> None:
    p = argparse.ArgumentParser(description="Markdown-aware prose line wrapper")
    p.add_argument("files", nargs="*", help="files to process (stdin if omitted)")
    p.add_argument("-w", "--width", type=int, default=120, help="target width (default: 120)")
    p.add_argument("-i", "--in-place", action="store_true", help="edit files in place")
    p.add_argument("--check", action="store_true", help="exit 1 if changes needed")
    p.add_argument(
        "--lines",
        type=parse_ranges,
        action="extend",
        metavar="RANGES",
        help="rewrap only the paragraphs and list items holding these 1-based lines, as N or N-M, "
        "comma-separated or repeated; every other line stays as written",
    )
    args = p.parse_args()

    if not args.files:
        content = sys.stdin.read()
        result = wrap_markdown(content, args.width, args.lines)
        if content.endswith("\n") and not result.endswith("\n"):
            result += "\n"
        sys.stdout.write(result)
        return

    rc = 0
    for fp in args.files:
        path = Path(fp)
        content = path.read_text()
        result = wrap_markdown(content, args.width, args.lines)
        if content.endswith("\n") and not result.endswith("\n"):
            result += "\n"

        if args.check:
            if content != result:
                print(f"{fp}: needs wrapping", file=sys.stderr)
                rc = 1
        elif args.in_place:
            if content != result:
                path.write_text(result)
        else:
            sys.stdout.write(result)

    sys.exit(rc)


if __name__ == "__main__":
    main()
