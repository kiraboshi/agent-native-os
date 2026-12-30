#!/usr/bin/env python3
"""llmproxy — a small, dependency-free, transparent LLM API gateway.

Built for agent-native-os (spec/cell.md §7, the `cellquota` proxy) and
intended to be reused as a library for an agent-side broker: callers
(cells, agents, the broker) authenticate with a proxy key that maps to a
principal; the proxy forwards the request to the registered provider with
the provider's real credential, passes bytes through unchanged, and meters
the usage reported by the provider into a hash-chained ledger.

Design rules:
  * The real provider key lives only in the controller-owned registry
    (0600). Clients hold a proxy key (`sk-cell-...`) that only the proxy
    understands; the provider never sees it and the client never sees the
    provider key.
  * Pass-through is transparent: method, path, query, request body and
    response bytes are relayed unmodified. The proxy only adds the
    upstream Authorization header and reads the JSON usage from
    streaming (SSE) or non-streaming responses after relaying them.
  * All enforcement is at the proxy: quota checks before forwarding,
    in-flight accounting for concurrency, 429 on exhaustion. Nothing in
    the client can bypass it while the provider key is hidden.

Stdlib only (http.server + http.client + ssl + threading) so it runs from
the Nix toolchain's python3 without extra packages.

CLI:
  llmproxy serve  --state DIR [--host 127.0.0.1] [--port 18080]
  llmproxy provider add NAME --base-url URL --api-key-env ENV
                  [--api-key-file F] [--models-url URL] [--discover]
  llmproxy provider list|show|remove NAME
  llmproxy provider refresh NAME            # re-enumerate GET /models
  llmproxy pricing set NAME MODEL --input P --output P
                  [--cached-input P] [--currency CUR] [--unit mtok|token]
  llmproxy pricing import NAME FILE.json    # merge a cost table
  llmproxy pricing list [--provider NAME]
  llmproxy key issue --principal ID [--provider NAME]
                  [--max-tokens-per-hour N] [--max-cost-per-day C]
                  [--max-concurrent-requests N] [--expires DURATION]
  llmproxy key list|revoke ID
  llmproxy usage [--principal ID] [--since DURATION] [--json]
  llmproxy ledger verify [--principal ID]
  llmproxy doctor
"""
from __future__ import annotations

import argparse
import base64
import contextlib
import fcntl
import hashlib
import http.client
import json
import os
import re
import secrets
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

GENESIS_HASH = "0" * 64
PROXY_VERSION = "0.1.0"
DEFAULT_STATE = Path(os.environ.get("LLMPROXY_STATE",
                                    "/var/lib/agent-native-os/llmproxy"))
MAX_BODY = 64 * 1024 * 1024          # request/response body cap for metering
HOP_BY_HOP = {
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
    "te", "trailers", "transfer-encoding", "upgrade", "host",
    "content-length",
}

# --------------------------------------------------------------------------
# small helpers
# --------------------------------------------------------------------------
def now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"),
                      ensure_ascii=False, default=str)


def content_hash(rec: dict[str, Any]) -> str:
    body = {k: v for k, v in rec.items() if k != "hash"}
    return hashlib.sha256(canonical_json(body).encode("utf-8")).hexdigest()


