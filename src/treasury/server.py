"""HTTP server for ``treasuryd`` over AF_UNIX (or loopback TCP in tests).

Wire contract (consumed by ``@local/dsh-treasury`` and ``treasuryctl``):
* Success: HTTP 2xx with JSON ``{"ok": true, "result": { ...object... }}``.
* Failure: HTTP 4xx/5xx with JSON
  ``{"ok": false, "error": {"code": "<snake_code>", "message": "<bounded>"}}``.

Authentication & authorization:
* Model-facing ``/v1/*`` endpoints derive ``account_id`` exclusively from
  ``Authorization: Bearer <token>`` resolved in ``ledger.tokens`` (SHA-256 hash
  lookup). Any attempt to pass ``account_id`` / ``role`` / ``principal_id`` /
  limit overrides in bodies is rejected by strict key allowlists before touching
  the ledger.
* ``/admin/*`` endpoints require an ``admin`` token from the token table. Raw new
  bearer tokens are only ever returned by ``POST /admin/accounts`` and
  ``POST /admin/tokens`` (never cached in idempotency tables and never logged).
* Initial ``admin`` tokens are minted offline via local ``treasuryctl init`` /
  ``admin create-admin-token`` using local DB + master key; HTTP admin routes only
  mint ``account`` tokens.
"""

from __future__ import annotations

import http.server
from http.server import BaseHTTPRequestHandler
import json
import os
import re
import signal
import socket
import socketserver
import sqlite3
import struct
import sys
import threading
import urllib.parse
from pathlib import Path
from typing import Any

from . import __version__, coin
from .errors import TreasuryError
from .ledger import Ledger, ROOT_ACCOUNT_ID
from .service import TreasuryService
from .util import ACCOUNT_ID_RE, MAX_SATS, check_keys, parse_bearer_header, require_int_field, require_str

MAX_BODY_BYTES = 65_536
CODE_SAFE_RE = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")


def _wire_account(acct: dict) -> dict:
    return dict(acct)


class TreasuryRequestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = f"treasuryd/{__version__}"

    # Silence BaseHTTPRequestHandler default stderr format (which is fine, but we
    # write structured lines without headers/bodies).
    def log_message(self, fmt: str, *args) -> None:  # noqa: A003
        return

    @property
    def tserver(self) -> "TreasuryHTTPServer":
        return self.server  # type: ignore[return-value]

    def _peer_uid(self) -> int | None:
        try:
            creds = self.connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
            _pid, uid, _gid = struct.unpack("3i", creds[:12])
            return int(uid)
        except Exception:
            return None

    def _send_json(self, status: int, obj: dict) -> None:
        body = json.dumps(obj, separators=(",", ":"), ensure_ascii=True, allow_nan=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

    def _send_error_treasury(self, exc: TreasuryError) -> None:
        code = exc.code if isinstance(exc.code, str) and CODE_SAFE_RE.match(exc.code) else "treasury_error"
        msg = str(exc.message or "treasury error")[:300]
        self._send_json(int(exc.status), {"ok": False, "error": {"code": code, "message": msg}})

    def _read_body(self, method: str) -> dict:
        te = self.headers.get("Transfer-Encoding")
        if te is not None:
            raise TreasuryError("bad_request", "Transfer-Encoding is not supported; use Content-Length", status=400)
        cl_raw = self.headers.get("Content-Length")
        if cl_raw is None:
            if method == "POST":
                raise TreasuryError("bad_request", "POST requires Content-Length", status=411)
            return {}
        try:
            cl = int(cl_raw)
        except ValueError as exc:
            raise TreasuryError("bad_request", "invalid Content-Length", status=400) from exc
        if cl < 0 or cl > MAX_BODY_BYTES:
            raise TreasuryError("body_too_large", f"request body exceeds {MAX_BODY_BYTES} bytes limit", status=413)
        raw = self.rfile.read(cl) if cl > 0 else b""
        if len(raw) != cl:
            raise TreasuryError("bad_request", "incomplete request body", status=400)
        if not raw:
            return {}
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            raise TreasuryError("bad_request", "request body is not valid UTF-8 JSON", status=400) from exc
        if not isinstance(parsed, dict):
            raise TreasuryError("bad_request", "request JSON body must be an object", status=400)
        return parsed

    def _principal(self) -> dict:
        tok = parse_bearer_header(self.headers.get("Authorization"))
        return self.tserver.ledger.lookup_token(tok)

    def _require_admin(self) -> dict:
        pr = self._principal()
        if pr["role"] != "admin":
            raise TreasuryError("forbidden", "human admin capability token required", status=403)
        return pr

    def _require_account(self) -> dict:
        pr = self._principal()
        if pr["role"] != "account" or not pr["account_id"]:
            raise TreasuryError("account_token_required",
                                "an account capability token is required for this endpoint", status=403)
        return pr

    def do_GET(self) -> None:  # noqa: N802
        self._handle("GET")

    def do_POST(self) -> None:  # noqa: N802
        self._handle("POST")

    def _handle(self, method: str) -> None:
        parsed_url = urllib.parse.urlsplit(self.path)
        path = parsed_url.path
        query = urllib.parse.parse_qs(parsed_url.query, keep_blank_values=True)
        try:
            allowed_uids = self.tserver.allowed_uids
            if allowed_uids is not None:
                uid = self._peer_uid()
                if uid is None or (uid not in allowed_uids and uid != 0):
                    raise TreasuryError("forbidden_peer", "peer UID not permitted on treasury socket", status=403)
            if method == "GET" and path == "/v1/health":
                self._read_body(method)
                self._send_json(200, {"ok": True, "result": self.tserver.service.health()})
                return
            body = self._read_body(method)
            result = self._dispatch(method, path, query, body)
            if not isinstance(result, dict):
                raise TreasuryError("internal_error", "endpoint produced non-object result", status=500)
            self._send_json(200, {"ok": True, "result": result})
        except TreasuryError as exc:
            self._send_error_treasury(exc)
        except ValueError as exc:
            text = str(exc)
            code = "bad_request"
            msg = text[:240]
            if ":" in text:
                head, tail = text.split(":", 1)
                if CODE_SAFE_RE.match(head) and " " not in head:
                    code = head
                    msg = tail.strip()[:240] or code
            self._send_error_treasury(TreasuryError(code, msg, status=400))
        except sqlite3.IntegrityError as exc:
            txt = str(exc)
            if "insufficient_balance" in txt:
                self._send_error_treasury(TreasuryError("insufficient_balance", "insufficient balance", status=409))
            elif "immutable" in txt:
                self._send_error_treasury(TreasuryError("immutable_record", "record is immutable", status=409))
            else:
                self._send_error_treasury(TreasuryError("constraint_violation", "database constraint rejected operation", status=409))
        except BrokenPipeError:
            self.close_connection = True
        except Exception as exc:  # noqa: BLE001
            # Log only class name & path — never headers, tokens, or bodies.
            sys.stderr.write(f"treasuryd error: {method} {path} {type(exc).__name__}\n")
            sys.stderr.flush()
            self._send_json(500, {"ok": False, "error": {"code": "internal_error", "message": "internal treasury error"}})

    # ------------------------------------------------------------------
    # Route dispatcher

    def _dispatch(self, method: str, path: str, query: dict, body: dict) -> dict:
        svc: TreasuryService = self.tserver.service
        ledger: Ledger = self.tserver.ledger
        s = svc.spend_gate

        # -------------------- Account model endpoints (/v1/*) --------------------
        if path == "/v1/me" and method == "GET":
            pr = self._require_account()
            acct = ledger.public_account(pr["account_id"])
            if acct is None:
                raise TreasuryError("not_found", "account not found", status=404)
            return {"account": _wire_account(acct)}

        if path == "/v1/subtree" and method == "GET":
            pr = self._principal()
            root_id = ROOT_ACCOUNT_ID if pr["role"] == "admin" else pr["account_id"]
            return ledger.overview_for_principal(pr["role"], root_id if pr["role"] == "account" else None)

        if path == "/v1/overview" and method == "GET":
            self._require_admin()
            with s:
                solv = ledger.solvency_snapshot(verify=True)
            accounts = ledger.subtree_accounts(ROOT_ACCOUNT_ID)
            return {"accounts": accounts, "total_balance_sats": sum(int(a["balance_sats"]) for a in accounts),
                    "solvency": solv}

        if path == "/v1/allocate" and method == "POST":
            pr = self._require_account()
            check_keys(body, context="/v1/allocate",
                       allowed={"child_ref", "child_account_id", "amount_sats", "idempotency_key",
                                "ttl_seconds", "note", "create_missing"},
                       required={"amount_sats", "idempotency_key"})
            has_ref = body.get("child_ref") is not None
            create_missing = body.get("create_missing") if "create_missing" in body else bool(has_ref)
            if type(create_missing) is not bool:
                raise TreasuryError("bad_request", "create_missing must be a boolean")
            if "ttl_seconds" in body and body["ttl_seconds"] is not None:
                require_int_field(body["ttl_seconds"], "ttl_seconds", minimum=60, maximum=2592000)
            with s:
                return svc.allocate(
                    caller_account_id=pr["account_id"],
                    child_ref=body.get("child_ref"), child_account_id=body.get("child_account_id"),
                    amount_sats=body["amount_sats"], idempotency_key=body["idempotency_key"],
                    ttl_seconds=body.get("ttl_seconds"), note=body.get("note") or "",
                    create_missing=create_missing)

        if path == "/v1/pay" and method == "POST":
            pr = self._require_account()
            with s:
                return svc.pay_from_account_token(caller_account_id=pr["account_id"], body=body)

        if path == "/v1/reclaim" and method == "POST":
            pr = self._require_account()
            check_keys(body, context="/v1/reclaim",
                       allowed={"child_account_id", "amount_sats", "idempotency_key"},
                       required={"child_account_id", "amount_sats", "idempotency_key"})
            with s:
                return svc.reclaim(caller_account_id=pr["account_id"],
                                   child_account_id=body["child_account_id"],
                                   amount_sats=body["amount_sats"],
                                   idempotency_key=body["idempotency_key"])

        if path == "/v1/sweep-expired" and method == "POST":
            pr = self._require_account()
            check_keys(body, context="/v1/sweep-expired", allowed=set(), required=set())
            with s:
                return {"swept": ledger.sweep_expired_for_root(pr["account_id"])}

        if path == "/v1/attest" and method == "POST":
            pr = self._require_account()
            check_keys(body, context="/v1/attest",
                       allowed={"statement", "amount_sats", "purpose"}, required={"statement"})
            for opt in ("amount_sats", "purpose"):
                if opt in body and body[opt] is None:
                    raise TreasuryError("bad_request", f"{opt} must be omitted rather than null")
            return ledger.attest_statement(
                account_id=pr["account_id"], statement=body["statement"],
                amount_sats=body.get("amount_sats"), purpose=body.get("purpose"))

        # -------------------- Admin endpoints (/admin/*) --------------------
        if not path.startswith("/admin/"):
            raise TreasuryError("not_found", f"no route for {method} {path}", status=404)
        self._require_admin()

        if path == "/admin/overview" and method == "GET":
            with s:
                solv = ledger.solvency_snapshot(verify=True)
            accounts = ledger.subtree_accounts(ROOT_ACCOUNT_ID)
            return {"accounts": accounts, "total_balance_sats": sum(int(a["balance_sats"]) for a in accounts),
                    "solvency": solv}

        if path == "/admin/accounts" and method == "POST":
            check_keys(body, context="/admin/accounts",
                       allowed={"label", "parent_account_id", "child_ref", "per_tx_limit_sats",
                                "daily_limit_sats", "max_external_auto_sats", "ttl_seconds", "issue_token"},
                       required={"label"})
            for lim in ("per_tx_limit_sats", "daily_limit_sats"):
                if body.get(lim) is not None:
                    require_int_field(body[lim], lim, minimum=0, maximum=MAX_SATS)
            max_auto = body.get("max_external_auto_sats", 0)
            require_int_field(max_auto, "max_external_auto_sats", minimum=0, maximum=MAX_SATS)
            ttl = body.get("ttl_seconds")
            if ttl is not None:
                require_int_field(ttl, "ttl_seconds", minimum=1, maximum=2592000)
            issue_token = body.get("issue_token", True)
            if type(issue_token) is not bool:
                raise TreasuryError("bad_request", "issue_token must be a boolean")
            return svc.admin_create_account(
                label=body["label"], parent_account_id=body.get("parent_account_id"),
                child_ref=body.get("child_ref"), per_tx_limit_sats=body.get("per_tx_limit_sats"),
                daily_limit_sats=body.get("daily_limit_sats"), max_external_auto_sats=int(max_auto),
                ttl_seconds=ttl, issue_token=issue_token)

        if path in ("/admin/tokens", "/admin/create-token", "/admin/issue-token") and method == "POST":
            check_keys(body, context="/admin/tokens",
                       allowed={"account_id", "label", "ttl_seconds"}, required={"account_id"})
            aid = body["account_id"]
            if not isinstance(aid, str) or not ACCOUNT_ID_RE.match(aid):
                raise TreasuryError("bad_request", "account_id must match acct_<32 hex>")
            label = body.get("label", "")
            require_str(label, "label", max_len=80, min_len=0)
            ttl = body.get("ttl_seconds")
            if ttl is not None:
                require_int_field(ttl, "ttl_seconds", minimum=10, maximum=31_536_000)
            issued = ledger.issue_token(role="account", account_id=aid, label=label, ttl_seconds=ttl)
            return {"token": issued["token"], "account_id": aid, "role": "account"}

        if path == "/admin/revoke-tokens" and method == "POST":
            check_keys(body, context="/admin/revoke-tokens",
                       allowed={"account_id", "cancel_authorizations"}, required={"account_id"})
            aid = body["account_id"]
            if not isinstance(aid, str) or not ACCOUNT_ID_RE.match(aid):
                raise TreasuryError("bad_request", "invalid account_id")
            cancel = body.get("cancel_authorizations", True)
            if type(cancel) is not bool:
                raise TreasuryError("bad_request", "cancel_authorizations must be boolean")
            if cancel:
                return ledger.revoke_and_cancel_tokens_authorizations_admin(account_id=aid)
            return {"tokens_revoked": ledger.revoke_tokens_for_account(aid), "authorizations_cancelled": 0}

        if path == "/admin/allocate" and method == "POST":
            check_keys(body, context="/admin/allocate",
                       allowed={"parent_account_id", "child_ref", "child_account_id", "amount_sats",
                                "idempotency_key", "ttl_seconds", "note", "create_missing"},
                       required={"parent_account_id", "amount_sats", "idempotency_key"})
            pid = body["parent_account_id"]
            if not isinstance(pid, str) or not ACCOUNT_ID_RE.match(pid):
                raise TreasuryError("bad_request", "invalid parent_account_id")
            create_missing = body.get("create_missing") if "create_missing" in body else (body.get("child_ref") is not None)
            if type(create_missing) is not bool:
                raise TreasuryError("bad_request", "create_missing must be boolean")
            with s:
                return svc.admin_allocate(
                    parent_account_id=pid, child_ref=body.get("child_ref"),
                    child_account_id=body.get("child_account_id"),
                    amount_sats=body["amount_sats"], idempotency_key=body["idempotency_key"],
                    ttl_seconds=body.get("ttl_seconds"), note=body.get("note") or "",
                    create_missing=create_missing)

        if path == "/admin/reclaim" and method == "POST":
            check_keys(body, context="/admin/reclaim",
                       allowed={"parent_account_id", "child_account_id", "amount_sats", "idempotency_key"},
                       required={"child_account_id", "amount_sats", "idempotency_key"})
            child_id = body["child_account_id"]
            pid = body.get("parent_account_id")
            if pid is None:
                crow = ledger.get_account(child_id)
                if crow is None or crow.get("parent_id") is None:
                    raise TreasuryError("not_found", "child or its parent not found", status=404)
                pid = crow["parent_id"]
            if not isinstance(pid, str) or not ACCOUNT_ID_RE.match(pid):
                raise TreasuryError("bad_request", "invalid parent_account_id")
            with s:
                return svc.admin_reclaim(parent_account_id=pid, child_account_id=child_id,
                                         amount_sats=body["amount_sats"],
                                         idempotency_key=body["idempotency_key"])

        if path == "/admin/limits" and method == "POST":
            check_keys(body, context="/admin/limits",
                       allowed={"account_id", "per_tx_limit_sats", "daily_limit_sats", "max_external_auto_sats"},
                       required={"account_id"})
            lim_keys = ("per_tx_limit_sats", "daily_limit_sats", "max_external_auto_sats")
            if not any(k in body for k in lim_keys):
                raise TreasuryError("bad_request", "at least one limit field is required")
            kwargs: dict[str, Any] = {"account_id": body["account_id"], "actor_label": "admin-http"}
            for k in lim_keys:
                if k in body:
                    kwargs[k] = body[k]
            return ledger.update_account_limits_admin(**kwargs)

        if path == "/admin/status" and method == "POST":
            check_keys(body, context="/admin/status",
                       allowed={"account_id", "status", "cascade"},
                       required={"account_id", "status"})
            cascade = body.get("cascade", False)
            if type(cascade) is not bool:
                raise TreasuryError("bad_request", "cascade must be boolean")
            with s:
                res = ledger.set_account_status_admin(
                    account_id=body["account_id"], status=body["status"], cascade_descendants=cascade)
                svc._sync_pool_unlocked()
                return res

        if path == "/admin/authorizations" and method == "GET":
            for qk in query:
                if qk not in ("state", "limit", "account_id"):
                    raise TreasuryError("bad_request", f"unexpected query parameter {qk}")
            state = query.get("state", [None])[0]
            limit_raw = query.get("limit", ["100"])[0]
            try:
                lim = int(limit_raw)
            except ValueError as exc:
                raise TreasuryError("bad_request", "limit must be integer") from exc
            aid = query.get("account_id", [None])[0]
            with s:
                items = ledger.list_authorizations(state, account_id=aid, limit=lim)
            return {"authorizations": items, "count": len(items)}

        if path == "/admin/authorizations/decision" and method == "POST":
            check_keys(body, context="decision",
                       allowed={"authorization_id", "decision"},
                       required={"authorization_id", "decision"})
            with s:
                return ledger.decide_authorization(authorization_id=body["authorization_id"],
                                                   decision=body["decision"])

        if path in ("/admin/authorizations/approve", "/admin/authorizations/deny") and method == "POST":
            check_keys(body, context="decision", allowed={"authorization_id"},
                       required={"authorization_id"})
            decision = "approved" if path.endswith("approve") else "denied"
            with s:
                return ledger.decide_authorization(authorization_id=body["authorization_id"],
                                                   decision=decision)

        if path in ("/admin/pool-address", "/admin/root-address") and method == "GET":
            acct = ledger.public_account(ROOT_ACCOUNT_ID)
            return {"account_id": ROOT_ACCOUNT_ID, "taproot_address": acct["taproot_address"],
                    "pubkey_xonly": acct["pubkey_xonly"], "network": ledger.network_name,
                    "network_hrp": ledger.network_hrp}

        if path == "/admin/sync" and method == "POST":
            check_keys(body, context="/admin/sync", allowed=set())
            return svc.sync_pool()

        if path == "/admin/solvency" and method == "GET":
            with s:
                return ledger.solvency_snapshot(verify=True)

        if path == "/admin/recover" and method == "POST":
            check_keys(body, context="/admin/recover", allowed=set())
            return {"recovered": svc.recover_unsettled_payouts()}

        if path == "/admin/sweep-expired" and method == "POST":
            check_keys(body, context="/admin/sweep-expired", allowed=set())
            with s:
                swept = ledger.sweep_expired()
                svc._sync_pool_unlocked()
                return {"swept": swept}

        if path == "/admin/psbt/import-signed" and method == "POST":
            check_keys(body, context="import-signed", allowed={"psbt_base64", "max_fee_sats", "min_pool_sats"},
                       required={"psbt_base64"})
            b64 = require_str(body["psbt_base64"], "psbt_base64", max_len=8 * 1024 * 1024)
            max_fee = body.get("max_fee_sats", 10_000)
            require_int_field(max_fee, "max_fee_sats", minimum=0, maximum=MAX_SATS)
            min_pool = body.get("min_pool_sats", 1)
            require_int_field(min_pool, "min_pool_sats", minimum=1, maximum=MAX_SATS)
            scripts = set()
            for a in ledger.tracked_addresses(include_root=True):
                scripts.add(coin.address_to_scriptpubkey(a, ledger.network_hrp).hex())
            with s:
                out = svc.chain.broadcast_signed_topup_psbt(b64, scripts, int(max_fee), int(min_pool))
                synced = svc._sync_pool_unlocked()
            return {"broadcast": out, "pool_sync": {"liabilities_sats": synced["liabilities_sats"],
                                                    "chain_utxo_sats": synced["chain_utxo_sats"]}}

        raise TreasuryError("not_found", f"no route for {method} {path}", status=404)


class TreasuryHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    address_family = socket.AF_UNIX
    daemon_threads = True
    request_queue_size = 64
    allow_reuse_address = False

    def __init__(self, sock_path: str, *, service: TreasuryService, ledger: Ledger,
                 allowed_uids: set[int] | None = None):
        self.service = service
        self.ledger = ledger
        self.allowed_uids = allowed_uids
        self._sock_path = sock_path
        super().__init__(sock_path, TreasuryRequestHandler)

    def server_bind(self) -> None:
        # Must NOT call HTTPServer.server_bind (it unpacks server_address[:2] as host/port).
        socketserver.UnixStreamServer.server_bind(self)
        self.server_name = "treasuryd"
        self.server_port = 0

    def process_request_thread(self, request, client_address) -> None:
        try:
            super().process_request_thread(request, client_address)
        finally:
            # Each HTTP connection runs in its own worker thread; close that
            # thread's thread-local SQLite connection so GC never sees an open DB.
            self.ledger.close()

    def server_close(self) -> None:
        try:
            self.socket.close()
        finally:
            try:
                if os.path.exists(self._sock_path):
                    os.unlink(self._sock_path)
            except OSError:
                pass


def prepare_unix_socket_path(sock_path: str | Path, *, allow_tmp_socket: bool = False) -> Path:
    p = Path(sock_path)
    if not p.is_absolute():
        raise TreasuryError("bad_socket_path", "treasury socket path must be absolute", status=500)
    raw = str(p)
    if len(raw.encode("utf-8")) > 100:
        raise TreasuryError("bad_socket_path", "Unix socket path must be <= 100 UTF-8 bytes", status=500)
    if raw.startswith("/tmp/") or raw.startswith("/var/tmp/"):
        if not allow_tmp_socket:
            raise TreasuryError("bad_socket_path",
                                "refusing /tmp socket path unless allow_tmp_socket=True (sandbox /tmp namespace confusion risk)",
                                status=500)
    p.parent.mkdir(parents=True, exist_ok=True)
    return p


def start_server(service: TreasuryService, sock_path: str, *,
                 socket_mode: int = 0o660, socket_group: str | None = None,
                 allowed_uids: set[int] | None = None,
                 allow_tmp_socket: bool = False) -> TreasuryHTTPServer:
    path = prepare_unix_socket_path(sock_path, allow_tmp_socket=allow_tmp_socket)
    if path.exists():
        # Refuse to unlink a socket that a live server is still serving.
        probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            probe.settimeout(1.0)
            probe.connect(str(path))
            probe.close()
            raise TreasuryError("socket_in_use",
                                f"another server is already listening on {path}", status=500)
        except (ConnectionRefusedError, FileNotFoundError, socket.timeout):
            with _suppress_oserror():
                os.unlink(str(path))
        except TreasuryError:
            raise
        except OSError:
            with _suppress_oserror():
                os.unlink(str(path))
        finally:
            probe.close()

    old_umask = os.umask(0o077)
    try:
        httpd = TreasuryHTTPServer(str(path), service=service, ledger=service.ledger,
                                   allowed_uids=allowed_uids)
    finally:
        os.umask(old_umask)
    os.chmod(str(path), socket_mode)
    if socket_group:
        import grp
        gid = grp.getgrnam(socket_group).gr_gid
        os.chown(str(path), -1, gid)
    return httpd


class _suppress_oserror:
    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return exc_type is not None and issubclass(exc_type, OSError)


def serve_forever_blocking(httpd: TreasuryHTTPServer) -> None:
    stop_event = threading.Event()

    def _sig_handler(_signum, _frame):
        if not stop_event.is_set():
            stop_event.set()
            threading.Thread(target=httpd.shutdown, daemon=True).start()

    old_int = signal.signal(signal.SIGINT, _sig_handler)
    old_term = signal.signal(signal.SIGTERM, _sig_handler)
    try:
        httpd.serve_forever(poll_interval=0.2)
    finally:
        httpd.server_close()
        signal.signal(signal.SIGINT, old_int)
        signal.signal(signal.SIGTERM, old_term)
