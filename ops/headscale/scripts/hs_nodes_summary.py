#!/usr/bin/env python3
"""Normalize `headscale nodes list -o json` into a bounded, secret-free summary.

Verified schema differences (tested against live v0.29.9 and v0.30.0-beta.1):
  - 0.29 prints JSON `null` when zero nodes exist (NOT `[]`), and omits falsy fields
    such as `online: false` and empty `tags` (Go protojson/json omitempty behavior).
    Node fields: id (int), name (hostname), given_name, ip_addresses, expiry
    (object {"seconds":..., "nanos":...} or null/absent), user (object or string),
    tags (only when tagged).
  - 0.30 prints `[]` when empty; fields are camelCase: id (string!), hostname/name,
    addresses, connectedToControl, expiry (RFC3339 string or null), expired (bool),
    owner (object with name/user/tags).
  - Never pass raw `nodes list -o json` to an LLM: it contains machine_key/node_key
    (0.29) and machineKey/nodeKey/discoKey (0.30). This script drops all key material
    and (by default) IP addresses, and caps listed names at --max-names.
"""

from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime, timezone
from typing import Any


def _to_iso_expiry(val: Any) -> str | None:
    if val is None or val == "":
        return None
    if isinstance(val, dict):
        secs = val.get("seconds")
        if secs is None:
            return None
        dt = datetime.fromtimestamp(int(secs), tz=timezone.utc)
        return dt.isoformat().replace("+00:00", "Z")
    if isinstance(val, (int, float)):
        dt = datetime.fromtimestamp(val, tz=timezone.utc)
        return dt.isoformat().replace("+00:00", "Z")
    if isinstance(val, str):
        try:
            dt = datetime.fromisoformat(val.replace("Z", "+00:00"))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            return dt.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
        except ValueError:
            return val  # Unknown format: pass through string rather than inventing a time
    return None


def _owner_label(n: dict[str, Any]) -> str | None:
    u = n.get("user", n.get("owner"))
    if isinstance(u, dict):
        for k in ("name", "username", "email", "id"):
            if u.get(k) is not None:
                return str(u[k])
        inner = u.get("user")
        if isinstance(inner, dict):
            for k in ("name", "username", "email"):
                if inner.get(k) is not None:
                    return str(inner[k])
        tags = u.get("tags")
        if isinstance(tags, list) and tags:
            return f"tag:{tags[0]}" if not str(tags[0]).startswith("tag:") else str(tags[0])
        return None
    if u is not None:
        return str(u)
    return None


def summarize_nodes(raw: Any, now: datetime | None = None, max_names: int = 50, include_addresses: bool = False) -> dict[str, Any]:
    now = now or datetime.now(timezone.utc)
    if raw is None:
        items: list[Any] = []
    elif isinstance(raw, list):
        items = raw
    elif isinstance(raw, dict) and isinstance(raw.get("nodes"), list):
        items = raw["nodes"]
    else:
        raise ValueError(f"unexpected nodes list JSON shape: {type(raw).__name__}")

    items = [x for x in items if isinstance(x, dict)]
    schema = "unknown"
    if items:
        schema = "0.30" if ("connectedToControl" in items[0] or "addresses" in items[0] or "owner" in items[0]) else "0.29"

    online_n = tagged_n = untagged_n = expired_flag_n = no_expiry_n = 0
    names: list[str] = []
    tags_seen: set[str] = set()
    norm_nodes: list[dict[str, Any]] = []

    for n in items:
        name = str(n.get("hostname") or n.get("name") or n.get("given_name") or "<unnamed>")
        if "connectedToControl" in n:
            online = bool(n.get("connectedToControl"))
        else:
            online = bool(n.get("online", False))

        tags = n.get("tags")
        if tags is None and isinstance(n.get("owner"), dict):
            tags = n["owner"].get("tags")
        tags_list = sorted(str(t) for t in tags) if isinstance(tags, list) else []
        is_tagged = bool(tags_list)

        exp_iso = _to_iso_expiry(n.get("expiry"))
        has_exp = exp_iso is not None
        expired_bool = bool(n["expired"]) if isinstance(n.get("expired"), bool) else False

        if online:
            online_n += 1
        if is_tagged:
            tagged_n += 1
        else:
            untagged_n += 1
        if expired_bool:
            expired_flag_n += 1
        if not has_exp:
            no_expiry_n += 1
        for t in tags_list:
            tags_seen.add(t)
        names.append(name)

        entry: dict[str, Any] = {
            "id": str(n.get("id")),
            "name": name,
            "online": online,
            "tagged": is_tagged,
            "tags": tags_list,
            "expiry": exp_iso,
            "has_expiry": has_exp,
        }
        if "expired" in n:
            entry["expired_flag"] = expired_bool
        addr = n.get("addresses") or n.get("ip_addresses") or []
        if isinstance(addr, list):
            entry["address_count"] = len(addr)
            if include_addresses:
                entry["addresses"] = [str(a) for a in addr]
        norm_nodes.append(entry)

    names.sort()
    norm_nodes.sort(key=lambda e: (e["name"], e["id"]))
    return {
        "schema_detected": schema,
        "total_nodes": len(items),
        "online_nodes": online_n,
        "tagged_nodes": tagged_n,
        "untagged_nodes": untagged_n,
        "expired_flag_nodes": expired_flag_n,
        "nodes_without_expiry": no_expiry_n,
        "distinct_tags": sorted(tags_seen),
        "names_truncated": max(0, len(names) - max_names),
        "names": names[:max_names],
        "nodes": norm_nodes[:max_names] if max_names > 0 else [],
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Summarize headscale nodes list -o json without leaking key material")
    ap.add_argument("--input", help="Read JSON from file instead of stdin")
    ap.add_argument("--max-names", type=int, default=50)
    ap.add_argument("--include-addresses", action="store_true", help="Include overlay IPs (omit for LLM contexts unless needed)")
    args = ap.parse_args(argv)

    try:
        text = open(args.input, encoding="utf-8").read() if args.input else sys.stdin.read()
        raw = json.loads(text) if text.strip() else []
        out = summarize_nodes(raw, max_names=max(0, args.max_names), include_addresses=args.include_addresses)
    except (OSError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}))
        return 2
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
