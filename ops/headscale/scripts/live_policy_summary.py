#!/usr/bin/env python3
"""Normalize `headscale policy get -o json` and check it against a policy file.

Verified output shapes:
  - 0.29.9: prints the raw policy object directly, e.g. {"grants": []}, or null/{}
    when no policy is loaded.
  - 0.30.0-beta.1: prints an API wrapper:
      {"policy": "{\"grants\": ...}\n", "updated": null, "mode": "file", "path": "..."}
    where `policy` is a STRING (or null/empty when nothing is loaded).

Crucially distinguishes:
  - explicit {"grants": []} (deny-all, explicit policy LOADED) from
  - missing/empty/no-grants-or-acls policy (NO policy loaded = Headscale ALLOW ALL!).
Exit 0 iff a policy is loaded (and if --file given, semantically matches it).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from typing import Any

from hujson_util import canonical_bytes, parse_hujson


def extract_loaded_policy(raw_out: str) -> tuple[bool, Any]:
    data = json.loads(raw_out)
    pol: Any = None
    if isinstance(data, dict) and "policy" in data:
        inner = data.get("policy")
        if isinstance(inner, str) and inner.strip():
            pol = parse_hujson(inner)
        elif isinstance(inner, dict):
            pol = inner
        else:
            pol = None
    else:
        pol = data

    if not isinstance(pol, dict) or not pol:
        return False, None
    # Loaded policy must explicitly carry grants or acls keys; a {} object in Headscale
    # compiles to allow-all (default) — flag as not-explicit-policy so humans verify.
    if "grants" not in pol and "acls" not in pol:
        return False, pol
    return True, pol


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Summarize live `headscale policy get -o json` and optionally compare to policy file")
    ap.add_argument("--file", help="Expected policy.hujson file on disk to compare semantically")
    args = ap.parse_args(argv)

    raw = sys.stdin.read()
    try:
        loaded, pol = extract_loaded_policy(raw)
    except (ValueError, json.JSONDecodeError) as exc:
        print(json.dumps({"ok": False, "loaded": False, "error": f"unparseable policy get output: {exc}"}))
        return 1

    out: dict[str, Any] = {"loaded": loaded, "explicit_rules_keys": False}
    if pol is not None:
        out["explicit_rules_keys"] = isinstance(pol, dict) and ("grants" in pol or "acls" in pol)
        out["live_policy_canonical_sha256"] = hashlib.sha256(canonical_bytes(pol)).hexdigest()
        out["live_grants_count"] = len(pol.get("grants", [])) if isinstance(pol.get("grants"), list) else 0
        out["live_acls_count"] = len(pol.get("acls", [])) if isinstance(pol.get("acls"), list) else 0

    ok = loaded
    if args.file:
        try:
            expected = parse_hujson(open(args.file, encoding="utf-8").read())
        except (OSError, ValueError) as exc:
            print(json.dumps({"ok": False, "loaded": loaded, "error": f"cannot parse expected policy file: {exc}"}))
            return 1
        out["expected_policy_canonical_sha256"] = hashlib.sha256(canonical_bytes(expected)).hexdigest()
        out["matches_file"] = loaded and pol == expected
        ok = loaded and pol == expected
    elif not loaded:
        ok = False

    # Allow explicit {} only when caller also passes --file pointing to {} (already handled by equality,
    # but never treat missing policy on server as healthy).
    out["ok"] = ok
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
