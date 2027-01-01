"""``treasuryctl`` human operator CLI and ``treasuryd`` daemon entry point.

Security conventions (matching agent-native-os broker CLI):
* Tokens and master keys are NEVER accepted as plain command-line argument values
  that show up in ``ps`` / process listings. Use ``--token-file`` (mode 0600) or
  ``--master-key-file`` / systemd credentials.
* Commands that mint a new token write it atomically (0600) to
  ``--out-token-file`` when specified and omit the raw secret from stdout JSON.
* ``admin approve <authorization_id>`` and ``admin deny <authorization_id>`` match
  the exact strings rendered by ``@local/dsh-treasury`` tool output.
"""

from __future__ import annotations

import argparse
import http.client
import json
import os
import secrets
import socket
import stat
import sys
import tempfile
from pathlib import Path
from typing import Any

from .adapter import CustomChainAdapter, CurrencySpec
from .chain import CHAIN_SPECS, BitcoindChain
from .errors import TreasuryError
from .keystore import KeyStore, load_master_key
from .ledger import Ledger, ROOT_ACCOUNT_ID
from .server import prepare_unix_socket_path, serve_forever_blocking, start_server
from .service import TreasuryService
from .signers import HotPoolSigner

DEFAULT_SOCKET = "/run/agent-native-os/treasury/treasury.sock"
DEFAULT_DB = "/var/lib/agent-native-os/treasury/treasury.db"


# ---------------------------------------------------------------------------
# Filesystem secret helpers (atomic, mode 0600)


def write_secret_file_atomic(path: str | Path, secret_text: str, *, overwrite: bool = True) -> Path:
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    if not overwrite and p.exists():
        raise TreasuryError("file_exists", f"refusing to overwrite existing file {p}", status=409)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{p.name}.", dir=str(p.parent))
    try:
        os.fchmod(fd, 0o600)
        data = (secret_text.rstrip("\n") + "\n").encode("utf-8")
        os.write(fd, data)
        os.fsync(fd)
        os.close(fd)
        fd = -1
        os.replace(tmp_name, str(p))
        os.chmod(str(p), 0o600)
    except BaseException:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return p


def read_token_file(path: str | Path, *, allow_loose_perms: bool = False) -> str:
    p = Path(path)
    try:
        st = p.stat()
        if not allow_loose_perms and stat.S_IMODE(st.st_mode) & 0o077:
            raise TreasuryError(
                "token_file_permissions",
                f"token file {p} is group/world accessible (0{stat.S_IMODE(st.st_mode):03o}); chmod 600 it",
                status=400)
        tok = p.read_text(encoding="utf-8").strip()
    except OSError as exc:
        raise TreasuryError("token_file_unreadable", f"cannot read token file {p}: {exc.strerror}", status=400) from exc
    if not tok.startswith("tok_"):
        raise TreasuryError("token_file_invalid", f"token file {p} does not contain a tok_ token", status=400)
    return tok


# ---------------------------------------------------------------------------
# UDS / loopback HTTP client


class _UDSHTTPConnection(http.client.HTTPConnection):
    def __init__(self, uds_path: str, timeout: float = 60.0):
        super().__init__("localhost", timeout=timeout)
        self._uds_path = uds_path

    def connect(self) -> None:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(self.timeout)
        s.connect(self._uds_path)
        self.sock = s


