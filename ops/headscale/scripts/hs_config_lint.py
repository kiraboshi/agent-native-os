#!/usr/bin/env python3
"""Static + binary-preflight linter for Headscale config.yaml (stdlib only).

Why this exists (all verified against real v0.29.9 and v0.30.0-beta.1 binaries):
  - `policy.path: ""` (empty) or policy file `{}` in `policy.mode: file` STARTS
    HEALTHY (`/health` 200) WITH NO POLICY = ALLOW ALL on BOTH 0.29.9 and 0.30.
    (A nonexistent policy.path file refuses startup exit 1; empty path skips init load.)
  - `policy.mode: bogus` passes 0.29.9 `configtest` AND starts a live 0.29.9 server
    (policy mode validation gap #3669); 0.30 rejects with exit 78.
  - `listen_addr` omitted in 0.30 defaults to `0.0.0.0:8080` (all IPv4 + IPv6).
  - `prefixes` omitted on 0.29 fails (`no IPv4 or IPv6 prefix configured`); 0.30
    defaults to CGNAT/ULA. Non-CGNAT v4 only warns on 0.29 (rc=0) and fails 0.30.
    0.30 rejects `prefixes.v4` inside 100.115.92.0/23 (reserved for ChromeOS VMs).
  - Unquoted `unix_socket_permission: 0770` parses as integer 504: 0.30 rejects
    (`must be quoted`), 0.29 silently uses wrong mode.
  - 0.29 `configtest` CREATES/MIGRATES the SQLite DB and generates a Noise private
    key (verified: db_before=False -> db_after=True). Therefore binary preflight
    on 0.29 ONLY ever runs on a rewritten temp copy inside a fresh temp dir.
  - 0.30 `check all <file>` is pure offline file validation (no server/DB writes).
  - 0.30 removes/renames keys with strict rejection (exit 78): disable_check_updates
    -> check_updates (inverted!), grpc_* removed, tls_cert_path -> tls.cert_path,
    derp.auto_update_enabled -> derp.refresh_interval (0 disables),
    derp.server.automatically_add_embedded_derp_region -> add_region_to_map.

Always outputs JSON to stdout. Exit 0 ok, 1 lint/preflight errors, 2 IO/parse error.
"""

from __future__ import annotations

import argparse
import copy
import ipaddress
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

from hujson_util import parse_hujson
from hs_policy_lint import lint_policy_obj
from yaml_subset import UnsupportedYamlError, dump_yaml, parse_yaml

_DURATION_RE = re.compile(r"^(?:\d+(?:\.\d+)?(?:ns|us|µs|ms|s|m|h|d))+$")
_HOST_LABEL_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$")
_CGNAT = ipaddress.ip_network("100.64.0.0/10")
_CHROMEOS = ipaddress.ip_network("100.115.92.0/23")
_TS_V6 = ipaddress.ip_network("fd7a:115c:a1e0::/48")

KNOWN_TOP_KEYS_029 = {
    "acme_email", "acme_url", "auto_update", "database", "derp", "disable_check_updates",
    "dns", "grpc_allow_insecure", "grpc_listen_addr", "listen_addr", "log", "logtail",
    "metrics_listen_addr", "node", "noise", "oidc", "policy", "prefixes", "server_url",
    "taildrop", "tls_cert_path", "tls_key_path", "tls_letsencrypt_cache_dir",
    "tls_letsencrypt_challenge_type", "tls_letsencrypt_hostname", "tls_letsencrypt_listen",
    "trusted_proxies", "tuning", "unix_socket", "unix_socket_permission",
}


def _parse_duration_seconds(val: Any) -> float | None:
    if isinstance(val, bool):
        return None
    if isinstance(val, int) or isinstance(val, float):
        return None  # Bare numbers lack a unit: 0.29 silently defaults to no expiry!
    if not isinstance(val, str):
        return None
    s = val.strip()
    if s in ("0", "0s", "0m", "0h"):
        return 0.0
    if not _DURATION_RE.match(s):
        return None
    units = {"ns": 1e-9, "us": 1e-6, "µs": 1e-6, "ms": 1e-3, "s": 1.0, "m": 60.0, "h": 3600.0, "d": 86400.0}
    return sum(float(num) * units[unit] for num, unit in re.findall(r"(\d+(?:\.\d+)?)(ns|us|µs|ms|s|m|h|d)", s))


