"""Tests for src/llmproxy.py against a local fake provider."""
import importlib.util
import json
import os
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load():
    spec = importlib.util.spec_from_file_location("llmproxy_under_test",
                                                  ROOT / "src" / "llmproxy.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


LP = load()

USAGE = {"prompt_tokens": 1000, "completion_tokens": 500, "total_tokens": 1500,
         "prompt_tokens_details": {"cached_tokens": 200}}


class FakeProvider(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    seen = []
    delay = 0.0
    reported_cost = None

    def log_message(self, *a):
        pass

    def _json(self, obj, status=200):
        b = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path.endswith("/models"):
            self._json({"object": "list", "data": [
                {"id": "acme/one", "context_length": 1000, "max_output_tokens": 100,
                 "tiers": [{"tier": "private", "price": {
                     "prompt_micros_per_mtok": 1_000_000,
                     "cached_prompt_micros_per_mtok": 100_000,
                     "completion_micros_per_mtok": 3_000_000}}]},
                {"id": "acme/two", "context_length": 2000}]})
        else:
            self._json({"error": "nf"}, 404)

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}")
        FakeProvider.seen.append({"path": self.path,
                                  "auth": self.headers.get("Authorization"),
                                  "body": body,
                                  "query": self.path.split("?", 1)[1]
                                  if "?" in self.path else ""})
        if FakeProvider.delay:
            time.sleep(FakeProvider.delay)
        usage = dict(USAGE)
        if FakeProvider.reported_cost is not None:
            usage["cost"] = FakeProvider.reported_cost
        if body.get("stream"):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            chunks = [
                b'data: {"choices":[{"delta":{"content":"hi"}}],"usage":null}\n\n',
                b"data: " + json.dumps({"choices": [], "usage": usage}).encode() + b"\n\n",
                b"data: [DONE]\n\n",
            ]
            for c in chunks:
                self.wfile.write(b"%x\r\n%s\r\n" % (len(c), c))
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        else:
            self._json({"id": "cmpl-1", "model": body.get("model"),
                        "choices": [{"message": {"content": "hi"}}],
                        "usage": usage})


class ProxyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.state = Path(cls.tmp.name) / "state"
        cls.upstream = ThreadingHTTPServer(("127.0.0.1", 0), FakeProvider)
        cls.up_port = cls.upstream.server_address[1]
        threading.Thread(target=cls.upstream.serve_forever, daemon=True).start()
        cls.store = LP.Store(cls.state)
        os.environ["FAKE_PROVIDER_KEY"] = "real-secret-key"
        rc = LP.main(["--state", str(cls.state), "provider", "add", "acme",
                      "--base-url", f"http://127.0.0.1:{cls.up_port}/v1",
                      "--api-key-env", "FAKE_PROVIDER_KEY", "--discover"])
        assert rc == 0
        cls.srv = LP.make_server(cls.store, "127.0.0.1", 0)
        cls.port = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.upstream.shutdown()
        cls.tmp.cleanup()

    def cli(self, *argv):
        import io
        import contextlib
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = LP.main(["--state", str(self.state), *argv])
        return rc, buf.getvalue()

    def issue(self, principal, **kw):
        args = ["key", "issue", "--principal", principal, "--provider", "acme"]
        for k, v in kw.items():
            args += [f"--{k.replace('_', '-')}", str(v)]
        rc, out = self.cli(*args)
        self.assertEqual(rc, 0)
        return json.loads(out)["key"]

    def call(self, key, body, path="/v1/chat/completions", expect=200):
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}",
            data=json.dumps(body).encode(), method="POST",
            headers={"Authorization": f"Bearer {key}",
                     "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            raw = e.read()
            self.assertEqual(e.code, expect, raw)
            return e.code, raw

    def usage(self, principal):
        time.sleep(0.3)   # the ledger append happens just after the last body byte
        rc, out = self.cli("usage", "--principal", principal, "--since", "1h")
        return json.loads(out)["usage"].get(principal, {})

    def test_ui_dashboard(self):
        # /ui serves the self-contained HTML dashboard (no auth: it is a
        # local read-only view, like /health).
        with urllib.request.urlopen(f"http://127.0.0.1:{self.port}/ui", timeout=10) as r:
            self.assertEqual(r.status, 200)
            self.assertIn("text/html", r.headers.get("Content-Type", ""))
            html = r.read().decode()
        self.assertIn("llmproxy", html)
        self.assertIn("/ui/api/summary", html)

        # /ui/api/summary returns providers, keys (without hashes), usage,
        # recent requests and ledger state.
        key = self.issue("cell-ui", max_tokens_per_hour=5000)
        self.call(key, {"model": "acme/one", "messages": [{"role": "user", "content": "hi"}]})
        time.sleep(0.3)
        with urllib.request.urlopen(
                f"http://127.0.0.1:{self.port}/ui/api/summary?window=1h", timeout=10) as r:
            self.assertEqual(r.status, 200)
            d = json.loads(r.read())
        self.assertEqual(d["version"], LP.PROXY_VERSION)
        self.assertEqual(d["window"], "1h")
        self.assertEqual([p["name"] for p in d["providers"]], ["acme"])
        self.assertEqual([m["id"] for m in d["providers"][0]["models"]],
                         ["acme/one", "acme/two"])
        self.assertTrue(d["ledger"]["ok"])
        self.assertTrue(all("key_hash" not in k for k in d["keys"]))
        self.assertTrue(any(k["principal"] == "cell-ui" for k in d["keys"]))
        self.assertEqual(d["usage"]["cell-ui"]["requests"], 1)
        self.assertTrue(any(r.get("principal") == "cell-ui" for r in d["recent"]))
        self.assertEqual(d["recent"][0]["model"], "acme/one")
        # throughput series + summary (duration_ms is recorded per request)
        tp = d["throughput"]
        self.assertGreater(tp["bucket_s"], 0)
        # auto buckets: 5s for a short window (1h), so ~721 slices
        self.assertEqual(tp["bucket_s"], 5.0)
        self.assertGreaterEqual(len(tp["buckets"]), 720)
        self.assertGreaterEqual(tp["summary"]["requests"], 1)
        self.assertGreaterEqual(tp["summary"]["completion_tokens"], 500)
        self.assertGreater(tp["summary"]["duration_s"], 0)
        self.assertGreater(tp["summary"]["avg_tok_s"], 0)
        self.assertGreaterEqual(tp["summary"]["requests_with_duration"], 1)
        self.assertIsInstance(d["recent"][0].get("duration_ms"), (int, float))

    def test_ui_query_filters_and_group_by(self):
        key = self.issue("cell-q", max_tokens_per_hour=100000)
        # a request with session/agent attribution headers
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/v1/chat/completions",
            data=json.dumps({"model": "acme/one",
                             "messages": [{"role": "user", "content": "hi"}]}).encode(),
            method="POST",
            headers={"Authorization": f"Bearer {key}",
                     "Content-Type": "application/json",
                     "X-Session-Id": "sess-abc",
                     "X-Agent-Id": "agent-7"})
        with urllib.request.urlopen(req, timeout=10) as r:
            self.assertEqual(r.status, 200)
        time.sleep(0.3)

        def summary(**qs):
            q = "&".join(f"{k}={urllib.parse.quote(str(v))}" for k, v in qs.items())
            with urllib.request.urlopen(
                    f"http://127.0.0.1:{self.port}/ui/api/summary?{q}", timeout=10) as r:
                return json.loads(r.read())

        d = summary(window="1h")
        tp = d["throughput"]
        self.assertEqual(tp["group_by"], "model")
        self.assertTrue(any("provider=acme" in f for f in tp["facets"]))
        self.assertTrue(any("session_id=sess-abc" in f for f in tp["facets"]))
        self.assertTrue(any("agent_id=agent-7" in f for f in tp["facets"]))
        self.assertGreaterEqual(tp["summary"]["requests"], 1)

        # group by provider
        d2 = summary(window="1h", group_by="provider")
        self.assertEqual(d2["throughput"]["group_by"], "provider")
        nonempty = [b for b in d2["throughput"]["buckets"] if b["requests"]]
        self.assertTrue(any("acme" in b["groups"] for b in nonempty))
        # filter by a provider that has no traffic
        d3 = summary(window="1h", provider="nope")
        self.assertEqual(d3["throughput"]["summary"]["requests"], 0)
        self.assertEqual(d3["throughput"]["filters"], {"provider": "nope"})
        # filter by provider that does
        d4 = summary(window="1h", provider="acme")
        self.assertGreaterEqual(d4["throughput"]["summary"]["requests"], 1)
        # group by session
        d5 = summary(window="1h", group_by="session_id")
        nonempty5 = [b for b in d5["throughput"]["buckets"] if b["requests"]]
        self.assertTrue(any("sess-abc" in b["groups"] for b in nonempty5))
        # invalid group_by falls back to model
        d6 = summary(window="1h", group_by="bogus")
        self.assertEqual(d6["throughput"]["group_by"], "model")
        # fixed 1s buckets: 5m window -> ~301 buckets, and the request lands
        d7 = summary(window="5m", bucket_s="1")
        tp7 = d7["throughput"]
        self.assertEqual(tp7["bucket_s"], 1.0)
        self.assertGreaterEqual(len(tp7["buckets"]), 300)
        self.assertGreaterEqual(tp7["summary"]["requests"], 1)

    def test_ui_sse_events(self):
        # Open the SSE stream, then issue a request; the stream should
        # deliver a usage event for it.
        import threading as _threading
        key = self.issue("cell-sse", max_tokens_per_hour=100000)
        got = []

        def reader():
            try:
                with urllib.request.urlopen(
                        f"http://127.0.0.1:{self.port}/ui/api/events", timeout=10) as r:
                    for raw in r:
                        line = raw.decode("utf-8", "replace").strip()
                        if line.startswith("data:"):
                            got.append(json.loads(line[5:].strip()))
                            if len(got) >= 1:
                                break
            except Exception:
                pass

        t = _threading.Thread(target=reader, daemon=True)
        t.start()
        time.sleep(0.3)
        self.call(key, {"model": "acme/one", "messages": [{"role": "user", "content": "hi"}]})
        t.join(timeout=8)
        self.assertTrue(got, "no SSE usage event received")
        ev = got[0]
        self.assertEqual(ev.get("principal"), "cell-sse")
        self.assertEqual(ev.get("model"), "acme/one")
        self.assertGreaterEqual(ev.get("total_tokens", 0), 1)

    def test_discovery_and_pricing(self):
        rc, out = self.cli("provider", "show", "acme")
        p = json.loads(out)
        self.assertEqual(p["api_key"], "***")
        self.assertEqual([m["id"] for m in p["models"]], ["acme/one", "acme/two"])
        self.assertEqual(p["pricing"]["acme/one"]["input"], 1e-6)
        self.assertEqual(p["pricing"]["acme/one"]["output"], 3e-6)
        self.assertAlmostEqual(p["pricing"]["acme/one"]["cached_input"], 1e-7, places=12)
        rc, out = self.cli("pricing", "set", "acme", "acme/two", "--input", "2",
                           "--output", "8")
        self.assertEqual(rc, 0)
        rc, out = self.cli("pricing", "list", "--provider", "acme")
        self.assertAlmostEqual(json.loads(out)["acme"]["models"]["acme/two"]["output"],
                               8e-6)

    def test_passthrough_and_metering(self):
        key = self.issue("cell-a")
        FakeProvider.seen.clear()
        status, raw = self.call(key, {"model": "acme/one", "stream": True,
                                      "messages": [{"role": "user", "content": "x"}]})
        self.assertEqual(status, 200)
        self.assertIn(b'"content":"hi"', raw)
        self.assertIn(b"[DONE]", raw)
        # upstream saw the real key, the original body and path+query intact
        seen = FakeProvider.seen[-1]
        self.assertEqual(seen["auth"], "Bearer real-secret-key")
        self.assertEqual(seen["path"], "/v1/chat/completions")
        self.assertEqual(seen["body"]["messages"], [{"role": "user", "content": "x"}])
        u = self.usage("cell-a")
        self.assertEqual(u["total_tokens"], 1500)
        # 800 uncached * 1 + 200 cached * 0.1 + 500 * 3 per mtok
        self.assertAlmostEqual(u["cost_usd"], (800 + 20 + 1500) / 1e6, places=9)
        # our own split: cached prefix vs. new inference
        self.assertEqual(u["cached_tokens"], 200)
        self.assertAlmostEqual(u["cached_input_cost_usd"], 200 * 0.1 / 1e6, places=12)
        self.assertAlmostEqual(u["new_inference_cost_usd"], (800 + 1500) / 1e6, places=12)
        self.assertAlmostEqual(u["computed_cost_usd"],
                               u["cached_input_cost_usd"] + u["new_inference_cost_usd"],
                               places=12)

        # non-stream, explicit provider prefix
        status, raw = self.call(key, {"model": "acme/two"}, path="/p/acme/chat/completions")
        self.assertEqual(status, 200)
        self.assertEqual(FakeProvider.seen[-1]["path"], "/v1/chat/completions")
        self.assertEqual(json.loads(raw)["usage"]["total_tokens"], 1500)
        # upstream-reported cost wins over the table when present
        before = self.usage("cell-a")["cost_usd"]
        FakeProvider.reported_cost = 0.0123
        try:
            self.call(key, {"model": "acme/two"})
        finally:
            FakeProvider.reported_cost = None
        after = self.usage("cell-a")["cost_usd"]
        self.assertAlmostEqual(after - before, 0.0123, places=9)
        # query string passes through
        self.call(key, {"model": "acme/two"}, path="/p/acme/chat/completions?x=1")
        self.assertEqual(FakeProvider.seen[-1]["query"], "x=1")
        self.assertEqual(FakeProvider.seen[-1]["path"], "/v1/chat/completions?x=1")

    def test_auth_errors(self):
        status, raw = self.call("sk-cell-bogus", {"model": "acme/one"}, expect=401)
        self.assertEqual(json.loads(raw)["error"]["code"], "unknown_key")
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/v1/chat/completions", data=b"{}",
            headers={"Content-Type": "application/json"})
        with self.assertRaises(urllib.error.HTTPError) as cm:
            urllib.request.urlopen(req)
        self.assertEqual(cm.exception.code, 401)

    def test_provider_binding(self):
        key = self.issue("cell-b")
        status, raw = self.call(key, {"model": "acme/one"}, path="/p/other/chat/completions",
                                expect=404)
        self.assertEqual(json.loads(raw)["error"]["code"], "unknown_provider")
        rc, out = self.cli("provider", "add", "other", "--base-url", "http://127.0.0.1:1/v1",
                           "--api-key-env", "FAKE_PROVIDER_KEY")
        status, raw = self.call(key, {"model": "acme/one"}, path="/p/other/chat/completions",
                                expect=403)
        self.assertEqual(json.loads(raw)["error"]["code"], "provider_not_allowed")
        self.cli("provider", "remove", "other")

    def test_token_quota_and_ledger(self):
        key = self.issue("cell-q", max_tokens_per_hour=2000)
        self.call(key, {"model": "acme/one"})
        self.call(key, {"model": "acme/one"})
        time.sleep(0.3)
        status, raw = self.call(key, {"model": "acme/one"}, expect=429)
        self.assertEqual(json.loads(raw)["error"]["code"], "max_tokens_per_hour")
        rc, out = self.cli("ledger", "verify")
        self.assertEqual(rc, 0, out)
        self.assertTrue(json.loads(out)["ok"])

    def test_cost_quota(self):
        self.cli("pricing", "set", "acme", "acme/two", "--input", "2", "--output", "8")
        key = self.issue("cell-c", max_cost_per_day=0.01)   # 0.006 per call
        self.call(key, {"model": "acme/two"})      # priced 2/8 per mtok
        self.call(key, {"model": "acme/two"})
        time.sleep(0.3)
        status, raw = self.call(key, {"model": "acme/two"}, expect=429)
        self.assertEqual(json.loads(raw)["error"]["code"], "max_cost_per_day")

    def test_concurrency(self):
        key = self.issue("cell-r", max_concurrent_requests=1)
        FakeProvider.delay = 0.6
        results = []
        t = threading.Thread(target=lambda: results.append(
            self.call(key, {"model": "acme/one"})))
        t.start()
        time.sleep(0.15)
        status, raw = self.call(key, {"model": "acme/one"}, expect=429)
        self.assertEqual(json.loads(raw)["error"]["code"], "max_concurrent_requests")
        t.join()
        FakeProvider.delay = 0.0
        self.assertEqual(results[0][0], 200)

    def test_revoke(self):
        rc, out = self.cli("key", "issue", "--principal", "cell-v", "--provider", "acme")
        j = json.loads(out)
        status, raw = self.call(j["key"], {"model": "acme/one"})
        self.assertEqual(status, 200)
        self.cli("key", "revoke", j["id"])
        status, raw = self.call(j["key"], {"model": "acme/one"}, expect=401)
        self.assertEqual(json.loads(raw)["error"]["code"], "key_revoked")

    def test_client_disconnect_counts_inflight(self):
        import socket
        key = self.issue("cell-d", max_concurrent_requests=1)
        FakeProvider.delay = 1.5
        body = json.dumps({"model": "acme/one"}).encode()
        s = socket.create_connection(("127.0.0.1", self.port))
        s.sendall(b"POST /v1/chat/completions HTTP/1.1\r\nHost: x\r\n"
                  b"Authorization: Bearer " + key.encode() + b"\r\n"
                  b"Content-Type: application/json\r\nContent-Length: "
                  + str(len(body)).encode() + b"\r\nConnection: close\r\n\r\n" + body)
        meter = self.srv.RequestHandlerClass.meter
        deadline = time.time() + 2.0
        while meter.inflight.get("cell-d", 0) == 0 and time.time() < deadline:
            time.sleep(0.02)            # proxy has entered the request
        self.assertEqual(meter.inflight.get("cell-d", 0), 1)
        s.close()                       # client goes away mid-request
        time.sleep(0.2)
        status, raw = self.call(key, {"model": "acme/one"}, expect=429)
        self.assertEqual(json.loads(raw)["error"]["code"], "max_concurrent_requests")
        time.sleep(2.0)
        FakeProvider.delay = 0.0
        status, raw = self.call(key, {"model": "acme/one"})
        self.assertEqual(status, 200)


if __name__ == "__main__":
    unittest.main()