def http_call(target: str, token: str | None, method: str, path: str,
              body: dict | None = None, timeout: float = 60.0) -> dict:
    target = target or DEFAULT_SOCKET
    if target.startswith("unix:"):
        target = target[len("unix:"):]
    payload = b""
    hdrs: dict[str, str] = {"Accept": "application/json", "Connection": "close"}
    if token:
        hdrs["Authorization"] = f"Bearer {token}"
    if body is not None or method == "POST":
        payload = json.dumps(body if body is not None else {}, separators=(",", ":")).encode("utf-8")
        hdrs["Content-Type"] = "application/json"
        hdrs["Content-Length"] = str(len(payload))
    if target.startswith("http://"):
        conn = http.client.HTTPConnection(target[len("http://"):], timeout=timeout)
    elif target.startswith("/"):
        conn = _UDSHTTPConnection(target, timeout=timeout)
    else:
        raise TreasuryError("bad_socket", f"invalid --socket target {target!r}", status=400)
    try:
        conn.request(method, path, payload if payload else None, hdrs)
        resp = conn.getresponse()
        raw = resp.read()
    except (OSError, http.client.HTTPException) as exc:
        raise TreasuryError("treasuryd_unreachable",
                            f"cannot reach treasuryd at {target}: {type(exc).__name__}", status=503) from exc
    finally:
        conn.close()
    try:
        parsed = json.loads(raw.decode("utf-8"))
    except Exception as exc:
        raise TreasuryError("bad_response", f"treasuryd returned non-JSON (HTTP {resp.status})", status=502) from exc
    if resp.status >= 400 or not parsed.get("ok"):
        err = (parsed or {}).get("error") or {}
        code = err.get("code", "http_error")
        msg = err.get("message", f"HTTP {resp.status}")
        status = resp.status if 400 <= resp.status <= 599 else 400
        raise TreasuryError(code, msg, status=status)
    res = parsed.get("result")
    if not isinstance(res, dict):
        raise TreasuryError("bad_response", "treasuryd result is not an object", status=502)
    return res


# ---------------------------------------------------------------------------
# Daemon runner


def build_service_from_args(args: argparse.Namespace) -> tuple[TreasuryService, Ledger]:
    cookie = args.rpc_cookie_file
    pw = args.rpc_password
    if args.rpc_password_file and not pw:
        pw = Path(args.rpc_password_file).read_text(encoding="utf-8").strip()
    kind = getattr(args, "chain_adapter", "bitcoin")
    # Validate adapter spec/params BEFORE reading keys or creating/opening the SQLite ledger on disk.
    spec: CurrencySpec | None = None
    if kind == "custom":
        net_spec = CHAIN_SPECS[args.network]
        spec = CurrencySpec(
            base_decimals=8, network=args.network,
            chain_rpc_name=net_spec["rpc_chain"], hrp=net_spec["hrp"],
            unit_label=getattr(args, "currency_unit_label", "sats"))
    elif kind != "bitcoin":
        raise TreasuryError("bad_chain_adapter", f"unknown chain adapter {kind!r}", status=400)

    mk = load_master_key(master_key_file=args.master_key_file,
                         credentials_dir=getattr(args, "credentials_dir", None))
    ks = KeyStore(mk)
    ledger: Ledger | None = None
    try:
        ledger = Ledger(args.db, keystore=ks, network_hrp=_network_hrp(args.network),
                        network_name=args.network, max_depth=getattr(args, "max_depth", 32))
        if kind == "bitcoin":
            chain: Any = BitcoindChain(rpc_url=args.rpc_url, rpc_host="127.0.0.1", rpc_port=args.rpc_port,
                                       rpc_user=args.rpc_user, rpc_password=pw, rpc_cookie_file=cookie,
                                       network=args.network, watch_wallet=args.watch_wallet)
        else:
            assert spec is not None
            chain = CustomChainAdapter(
                spec=spec, rpc_url=args.rpc_url, rpc_host="127.0.0.1", rpc_port=args.rpc_port,
                rpc_user=args.rpc_user, rpc_password=pw, rpc_cookie_file=cookie,
                watch_wallet=args.watch_wallet)
        signer = HotPoolSigner(ks, lambda aid, inc=True: ledger.get_account(aid, include_enc=inc))
        svc = TreasuryService(ledger=ledger, chain=chain, signer=signer,
                              max_fee_rate_sat_vb=args.max_fee_rate_sat_vb,
                              default_fee_rate_sat_vb=args.default_fee_rate_sat_vb,
                              auth_ttl_seconds=args.auth_ttl_seconds)
    except BaseException:
        if ledger is not None:
            ledger.close()
        raise
    return svc, ledger


def _network_hrp(network: str) -> str:
    return {"regtest": "bcrt", "signet": "tb", "testnet": "tb", "main": "bc"}[network]