def parse_duration(s: str) -> float:
    """'8h', '30m', '45s', '7d' -> seconds."""
    m = re.fullmatch(r"\s*(\d+(?:\.\d+)?)\s*([smhd])\s*", s or "")
    if not m:
        raise ValueError(f"bad duration: {s!r} (want e.g. 30m, 8h, 7d)")
    n = float(m.group(1))
    return n * {"s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]


def _write_json(path: Path, obj: Any, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, path)


def _read_json(path: Path, default: Any) -> Any:
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return default


def _key_hash(key: str) -> str:
    return hashlib.sha256(key.encode("utf-8")).hexdigest()


class FileLock:
    """Exclusive flock on `<path>.lock`."""

    def __init__(self, path: Path):
        self.path = path.with_name(path.name + ".lock")

    def __enter__(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._f = open(self.path, "a+")
        fcntl.flock(self._f, fcntl.LOCK_EX)
        return self

    def __exit__(self, *exc):
        fcntl.flock(self._f, fcntl.LOCK_UN)
        self._f.close()


# --------------------------------------------------------------------------
# hash-chained JSONL ledger (same mechanics as agentctl's Audit)
# --------------------------------------------------------------------------
class Ledger:
    def __init__(self, path: Path):
        self.path = path
        path.parent.mkdir(parents=True, exist_ok=True)

    def _last(self) -> tuple[int, str]:
        if not self.path.exists():
            return 0, GENESIS_HASH
        last_line = ""
        with open(self.path, "r", encoding="utf-8") as f:
            for line in f:
                if line.strip():
                    last_line = line
        if not last_line:
            return 0, GENESIS_HASH
        rec = json.loads(last_line)
        if rec.get("hash") != content_hash(rec):
            raise RuntimeError(f"ledger tail hash mismatch ({self.path}); "
                               "refusing to append")
        return int(rec["seq"]), str(rec["hash"])

    def append(self, event: str, **fields: Any) -> dict[str, Any]:
        with FileLock(self.path):
            seq, prev = self._last()
            rec = {"seq": seq + 1, "ts": now_iso(), "event": event,
                   **fields}
            rec["prev_hash"] = prev
            rec["hash"] = content_hash(rec)
            with open(self.path, "a", encoding="utf-8") as f:
                f.write(canonical_json(rec) + "\n")
                f.flush()
                os.fsync(f.fileno())
            with contextlib.suppress(OSError):
                os.chmod(self.path, 0o600)
            return rec

    def records(self):
        if not self.path.exists():
            return
        with open(self.path, "r", encoding="utf-8") as f:
            for lineno, line in enumerate(f, 1):
                line = line.strip()
                if not line:
                    continue
                try:
                    yield lineno, json.loads(line)
                except json.JSONDecodeError as e:
                    yield lineno, {"_bad": f"invalid JSON: {e}"}

    def verify(self) -> dict[str, Any]:
        out: dict[str, Any] = {"ok": True, "records": 0,
                               "first_bad_seq": None, "reason": None}
        prev = GENESIS_HASH
        for lineno, rec in self.records():
            out["records"] += 1
            if "_bad" in rec:
                return {**out, "ok": False, "first_bad_seq": lineno,
                        "reason": f"line {lineno}: {rec['_bad']}"}
            if rec.get("seq") != out["records"]:
                return {**out, "ok": False, "first_bad_seq": rec.get("seq"),
                        "reason": f"line {lineno}: seq != position"}
            if rec.get("prev_hash") != prev:
                return {**out, "ok": False, "first_bad_seq": rec.get("seq"),
                        "reason": f"line {lineno}: prev_hash mismatch"}
            if rec.get("hash") != content_hash(rec):
                return {**out, "ok": False, "first_bad_seq": rec.get("seq"),
                        "reason": f"line {lineno}: hash mismatch"}
            prev = rec["hash"]
        out["head_hash"] = prev
        return out


# --------------------------------------------------------------------------
# cost model
# --------------------------------------------------------------------------
def _price_to_usd_per_token(price: float, unit: str, currency: str,
                            fx: dict[str, float]) -> float:
    """Normalise a price to USD per token.

    unit: 'mtok' (USD per million tokens; trymorse-style micros are
    `micros_per_mtok / 1e6`, i.e. the same numeric value in USD per mtok)
    or 'token' (USD per token).
    """
    if unit not in ("mtok", "token"):
        raise ValueError(f"bad price unit: {unit!r}")
    rate = 1.0 if currency.upper() == "USD" else float(fx.get(currency.upper(), 1.0))
    per_mtok = float(price) if unit == "mtok" else float(price) * 1_000_000
    return per_mtok * rate / 1_000_000


def usage_cost_usd(usage: dict[str, Any], price: dict[str, Any]) -> float:
    """Cost of one response from an OpenAI-style usage object.

    Recognised input fields: prompt_tokens, prompt_tokens_details.cached_tokens,
    prompt_cache_hit_tokens, cached_tokens; output: completion_tokens.
    Cached input tokens are billed at cached-input price when given, and the
    remaining prompt tokens at input price.
    """
    prompt = int(usage.get("prompt_tokens") or 0)
    cached = (usage.get("prompt_tokens_details") or {}).get("cached_tokens")
    if cached is None:
        cached = usage.get("prompt_cache_hit_tokens", usage.get("cached_tokens"))
    cached = int(cached or 0)
    completion = int(usage.get("completion_tokens") or 0)
    uncached = max(0, prompt - cached)
    p_in = float(price.get("input", 0.0))
    p_out = float(price.get("output", 0.0))
    p_cache = float(price.get("cached_input", p_in))
    return uncached * p_in + cached * p_cache + completion * p_out


# --------------------------------------------------------------------------
# provider registry / pricing / keys  (state dir, controller-owned, 0600)
# --------------------------------------------------------------------------
class Store:
    def __init__(self, state_dir: Path):
        self.dir = state_dir
        self.dir.mkdir(parents=True, exist_ok=True)
        with contextlib.suppress(OSError):
            os.chmod(self.dir, 0o700)
        self.providers = self.dir / "providers.json"
        self.pricing = self.dir / "pricing.json"
        self.keys = self.dir / "keys.json"
        self.ledger = Ledger(self.dir / "ledger.jsonl")

    # ---- providers
    def load_providers(self) -> dict[str, Any]:
        return _read_json(self.providers, {"providers": {}})

    def save_providers(self, data: dict[str, Any]) -> None:
        _write_json(self.providers, data)

    # ---- pricing
    def load_pricing(self) -> dict[str, Any]:
        return _read_json(self.pricing, {"providers": {}})

    def save_pricing(self, data: dict[str, Any]) -> None:
        _write_json(self.pricing, data)

    # ---- keys
    def load_keys(self) -> dict[str, Any]:
        return _read_json(self.keys, {"keys": {}})

    def save_keys(self, data: dict[str, Any]) -> None:
        _write_json(self.keys, data)


# --------------------------------------------------------------------------
# model discovery
# --------------------------------------------------------------------------
def discover_models(base_url: str, api_key: str, models_url: str | None = None,
                    timeout: float = 20.0) -> list[dict[str, Any]]:
    """GET the provider's /models endpoint and return a normalised list.

    Handles OpenAI-style `{"data":[{id,...}]}` (including trymorse's extra
    `tiers[].price` cost data) and bare lists. Never raises for a single bad
    entry.
    """
    url = models_url or (base_url.rstrip("/") + "/models")
    req = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {api_key}",
        "Accept": "application/json",
        "User-Agent": f"agent-native-os-llmproxy/{PROXY_VERSION}",
    })
    with urllib.request.urlopen(req, timeout=timeout) as r:
        payload = json.loads(r.read(8 * 1024 * 1024).decode("utf-8"))
    entries = payload.get("data") if isinstance(payload, dict) else payload
    if not isinstance(entries, list):
        raise ValueError("models endpoint returned no list")
    out: list[dict[str, Any]] = []
    for e in entries:
        if not isinstance(e, dict) or not e.get("id"):
            continue
        m = {"id": str(e["id"])}
        for k in ("type", "label", "owned_by", "context_length",
                  "max_output_tokens", "input_modalities",
                  "reasoning_efforts", "supported_parameters"):
            if k in e:
                m[k] = e[k]
        if "context_length" not in m:
            for alt in ("context_window", "contextWindow", "context_length"):
                if alt in e:
                    m["context_length"] = e[alt]
                    break
        prices = []
        for t in e.get("tiers") or []:
            if not isinstance(t, dict):
                continue
            pr = t.get("price") or {}
            if "prompt_micros_per_mtok" in pr or "completion_micros_per_mtok" in pr:
                # micros per million tokens == USD per million tokens
                prices.append({
                    "tier": t.get("tier", "default"),
                    "input": pr.get("prompt_micros_per_mtok", 0) / 1e6,
                    "output": pr.get("completion_micros_per_mtok", 0) / 1e6,
                    "cached_input": pr.get("cached_prompt_micros_per_mtok", 0) / 1e6,
                    "unit": "mtok", "currency": "USD",
                })
        if prices:
            m["prices"] = prices
        out.append(m)
    return out