def _host_of(hostport: str) -> str:
    s = hostport.strip()
    if s.startswith("["):
        end = s.find("]")
        return s[1:end] if end != -1 else s
    return s.split(":", 1)[0]


def lint_config_obj(cfg: Any, raw_text: str, target: str, policy_base_dir: str,
                    allow_public_listen: bool = False, allow_http: bool = False,
                    allow_db_policy: bool = False, allow_postgres: bool = False) -> dict[str, Any]:
    errors: list[dict[str, str]] = []
    warnings: list[dict[str, str]] = []

    def err(code: str, path: str, message: str) -> None:
        errors.append({"code": code, "path": path, "message": message})

    def warn(code: str, path: str, message: str) -> None:
        warnings.append({"code": code, "path": path, "message": message})

    if not isinstance(cfg, dict):
        err("ROOT_NOT_MAPPING", "$", "Config root must be a YAML mapping.")
        return {"ok": False, "target": target, "errors": errors, "warnings": warnings}

    server_url = cfg.get("server_url")
    server_host = ""
    if not isinstance(server_url, str) or not server_url.strip():
        err("SERVER_URL_MISSING", "server_url", "server_url must be set to a non-empty URL.")
    else:
        parsed = urlparse(server_url.strip())
        server_host = parsed.hostname or ""
        if parsed.scheme not in ("http", "https") or not server_host:
            err("SERVER_URL_INVALID", "server_url", f"server_url must be a valid http(s) URL: {server_url!r}")
        elif parsed.scheme != "https" and not allow_http:
            err("SERVER_URL_NOT_HTTPS", "server_url", "Production server_url should be https:// (use --allow-http only for local loopback tests).")

    listen_addr = cfg.get("listen_addr")
    if listen_addr is None or not str(listen_addr).strip():
        if target == "0.30" and not allow_public_listen:
            err("LISTEN_ADDR_PUBLIC_DEFAULT", "listen_addr", 'listen_addr omitted: Headscale 0.30 defaults to "0.0.0.0:8080" on all IPv4/IPv6. Set "127.0.0.1:8080" behind a reverse proxy.')
    else:
        lh = _host_of(str(listen_addr))
        if lh in ("", "0.0.0.0", "::") and not allow_public_listen:
            err("LISTEN_ADDR_PUBLIC", "listen_addr", f"listen_addr {listen_addr!r} binds all interfaces; use 127.0.0.1:<port> behind Caddy/nginx (or --allow-public-listen).")

    metrics_addr = cfg.get("metrics_listen_addr")
    if metrics_addr is not None and str(metrics_addr).strip() != "":
        mh = _host_of(str(metrics_addr))
        if mh not in ("127.0.0.1", "::1", "localhost"):
            err("METRICS_PUBLIC_BIND", "metrics_listen_addr", f"metrics_listen_addr {metrics_addr!r} exposes /metrics and /debug off-loopback; keep loopback or empty.")

    prefixes = cfg.get("prefixes")
    if not isinstance(prefixes, dict):
        prefixes = {}
    v4 = prefixes.get("v4")
    v6 = prefixes.get("v6")
    v4_s = str(v4).strip() if v4 is not None else ""
    v6_s = str(v6).strip() if v6 is not None else ""
    if not v4_s and not v6_s:
        err("MISSING_PREFIXES", "prefixes", "At least one of prefixes.v4 or prefixes.v6 must be set (0.29 refuses to start without one).")
    if v4_s:
        try:
            net4 = ipaddress.ip_network(v4_s, strict=False)
            if net4.version != 4 or not net4.subnet_of(_CGNAT):
                err("PREFIX_V4_OUTSIDE_CGNAT", "prefixes.v4", f"prefixes.v4 {v4_s} outside 100.64.0.0/10: 0.29 only warns (clients break in subtle ways); 0.30 refuses startup.")
            elif target == "0.30" and net4 != _CGNAT and net4.overlaps(_CHROMEOS):
                err("PREFIX_V4_CHROMEOS_RESERVED", "prefixes.v4", f"prefixes.v4 {v4_s} overlaps 100.115.92.0/23 reserved by Tailscale for ChromeOS VMs (0.30 fails startup).")
        except ValueError as exc:
            err("PREFIX_V4_INVALID", "prefixes.v4", f"Invalid IPv4 CIDR {v4_s!r}: {exc}")
    if v6_s:
        try:
            net6 = ipaddress.ip_network(v6_s, strict=False)
            if net6.version != 6 or not net6.subnet_of(_TS_V6):
                err("PREFIX_V6_OUTSIDE_ULA", "prefixes.v6", f"prefixes.v6 {v6_s} outside fd7a:115c:a1e0::/48 (Tailscale clients hardcode this ULA).")
        except ValueError as exc:
            err("PREFIX_V6_INVALID", "prefixes.v6", f"Invalid IPv6 CIDR {v6_s!r}: {exc}")

    db = cfg.get("database") if isinstance(cfg.get("database"), dict) else {}
    db_type = str(db.get("type", "sqlite"))
    if db_type in ("postgres", "postgresql") and not allow_postgres:
        err("POSTGRES_DISCOURAGED", "database.type", "Upstream marks PostgreSQL 'highly discouraged... legacy reasons'; this team standardizes on single-writer SQLite.")

    pol = cfg.get("policy") if isinstance(cfg.get("policy"), dict) else {}
    pmode = pol.get("mode")
    if pmode not in ("file", "database"):
        err("POLICY_MODE_INVALID", "policy.mode", f'policy.mode {pmode!r} is neither "file" nor "database". On 0.29 an invalid mode passes configtest and boots HEALTHY ignoring policy file = ALLOW ALL (verified, #3669).')
    elif pmode == "database" and not allow_db_policy:
        err("POLICY_MODE_DATABASE", "policy.mode", 'policy.mode "database" bypasses git PR review of policy files; team standard is policy.mode: file (override with --allow-db-policy).')
    ppath = pol.get("path")
    ppath_s = str(ppath).strip() if ppath is not None else ""
    if pmode == "file":
        if not ppath_s:
            err("POLICY_PATH_EMPTY", "policy.path", "policy.mode is file but policy.path is empty: BOTH 0.29.9 and 0.30.0-beta.1 START HEALTHY (/health 200) WITH NO POLICY ACTIVE = ALLOW ALL (verified).")
        else:
            full_ppath = ppath_s if os.path.isabs(ppath_s) else os.path.join(policy_base_dir, ppath_s)
            if not os.path.isfile(full_ppath):
                err("POLICY_FILE_MISSING", "policy.path", f"Policy file {full_ppath} does not exist: Headscale REFUSES STARTUP with exit 1 ('loading policy: open ... no such file') — preflight prevents this outage.")
            else:
                try:
                    pobj = parse_hujson(open(full_ppath, encoding="utf-8").read())
                    plint = lint_policy_obj(pobj)
                    for e in plint["errors"]:
                        err(f"POLICY:{e['code']}", f"policy.path->{e['path']}", e["message"])
                    for w in plint["warnings"]:
                        warn(f"POLICY:{w['code']}", f"policy.path->{w['path']}", w["message"])
                except (OSError, UnicodeDecodeError, ValueError) as exc:
                    err("POLICY_FILE_UNREADABLE", "policy.path", f"Cannot parse policy file {full_ppath}: {exc}")

    if "node" in cfg and isinstance(cfg["node"], dict) and "expiry" in cfg["node"]:
        ev = cfg["node"]["expiry"]
        secs = _parse_duration_seconds(ev)
        if secs is None:
            err("NODE_EXPIRY_NO_UNIT_OR_INVALID", "node.expiry", f"node.expiry {ev!r} has no valid duration unit or is a bare number. On 0.29 this logs 'failed to parse node.expiry, defaulting to no expiry' and leaves keys NEVER expiring; 0.30 fails startup. Use a string like \"4320h\" or \"180d\" (or 0 to disable).")
        elif secs > 0 and secs < 3600:
            warn("NODE_EXPIRY_SHORT", "node.expiry", f"node.expiry {ev!r} is under 1 hour — nodes will need frequent re-login.")

    # Unix socket permission octal check (verified 0.30 error: current 504, must be quoted).
    if re.search(r"(?m)^unix_socket_permission:[ \t]*0[0-7]{3}[ \t]*(?:#.*)?$", raw_text):
        err("UNQUOTED_OCTAL_PERMISSION", "unix_socket_permission", 'Quote file modes: unix_socket_permission: "0770" (unquoted 0770 parses as decimal 504; 0.30 rejects, 0.29 uses wrong mode).')
    elif isinstance(cfg.get("unix_socket_permission"), int):
        err("UNQUOTED_OCTAL_PERMISSION", "unix_socket_permission", "unix_socket_permission parsed as integer — write it as a quoted octal string like \"0770\".")

    oidc = cfg.get("oidc") if isinstance(cfg.get("oidc"), dict) else {}
    if oidc:
        cs = oidc.get("client_secret")
        if isinstance(cs, str) and cs.strip() and not cs.startswith("file:"):
            if "${CREDENTIALS_DIRECTORY}" not in cs:
                err("INLINE_OIDC_SECRET", "oidc.client_secret", "Inline oidc.client_secret puts a secret in config.yaml. Use systemd LoadCredential= and oidc.client_secret: \"file:${CREDENTIALS_DIRECTORY}/oidc_client_secret\" (0.30) or client_secret_path (0.29).")
        if target == "0.30" and "client_secret_path" in oidc:
            err("REMOVED_KEY_030", "oidc.client_secret_path", 'Removed in 0.30: use oidc.client_secret: "file:<path>" (supports ${CREDENTIALS_DIRECTORY} with systemd LoadCredential).')
        if oidc.get("only_start_if_oidc_is_available") is True:
            warn("OIDC_BLOCKS_RESTART_WHEN_IDP_DOWN", "oidc.only_start_if_oidc_is_available", "With true, an OIDC provider outage blocks Headscale startup/restart. Consider false once nodes are enrolled (trade-off: OIDC login unavailable until IdP returns).")

    # Version-specific removed/renamed keys.
    if target == "0.30":
        removed_map = {
            "disable_check_updates": "use check_updates with the OPPOSITE boolean (verified hint from 0.30 check all)",
            "grpc_listen_addr": "gRPC is removed in 0.30; remove key (close tcp/50443 in firewall too)",
            "grpc_allow_insecure": "gRPC is removed in 0.30; remove key",
            "tls_cert_path": "use tls.cert_path",
            "tls_key_path": "use tls.key_path",
            "acme_url": "moved under tls.acme",
            "acme_email": "moved under tls.acme",
            "tls_letsencrypt_hostname": "moved under tls.acme (hostname)",
            "tls_letsencrypt_cache_dir": "moved under tls.acme (cache_dir)",
            "tls_letsencrypt_challenge_type": "moved under tls.acme (challenge_type)",
            "tls_letsencrypt_listen": "moved under tls.acme (http_listen_addr)",
        }
        for k, hint in removed_map.items():
            if k in cfg:
                err("REMOVED_KEY_030", k, f"Key `{k}` removed in 0.30 strict config (stops startup exit 78): {hint}.")
        if "update_check" in cfg:
            warn("SUSPECT_KEY_030", "update_check", "Unrecognized key for Headscale 0.30 — verify with `./headscale check all config.yaml`.")
        derp = cfg.get("derp") if isinstance(cfg.get("derp"), dict) else {}
        if "auto_update_enabled" in derp:
            err("REMOVED_KEY_030", "derp.auto_update_enabled", "Removed in 0.30: use derp.refresh_interval (0 disables refresh) — verified hint from 0.30 check all.")
        if "update_frequency" in derp:
            err("REMOVED_KEY_030", "derp.update_frequency", "Removed in 0.30: use derp.refresh_interval.")
        dserver = derp.get("server") if isinstance(derp.get("server"), dict) else {}
        if "automatically_add_embedded_derp_region" in dserver:
            err("REMOVED_KEY_030", "derp.server.automatically_add_embedded_derp_region", "Removed/renamed in 0.30: use derp.server.add_region_to_map.")
        if "stun" in dserver:
            err("REMOVED_KEY_030", "derp.server.stun", "derp.server.stun.* is not a Headscale 0.30 config section (STUN is always served when embedded DERP runs; configure stun_listen_addr).")
        if target == "0.30":
            node = cfg.get("node") if isinstance(cfg.get("node"), dict) else {}
            eph = node.get("ephemeral") if isinstance(node.get("ephemeral"), dict) else {}
            ito = eph.get("inactivity_timeout")
            secs_ito = _parse_duration_seconds(ito) if ito is not None else None
            if secs_ito is not None and 0 < secs_ito <= 65:
                err("EPHEMERAL_TIMEOUT_TOO_SHORT", "node.ephemeral.inactivity_timeout", f"{ito!r} must exceed 65s (client keepalive plus margin; verified 0.30 config spec).")
            au = cfg.get("auto_update") if isinstance(cfg.get("auto_update"), dict) else {}
            if au.get("check_client_versions") is not False:
                warn("CLIENT_VERSION_FETCH_OUTBOUND", "auto_update.check_client_versions", "Defaults to true: server fetches https://pkgs.tailscale.com/stable/?mode=json at start and every 6h. Set false to prevent that outbound metadata call.")
    else:
        # 0.29 rules
        if cfg.get("check_updates") is not None:
            err("UNKNOWN_KEY_029", "check_updates", "check_updates is the 0.30 name; on 0.29 use disable_check_updates: true (0.29 ignores unknown YAML keys silently!).")
        if cfg.get("disable_check_updates") is not True:
            warn("UPDATE_CHECK_ENABLED_029", "disable_check_updates", "Not set to true: on 0.29.7+ CLI commands (including help/health/version) can hang ~30s when GitHub is unreachable (issue #3639).")
        for k in sorted(set(cfg.keys()) - KNOWN_TOP_KEYS_029):
            warn("UNKNOWN_TOP_KEY_029", k, f"Top-level key `{k}` not in known 0.29 schema — 0.29 may silently ignore typos. Verify with configtest on an isolated temp copy.")
        if cfg.get("grpc_allow_insecure") is True:
            err("GRPC_INSECURE_ENABLED", "grpc_allow_insecure", "grpc_allow_insecure: true sends gRPC admin traffic unencrypted.")
        gl = cfg.get("grpc_listen_addr")
        if isinstance(gl, str) and gl.strip():
            gh = _host_of(gl)
            if gh not in ("127.0.0.1", "::1", "localhost"):
                warn("GRPC_PUBLIC_BIND", "grpc_listen_addr", "gRPC listener bound off-loopback; keep 127.0.0.1 or use unix_socket with 0750/0770 directory perms.")

    derp = cfg.get("derp") if isinstance(cfg.get("derp"), dict) else {}
    dserver = derp.get("server") if isinstance(derp.get("server"), dict) else {}
    if dserver.get("enabled") is True:
        if not server_url or not str(server_url).startswith("https://"):
            err("DERP_HTTPS_REQUIRED", "derp.server.enabled", "Embedded DERP requires an https:// server_url (TLS termination on 443).")
        if not str(dserver.get("stun_listen_addr") or "").strip():
            err("DERP_STUN_MISSING", "derp.server.stun_listen_addr", "stun_listen_addr is required when embedded DERP is enabled (e.g. \"0.0.0.0:3478\" with UDP 3478 open).")
        if target == "0.30":
            dpk = str(dserver.get("private_key_path") or "").strip()
            npk = str(((cfg.get("noise") or {}).get("private_key_path")) or "").strip()
            if not dpk or (npk and os.path.abspath(dpk) == os.path.abspath(npk)):
                err("DERP_KEY_PATH_INVALID", "derp.server.private_key_path", "0.30 requires derp.server.private_key_path and it must differ from noise.private_key_path.")

    logtail = cfg.get("logtail") if isinstance(cfg.get("logtail"), dict) else {}
    if logtail.get("enabled") is True:
        warn("LOGTAIL_TELEMETRY_ENABLED", "logtail.enabled", "logtail.enabled=true makes clients send logs to Tailscale Inc even when coordinated by Headscale.")

    dns = cfg.get("dns") if isinstance(cfg.get("dns"), dict) else {}
    magic_dns = dns.get("magic_dns", True)
    bd = str(dns.get("base_domain") or "").strip()
    if magic_dns:
        if not bd:
            warn("DNS_BASE_DOMAIN_EMPTY", "dns.base_domain", "MagicDNS enabled with empty dns.base_domain (0.30 defaults to tailnet.internal); set an explicit FQDN without trailing dot.")
        else:
            if bd.endswith("."):
                err("DNS_TRAILING_DOT", "dns.base_domain", "dns.base_domain must be an FQDN without trailing dot.")
            if any(not _HOST_LABEL_RE.match(lbl) for lbl in bd.split(".")):
                err("DNS_BASE_DOMAIN_INVALID", "dns.base_domain", f"dns.base_domain {bd!r} contains invalid RFC1035 labels.")
            if server_host:
                if bd.lower() == server_host.lower() or server_host.lower().endswith("." + bd.lower()):
                    err("BASE_DOMAIN_SERVER_CONFLICT", "dns.base_domain", f"dns.base_domain {bd!r} is equal to or a parent of server_url host {server_host!r} — Headscale refuses startup ('server_url cannot use the same domain' / 'cannot be part of base_domain').")
        if dns.get("override_local_dns", True) is True:
            ns = dns.get("nameservers") if isinstance(dns.get("nameservers"), dict) else {}
            glob_ns = ns.get("global")
            if not isinstance(glob_ns, list) or not glob_ns:
                err("DNS_GLOBAL_NS_REQUIRED", "dns.nameservers.global", "override_local_dns is true (default) but dns.nameservers.global is empty — Headscale refuses startup ('dns.nameservers.global must be set when dns.override_local_dns is true').")

    return {
        "ok": not errors,
        "target": target,
        "errors": sorted(errors, key=lambda e: (e["path"], e["code"])),
        "warnings": sorted(warnings, key=lambda w: (w["path"], w["code"])),
    }


