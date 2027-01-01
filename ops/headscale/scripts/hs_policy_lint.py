#!/usr/bin/env python3
"""Static least-privilege linter for Headscale HuJSON policy files (stdlib only).

Catches empirically verified Headscale footguns before a file ever reaches
`systemctl reload headscale` (SIGHUP) or a git commit:
  - Allow-all defaults: `{}` or omitting both `grants` and `acls` allows ALL traffic
    (verified on Headscale v0.29.9 and policy docs).
  - `policy.path: ""` (empty string) or a `{}` policy file starts Headscale HEALTHY
    (`/health` 200) with NO policy (allow-all) on BOTH 0.29.9 and 0.30.0-beta.1.
    (A nonexistent policy.path file refuses startup exit 1.)
  - `autogroup:danger-all` used in `dst` (source-only selector).
  - Unsupported policy sections (`postures` / `srcPosture`, `ipsets`/`ipSets`).
  - SSH `dst: autogroup:member` — accepted by 0.29.9 at runtime, REJECTED at startup
    by 0.30.0-beta.1 (`[ssh] invalid dst "autogroup:member"`, exit 1). Failing on it
    now prevents an upgrade-time outage.
  - Policy `tests` with `src: autogroup:member` — verified to fail resolution on
    both 0.29.9 and 0.30.0-beta.1 (`resolved to no IP addresses` / unknown user).

Always outputs JSON to stdout. Exit code: 0 clean, 1 lint errors (or warnings
with --strict-warnings), 2 unreadable/invalid HuJSON.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from typing import Any

from hujson_util import parse_hujson

_TAG_REF_RE = re.compile(r"^(tag:[a-z0-9][a-z0-9-]*)(?::[0-9*][0-9,-]*)?$")


def _as_list(v: Any) -> list[Any]:
    return v if isinstance(v, list) else []


def _collect_tags(value: Any, found: set[str]) -> None:
    if isinstance(value, str):
        # Tests use tag:port selectors like "tag:server:443" — strip port suffix.
        m = _TAG_REF_RE.match(value)
        if m:
            found.add(m.group(1))
    elif isinstance(value, list):
        for item in value:
            _collect_tags(item, found)
    elif isinstance(value, dict):
        for v in value.values():
            _collect_tags(v, found)


def lint_policy_obj(pol: Any, allow_allow_all: bool = False) -> dict[str, Any]:
    errors: list[dict[str, str]] = []
    warnings: list[dict[str, str]] = []

    def err(code: str, path: str, message: str) -> None:
        errors.append({"code": code, "path": path, "message": message})

    def warn(code: str, path: str, message: str) -> None:
        warnings.append({"code": code, "path": path, "message": message})

    if not isinstance(pol, dict):
        err("ROOT_NOT_OBJECT", "$", "Policy root must be a HuJSON object.")
        return {"ok": False, "errors": errors, "warnings": warnings}

    has_grants = isinstance(pol.get("grants"), list)
    has_acls = isinstance(pol.get("acls"), list)
    explicit_deny_all = pol.get("grants") == [] and not has_acls

    if (not has_grants and not has_acls) or pol == {}:
        if not allow_allow_all:
            err(
                "ALLOW_ALL_DEFAULT",
                "$",
                'Policy omits both "grants" and "acls" (or is {}): Headscale treats this as ALLOW ALL. '
                'Use {"grants": []} for explicit deny-all or add least-privilege grants.',
            )

    if has_acls and not has_grants:
        warn("LEGACY_ACLS_ONLY", "acls", "Using legacy acls only; prefer grants (acls get no new features).")
    elif has_acls and has_grants:
        warn("MIXED_ACLS_AND_GRANTS", "acls", "Both acls and grants present; Headscale merges them — prefer grants only.")

    for top_key in ("postures", "srcPosture"):
        if top_key in pol:
            err("UNSUPPORTED_POSTURES", top_key, f"Headscale does not support {top_key} — rules relying on it give false assurance.")
    for top_key in ("ipsets", "ipSets"):
        if top_key in pol:
            err("UNSUPPORTED_IPSETS", top_key, f"Headscale does not support {top_key} — use inline CIDRs/IPs or tags.")

    tag_owners = pol.get("tagOwners")
    owned_tags = set(tag_owners.keys()) if isinstance(tag_owners, dict) else set()
    referenced_tags: set[str] = set()

    for section in ("grants", "acls"):
        for idx, rule in enumerate(_as_list(pol.get(section))):
            p = f"{section}[{idx}]"
            if not isinstance(rule, dict):
                err("RULE_NOT_OBJECT", p, "Rule must be an object.")
                continue
            src = _as_list(rule.get("src"))
            dst = _as_list(rule.get("dst"))
            _collect_tags(src, referenced_tags)
            _collect_tags(dst, referenced_tags)
            if "autogroup:danger-all" in dst:
                err("DANGER_ALL_IN_DST", f"{p}.dst", "autogroup:danger-all is source-only and cannot appear in dst.")
            if "autogroup:danger-all" in src:
                warn("DANGER_ALL_SRC", f"{p}.src", "autogroup:danger-all matches all IPs (0.0.0.0/0, ::/0) including outside tailnet.")
            if "*" in dst:
                warn("WILDCARD_DST", f"{p}.dst", '"*" in dst matches tailnet addresses (0.29+); use autogroup:internet explicitly for exit-node internet.')
            if "autogroup:self" in dst:
                warn("AUTOGROUP_SELF_PERF", f"{p}.dst", "autogroup:self compiles per-node filters and can degrade coordinator CPU on larger tailnets.")
            if "srcPosture" in rule:
                err("UNSUPPORTED_SRC_POSTURE", f"{p}.srcPosture", "srcPosture / device posture is not supported by Headscale.")
            if section == "grants" and "ip" not in rule and "app" not in rule:
                warn("GRANT_NO_IP_OR_APP", p, "Grant has neither `ip` nor `app` — check it is not a no-op.")

    for idx, rule in enumerate(_as_list(pol.get("ssh"))):
        p = f"ssh[{idx}]"
        if not isinstance(rule, dict):
            err("SSH_RULE_NOT_OBJECT", p, "SSH rule must be an object.")
            continue
        action = rule.get("action")
        src = _as_list(rule.get("src"))
        dst = _as_list(rule.get("dst"))
        users = _as_list(rule.get("users"))
        _collect_tags(src, referenced_tags)
        _collect_tags(dst, referenced_tags)
        if action not in ("accept", "check"):
            err("SSH_BAD_ACTION", f"{p}.action", f"SSH action must be accept or check, got {action!r}.")
        if "autogroup:member" in dst:
            err(
                "SSH_AUTOGROUP_MEMBER_DST",
                f"{p}.dst",
                'Headscale 0.30 refuses startup on ssh dst autogroup:member (verified exit 1); use tags, autogroup:self, or explicit users.',
            )
        if "root" in users:
            warn("SSH_ROOT_USER", f"{p}.users", "SSH rule permits root login; prefer autogroup:nonroot and per-service users.")
        if action == "accept" and ("*" in src or "autogroup:member" in src):
            warn("SSH_BROAD_ACCEPT", f"{p}.src", "Broad SSH accept rule without check mode; prefer narrower src or action=check.")

    tests = _as_list(pol.get("tests"))
    if "tests" in pol and not tests:
        warn("TESTS_EMPTY", "tests", "tests array is empty — add reachability assertions for critical allows/denies.")
    for idx, t in enumerate(tests):
        p = f"tests[{idx}]"
        if not isinstance(t, dict):
            err("TEST_NOT_OBJECT", p, "Test entry must be an object.")
            continue
        if t.get("src") == "autogroup:member":
            err(
                "TESTS_AUTOGROUP_MEMBER_SRC",
                f"{p}.src",
                'tests src "autogroup:member" fails resolution on both 0.29.9 and 0.30.0-beta.1; use a concrete user (e.g. alice@) or tag.',
            )
        _collect_tags(t.get("src"), referenced_tags)
        _collect_tags(t.get("accept"), referenced_tags)
        _collect_tags(t.get("deny"), referenced_tags)

    unowned = sorted(referenced_tags - owned_tags)
    for tag in unowned:
        warn(
            "TAG_NOT_IN_TAG_OWNERS",
            "tagOwners",
            f"Tag {tag} is referenced in rules but not declared in tagOwners; tag auth keys for undeclared tags fail.",
        )

    return {
        "ok": not errors,
        "errors": sorted(errors, key=lambda e: (e["path"], e["code"])),
        "warnings": sorted(warnings, key=lambda w: (w["path"], w["code"])),
        "stats": {
            "grants_count": len(_as_list(pol.get("grants"))),
            "acls_count": len(_as_list(pol.get("acls"))),
            "ssh_count": len(_as_list(pol.get("ssh"))),
            "tests_count": len(tests),
            "explicit_deny_all": explicit_deny_all,
        },
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Lint Headscale HuJSON policy file")
    ap.add_argument("policy", help="Path to policy.hujson")
    ap.add_argument("--allow-allow-all", action="store_true", help="Permit explicit allow-all defaults (lab only; never prod)")
    ap.add_argument("--strict-warnings", action="store_true", help="Exit 1 on warnings as well as errors")
    args = ap.parse_args(argv)

    try:
        raw = open(args.policy, "rb").read()
    except OSError as exc:
        print(json.dumps({"ok": False, "fatal": True, "errors": [{"code": "IO_ERROR", "path": args.policy, "message": str(exc)}]}))
        return 2

    sha = hashlib.sha256(raw).hexdigest()
    try:
        obj = parse_hujson(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        print(json.dumps({"ok": False, "fatal": True, "file_sha256": sha, "errors": [{"code": "PARSE_ERROR", "path": args.policy, "message": str(exc)}]}))
        return 2

    res = lint_policy_obj(obj, allow_allow_all=args.allow_allow_all)
    res["file_sha256"] = sha
    print(json.dumps(res, indent=2, sort_keys=True))
    if res["errors"]:
        return 1
    if args.strict_warnings and res["warnings"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