# --------------------------------------------------------------------------
# quota metering
# --------------------------------------------------------------------------
class Meter:
    """In-memory rolling usage per principal, rebuilt from the ledger.

    Quota checks happen before forwarding; usage is charged when the
    upstream response completes (or the client disconnects, in which case
    one in-flight request is still counted as concurrent until closed).
    """

    def __init__(self, store: Store):
        self.store = store
        self.lock = threading.Lock()
        self.inflight: dict[str, int] = {}
        self._events: list[dict[str, Any]] = []   # recent usage events
        # SSE subscribers: each is a queue.Queue of usage records
        self._subscribers: list[Any] = []
        self._sub_lock = threading.Lock()
        self._load()

    def subscribe(self):
        """Register an SSE subscriber; returns a queue of usage records."""
        import queue as _queue
        q: _queue.Queue = _queue.Queue(maxsize=256)
        with self._sub_lock:
            self._subscribers.append(q)
        return q

    def unsubscribe(self, q) -> None:
        with self._sub_lock:
            with contextlib.suppress(ValueError):
                self._subscribers.remove(q)

    def _publish(self, rec: dict[str, Any]) -> None:
        with self._sub_lock:
            subs = list(self._subscribers)
        for q in subs:
            with contextlib.suppress(Exception):
                q.put_nowait(rec)

    def _load(self) -> None:
        cutoff = time.time() - 2 * 86400
        for _, rec in (self.store.ledger.records() or []):
            if rec.get("event") != "usage" or "_bad" in rec:
                continue
            ts = rec.get("ts_epoch")
            if isinstance(ts, (int, float)) and ts >= cutoff:
                self._events.append(rec)

    def _window(self, principal: str, seconds: float) -> list[dict[str, Any]]:
        since = time.time() - seconds
        return [e for e in self._events
                if e.get("principal") == principal and e.get("ts_epoch", 0) >= since]

    def check(self, key: dict[str, Any]) -> str | None:
        """Return a refusal reason or None."""
        principal = key["principal"]
        now = time.time()
        if key.get("expires_at") and now >= key["expires_at"]:
            return "key_expired"
        with self.lock:
            if (key.get("max_concurrent_requests") is not None
                    and self.inflight.get(principal, 0) >= key["max_concurrent_requests"]):
                return "max_concurrent_requests"
            if key.get("max_tokens_per_hour") is not None:
                used = sum(e.get("total_tokens", 0) for e in self._window(principal, 3600))
                if used >= key["max_tokens_per_hour"]:
                    return "max_tokens_per_hour"
            if key.get("max_cost_per_day") is not None:
                used = sum(e.get("cost_usd", 0.0) for e in self._window(principal, 86400))
                if used >= key["max_cost_per_day"]:
                    return "max_cost_per_day"
        return None

    def enter(self, principal: str) -> None:
        with self.lock:
            self.inflight[principal] = self.inflight.get(principal, 0) + 1

    def leave(self, principal: str) -> None:
        with self.lock:
            self.inflight[principal] = max(0, self.inflight.get(principal, 1) - 1)

    def charge(self, key: dict[str, Any], provider: str, model: str,
               usage: dict[str, Any], price: dict[str, Any] | None,
               request_id: str, status: int, streamed: bool,
               disconnected: bool = False,
               duration_ms: float | None = None,
               session_id: str | None = None,
               agent_id: str | None = None) -> dict[str, Any]:
        principal = key["principal"]
        total = int(usage.get("total_tokens") or
                    (int(usage.get("prompt_tokens") or 0) +
                     int(usage.get("completion_tokens") or 0)))
        # providers that report the billed cost (e.g. trymorse `usage.cost`)
        # are authoritative; otherwise use the proxy's cost table.
        reported = usage.get("cost")
        if isinstance(reported, (int, float)) and not isinstance(reported, bool):
            cost = float(reported)
        else:
            cost = usage_cost_usd(usage, price) if price else 0.0
        # Our own split of the cost: cached prefix tokens at the cached-input
        # price vs. new inference (uncached input + completion). Computed
        # from the usage object and the cost table even when the provider
        # reports the billed cost, so the two can be compared.
        prompt = int(usage.get("prompt_tokens") or 0)
        cached = int((usage.get("prompt_tokens_details") or {}).get(
            "cached_tokens") or usage.get("prompt_cache_hit_tokens") or 0)
        completion = int(usage.get("completion_tokens") or 0)
        uncached = max(0, prompt - cached)
        if price:
            p_in = float(price.get("input", 0.0))
            p_out = float(price.get("output", 0.0))
            p_cache = float(price.get("cached_input", p_in))
            cached_cost = cached * p_cache
            uncached_cost = uncached * p_in
            completion_cost = completion * p_out
        else:
            cached_cost = uncached_cost = completion_cost = 0.0
        computed_cost = cached_cost + uncached_cost + completion_cost
        new_inference_cost = uncached_cost + completion_cost
        rec = self.store.ledger.append(
            "usage", principal=principal, provider=provider, model=model,
            key_id=key.get("id"), request_id=request_id, status=status,
            streamed=streamed, disconnected=disconnected,
            prompt_tokens=prompt, completion_tokens=completion,
            cached_tokens=cached, uncached_input_tokens=uncached,
            total_tokens=total, cost_usd=round(cost, 12),
            cached_input_cost_usd=round(cached_cost, 12),
            new_inference_cost_usd=round(new_inference_cost, 12),
            uncached_input_cost_usd=round(uncached_cost, 12),
            completion_cost_usd=round(completion_cost, 12),
            computed_cost_usd=round(computed_cost, 12),
            priced=bool(price) or isinstance(reported, (int, float)),
            cost_source=("reported" if isinstance(reported, (int, float))
                         else "table" if price else "none"),
            duration_ms=(round(duration_ms, 1) if duration_ms is not None else None),
            session_id=session_id, agent_id=agent_id,
            ts_epoch=time.time())
        with self.lock:
            self._events.append(rec)
        self._publish(rec)
        return rec


# --------------------------------------------------------------------------
# HTTP proxy
# --------------------------------------------------------------------------
def _extract_usage_from_sse(buf: bytes) -> dict[str, Any] | None:
    """Last `usage` object found in OpenAI-style SSE `data: {...}` events."""
    last = None
    for line in buf.splitlines():
        if not line.startswith(b"data:"):
            continue
        payload = line[5:].strip()
        if not payload or payload == b"[DONE]":
            continue
        try:
            obj = json.loads(payload)
        except (json.JSONDecodeError, UnicodeDecodeError):
            continue
        if isinstance(obj, dict) and isinstance(obj.get("usage"), dict):
            last = obj["usage"]
    return last


class ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = f"agent-native-os-llmproxy/{PROXY_VERSION}"

    # injected by make_server
    store: Store
    meter: Meter

    def log_message(self, fmt, *args):  # quiet by default; ledger is the log
        if os.environ.get("LLMPROXY_DEBUG"):
            super().log_message(fmt, *args)

    # ---- routing
    def _provider_route(self) -> tuple[str, str]:
        """Resolve provider and the upstream path to request.

        `/p/<name>/<rest>` selects the provider explicitly: the prefix is
        stripped and the remainder is appended to the provider's base_url
        path. Any other path (e.g. `/v1/chat/completions`) is passed through
        as-is to the key's bound provider, or to the only registered one.
        """
        path = urllib.parse.urlsplit(self.path).path
        parts = [p for p in path.split("/") if p]
        if len(parts) >= 2 and parts[0] == "p":
            return parts[1], "/" + "/".join(parts[2:])
        return "", path

    def _authenticate(self) -> tuple[dict[str, Any] | None, str | None]:
        auth = self.headers.get("Authorization", "")
        token = ""
        if auth.lower().startswith("bearer "):
            token = auth[7:].strip()
        elif self.headers.get("x-api-key"):
            token = self.headers["x-api-key"].strip()
        if not token:
            return None, "missing_key"
        kh = _key_hash(token)
        with FileLock(self.store.keys):
            keys = self.store.load_keys()["keys"]
            for kid, k in keys.items():
                if k.get("key_hash") == kh:
                    if k.get("revoked_at"):
                        return None, "key_revoked"
                    return {**k, "id": kid}, None
        return None, "unknown_key"

    def _json(self, status: int, obj: Any) -> None:
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _refuse(self, status: int, reason: str, message: str) -> None:
        self._json(status, {"error": {"message": message, "type": "proxy_error",
                                      "code": reason}})

    # ---- GET /health, the dashboard UI, and local management
    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == "/health":
            v = self.store.ledger.verify()
            self._json(200, {"ok": True, "version": PROXY_VERSION,
                             "ledger": {"ok": v["ok"], "records": v["records"]},
                             "providers": list(self.store.load_providers()["providers"])})
            return
        if path in ("/ui", "/ui/"):
            body = _ui_html()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/ui/api/events":
            self._sse_events()
            return
        if path == "/ui/api/summary":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            def one(name: str) -> str | None:
                v = (q.get(name) or [None])[0]
                return v if v else None
            filters = {k: v for k in ("provider", "model", "principal", "key_id")
                       if (v := one(k))}
            group_by = one("group_by") or "model"
            if group_by not in ("model", "provider", "principal", "key_id",
                                "session_id", "agent_id"):
                group_by = "model"
            bucket_s = None
            try:
                if one("bucket_s"):
                    bucket_s = float(one("bucket_s"))
            except ValueError:
                bucket_s = None
            self._json(200, _ui_summary(self.store, one("window"), filters,
                                        group_by, bucket_s))
            return
        self._proxy()

    def do_POST(self):
        self._proxy()

    def do_PUT(self):
        self._proxy()

    def do_PATCH(self):
        self._proxy()

    def do_DELETE(self):
        self._proxy()

    def do_OPTIONS(self):
        self._proxy()

    # ---- the pass-through
    def _read_body(self) -> bytes:
        """Read the request body; tolerate clients that omit Content-Length
        (they send the body then half-close, which http.server would
        otherwise turn into an immediate 501)."""
        te = self.headers.get("Transfer-Encoding", "").lower()
        if "chunked" in te:
            out = bytearray()
            while True:
                line = self.rfile.readline(65536)
                if not line:
                    break
                size = int(line.split(b";", 1)[0].strip() or b"0", 16)
                if size == 0:
                    # consume trailers until blank line
                    while self.rfile.readline(65536).strip():
                        pass
                    break
                out += self.rfile.read(size)
                self.rfile.read(2)
                if len(out) > MAX_BODY:
                    raise ValueError("body_too_large")
            return bytes(out)
        clen = self.headers.get("Content-Length")
        if clen is None:
            return b""
        n = int(clen)
        if n > MAX_BODY:
            raise ValueError("body_too_large")
        return self.rfile.read(n) if n > 0 else b""

    def _sse_events(self):
        """Server-Sent Events stream of usage records as they complete.

        Each `usage` record is sent as `data: {json}`; a keep-alive comment
        is sent every 15s so proxies and browsers keep the connection open.
        """
        import queue as _queue
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "keep-alive")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()
        q = self.meter.subscribe()
        try:
            self.wfile.write(b": connected\n\n")
            self.wfile.flush()
            while True:
                try:
                    rec = q.get(timeout=15.0)
                except _queue.Empty:
                    self.wfile.write(b": keep-alive\n\n")
                    self.wfile.flush()
                    continue
                payload = json.dumps({k: rec.get(k) for k in (
                    "ts", "ts_epoch", "principal", "provider", "model",
                    "key_id", "session_id", "agent_id", "request_id",
                    "prompt_tokens", "completion_tokens", "cached_tokens",
                    "total_tokens", "cost_usd", "duration_ms", "status",
                    "streamed")})
                self.wfile.write(b"data: " + payload.encode() + b"\n\n")
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            self.meter.unsubscribe(q)

    def _proxy(self):
        key, err = self._authenticate()
        if key is None:
            self._refuse(401, err or "unauthorized", f"proxy authentication failed: {err}")
            return
        provider, rest = self._provider_route()
        provs = self.store.load_providers()["providers"]
        explicit = bool(provider)
        if not explicit:
            # bare path: the key's bound provider, or the only one registered
            bound = key.get("provider")
            if bound in provs:
                provider = bound
            elif len(provs) == 1:
                provider = next(iter(provs))
            else:
                self._refuse(404, "unknown_provider",
                             "no provider selected; use /v1/<provider>/... "
                             "or bind the key to one")
                return
        if provider not in provs:
            self._refuse(404, "unknown_provider",
                         f"provider {provider!r} is not registered")
            return
        if key.get("provider") and key["provider"] != provider:
            self._refuse(403, "provider_not_allowed",
                         f"key is bound to provider {key['provider']!r}")
            return
        upstream_path = rest if explicit else urllib.parse.urlsplit(self.path).path

        # body (buffered so we can meter; transparently re-sent)
        try:
            body = self._read_body()
        except ValueError:
            self._refuse(413, "body_too_large", "request body too large")
            return

        reason = self.meter.check(key)
        if reason:
            self.store.ledger.append("denied", principal=key["principal"],
                                     provider=provider, reason=reason,
                                     path=upstream_path)
            self._refuse(429, reason, f"quota exceeded: {reason}")
            return

        model = ""
        streamed = False
        if body:
            with contextlib.suppress(Exception):
                j = json.loads(body)
                if isinstance(j, dict):
                    model = str(j.get("model") or "")
                    streamed = bool(j.get("stream"))

        p = provs[provider]
        api_key = p.get("api_key")
        if not api_key:
            self._refuse(500, "provider_key_missing",
                         f"provider {provider!r} has no key configured")
            return
        base = urllib.parse.urlsplit(p["base_url"])
        # `/p/<name>/x` and `/v1/<name>/x` both map onto base_url's own path
        # prefix: e.g. base https://h/v1 + /v1/chat/completions -> /v1/chat/completions.
        bpath = base.path.rstrip("/")
        if bpath and (upstream_path == bpath or upstream_path.startswith(bpath + "/")):
            up_path = upstream_path
        else:
            up_path = bpath + upstream_path
        q = urllib.parse.urlsplit(self.path).query
        target = f"{up_path}?{q}" if q else up_path

        self.meter.enter(key["principal"])
        req_id = secrets.token_hex(8)
        t_start = time.time()
        attribution = _request_attribution(self.headers)
        try:
            self._forward(key, provider, p, base, target, api_key, body, model,
                          streamed, req_id, t_start, attribution)
        finally:
            self.meter.leave(key["principal"])

    def _forward(self, key, provider, p, base, target, api_key, body, model,
                 streamed, req_id, t_start=None, attribution=None):
        attribution = attribution or {}
        session_id = (attribution.get("x-session-id")
                      or attribution.get("x-dsh-session"))
        agent_id = attribution.get("x-agent-id") or attribution.get("x-agent")
        headers = {}
        for k, v in self.headers.items():
            if k.lower() in HOP_BY_HOP or k.lower() == "authorization":
                continue
            headers[k] = v
        headers["Authorization"] = f"Bearer {api_key}"
        headers["Host"] = base.netloc
        headers["User-Agent"] = f"agent-native-os-llmproxy/{PROXY_VERSION}"
        headers["X-Proxy-Request-Id"] = req_id
        if body:
            headers["Content-Length"] = str(len(body))
        conn_cls = (http.client.HTTPSConnection if base.scheme == "https"
                    else http.client.HTTPConnection)
        kw = {}
        if base.scheme == "https":
            ca = os.environ.get("LLMPROXY_CA_FILE")
            if ca:
                kw["context"] = ssl.create_default_context(cafile=ca)
        conn = conn_cls(base.hostname, base.port or (443 if base.scheme == "https" else 80),
                        timeout=float(p.get("timeout", 600)), **kw)
        try:
            conn.request(self.command, target, body=body or None, headers=headers)
            resp = conn.getresponse()
        except Exception as e:  # upstream unreachable
            conn.close()
            self.store.ledger.append("upstream_error", principal=key["principal"],
                                     provider=provider, request_id=req_id,
                                     error=str(e)[:300])
            self._refuse(502, "upstream_error", f"upstream request failed: {e}")
            return

        status = resp.status
        ctype = resp.getheader("Content-Type", "")
        is_sse = "text/event-stream" in ctype.lower() or streamed
        # relay headers
        self.send_response(status)
        for k, v in resp.getheaders():
            if k.lower() in HOP_BY_HOP:
                continue
            self.send_header(k, v)
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("X-Proxy-Request-Id", req_id)
        self.end_headers()

        collected = bytearray()
        usage = None
        disconnected = False
        try:
            while True:
                chunk = resp.read1(65536) if hasattr(resp, "read1") else resp.read(65536)
                if not chunk:
                    break
                if len(collected) < MAX_BODY:
                    collected.extend(chunk)
                self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            disconnected = True
        finally:
            conn.close()

        # usage extraction (after the client has all the bytes)
        try:
            if is_sse:
                usage = _extract_usage_from_sse(bytes(collected))
            else:
                obj = json.loads(bytes(collected).decode("utf-8"))
                if isinstance(obj, dict) and isinstance(obj.get("usage"), dict):
                    usage = obj["usage"]
        except Exception:
            usage = None
        if not model:
            with contextlib.suppress(Exception):
                j = json.loads(body)
                model = str(j.get("model") or "")
        # price is resolved at completion so a table edited while a request
        # is in flight (pricing set/import/refresh) applies to it
        price = self._price(provider, model)
        duration_ms = ((time.time() - t_start) * 1000.0) if t_start else None
        if usage is not None:
            self.meter.charge(key, provider, model, usage, price, req_id, status,
                              is_sse, disconnected, duration_ms=duration_ms,
                              session_id=session_id, agent_id=agent_id)
        else:
            # Unknown usage (e.g. upstream error or a non-metered endpoint):
            # still record the request so concurrency/denial accounting is
            # auditable; nothing is debited.
            self.store.ledger.append(
                "usage", principal=key["principal"], provider=provider,
                model=model, key_id=key.get("id"), request_id=req_id,
                status=status, streamed=is_sse, disconnected=disconnected,
                prompt_tokens=0, completion_tokens=0, cached_tokens=0,
                total_tokens=0, cost_usd=0.0, priced=bool(price),
                usage_missing=True,
                duration_ms=(round(duration_ms, 1) if duration_ms is not None else None),
                session_id=session_id, agent_id=agent_id,
                ts_epoch=time.time())

    def _price(self, provider: str, model: str) -> dict[str, Any] | None:
        pr = self.store.load_pricing()["providers"].get(provider, {})
        m = pr.get("models", {}).get(model)
        if m:
            return m
        # fall back to the provider registry's own pricing snapshot
        p = self.store.load_providers()["providers"].get(provider, {})
        return (p.get("pricing") or {}).get(model)



