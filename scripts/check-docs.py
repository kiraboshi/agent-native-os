#!/usr/bin/env python3
"""Structural documentation check for agent-native-os.

Checks (see docs/DOCUMENTATION.md "Executable Check"):
  * OKF front matter on every maintained Markdown file (type, title, description, tags, status);
  * last_verified where the document describes implementation;
  * ADR index rows, status agreement, numbering, headings;
  * relative Markdown links and library references (doc:, decision:, plan:, evaluation:);
  * no absolute /Users/ or /home/ paths.

Usage: python3 scripts/check-docs.py [--root DIR] [--quiet]
Exit status 0 when clean, 1 when problems are found.
"""
from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

TYPES = {
    "constitution", "policy", "architecture", "adr", "reference", "guide", "onboarding",
    "diagram", "spec", "plan", "research", "note", "evaluation", "evidence", "archive", "presentation",
}
STATUSES = {"current", "proposed", "draft", "accepted", "superseded", "deprecated", "historical", "evidence"}
REQUIRED = ["type", "title", "description", "tags", "status"]
SKIP_DIRS = {".git", "vendor", "node_modules", "cells", "hosts", "runtime", "_build", ".tmp"}
IMPLEMENTATION_TYPES = {"reference", "guide", "onboarding", "diagram", "architecture", "policy", "constitution", "spec", "adr"}
# Library references are repo-root-relative (whole-repo registration, ADR-0006):
# doc:<path>, decision:<path>, plan:<path>, evaluation:<path>.
LIBRARY_KINDS = {"doc", "decision", "plan", "evaluation"}
ABSOLUTE_PATH_RE = re.compile(r"(?<![\w.~/:*])(?:/Users/|/home/)[A-Za-z0-9_][A-Za-z0-9_.-]*")
LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
LIBREF_RE = re.compile(r"\b(doc|decision|plan|evaluation):([A-Za-z0-9_./-]+)")


def iter_markdown(root: Path):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("result-"))
        for name in sorted(filenames):
            if name.endswith(".md"):
                yield Path(dirpath) / name


def parse_front_matter(text: str):
    """Minimal YAML front matter reader: top-level scalar keys and simple lists."""
    if not text.startswith("---\n"):
        return None, text, 0
    end = text.find("\n---\n", 4)
    if end == -1:
        return None, text, 0
    block = text[4:end]
    fields: dict[str, object] = {}
    lines = block.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        if not line.strip() or line.startswith("#"):
            i += 1
            continue
        if line[0] in " \t-":
            i += 1
            continue
        m = re.match(r"^([A-Za-z_][\w-]*):\s*(.*)$", line)
        if not m:
            i += 1
            continue
        key, value = m.group(1), m.group(2).strip()
        if value in ("", "|", ">"):
            items = []
            j = i + 1
            while j < len(lines) and (lines[j].startswith(" ") or lines[j].startswith("\t") or lines[j].startswith("- ")):
                s = lines[j].strip()
                if s.startswith("- "):
                    items.append(s[2:].strip().strip("\"'"))
                j += 1
            fields[key] = items if items else ""
            i = j
            continue
        if value.startswith("[") and value.endswith("]"):
            inner = value[1:-1].strip()
            fields[key] = [x.strip().strip("\"'") for x in inner.split(",")] if inner else []
        else:
            fields[key] = value.strip("\"'")
        i += 1
    body = text[end + 5:]
    return fields, body, end


def strip_code(text: str) -> str:
    """Remove fenced code blocks and inline code spans."""
    out, in_fence = [], False
    for line in text.split("\n"):
        if line.strip().startswith(("```", "~~~")):
            in_fence = not in_fence
            continue
        if not in_fence:
            out.append(re.sub(r"`[^`]*`", "", line))
    return "\n".join(out)


def library_target(root: Path, kind: str, ident: str):
    return root / (ident + ".md")


