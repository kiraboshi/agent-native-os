#!/usr/bin/env python3
"""Minimal, fail-closed YAML subset parser/serializer (stdlib only).

Supports the shapes used by Headscale config.yaml: nested block mappings by
indentation, block lists of scalars, inline flow lists of scalars, quoted/unquoted
scalars (including YAML 1.1 octal integers like 0770 -> 504 so we catch unquoted
file modes), booleans, and null.

Deliberately raises UnsupportedYamlError on constructs it cannot represent with
100% fidelity (anchors/aliases, tags, block scalars, mapping items inside block
lists). Failing closed beats silently mis-parsing a production config.
Authoritative validation always uses the candidate `headscale` binary.
"""

from __future__ import annotations

import re
from typing import Any


class UnsupportedYamlError(ValueError):
    pass


_INT_DEC = re.compile(r"^-?(0|[1-9][0-9]*)$")
_INT_OCT = re.compile(r"^0[0-7]+$")
_FLOAT = re.compile(r"^-?(?:[0-9]+\.[0-9]*|[0-9]*\.[0-9]+)$")


def _strip_comment(line: str) -> str:
    in_s: str | None = None
    escape = False
    for idx, ch in enumerate(line):
        if in_s:
            if in_s == '"' and escape:
                escape = False
            elif in_s == '"' and ch == "\\":
                escape = True
            elif ch == in_s:
                in_s = None
            continue
        if ch in ('"', "'"):
            in_s = ch
            continue
        if ch == "#" and (idx == 0 or line[idx - 1] in " \t"):
            return line[:idx]
    return line


def parse_scalar(raw: str) -> Any:
    s = raw.strip()
    if s == "":
        return None
    if s == "{}":
        return {}
    if s.startswith("{"):
        raise UnsupportedYamlError(f"inline flow mappings other than {{}} not supported: {s}")
    if s.startswith("[") and s.endswith("]"):
        inner = s[1:-1].strip()
        if not inner:
            return []
        if any(q in inner for q in ("[", "]", "{", "}")):
            raise UnsupportedYamlError(f"nested flow collections not supported: {s}")
        # Split flow list on commas outside quotes.
        parts, cur, q, esc = [], [], None, False
        for ch in inner:
            if q:
                cur.append(ch)
                if q == '"' and esc:
                    esc = False
                elif q == '"' and ch == "\\":
                    esc = True
                elif ch == q:
                    q = None
            else:
                if ch in ('"', "'"):
                    q = ch
                    cur.append(ch)
                elif ch == ",":
                    parts.append("".join(cur).strip())
                    cur = []
                else:
                    cur.append(ch)
        parts.append("".join(cur).strip())
        return [parse_scalar(p) for p in parts]
    if s[0] in ("&", "*", "!"):
        raise UnsupportedYamlError(f"YAML anchors/aliases/tags not supported: {s}")
    if s.startswith('"'):
        if not s.endswith('"') or len(s) < 2:
            raise ValueError(f"unterminated double-quoted scalar: {s}")
        # YAML double-quoted escapes used in Headscale configs match common JSON escapes.
        out, i = [], 1
        while i < len(s) - 1:
            ch = s[i]
            if ch == "\\" and i + 1 < len(s) - 1:
                nxt = s[i + 1]
                mapping = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "0": "\0"}
                out.append(mapping.get(nxt, nxt))
                i += 2
            else:
                out.append(ch)
                i += 1
        return "".join(out)
    if s.startswith("'"):
        if not s.endswith("'") or len(s) < 2:
            raise ValueError(f"unterminated single-quoted scalar: {s}")
        return s[1:-1].replace("''", "'")
    if s in ("|", ">") or s.startswith(("|", ">")):
        raise UnsupportedYamlError(f"block scalar not supported: {s}")
    low = s.lower()
    if low in ("true", "yes", "on"):
        return True
    if low in ("false", "no", "off"):
        return False
    if low in ("null", "~"):
        return None
    if _INT_OCT.match(s) and len(s) > 1:
        return int(s, 8)
    if _INT_DEC.match(s):
        return int(s, 10)
    if _FLOAT.match(s):
        return float(s)
    return s