# --------------------------------------------------------------------------
# dashboard UI (GET /ui, GET /ui/api/summary)
# --------------------------------------------------------------------------
_UI_PATH = Path(__file__).with_name("llmproxy_ui.html")


def _ui_html() -> bytes:
    return _UI_PATH.read_bytes()


def _recent_usage(store: Store, limit: int = 50) -> list[dict[str, Any]]:
    """The most recent usage records (newest first), for the UI's table."""
    out: list[dict[str, Any]] = []
    for _, rec in (store.ledger.records() or []):
        if rec.get("event") == "usage":
            out.append({k: rec.get(k) for k in
                        ("ts", "principal", "provider", "model",
                         "total_tokens", "completion_tokens", "cost_usd",
                         "status", "streamed", "duration_ms",
                         "session_id", "agent_id")})
    out.reverse()
    return out[:limit]




# Request attribution headers a client may send so usage can be split by
# session/agent. DSH sends none by default; a header-contributing plugin or
# any other client can set them.
_SESSION_HEADERS = ("x-session-id", "x-dsh-session", "x-agent-id", "x-agent")


def _request_attribution(headers) -> dict[str, str]:
    out: dict[str, str] = {}
    for name in _SESSION_HEADERS:
        v = headers.get(name)
        if v:
            out[name] = v.strip()[:200]
    return out


def _usage_matches(rec: dict[str, Any], filters: dict[str, str]) -> bool:
    """Apply equality filters over a usage record (provider/model/principal/key)."""
    if filters.get("provider") and rec.get("provider") != filters["provider"]:
        return False
    if filters.get("model") and rec.get("model") != filters["model"]:
        return False
    if filters.get("principal") and rec.get("principal") != filters["principal"]:
        return False
    if filters.get("key_id") and rec.get("key_id") != filters["key_id"]:
        return False
    return True