def binary_preflight_030(binary: str, config_path: str, timeout: int = 25) -> dict[str, Any]:
    """Run `./headscale check all <config>` — verified offline, no DB writes."""
    try:
        r = subprocess.run([binary, "check", "all", config_path], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return {"ok": False, "rc": -1, "error": f"headscale check all timed out after {timeout}s"}
    return {"ok": r.returncode == 0, "rc": r.returncode, "mode": "check-all-offline", "stdout": r.stdout[-4000:], "stderr": r.stderr[-2000:]}


def binary_preflight_029_isolated(binary: str, cfg: dict[str, Any], timeout: int = 25) -> dict[str, Any]:
    """Run 0.29 `configtest` ONLY inside a temp dir with rewritten paths.

    Verified: 0.29 configtest creates/migrates SQLite DB and writes a Noise private
    key. We therefore rewrite all state paths into a fresh TemporaryDirectory and
    assert realpath confinement before invoking the binary.
    """
    with tempfile.TemporaryDirectory(prefix="hs-029-preflight-") as td:
        td_real = os.path.realpath(td)
        work = copy.deepcopy(cfg)
        work["listen_addr"] = "127.0.0.1:0"
        work["metrics_listen_addr"] = ""
        if "grpc_listen_addr" in work:
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                gp = s.getsockname()[1]
            work["grpc_listen_addr"] = f"127.0.0.1:{gp}"
        work["unix_socket"] = os.path.join(td_real, "hs.sock")
        work.setdefault("noise", {})["private_key_path"] = os.path.join(td_real, "noise.key")
        work.setdefault("database", {}).setdefault("sqlite", {})["path"] = os.path.join(td_real, "db.sqlite")
        work["database"]["type"] = "sqlite"
        # Keep policy file read-only from its real location (configtest did not read policy, serve does).
        # Also isolate hermetic DERP so configtest never fetches remote DERP URLs if changed by future versions.
        derp_local = os.path.join(td_real, "derp-local.yaml")
        with open(derp_local, "w", encoding="utf-8") as f:
            f.write("regions:\n  999:\n    regionid: 999\n    regioncode: preflight\n    regionname: Preflight\n    nodes:\n      - name: 999a\n        regionid: 999\n        hostname: 127.0.0.1\n        ipv4: 127.0.0.1\n")
        work["derp"] = {"urls": [], "paths": [derp_local], "auto_update_enabled": False}
        work["disable_check_updates"] = True

        db_real = os.path.realpath(work["database"]["sqlite"]["path"])
        nk_real = os.path.realpath(work["noise"]["private_key_path"])
        if not db_real.startswith(td_real + os.sep) or not nk_real.startswith(td_real + os.sep):
            return {"ok": False, "error": "internal error: temp path confinement check failed"}

        cfg_tmp = os.path.join(td_real, "preflight.yaml")
        with open(cfg_tmp, "w", encoding="utf-8") as f:
            f.write(dump_yaml(work) + "\n")
        os.chmod(cfg_tmp, 0o600)
        env = dict(os.environ, HOME=td_real, XDG_CONFIG_HOME=td_real, TZ="UTC")
        try:
            r = subprocess.run([binary, "-c", cfg_tmp, "configtest"], capture_output=True, text=True, timeout=timeout, env=env, cwd=td_real)
        except subprocess.TimeoutExpired:
            return {"ok": False, "rc": -1, "error": f"0.29 configtest (isolated temp copy) timed out after {timeout}s"}
        # Ensure no writes escaped into any other path (check original DB path was not touched is caller's job).
        return {
            "ok": r.returncode == 0,
            "rc": r.returncode,
            "mode": "configtest-isolated-tempdir",
            "stdout": r.stdout[-2000:],
            "stderr": r.stderr[-3000:],
        }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Lint Headscale config.yaml (+ optional isolated binary preflight)")
    ap.add_argument("config", help="Path to config.yaml")
    ap.add_argument("--target", choices=["0.29", "0.30"], required=True, help="Target Headscale release series")
    ap.add_argument("--binary", help="Optional headscale binary for authoritative preflight (0.30: check all; 0.29: isolated temp configtest)")
    ap.add_argument("--no-preflight", action="store_true", help="Only run static lint even if --binary given")
    ap.add_argument("--strict-warnings", action="store_true")
    ap.add_argument("--allow-public-listen", action="store_true")
    ap.add_argument("--allow-http", action="store_true")
    ap.add_argument("--allow-db-policy", action="store_true")
    ap.add_argument("--allow-postgres", action="store_true")
    args = ap.parse_args(argv)

    try:
        raw_text = open(args.config, encoding="utf-8").read()
    except OSError as exc:
        print(json.dumps({"ok": False, "fatal": True, "errors": [{"code": "IO_ERROR", "path": args.config, "message": str(exc)}]}))
        return 2

    try:
        cfg = parse_yaml(raw_text)
    except (ValueError, UnsupportedYamlError) as exc:
        # Still return structured JSON; caller should run binary preflight which uses real YAML parser.
        res = {
            "ok": False,
            "fatal": False,
            "static_parse_skipped": True,
            "target": args.target,
            "errors": [{"code": "STATIC_YAML_UNSUPPORTED", "path": args.config, "message": f"{exc}. Use binary preflight (--binary) for authoritative YAML parsing."}],
            "warnings": [],
        }
        if args.binary and not args.no_preflight and args.target == "0.30":
            pre = binary_preflight_030(args.binary, os.path.abspath(args.config))
            res["binary_preflight"] = pre
            if pre["ok"]:
                res["errors"] = []
                res["ok"] = True
        print(json.dumps(res, indent=2, sort_keys=True))
        return 0 if res["ok"] else 1

    base_dir = os.path.dirname(os.path.abspath(args.config))
    res = lint_config_obj(
        cfg, raw_text, args.target, base_dir,
        allow_public_listen=args.allow_public_listen,
        allow_http=args.allow_http,
        allow_db_policy=args.allow_db_policy,
        allow_postgres=args.allow_postgres,
    )
    if args.binary and not args.no_preflight:
        cfg_path = os.path.abspath(args.config)
        if args.target == "0.30":
            pre = binary_preflight_030(args.binary, cfg_path)
        else:
            # Only run isolated preflight when static config is structurally sound enough to serialize.
            pre = binary_preflight_029_isolated(args.binary, cfg)
        res["binary_preflight"] = pre
        if not pre["ok"]:
            res["errors"].append({"code": "BINARY_PREFLIGHT_FAILED", "path": args.config, "message": f"{pre.get('mode', 'preflight')} failed (rc={pre.get('rc')}) — see binary_preflight stderr tail."})
    res["ok"] = not res["errors"] and (not args.strict_warnings or not res["warnings"])
    print(json.dumps(res, indent=2, sort_keys=True))
    return 0 if res["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