def cmd_serve(args: argparse.Namespace) -> int:
    if not args.allow_tmp_socket and args.socket.startswith("/tmp/"):
        raise TreasuryError("bad_socket_path", "refusing /tmp socket without --allow-tmp-socket", status=500)
    svc, ledger = build_service_from_args(args)
    init_info = svc.initialize()
    if args.init_only:
        print(json.dumps({"ok": True, "result": init_info}, indent=2, sort_keys=True))
        return 0
    mode = int(str(args.socket_mode), 8)
    httpd = start_server(svc, args.socket, socket_mode=mode, socket_group=args.socket_group,
                         allow_tmp_socket=args.allow_tmp_socket)
    sys.stderr.write(f"treasuryd listening on {args.socket} (network={args.network}, pid={os.getpid()})\n")
    sys.stderr.flush()
    try:
        serve_forever_blocking(httpd)
    finally:
        ledger.close()
    return 0


def _local_offline_ledger(args: argparse.Namespace) -> Ledger:
    mk = load_master_key(master_key_file=args.master_key_file,
                         credentials_dir=getattr(args, "credentials_dir", None),
                         check_permissions=not getattr(args, "allow_loose_key_perms", False))
    return Ledger(args.db, keystore=KeyStore(mk),
                  network_hrp=_network_hrp(getattr(args, "network", "regtest")),
                  network_name=getattr(args, "network", "regtest"))


# ---------------------------------------------------------------------------
# CLI subcommands


def cmd_init(args: argparse.Namespace) -> int:
    if args.generate_master_key:
        mk_path = Path(args.generate_master_key)
        if mk_path.exists() and not args.force:
            raise TreasuryError("file_exists", f"master key file {mk_path} already exists (pass --force to replace)", status=409)
        write_secret_file_atomic(mk_path, secrets.token_hex(32), overwrite=args.force)
        args.master_key_file = str(mk_path)
    ledger = _local_offline_ledger(args)
    try:
        root = ledger.public_account(ROOT_ACCOUNT_ID)
        tok = ledger.issue_token(role="admin", label=args.label or "human-admin-init")
        out = {
            "initialized": True, "db": args.db,
            "root_account_id": ROOT_ACCOUNT_ID,
            "root_taproot_address": root["taproot_address"],
            "admin_token_hash": tok["token_hash"],
            "audit_ok": ledger.verify_chain()["ok"],
        }
        if args.out_admin_token_file:
            p = write_secret_file_atomic(args.out_admin_token_file, tok["token"], overwrite=args.force)
            out["admin_token_file"] = str(p)
        else:
            out["admin_token"] = tok["token"]
        print(json.dumps(out, indent=2, sort_keys=True))
        return 0
    finally:
        ledger.close()


def cmd_create_admin_token(args: argparse.Namespace) -> int:
    ledger = _local_offline_ledger(args)
    try:
        tok = ledger.issue_token(role="admin", label=args.label or "human-admin")
        out = {"role": "admin", "token_hash": tok["token_hash"]}
        if args.out_token_file:
            p = write_secret_file_atomic(args.out_token_file, tok["token"], overwrite=args.force)
            out["token_file"] = str(p)
        else:
            out["token"] = tok["token"]
        print(json.dumps(out, indent=2, sort_keys=True))
        return 0
    finally:
        ledger.close()


def cmd_verify_audit(args: argparse.Namespace) -> int:
    ledger = _local_offline_ledger(args)
    try:
        rep = ledger.verify_chain()
        solv = ledger.solvency_snapshot(verify=False)
        ok = bool(rep.get("ok") and solv["accounting_identity_ok"])
        print(json.dumps({"ok": ok, "chain": rep, "solvency": solv}, indent=2, sort_keys=True))
        return 0 if ok else 2
    finally:
        ledger.close()


def _client_call_from_args(args: argparse.Namespace, method: str, path: str,
                           body: dict | None = None) -> dict:
    tok_file = getattr(args, "token_file", None) or os.environ.get("TREASURY_ADMIN_TOKEN_FILE", "")
    if not tok_file:
        raise TreasuryError("token_file_missing",
                            "pass --token-file <0600 admin token file> (or TREASURY_ADMIN_TOKEN_FILE)", status=400)
    tok = read_token_file(tok_file, allow_loose_perms=getattr(args, "allow_loose_token_file_perms", False))
    sock_target = getattr(args, "socket", None) or os.environ.get("TREASURY_SOCKET") or DEFAULT_SOCKET
    return http_call(sock_target, tok, method, path, body)