def throughput_series(store: Store, window_s: float, buckets: int = 60,
                      filters: dict[str, str] | None = None,
                      group_by: str = "model",
                      bucket_s: float | None = None) -> dict[str, Any]:
    """Token throughput over the window, as fixed-width time buckets.

    `filters` is an equality filter over provider/model/principal/key_id.
    `group_by` picks the per-bucket breakdown dimension ("model", "provider",
    "principal", "key_id", "session"); the breakdown is returned under
    `groups` (and `models` is kept as an alias for the model dimension).
    `bucket_s` fixes the bucket width (e.g. 1 for a per-second view); when
    omitted the window is split into `buckets` equal slices.

    Returns {"bucket_s", "buckets": [{t, completion, prompt, total, requests,
    tok_s, groups}], "summary": {...}} where tok_s is completion tokens per
    second of request wall time when durations are known.
    """
    filters = filters or {}
    now = time.time()
    start = now - window_s
    if bucket_s is not None and bucket_s > 0:
        # Fixed width: round up so the newest request still lands in range.
        bucket_s = float(bucket_s)
        buckets = max(1, int(window_s / bucket_s) + 1)
    else:
        # "auto": 5s buckets for short windows (a live view), falling back to
        # 60 equal slices for long ones so the payload stays bounded.
        bucket_s = 5.0 if window_s <= 3600 else max(1.0, window_s / max(1, buckets))
        buckets = max(1, int(window_s / bucket_s) + 1)
    series = [{"t": start + i * bucket_s, "completion": 0, "prompt": 0,
               "total": 0, "requests": 0, "duration_s": 0.0,
               "models": {}, "groups": {}}
              for i in range(buckets)]
    tot_comp = tot_prompt = tot_total = tot_req = 0
    tot_dur = 0.0
    dur_known = 0
    seen: set[str] = set()
    for _, rec in (store.ledger.records() or []):
        if rec.get("event") != "usage":
            continue
        if not _usage_matches(rec, filters):
            continue
        ts = float(rec.get("ts_epoch") or 0)
        if ts < start:
            continue
        i = int((ts - start) / bucket_s)
        if i < 0:
            i = 0
        elif i >= buckets:
            i = buckets - 1
        b = series[i]
        comp = int(rec.get("completion_tokens") or 0)
        prompt = int(rec.get("prompt_tokens") or 0)
        total = int(rec.get("total_tokens") or 0)
        b["completion"] += comp
        b["prompt"] += prompt
        b["total"] += total
        b["requests"] += 1
        d = rec.get("duration_ms")
        d_s = d / 1000.0 if isinstance(d, (int, float)) and d > 0 else 0.0
        if d_s:
            b["duration_s"] += d_s
            tot_dur += d_s
            dur_known += 1
        model = str(rec.get("model") or "unknown")
        mb = b["models"].setdefault(model, {"completion": 0, "prompt": 0,
                                            "total": 0, "requests": 0,
                                            "duration_s": 0.0})
        mb["completion"] += comp
        mb["prompt"] += prompt
        mb["total"] += total
        mb["requests"] += 1
        mb["duration_s"] += d_s
        gkey = str(rec.get(group_by) or "unknown")
        gb = b["groups"].setdefault(gkey, {"completion": 0, "prompt": 0,
                                           "total": 0, "requests": 0,
                                           "duration_s": 0.0})
        gb["completion"] += comp
        gb["prompt"] += prompt
        gb["total"] += total
        gb["requests"] += 1
        gb["duration_s"] += d_s
        for f in ("provider", "model", "principal", "key_id", "session_id",
                  "agent_id"):
            if rec.get(f) is not None:
                seen.add(f"{f}={rec[f]}")
        tot_comp += comp
        tot_prompt += prompt
        tot_total += total
        tot_req += 1
    for b in series:
        b["tok_s"] = round(b["completion"] / b["duration_s"], 1) if b["duration_s"] > 0 else 0.0
        b["duration_s"] = round(b["duration_s"], 2)
        for mb in b["models"].values():
            mb["tok_s"] = (round(mb["completion"] / mb["duration_s"], 1)
                           if mb["duration_s"] > 0 else 0.0)
            mb["duration_s"] = round(mb["duration_s"], 2)
        for gb in b["groups"].values():
            gb["tok_s"] = (round(gb["completion"] / gb["duration_s"], 1)
                           if gb["duration_s"] > 0 else 0.0)
            gb["duration_s"] = round(gb["duration_s"], 2)
        # keep the per-model list bounded and deterministic
        b["models"] = dict(sorted(b["models"].items(),
                                  key=lambda kv: kv[1]["completion"],
                                  reverse=True)[:8])
        b["groups"] = dict(sorted(b["groups"].items(),
                                  key=lambda kv: kv[1]["completion"],
                                  reverse=True)[:8])
    # overall: completion tokens per second of request wall time, and a
    # wall-clock average over the window for comparison.
    avg_tok_s = round(tot_comp / tot_dur, 1) if tot_dur > 0 else 0.0
    return {
        "bucket_s": bucket_s,
        "buckets": series,
        "filters": {k: v for k, v in filters.items() if v},
        "group_by": group_by,
        "facets": sorted(seen),
        "summary": {
            "requests": tot_req,
            "completion_tokens": tot_comp,
            "prompt_tokens": tot_prompt,
            "total_tokens": tot_total,
            "duration_s": round(tot_dur, 2),
            "avg_tok_s": avg_tok_s,
            "wall_tok_s": round(tot_comp / window_s, 2) if window_s else 0.0,
            "requests_with_duration": dur_known,
        },
    }


def _ui_summary(store: Store, window: str | None,
                filters: dict[str, str] | None = None,
                group_by: str = "model",
                bucket_s: float | None = None) -> dict[str, Any]:
    since_s = parse_duration(window) if window else 86400
    filters = filters or {}
    providers = []
    for name, p in store.load_providers()["providers"].items():
        providers.append({
            "name": name,
            "base_url": p.get("base_url"),
            "refreshed_at": p.get("models_refreshed_at"),
            "models": [{"id": m.get("id"),
                        "context_length": m.get("context_length"),
                        "max_output_tokens": m.get("max_output_tokens"),
                        "input": (p.get("pricing") or {}).get(m.get("id"), {}).get("input"),
                        "output": (p.get("pricing") or {}).get(m.get("id"), {}).get("output")}
                       for m in (p.get("models") or [])],
        })
    providers.sort(key=lambda p: p["name"])
    with FileLock(store.keys):
        keys = [{k: v for k, v in rec.items() if k != "key_hash"}
                for rec in store.load_keys()["keys"].values()]
    keys.sort(key=lambda k: k.get("created_at", ""), reverse=True)
    v = store.ledger.verify()
    return {
        "version": PROXY_VERSION,
        "window": window or "24h",
        "filters": {k: v for k, v in filters.items() if v},
        "group_by": group_by,
        "providers": providers,
        "keys": keys,
        "usage": usage_summary(store, since_s),
        "throughput": throughput_series(store, since_s, filters=filters,
                                        group_by=group_by, bucket_s=bucket_s),
        "recent": _recent_usage(store),
        "ledger": {"ok": v["ok"], "records": v["records"],
                   "first_bad_seq": v["first_bad_seq"],
                   "reason": v["reason"], "head_hash": v.get("head_hash")},
    }


def make_server(store: Store, host: str, port: int) -> ThreadingHTTPServer:
    meter = Meter(store)

    class H(ProxyHandler):
        pass

    H.store = store
    H.meter = meter
    srv = ThreadingHTTPServer((host, port), H)
    srv.daemon_threads = True

    def _handle_error(request, client_address):
        # clients (DSH, agents) drop connections routinely; keep-alive sockets
        # closed by the client surface as ConnectionResetError in readline.
        import sys as _sys
        _sys.exc_info()
        if os.environ.get("LLMPROXY_DEBUG"):
            srv.handle_error(request, client_address)

    srv.handle_error = _handle_error
    return srv


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------
def _store(args) -> Store:
    return Store(Path(args.state))


def _resolve_api_key(args) -> str:
    if args.api_key_env:
        v = os.environ.get(args.api_key_env)
        if v:
            return v
    if args.api_key_file:
        return Path(args.api_key_file).read_text().strip()
    if args.api_key_env:
        # fall back to the shared DSH credential store (yaml: KEY: value)
        cred = Path.home() / ".dsh" / ".credentials.yaml"
        if cred.exists():
            for line in cred.read_text().splitlines():
                m = re.match(rf"^\s*{re.escape(args.api_key_env)}\s*:\s*(.+?)\s*$", line)
                if m:
                    return m.group(1).strip("'\"")
    return ""