def check(root: Path):
    problems: list[str] = []
    docs = list(iter_markdown(root))
    info = {}
    for path in docs:
        rel = path.relative_to(root).as_posix()
        text = path.read_text(encoding="utf-8", errors="replace")
        fm, body, _ = parse_front_matter(text)
        info[rel] = (fm, body)
        if fm is None:
            problems.append(f"{rel}: missing OKF front matter")
            continue
        for key in REQUIRED:
            if key not in fm or fm[key] in ("", []):
                problems.append(f"{rel}: front matter missing '{key}'")
        t = fm.get("type")
        if isinstance(t, str) and t and t not in TYPES:
            problems.append(f"{rel}: unknown type '{t}'")
        s = fm.get("status")
        if isinstance(s, str) and s and s not in STATUSES:
            problems.append(f"{rel}: unknown status '{s}'")
        describes_impl = rel.startswith(("docs/reference/", "docs/onboarding/")) or s == "current" or t in IMPLEMENTATION_TYPES
        if describes_impl and "last_verified" not in fm and t != "adr" and t != "constitution":
            problems.append(f"{rel}: describes implementation but has no last_verified")
        if "last_verified" in fm and not re.match(r"^\d{4}-\d{2}-\d{2}", str(fm["last_verified"])):
            problems.append(f"{rel}: last_verified is not a YYYY-MM-DD date")

        cleaned = strip_code(body)
        # absolute paths
        in_fence = False
        for lineno, line in enumerate(body.split("\n"), 1):
            if line.strip().startswith(("```", "~~~")):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            m = ABSOLUTE_PATH_RE.search(line)
            illustrative = "{" in line or "\"" in line
            if m and "vms/agent-native-os" not in line and not illustrative:
                problems.append(f"{rel}:{lineno}: absolute path {m.group(0)!r}")
                break
        # relative links
        for lineno, line in enumerate(cleaned.split("\n"), 1):
            for m in LINK_RE.finditer(line):
                target = m.group(1)
                if re.match(r"^[a-z][a-z0-9+.-]*:", target) or target.startswith("#"):
                    continue
                target = target.split("#", 1)[0]
                if not target:
                    continue
                resolved = (path.parent / target).resolve()
                if not resolved.exists():
                    problems.append(f"{rel}: broken link '{m.group(1)}'")
            # library references outside front matter
            for m in LIBREF_RE.finditer(line):
                kind, ident = m.group(1), m.group(2).rstrip(".,;)")
                if kind in LIBRARY_KINDS and (root / "docs").exists():
                    if not library_target(root, kind, ident).exists():
                        problems.append(f"{rel}: unresolved library reference '{kind}:{ident}' (paths are repo-root-relative)")

        # library references in front matter (the knowledge service reads them there)
        for m in LIBREF_RE.finditer(text[:len(text) - len(body)]):
            kind, ident = m.group(1), m.group(2).rstrip(".,;)")
            if kind in LIBRARY_KINDS and (root / "docs").exists():
                if not library_target(root, kind, ident).exists():
                    problems.append(f"{rel}: unresolved library reference '{kind}:{ident}' in front matter (paths are repo-root-relative)")

    # ADR index and numbering
    adr_dir = root / "docs" / "adr"
    index = adr_dir / "README.md"
    if adr_dir.is_dir():
        adr_files = sorted(p for p in adr_dir.glob("*.md") if p.name != "README.md")
        numbers = {}
        for p in adr_files:
            m = re.match(r"^(\d{4})-[a-z0-9-]+\.md$", p.name)
            if not m:
                problems.append(f"{p.relative_to(root)}: ADR file name is not NNNN-short-title.md")
                continue
            num = m.group(1)
            if num in numbers:
                problems.append(f"{p.relative_to(root)}: duplicate ADR number {num}")
            numbers[num] = p
            fm, body = info.get(p.relative_to(root).as_posix(), (None, ""))
            first = body.lstrip("\n").split("\n", 1)[0] if body else ""
            if not first.startswith(f"# ADR-{num}"):
                problems.append(f"{p.relative_to(root)}: heading must start '# ADR-{num}'")
            if fm and fm.get("type") != "adr":
                problems.append(f"{p.relative_to(root)}: type must be 'adr'")
        if numbers:
            nums = sorted(int(n) for n in numbers)
            expected = list(range(1, nums[-1] + 1))
            for n in expected:
                if n not in nums:
                    problems.append(f"docs/adr: missing ADR number {n:04d}")
        rows = {}
        if index.exists():
            fm, body = info.get(index.relative_to(root).as_posix(), (None, ""))
            for line in strip_code(body).split("\n"):
                m = re.match(r"^\|\s*\[(\d{4})\]\((\d{4}-[a-z0-9-]+\.md)\)\s*\|\s*(.*?)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|", line)
                if m:
                    rows[m.group(1)] = (m.group(2), m.group(4).strip().lower())
            for num, p in numbers.items():
                if num not in rows:
                    problems.append(f"docs/adr/README.md: ADR-{num} has no index row")
                    continue
                target, row_status = rows[num]
                if target != p.name:
                    problems.append(f"docs/adr/README.md: ADR-{num} row links {target}, file is {p.name}")
                fm, _ = info.get(p.relative_to(root).as_posix(), (None, ""))
                file_status = str((fm or {}).get("status", "")).lower()
                if row_status != file_status:
                    problems.append(f"docs/adr/README.md: ADR-{num} row status '{row_status}' != file status '{file_status}'")
            for num in rows:
                if num not in numbers:
                    problems.append(f"docs/adr/README.md: row ADR-{num} has no file")
        else:
            problems.append("docs/adr/README.md: missing")
    return problems, len(docs)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", default=str(Path(__file__).resolve().parent.parent))
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args(argv)
    root = Path(args.root).resolve()
    problems, count = check(root)
    if problems:
        for p in problems:
            print(p)
        print(f"\n{len(problems)} problem(s) in {count} Markdown files", file=sys.stderr)
        return 1
    if not args.quiet:
        print(f"docs check ok: {count} Markdown files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