def _maybe_write_out_token(out: dict, args: argparse.Namespace, key: str = "token") -> dict:
    token = out.get(key)
    out_path = getattr(args, "out_token_file", None)
    if token and out_path:
        p = write_secret_file_atomic(out_path, token, overwrite=True)
        clean = {k: v for k, v in out.items() if k != key}
        clean[f"{key}_file"] = str(p)
        return clean
    return out


def _emit(obj: Any) -> None:
    print(json.dumps(obj, indent=2, sort_keys=True))


def cmd_admin_action(args: argparse.Namespace) -> int:
    action = args.admin_cmd
    if action in ("overview", "pool-overview"):
        _emit(_client_call_from_args(args, "GET", "/admin/overview"))
    elif action in ("pool-address", "root-address"):
        _emit(_client_call_from_args(args, "GET", "/admin/root-address"))
    elif action == "create-account":
        body: dict[str, Any] = {"label": args.label, "issue_token": not args.no_issue_token}
        for arg_name, body_key in (
            ("parent_account_id", "parent_account_id"), ("child_ref", "child_ref"),
            ("per_tx_limit_sats", "per_tx_limit_sats"), ("daily_limit_sats", "daily_limit_sats"),
            ("max_external_auto_sats", "max_external_auto_sats"), ("ttl_seconds", "ttl_seconds"),
        ):
            val = getattr(args, arg_name, None)
            if val is not None:
                body[body_key] = val
        res = _client_call_from_args(args, "POST", "/admin/accounts", body)
        _emit(_maybe_write_out_token(res, args))
    elif action in ("create-token", "issue-token"):
        body = {"account_id": args.account_id}
        if args.label:
            body["label"] = args.label
        if args.ttl_seconds is not None:
            body["ttl_seconds"] = args.ttl_seconds
        res = _client_call_from_args(args, "POST", "/admin/tokens", body)
        _emit(_maybe_write_out_token(res, args))
    elif action == "allocate":
        idem = args.idempotency_key or ("cli-alloc-" + secrets.token_hex(12))
        body = {"parent_account_id": args.parent_account_id, "amount_sats": args.amount_sats,
                "idempotency_key": idem}
        for k, v in (("child_ref", args.child_ref), ("child_account_id", args.child_account_id),
                     ("ttl_seconds", args.ttl_seconds), ("note", args.note)):
            if v is not None:
                body[k] = v
        if args.no_create_missing:
            body["create_missing"] = False
        _emit(_client_call_from_args(args, "POST", "/admin/allocate", body))
    elif action == "reclaim":
        idem = args.idempotency_key or ("cli-reclaim-" + secrets.token_hex(12))
        body = {"child_account_id": args.child_account_id, "amount_sats": args.amount_sats,
                "idempotency_key": idem}
        if args.parent_account_id:
            body["parent_account_id"] = args.parent_account_id
        _emit(_client_call_from_args(args, "POST", "/admin/reclaim", body))
    elif action == "limits":
        body = {"account_id": args.account_id}
        if args.per_tx_limit_sats is not None:
            body["per_tx_limit_sats"] = args.per_tx_limit_sats
        if args.clear_per_tx_limit:
            body["per_tx_limit_sats"] = None
        if args.daily_limit_sats is not None:
            body["daily_limit_sats"] = args.daily_limit_sats
        if args.clear_daily_limit:
            body["daily_limit_sats"] = None
        if args.max_external_auto_sats is not None:
            body["max_external_auto_sats"] = args.max_external_auto_sats
        _emit(_client_call_from_args(args, "POST", "/admin/limits", body))
    elif action == "status":
        body = {"account_id": args.account_id, "status": args.set_status, "cascade": bool(args.cascade)}
        _emit(_client_call_from_args(args, "POST", "/admin/status", body))
    elif action == "revoke-tokens":
        body = {"account_id": args.account_id, "cancel_authorizations": not args.no_cancel_authorizations}
        _emit(_client_call_from_args(args, "POST", "/admin/revoke-tokens", body))
    elif action in ("approvals", "list-approvals"):
        q = f"/admin/authorizations?state={args.state}" if args.state else "/admin/authorizations"
        res = _client_call_from_args(args, "GET", q)
        _emit(res)
    elif action in ("approve", "deny"):
        decision = "approved" if action == "approve" else "denied"
        auth_id = args.authorization_id
        if not args.yes and sys.stdin.isatty():
            # Show intent summary before asking human to confirm (avoid blind approval).
            lst = _client_call_from_args(args, "GET", "/admin/authorizations")
            match = next((a for a in lst.get("authorizations", [])
                          if a["authorization_id"] == auth_id), None)
            if match:
                sys.stderr.write(
                    f"{action.upper()} request {auth_id}:\n"
                    f"  from account : {match['account_id']}\n"
                    f"  to address   : {match['to_address']}\n"
                    f"  amount       : {match['amount_sats']} sats\n"
                    f"  max fee      : {match['max_fee_sats']} sats (max debit {match['max_debit_sats']})\n"
                    f"  intent digest: {match['intent_digest']}\n")
            ans = input(f"Type '{action}' to confirm: ").strip().lower()
            if ans != action:
                raise TreasuryError("cancelled_by_operator", "confirmation not typed; nothing changed", status=1)
        res = _client_call_from_args(
            args, "POST", "/admin/authorizations/decision",
            {"authorization_id": auth_id, "decision": decision})
        _emit(res)
    elif action == "sync":
        _emit(_client_call_from_args(args, "POST", "/admin/sync", {}))
    elif action == "solvency":
        _emit(_client_call_from_args(args, "GET", "/admin/solvency"))
    elif action == "recover":
        _emit(_client_call_from_args(args, "POST", "/admin/recover", {}))
    elif action == "sweep-expired":
        _emit(_client_call_from_args(args, "POST", "/admin/sweep-expired", {}))
    elif action == "import-psbt":
        b64_text = Path(args.psbt_file).read_text(encoding="utf-8").strip()
        body = {"psbt_base64": b64_text, "max_fee_sats": args.max_fee_sats}
        _emit(_client_call_from_args(args, "POST", "/admin/psbt/import-signed", body))
    else:
        raise TreasuryError("bad_request", f"unknown admin subcommand {action}", status=400)
    return 0