def cmd_provider(args, store: Store) -> int:
    data = store.load_providers()
    provs = data["providers"]
    if args.action == "add":
        if args.name in provs and not args.force:
            print(f"provider {args.name} exists (use --force)", file=sys.stderr)
            return 1
        key = _resolve_api_key(args)
        if not key:
            print(f"no api key for {args.name}: set ${args.api_key_env} or pass --api-key-file",
                  file=sys.stderr)
            return 1
        p = {"name": args.name, "base_url": args.base_url.rstrip("/"),
             "api_key": key, "key_source": args.api_key_env or args.api_key_file,
             "models_url": args.models_url, "added_at": now_iso(),
             "models": [], "pricing": {}}
        if args.discover or args.models_url:
            try:
                models = discover_models(p["base_url"], key, args.models_url)
                p["models"] = models
                p["models_refreshed_at"] = now_iso()
                p["pricing"] = _prices_from_models(models)
            except Exception as e:
                print(f"model discovery failed: {e}", file=sys.stderr)
                if args.discover:
                    return 1
        provs[args.name] = p
        store.save_providers(data)
        # persist discovered cost table
        if p.get("pricing"):
            pr = store.load_pricing()
            pr["providers"].setdefault(args.name, {"models": {}})["models"].update(
                p["pricing"])
            store.save_pricing(pr)
        store.ledger.append("provider.added", provider=args.name,
                            base_url=p["base_url"], models=len(p["models"]))
        print(json.dumps({"ok": True, "provider": args.name,
                          "models": len(p["models"])}))
        return 0
    if args.action == "list":
        print(json.dumps({"providers": [
            {"name": n, "base_url": p["base_url"], "models": len(p.get("models", [])),
             "refreshed_at": p.get("models_refreshed_at")}
            for n, p in provs.items()]}, indent=2))
        return 0
    if args.action == "show":
        p = provs.get(args.name)
        if not p:
            print(f"no such provider: {args.name}", file=sys.stderr)
            return 1
        out = {k: v for k, v in p.items() if k != "api_key"}
        out["api_key"] = "***"
        print(json.dumps(out, indent=2))
        return 0
    if args.action == "remove":
        if args.name not in provs:
            print(f"no such provider: {args.name}", file=sys.stderr)
            return 1
        del provs[args.name]
        store.save_providers(data)
        store.ledger.append("provider.removed", provider=args.name)
        return 0
    if args.action == "refresh":
        p = provs.get(args.name)
        if not p:
            print(f"no such provider: {args.name}", file=sys.stderr)
            return 1
        try:
            models = discover_models(p["base_url"], p["api_key"], p.get("models_url"))
        except Exception as e:
            print(f"model discovery failed: {e}", file=sys.stderr)
            return 1
        p["models"] = models
        p["models_refreshed_at"] = now_iso()
        p["pricing"] = _prices_from_models(models)
        store.save_providers(data)
        pr = store.load_pricing()
        pr["providers"].setdefault(args.name, {"models": {}})["models"].update(p["pricing"])
        store.save_pricing(pr)
        pr = store.load_pricing()
        pr["providers"].setdefault(args.name, {"models": {}})["models"].update(p["pricing"])
        store.save_pricing(pr)
        store.ledger.append("provider.refreshed", provider=args.name, models=len(models))
        print(json.dumps({"ok": True, "models": len(models)}))
        return 0
    return 2


def _prices_from_models(models: list[dict[str, Any]]) -> dict[str, Any]:
    """Pick one price per model from the listing's tiers (first non-empty)."""
    out = {}
    for m in models:
        prices = m.get("prices") or []
        if prices:
            pr = prices[0]
            # the listing gives USD per million tokens; store USD per token
            out[m["id"]] = {"input": pr["input"] / 1_000_000,
                            "output": pr["output"] / 1_000_000,
                            "cached_input": pr.get("cached_input", pr["input"]) / 1_000_000,
                            "source": "discovery", "tier": pr.get("tier")}
    return out


def cmd_pricing(args, store: Store) -> int:
    data = store.load_pricing()
    provs = data["providers"]
    if args.action == "set":
        fx = {"EUR": 1.08, "GBP": 1.27}
        m = provs.setdefault(args.provider, {"models": {}})["models"]
        m[args.model] = {
            "input": _price_to_usd_per_token(args.input, args.unit, args.currency, fx),
            "output": _price_to_usd_per_token(args.output, args.unit, args.currency, fx),
            "cached_input": _price_to_usd_per_token(
                args.cached_input if args.cached_input is not None else args.input,
                args.unit, args.currency, fx),
            "source": "manual", "set_at": now_iso(),
        }
        store.save_pricing(data)
        store.ledger.append("pricing.set", provider=args.provider, model=args.model,
                            input=m[args.model]["input"], output=m[args.model]["output"])
        print(json.dumps({"ok": True, "model": args.model, "price": m[args.model]}))
        return 0
    if args.action == "import":
        table = json.loads(Path(args.file).read_text())
        # accept {"model": {"input":..,"output":..}} or {"models": {...}} or a
        # discovery-style list
        if isinstance(table, list):
            table = _prices_from_models(table)
        elif "models" in table and isinstance(table["models"], dict):
            table = table["models"]
        elif isinstance(table, dict) and table.get("models") and isinstance(
                table["models"], list):
            table = table["models"]
        fx = {"EUR": 1.08, "GBP": 1.27}
        m = provs.setdefault(args.provider, {"models": {}})["models"]
        n = 0
        for model, pr in table.items():
            if not isinstance(pr, dict) or "input" not in pr or "output" not in pr:
                continue
            unit = pr.get("unit", "mtok")
            cur = pr.get("currency", "USD")
            m[model] = {
                "input": _price_to_usd_per_token(pr["input"], unit, cur, fx),
                "output": _price_to_usd_per_token(pr["output"], unit, cur, fx),
                "cached_input": _price_to_usd_per_token(
                    pr.get("cached_input", pr["input"]), unit, cur, fx),
                "source": "import", "set_at": now_iso(),
            }
            n += 1
        store.save_pricing(data)
        store.ledger.append("pricing.imported", provider=args.provider, models=n)
        print(json.dumps({"ok": True, "imported": n}))
        return 0
    if args.action == "list":
        out = provs if not args.provider else {args.provider: provs.get(args.provider, {})}
        print(json.dumps(out, indent=2))
        return 0
    return 2