def parse_yaml(text: str) -> dict[str, Any]:
    rows: list[tuple[int, str, int]] = []
    for lineno, raw in enumerate(text.splitlines(), start=1):
        clean = _strip_comment(raw.rstrip())
        if not clean.strip() or clean.strip() in ("---", "..."):
            continue
        if "\t" in clean[: len(clean) - len(clean.lstrip())]:
            raise ValueError(f"tab used for indentation on line {lineno}")
        indent = len(clean) - len(clean.lstrip(" "))
        rows.append((indent, clean.strip(), lineno))

    if not rows:
        return {}

    root: dict[str, Any] = {}
    # Stack of (indent, container). Containers are dicts or lists.
    stack: list[tuple[int, Any]] = [(-1, root)]
    last_key_at_indent: dict[int, str] = {}

    for idx, (indent, content, lineno) in enumerate(rows):
        is_list_item = content.startswith("- ") or content == "-"
        if is_list_item:
            # YAML permits sequence dashes either deeper than the key or at the same indent.
            while len(stack) > 1 and indent < stack[-1][0]:
                stack.pop()
        else:
            while len(stack) > 1 and indent <= stack[-1][0]:
                stack.pop()
        parent = stack[-1][1]

        if is_list_item:
            if not isinstance(parent, list):
                # Convert a dict placeholder created by `key:` into a list in its parent dict.
                if isinstance(parent, dict):
                    # Find which key of grandparent points to this dict placeholder.
                    grand = stack[-2][1] if len(stack) >= 2 else None
                    found = None
                    if isinstance(grand, dict):
                        for k, v in grand.items():
                            if v is parent:
                                found = k
                                break
                    if found is not None:
                        new_list: list[Any] = []
                        grand[found] = new_list
                        stack[-1] = (stack[-1][0], new_list)
                        parent = new_list
                    else:
                        raise UnsupportedYamlError(f"list item in non-list context at line {lineno}: {content}")
            item_raw = content[1:].strip()
            if ":" in item_raw and not item_raw.startswith(('"', "'")) and re.match(r"^[^:\s]+:\s", item_raw):
                raise UnsupportedYamlError(f"mapping items inside block lists not supported (line {lineno}); use headscale check all or PyYAML")
            parent.append(parse_scalar(item_raw))
            continue

        # Mapping entry: key: value or key:
        m = re.match(r"^([^:#]+?):\s*(.*)$", content)
        if not m:
            raise UnsupportedYamlError(f"unrecognized YAML line {lineno}: {content}")
        key = m.group(1).strip()
        rest = m.group(2)
        if not isinstance(parent, dict):
            raise UnsupportedYamlError(f"mapping key inside scalar list at line {lineno}: {content}")
        if rest == "":
            # Look ahead to decide dict vs list placeholder (default dict; list conversion happens above).
            placeholder: dict[str, Any] = {}
            parent[key] = placeholder
            stack.append((indent, placeholder))
        else:
            parent[key] = parse_scalar(rest)

    return root


def dump_yaml(obj: Any, indent: int = 0) -> str:
    """Serialize dicts / lists of scalars / scalars produced by parse_yaml."""
    lines: list[str] = []
    sp = "  " * indent

    def fmt_scalar(v: Any) -> str:
        if v is None:
            return "null"
        if isinstance(v, bool):
            return "true" if v else "false"
        if isinstance(v, int):
            return str(v)
        if isinstance(v, float):
            return str(v)
        s = str(v)
        # Always quote strings to preserve leading zeros, colons, # characters, and octal intent.
        escaped = s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
        return f'"{escaped}"'

    if isinstance(obj, dict):
        for k, v in obj.items():
            key_s = str(k)
            if isinstance(v, dict):
                if not v:
                    lines.append(f"{sp}{key_s}: {{}}")
                else:
                    lines.append(f"{sp}{key_s}:")
                    lines.extend(dump_yaml(v, indent + 1).splitlines())
            elif isinstance(v, list):
                if not v:
                    lines.append(f"{sp}{key_s}: []")
                else:
                    lines.append(f"{sp}{key_s}:")
                    for item in v:
                        if isinstance(item, (dict, list)):
                            raise UnsupportedYamlError("dump_yaml only supports lists of scalars")
                        lines.append(f"{sp}- {fmt_scalar(item)}")
            else:
                lines.append(f"{sp}{key_s}: {fmt_scalar(v)}")
        return "\n".join(lines)
    raise UnsupportedYamlError("dump_yaml root must be a mapping")