def add_daemon_options(p: argparse.ArgumentParser) -> None:
    p.add_argument("--db", default=os.environ.get("TREASURY_DB", DEFAULT_DB))
    p.add_argument("--master-key-file", default=os.environ.get("TREASURY_MASTER_KEY_FILE"))
    p.add_argument("--credentials-dir", default=None)
    p.add_argument("--network", default="regtest", choices=["regtest", "signet", "testnet", "main"])
    p.add_argument("--chain-adapter", default=os.environ.get("TREASURY_CHAIN_ADAPTER", "bitcoin"),
                   choices=["bitcoin", "custom"],
                   help="Chain adapter implementation (default bitcoin = BitcoindChain; "
                        "custom = CustomChainAdapter for the confirmed 8-decimal UTXO currency profile)")
    p.add_argument("--currency-unit-label",
                   default=os.environ.get("TREASURY_CURRENCY_UNIT_LABEL", "sats"),
                   help="Display-only unit label for --chain-adapter custom (amounts stay integer base units)")
    p.add_argument("--socket", default=os.environ.get("TREASURY_SOCKET", DEFAULT_SOCKET))
    p.add_argument("--socket-mode", default="0660")
    p.add_argument("--socket-group", default=None)
    p.add_argument("--allow-tmp-socket", action="store_true")
    p.add_argument("--rpc-url", default=None)
    p.add_argument("--rpc-port", type=int, default=None)
    p.add_argument("--rpc-cookie-file", default=None)
    p.add_argument("--rpc-user", default=None)
    p.add_argument("--rpc-password", default=None)
    p.add_argument("--rpc-password-file", default=None)
    p.add_argument("--watch-wallet", default="treasury-watch")
    p.add_argument("--max-fee-rate-sat-vb", type=int, default=50)
    p.add_argument("--default-fee-rate-sat-vb", type=int, default=2)
    p.add_argument("--auth-ttl-seconds", type=int, default=300)
    p.add_argument("--max-depth", type=int, default=32)
    p.add_argument("--init-only", action="store_true")


