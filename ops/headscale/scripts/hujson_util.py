#!/usr/bin/env python3
"""Pure-stdlib HuJSON (JSON + // and /* */ comments + trailing commas) helpers.

No third-party dependencies so these run on a bare Debian 13 host or inside an
isolated agent workspace. Comment stripping is string-literal aware (URLs such as
"https://example.com" inside policy strings are preserved verbatim).
"""

from __future__ import annotations

import json
from typing import Any


def strip_hujson(text: str) -> str:
    """Remove comments and trailing commas while preserving string literals."""
    no_comments: list[str] = []
    i = 0
    n = len(text)
    in_str = False
    escape = False
    while i < n:
        ch = text[i]
        if in_str:
            no_comments.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            no_comments.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            end = text.find("*/", i + 2)
            if end == -1:
                raise ValueError("unterminated /* ... */ comment in HuJSON input")
            i = end + 2
            continue
        no_comments.append(ch)
        i += 1

    compact = "".join(no_comments)
    out: list[str] = []
    i = 0
    n = len(compact)
    in_str = False
    escape = False
    while i < n:
        ch = compact[i]
        if in_str:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue
        if ch == ",":
            j = i + 1
            while j < n and compact[j] in " \t\r\n":
                j += 1
            if j < n and compact[j] in "}]":
                # Trailing comma: skip the comma itself, keep whitespace.
                i += 1
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def parse_hujson(text: str) -> Any:
    """Parse HuJSON text into Python objects. Raises ValueError on syntax errors."""
    try:
        return json.loads(strip_hujson(text))
    except json.JSONDecodeError as exc:
        raise ValueError(f"invalid HuJSON/JSON: {exc.msg} at line {exc.lineno}, column {exc.colno}") from exc


def canonical_bytes(obj: Any) -> bytes:
    """Canonical JSON bytes used for semantic equality and signing."""
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