def cmd_key(args, store: Store) -> int:
    with FileLock(store.keys):
        data = store.load_keys()
        keys = data["keys"]
        if args.action == "issue":
            raw = "sk-cell-" + secrets.token_urlsafe(24)
            kid = "k-" + secrets.token_hex(4)
            exp = None
            if args.expires:
                exp = time.time() + parse_duration(args.expires)
            rec = {"id": kid, "principal": args.principal,
                   "provider": args.provider, "key_hash": _key_hash(raw),
                   "created_at": now_iso(), "expires_at": exp,
                   "max_tokens_per_hour": args.max_tokens_per_hour,
                   "max_cost_per_day": args.max_cost_per_day,
                   "max_concurrent_requests": args.max_concurrent_requests}
            keys[kid] = rec
            store.save_keys(data)
            store.ledger.append("key.issued", key_id=kid,
                                principal=args.principal,
                                provider=args.provider)
            print(json.dumps({"ok": True, "id": kid, "key": raw,
                              "principal": args.principal}))
            return 0
        if args.action == "list":
            print(json.dumps({"keys": [
                {k: v for k, v in rec.items() if k != "key_hash"}
                for rec in keys.values()]}, indent=2))
            return 0
        if args.action == "revoke":
            rec = keys.get(args.id)
            if not rec:
                print(f"no such key: {args.id}", file=sys.stderr)
                return 1
            rec["revoked_at"] = now_iso()
            store.save_keys(data)
            store.ledger.append("key.revoked", key_id=args.id,
                                principal=rec["principal"])
            return 0
    return 2



def usage_summary(store: Store, since_s: float | None = None,
                  principal: str | None = None) -> dict[str, dict[str, Any]]:
    """Aggregate ledger usage records into per-principal totals.

    Shared by `llmproxy usage` and the UI's JSON endpoint.
    """
    cutoff = time.time() - (since_s if since_s else 86400)
    agg: dict[str, dict[str, Any]] = {}
    for _, rec in (store.ledger.records() or []):
        if rec.get("event") != "usage" or rec.get("ts_epoch", 0) < cutoff:
            continue
        p = rec.get("principal", "?")
        if principal and p != principal:
            continue
        a = agg.setdefault(p, {"requests": 0, "prompt_tokens": 0,
                               "completion_tokens": 0, "total_tokens": 0,
                               "cached_tokens": 0,
                               "cost_usd": 0.0,
                               "cached_input_cost_usd": 0.0,
                               "new_inference_cost_usd": 0.0,
                               "computed_cost_usd": 0.0,
                               "unpriced": 0})
        a["requests"] += 1
        a["prompt_tokens"] += rec.get("prompt_tokens", 0)
        a["completion_tokens"] += rec.get("completion_tokens", 0)
        a["total_tokens"] += rec.get("total_tokens", 0)
        a["cached_tokens"] += rec.get("cached_tokens", 0)
        a["cost_usd"] = round(a["cost_usd"] + rec.get("cost_usd", 0.0), 10)
        a["cached_input_cost_usd"] = round(
            a["cached_input_cost_usd"] + rec.get("cached_input_cost_usd", 0.0), 10)
        a["new_inference_cost_usd"] = round(
            a["new_inference_cost_usd"] + rec.get("new_inference_cost_usd", 0.0), 10)
        a["computed_cost_usd"] = round(
            a["computed_cost_usd"] + rec.get("computed_cost_usd", 0.0), 10)
        if not rec.get("priced") and rec.get("total_tokens"):
            a["unpriced"] += 1
    return agg


def cmd_usage(args, store: Store) -> int:
    since_s = parse_duration(args.since) if args.since else None
    agg = usage_summary(store, since_s, args.principal)
    print(json.dumps({"since": args.since or "24h", "usage": agg}, indent=2))
    return 0


def cmd_ledger(args, store: Store) -> int:
    v = store.ledger.verify()
    print(json.dumps(v, indent=2))
    return 0 if v["ok"] else 1


def cmd_serve(args, store: Store) -> int:
    srv = make_server(store, args.host, args.port)
    store.ledger.append("proxy.started", host=args.host, port=args.port,
                        version=PROXY_VERSION)
    print(f"llmproxy listening on http://{args.host}:{args.port}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        store.ledger.append("proxy.stopped")
        srv.server_close()
    return 0


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="llmproxy", description=__doc__.split("\n")[0])
    ap.add_argument("--state", default=str(DEFAULT_STATE),
                    help=f"state directory (default {DEFAULT_STATE}, or $LLMPROXY_STATE)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("serve")
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=18080)

    p = sub.add_parser("provider")
    ps = p.add_subparsers(dest="action", required=True)
    a = ps.add_parser("add")
    a.add_argument("name")
    a.add_argument("--base-url", required=True)
    a.add_argument("--api-key-env", help="env var holding the provider key")
    a.add_argument("--api-key-file", help="file holding the provider key")
    a.add_argument("--models-url", help="explicit model listing URL")
    a.add_argument("--discover", action="store_true",
                   help="fail if model discovery fails")
    a.add_argument("--force", action="store_true")
    for name in ("list",):
        ps.add_parser(name)
    for name in ("show", "remove", "refresh"):
        b = ps.add_parser(name)
        b.add_argument("name")

    p = sub.add_parser("pricing")
    ps = p.add_subparsers(dest="action", required=True)
    a = ps.add_parser("set")
    a.add_argument("provider")
    a.add_argument("model")
    a.add_argument("--input", type=float, required=True)
    a.add_argument("--output", type=float, required=True)
    a.add_argument("--cached-input", type=float)
    a.add_argument("--currency", default="USD")
    a.add_argument("--unit", choices=["mtok", "token"], default="mtok")
    a = ps.add_parser("import")
    a.add_argument("provider")
    a.add_argument("file")
    a = ps.add_parser("list")
    a.add_argument("--provider")

    p = sub.add_parser("key")
    ps = p.add_subparsers(dest="action", required=True)
    a = ps.add_parser("issue")
    a.add_argument("--principal", required=True)
    a.add_argument("--provider")
    a.add_argument("--max-tokens-per-hour", type=int)
    a.add_argument("--max-cost-per-day", type=float)
    a.add_argument("--max-concurrent-requests", type=int)
    a.add_argument("--expires", help="e.g. 8h, 7d")
    ps.add_parser("list")
    a = ps.add_parser("revoke")
    a.add_argument("id")

    p = sub.add_parser("usage")
    p.add_argument("--principal")
    p.add_argument("--since", help="e.g. 1h, 24h, 7d (default 24h)")
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("ledger")
    p.add_argument("action", choices=["verify"])

    sub.add_parser("doctor")
    return ap


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    store = _store(args)
    if args.cmd == "serve":
        return cmd_serve(args, store)
    if args.cmd == "provider":
        return cmd_provider(args, store)
    if args.cmd == "pricing":
        return cmd_pricing(args, store)
    if args.cmd == "key":
        return cmd_key(args, store)
    if args.cmd == "usage":
        return cmd_usage(args, store)
    if args.cmd == "ledger":
        return cmd_ledger(args, store)
    if args.cmd == "doctor":
        v = store.ledger.verify()
        print(json.dumps({"ok": v["ok"], "state": str(store.dir),
                          "providers": list(store.load_providers()["providers"]),
                          "ledger": v}, indent=2))
        return 0 if v["ok"] else 1
    return 2


if __name__ == "__main__":
    sys.exit(main())