def add_client_common(p: argparse.ArgumentParser) -> None:
    p.add_argument("--socket", default=argparse.SUPPRESS, help=f"UDS path, unix:<path>, or http://127.0.0.1:<port> (default {DEFAULT_SOCKET})")
    p.add_argument("--token-file", default=argparse.SUPPRESS, help="Path to 0600 file containing admin bearer token (never raw token on argv)")
    p.add_argument("--allow-loose-token-file-perms", action="store_true", default=argparse.SUPPRESS)


def build_parser(prog: str = "treasuryctl", default_command: str | None = None) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog=prog, description="Treasury bank operator CLI")
    add_client_common(parser)  # allow --socket / --token-file before top-level subcommand too
    sub = parser.add_subparsers(dest="top_cmd")

    p_serve = sub.add_parser("serve", help="Run treasuryd server")
    add_daemon_options(p_serve)

    p_init = sub.add_parser("init", help="Initialize DB offline and mint initial admin token")
    p_init.add_argument("--db", default=DEFAULT_DB)
    p_init.add_argument("--master-key-file", default=None)
    p_init.add_argument("--generate-master-key", default=None,
                        help="Generate a fresh random 32-byte hex master key at this 0600 path")
    p_init.add_argument("--out-admin-token-file", default=None)
    p_init.add_argument("--label", default="human-admin")
    p_init.add_argument("--network", default="regtest", choices=["regtest", "signet", "testnet", "main"])
    p_init.add_argument("--force", action="store_true")
    p_init.add_argument("--allow-loose-key-perms", action="store_true")

    p_cat = sub.add_parser("create-admin-token", help="Mint an additional admin token offline")
    p_cat.add_argument("--db", default=DEFAULT_DB)
    p_cat.add_argument("--master-key-file", required=True)
    p_cat.add_argument("--out-token-file", default=None)
    p_cat.add_argument("--label", default="human-admin")
    p_cat.add_argument("--network", default="regtest")
    p_cat.add_argument("--force", action="store_true")
    p_cat.add_argument("--allow-loose-key-perms", action="store_true")

    p_va = sub.add_parser("verify-audit", help="Verify HMAC audit chain offline and exit nonzero on tamper")
    p_va.add_argument("--db", default=DEFAULT_DB)
    p_va.add_argument("--master-key-file", required=True)
    p_va.add_argument("--network", default="regtest")
    p_va.add_argument("--allow-loose-key-perms", action="store_true")

    p_root = sub.add_parser("root-address", help="Print the reserve root Taproot deposit address")
    add_client_common(p_root)

    p_admin = sub.add_parser("admin", help="Human admin operations via treasuryd HTTP")
    add_client_common(p_admin)
    asub = p_admin.add_subparsers(dest="admin_cmd", required=True)

    def _mk(name: str):
        sp = asub.add_parser(name)
        add_client_common(sp)
        return sp

    for name in ("overview", "pool-address", "root-address", "sync", "solvency", "recover", "sweep-expired"):
        _mk(name)

    sp_ca = _mk("create-account")
    sp_ca.add_argument("--label", required=True)
    sp_ca.add_argument("--parent-account-id", default=None)
    sp_ca.add_argument("--child-ref", default=None)
    sp_ca.add_argument("--per-tx-limit-sats", type=int, default=None)
    sp_ca.add_argument("--daily-limit-sats", type=int, default=None)
    sp_ca.add_argument("--max-external-auto-sats", type=int, default=None)
    sp_ca.add_argument("--ttl-seconds", type=int, default=None)
    sp_ca.add_argument("--no-issue-token", action="store_true")
    sp_ca.add_argument("--out-token-file", default=None)

    for nm in ("create-token", "issue-token"):
        sp_ct = _mk(nm)
        sp_ct.add_argument("--account-id", required=True)
        sp_ct.add_argument("--label", default=None)
        sp_ct.add_argument("--ttl-seconds", type=int, default=None)
        sp_ct.add_argument("--out-token-file", default=None)

    sp_al = _mk("allocate")
    sp_al.add_argument("--parent-account-id", required=True)
    sp_al.add_argument("--amount-sats", type=int, required=True)
    grp = sp_al.add_mutually_exclusive_group(required=True)
    grp.add_argument("--child-ref", default=None)
    grp.add_argument("--child-account-id", default=None)
    sp_al.add_argument("--ttl-seconds", type=int, default=None)
    sp_al.add_argument("--note", default=None)
    sp_al.add_argument("--idempotency-key", default=None)
    sp_al.add_argument("--no-create-missing", action="store_true")

    sp_rc = _mk("reclaim")
    sp_rc.add_argument("--child-account-id", required=True)
    sp_rc.add_argument("--amount-sats", type=int, required=True)
    sp_rc.add_argument("--parent-account-id", default=None)
    sp_rc.add_argument("--idempotency-key", default=None)

    sp_lm = _mk("limits")
    sp_lm.add_argument("--account-id", required=True)
    sp_lm.add_argument("--per-tx-limit-sats", type=int, default=None)
    sp_lm.add_argument("--clear-per-tx-limit", action="store_true")
    sp_lm.add_argument("--daily-limit-sats", type=int, default=None)
    sp_lm.add_argument("--clear-daily-limit", action="store_true")
    sp_lm.add_argument("--max-external-auto-sats", type=int, default=None)

    sp_st = _mk("status")
    sp_st.add_argument("--account-id", required=True)
    sp_st.add_argument("--set", dest="set_status", required=True, choices=["active", "frozen", "closed"])
    sp_st.add_argument("--cascade", action="store_true")

    sp_rv = _mk("revoke-tokens")
    sp_rv.add_argument("--account-id", required=True)
    sp_rv.add_argument("--no-cancel-authorizations", action="store_true")

    sp_ap = _mk("approvals")
    sp_ap.add_argument("--state", default="pending_approval")
    _mk("list-approvals")

    for nm in ("approve", "deny"):
        sp_dec = _mk(nm)
        sp_dec.add_argument("authorization_id")
        sp_dec.add_argument("--yes", action="store_true")

    sp_ip = _mk("import-psbt")
    sp_ip.add_argument("--psbt-file", required=True)
    sp_ip.add_argument("--max-fee-sats", type=int, default=10_000)

    parser.set_defaults(_default_command=default_command)
    return parser


