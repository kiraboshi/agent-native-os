#!/usr/bin/env python3
"""Scalability benchmark for llmproxy against the OCaml fake provider.

The fake upstream is `ocaml/llmproxy/_build/default/fake/fake_provider.exe`
(compiled, event-loop based, no GIL), so the measured latency/throughput is
the proxy's, not the harness's.

Each client thread is one "session": its own keep-alive connection and its
own proxy key (principal = session-N). The proxy process is sampled from
/proc for RSS, CPU, FDs and threads.

Usage:
  dune build && python3 ocaml/llmproxy/bench/sweep.py --workers 4 \
      --latency 0.05 --levels 25,100,200,400
"""
import argparse, json, os, socket, subprocess, sys, tempfile, threading, time
import http.client, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
EXE = os.path.join(ROOT, "ocaml/llmproxy/_build/default/bin/main.exe")
FAKE = os.path.join(ROOT, "ocaml/llmproxy/_build/default/fake/fake_provider.exe")


def proc_stats(pid):
    st = open(f"/proc/{pid}/status").read()
    rss = threads = 0
    for line in st.splitlines():
        if line.startswith("VmRSS:"): rss = int(line.split()[1])
        elif line.startswith("Threads:"): threads = int(line.split()[1])
    f = open(f"/proc/{pid}/stat").read().split()
    ticks = int(f[13]) + int(f[14])
    return rss, ticks, len(os.listdir(f"/proc/{pid}/fd")), threads


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--latency", type=float, default=0.05)
    ap.add_argument("--duration", type=float, default=4.0)
    ap.add_argument("--levels", default="25,100,200,400")
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--stream", action="store_true")
    args = ap.parse_args()

    up = subprocess.Popen([FAKE, "--port", "0", "--delay", str(args.latency)]
                          + (["--stream"] if args.stream else []),
                          stdout=subprocess.PIPE, text=True)
    up_port = int(up.stdout.readline())

    state = tempfile.mkdtemp(prefix="llmproxy-bench-")
    os.chmod(state, 0o700)
    env = dict(os.environ, FAKE_KEY="k")

    def run(*a):
        r = subprocess.run([EXE, *a], env=env, capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        return r.stdout

    run("provider", "--state", state, "add", "fake",
        "--base-url", f"http://127.0.0.1:{up_port}/v1", "--api-key-env", "FAKE_KEY", "--discover")
    maxn = max(int(x) for x in args.levels.split(","))
    keys = [json.loads(run("key", "--state", state, "issue",
                           "--principal", f"session-{i}", "--provider", "fake"))["key"]
            for i in range(maxn)]

    s = socket.socket(); s.bind(("127.0.0.1", 0)); pp = s.getsockname()[1]; s.close()
    proxy = subprocess.Popen([EXE, "serve", "--state", state, "--host", "127.0.0.1",
                              "--port", str(pp), "--workers", str(args.workers)],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(200):
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{pp}/health", timeout=1).read(); break
        except Exception: time.sleep(0.05)

    body = json.dumps({"model": "fake/model",
                       "messages": [{"role": "user", "content": "hi"}],
                       "max_tokens": 8, **({"stream": True} if args.stream else {})}).encode()
    results = []
    for n in [int(x) for x in args.levels.split(",")]:
        lat = []; errs = [0]; lock = threading.Lock(); stop = threading.Event()
        t0 = time.time()
        _, ticks0, _, _ = proc_stats(proxy.pid)

        def worker(i):
            conn = http.client.HTTPConnection("127.0.0.1", pp, timeout=60)
            while not stop.is_set():
                ts = time.time()
                try:
                    conn.request("POST", "/p/fake/chat/completions", body=body,
                                 headers={"Authorization": "Bearer " + keys[i],
                                          "Content-Type": "application/json"})
                    conn.getresponse().read()
                    with lock: lat.append(time.time() - ts)
                except Exception:
                    with lock: errs[0] += 1
                    try: conn.close()
                    except Exception: pass
                    conn = http.client.HTTPConnection("127.0.0.1", pp, timeout=60)

        threads = [threading.Thread(target=worker, args=(i,), daemon=True) for i in range(n)]
        for t in threads: t.start()
        time.sleep(args.duration); stop.set()
        for t in threads: t.join(timeout=30)
        wall = time.time() - t0
        rss, ticks, fds, thr = proc_stats(proxy.pid)
        lat.sort()
        results.append({
            "sessions": n, "ok": len(lat), "err": errs[0],
            "rps": round(len(lat) / wall, 1),
            "p50_ms": round(lat[len(lat)//2] * 1000, 1) if lat else None,
            "p95_ms": round(lat[int(len(lat)*0.95)] * 1000, 1) if lat else None,
            "rss_mb": round(rss / 1024, 1), "fds": fds, "threads": thr,
            "cpu_pct": round(100 * (ticks - ticks0) / os.sysconf("SC_CLK_TCK") / wall, 1),
        })
        print(json.dumps(results[-1]), file=sys.stderr, flush=True)

    proxy.terminate(); proxy.wait(timeout=10); up.terminate()
    print(json.dumps({"workers": args.workers, "latency_s": args.latency,
                      "stream": args.stream, "results": results}, indent=1))


if __name__ == "__main__":
    main()