def main(argv: list[str] | None = None, *, prog: str = "treasuryctl",
         default_command: str | None = None) -> int:
    argv_list = list(sys.argv[1:] if argv is None else argv)
    if default_command and (not argv_list or argv_list[0].startswith("-") or
                            argv_list[0] not in ("serve", "help", "-h", "--help")):
        argv_list = [default_command] + argv_list
    parser = build_parser(prog=prog)
    args = parser.parse_args(argv_list)
    try:
        cmd = args.top_cmd or default_command
        if cmd == "serve":
            return cmd_serve(args)
        if cmd == "init":
            return cmd_init(args)
        if cmd == "create-admin-token":
            return cmd_create_admin_token(args)
        if cmd == "verify-audit":
            return cmd_verify_audit(args)
        if cmd == "root-address":
            tok_file = getattr(args, "token_file", None) or os.environ.get("TREASURY_ADMIN_TOKEN_FILE")
            if not tok_file:
                raise TreasuryError("token_file_missing", "pass --token-file <admin token file>", status=400)
            tok = read_token_file(tok_file, allow_loose_perms=getattr(args, "allow_loose_token_file_perms", False))
            target = getattr(args, "socket", None) or DEFAULT_SOCKET
            _emit(http_call(target, tok, "GET", "/admin/root-address"))
            return 0
        if cmd == "admin":
            return cmd_admin_action(args)
        parser.print_help()
        return 1
    except TreasuryError as exc:
        print(json.dumps({"ok": False, "error": {"code": exc.code, "message": exc.message}},
                         sort_keys=True), file=sys.stdout)
        return 1 if exc.status < 500 else 2
    except KeyboardInterrupt:
        return 130
