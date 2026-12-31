#!/usr/bin/env bash
# hs_ctl.sh — version-aware, non-mutating interface between agents and Headscale.
#
# Why this wrapper exists (verified against real 0.29.9 and 0.30.0-beta.1 binaries):
#   - 0.29 CLI: `configtest` WRITES/MIGRATES the DB and creates a Noise key;
#     `policy check -f <f>` needs the running server via unix socket; `health` is a
#     CLI verb (renamed `debug health` in 0.30); `help` exists on 0.29 and is
#     REMOVED on 0.30 (`unknown command "help"`).
#   - 0.30 CLI: `check all <file>` and `check policy <file>` are offline file checks
#     (no server/DB writes); `policy reload` reloads policy server-side; `policy set
#     --dry-run <file>` validates against live users/nodes without applying;
#     `nodes list -o json` uses camelCase keys and string IDs (0.29 snake_case + int
#     IDs + `null` for empty list + omitted falsy fields).
#   - SIGHUP reload on 0.29 APPLIES a policy whose `tests` FAIL (verified live:
#     old tcp:443 replaced by tcp:22 despite ERR reloading policy test failure).
#     0.30 refuses failed-test reloads and keeps last valid policy.
#   - CLI calls can hang ~30s on 0.29.7+ when GitHub is unreachable (issue #3639).
#     Every call here runs under `timeout --kill-after=5` and reads HTTP /health
#     for liveness instead of `headscale health`.
#
# HARD SAFETY PROPERTY: hs_ctl.sh exposes ONLY read/validate verbs. It contains no
# code path for deleting nodes/keys, mutating users, setting policy into DB,
# writing live SQLite, or restarting services. Production mutations must go
# through an approval-gated CI job or root wrapper that verifies approval_gate.py.
#
# Config via env:
#   HEADSCALE_BIN     (default /usr/bin/headscale)
#   HEADSCALE_CONFIG  (default /etc/headscale/config.yaml)
#   HS_TIMEOUT        seconds per CLI call (default 15)
#   HS_HEALTH_URL     override http://.../health URL (useful for tests)
#   HS_SERVER_SERIES  override detected series "0.29"/"0.30" (tests only)
#   HS_ALLOW_HTTP=1   allow http server_url in lint (local staging only)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "${HEADSCALE_BIN:-}" ]]; then
  if [[ -x /opt/headscale/current/headscale ]]; then
    HEADSCALE_BIN="/opt/headscale/current/headscale"
  else
    HEADSCALE_BIN="/usr/bin/headscale"
  fi
fi
BIN="$HEADSCALE_BIN"
CFG="${HEADSCALE_CONFIG:-/etc/headscale/config.yaml}"
TMO="${HS_TIMEOUT:-15}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config|-c) CFG="$2"; shift 2 ;;
    --bin) BIN="$2"; shift 2 ;;
    *) break ;;
  esac
done

VERB="${1:-}"
if [[ -z "$VERB" ]]; then
  echo "usage: hs_ctl.sh [--config cfg] [--bin binary] <series|version|health|config-check|policy-lint|policy-check|policy-dry-run|nodes-summary|nodes-list-raw|policy-get|live-policy-check> [args]" >&2
  exit 64
fi
shift || true

detect_series() {
  if [[ -n "${HS_SERVER_SERIES:-}" ]]; then
    printf '%s' "$HS_SERVER_SERIES"
    return 0
  fi
  local out
  if ! out="$(timeout --kill-after=5 "${TMO}" "$BIN" version -o json 2>/dev/null)"; then
    printf 'unknown'
    return 0
  fi
  OUT_JSON="$out" python3 - <<'PY'
import json, os, re
s = os.environ.get("OUT_JSON", "")
i, j = s.find("{"), s.rfind("}")
if i == -1 or j == -1:
    print("unknown")
else:
    try:
        d = json.loads(s[i:j+1])
        v = str(d.get("version") or d.get("Version") or "")
        m = re.search(r"v?(\d+\.\d+)\.", v)
        print(m.group(1) if m else "unknown")
    except Exception:
        print("unknown")
PY
}

SERIES="$(detect_series)"

require_supported_series() {
  if [[ "$SERIES" != "0.29" && "$SERIES" != "0.30" ]]; then
    python3 -c 'import json,sys; print(json.dumps({"ok":False,"error":f"unsupported or undetectable headscale series ({sys.argv[1]}) — failing closed instead of guessing CLI flags; run staging discovery first"}, indent=2))' "$SERIES"
    exit 3
  fi
}

json_result_from_run() {
  # Usage: json_result_from_run <rc> <stdout> <stderr> <context> [extra-json-key=val]
  python3 - "$@" <<'PY'
import json, sys
rc = int(sys.argv[1])
out, err, ctx = sys.argv[2], sys.argv[3], sys.argv[4]
print(json.dumps({"ok": rc == 0, "rc": rc, "context": ctx, "stdout_tail": out[-3000:], "stderr_tail": err[-2000:]}, indent=2, sort_keys=True))
PY
}

case "$VERB" in
  series)
    printf '%s\n' "$SERIES"
    ;;

  version)
    require_supported_series
    timeout --kill-after=5 "${TMO}" "$BIN" version -o json
    ;;

  health)
    URL="${HS_HEALTH_URL:-}"
    if [[ -z "$URL" ]]; then
      URL="$(CFG_PATH="$CFG" python3 - "$SCRIPT_DIR" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
try:
    from yaml_subset import parse_yaml
    cfg = parse_yaml(open(os.environ["CFG_PATH"], encoding="utf-8").read())
    la = str(cfg.get("listen_addr") or "127.0.0.1:8080")
    if la.startswith("["):
        host, _, port = la.partition("]")
        host = "127.0.0.1" if host[1:] in ("::", "::0") else host[1:]
        port = port.lstrip(":")
    else:
        host, _, port = la.partition(":")
        if host in ("0.0.0.0", "", "::"):
            host = "127.0.0.1"
    if host.startswith("["):
        url = f"http://{host}:{port}/health"
    elif ":" in host:
        url = f"http://[{host}]:{port}/health"
    else:
        url = f"http://{host}:{port}/health"
    print(url)
except Exception:
    print("http://127.0.0.1:8080/health")
PY
)"
    fi
    TMPB="$(mktemp)"
    trap 'rm -f "$TMPB"' EXIT
    set +e
    CODE="$("${HS_CURL:-curl}" --silent --show-error --max-time 5 -o "$TMPB" -w '%{http_code}' "$URL" 2>/dev/null)"
    CRC=$?
    set -e
    BODY="$(head -c 2000 "$TMPB" 2>/dev/null || true)"
    rm -f "$TMPB"
    trap - EXIT
    CODE="$CODE" CRC="$CRC" BODY="$BODY" python3 - <<'PY'
import json, os
code = int(os.environ["CODE"] or "0")
crc = int(os.environ["CRC"])
body = os.environ.get("BODY", "")
ok = crc == 0 and code == 200 and '"pass"' in body.replace(" ", "")
print(json.dumps({"ok": ok, "http_status": code, "curl_exit": crc, "body": body[:1000]}, indent=2, sort_keys=True))
PY
    [[ "$CRC" == "0" && "$CODE" == "200" ]] || exit 1
    ;;

  config-check)
    require_supported_series
    TARGET_CFG="${1:-$CFG}"
    EXTRA=()
    if [[ "${HS_ALLOW_HTTP:-0}" == "1" ]]; then EXTRA+=(--allow-http); fi
    python3 "$SCRIPT_DIR/hs_config_lint.py" "$TARGET_CFG" --target "$SERIES" --binary "$BIN" "${EXTRA[@]}"
    ;;

  policy-lint)
    F="${1:?policy file required}"
    python3 "$SCRIPT_DIR/hs_policy_lint.py" "$F"
    ;;

  policy-check)
    F="${1:?policy file required}"
    require_supported_series
    # Static lint always runs first; fail before touching the running server if footguns present.
    python3 "$SCRIPT_DIR/hs_policy_lint.py" "$F" >/dev/null || {
      echo '{"ok":false,"stage":"static-lint","error":"policy failed hs_policy_lint.py — run hs_ctl.sh policy-lint <file> for details"}'
      exit 1
    }
    set +e
    if [[ "$SERIES" == "0.30" ]]; then
      OUT="$(timeout --kill-after=5 "${TMO}" "$BIN" check policy "$F" 2>&1)"
      RC=$?
    else
      OUT="$(timeout --kill-after=5 "${TMO}" "$BIN" -c "$CFG" policy check --file "$F" 2>&1)"
      RC=$?
    fi
    set -e
    python3 -c 'import json,sys; print(json.dumps({"ok":int(sys.argv[1])==0,"rc":int(sys.argv[1]),"series":sys.argv[2],"mode":"0.30 check policy (offline file+tests)" if sys.argv[2]=="0.30" else "0.29 policy check via local socket (read-only)","output":sys.argv[3][-2000:]}, indent=2))' "$RC" "$SERIES" "$OUT"
    [[ "$RC" == "0" ]]
    ;;

  policy-dry-run)
    F="${1:?policy file required}"
    require_supported_series
    python3 "$SCRIPT_DIR/hs_policy_lint.py" "$F" >/dev/null || {
      echo '{"ok":false,"stage":"static-lint","error":"policy failed static lint"}'
      exit 1
    }
    if [[ "$SERIES" != "0.30" ]]; then
      echo '{"ok":false,"supported":false,"series":"0.29","error":"0.29 has NO policy set --dry-run AND applies policies whose tests fail on SIGHUP reload (empirically verified on v0.29.9). Never blind-reload 0.29 from unverified files: rehearse reload on an isolated loopback staging headscale instance with a DB snapshot copy, then apply via policy-change runbook."}'
      exit 1
    fi
    set +e
    OUT="$(timeout --kill-after=5 "${TMO}" "$BIN" -c "$CFG" policy set --dry-run "$F" 2>&1)"
    RC=$?
    set -e
    python3 -c 'import json,sys; print(json.dumps({"ok":int(sys.argv[1])==0,"rc":int(sys.argv[1]),"series":"0.30","mode":"policy set --dry-run against live users/nodes (non-mutating)","output":sys.argv[2][-3000:]}, indent=2))' "$RC" "$OUT"
    [[ "$RC" == "0" ]]
    ;;

  nodes-list-raw)
    require_supported_series
    echo "note: raw node JSON contains machine/node keys; prefer nodes-summary and do not paste raw output into LLM context" >&2
    timeout --kill-after=5 "${TMO}" "$BIN" -c "$CFG" nodes list -o json
    ;;

  nodes-summary)
    require_supported_series
    EXTRA=()
    if [[ "${1:-}" == "--include-addresses" ]]; then EXTRA+=(--include-addresses); fi
    set +e
    OUT="$(timeout --kill-after=5 "${TMO}" "$BIN" -c "$CFG" nodes list -o json 2>/dev/null)"
    RC=$?
    set -e
    if [[ "$RC" != "0" ]]; then
      python3 -c 'import json,sys; print(json.dumps({"ok":False,"rc":int(sys.argv[1]),"error":"nodes list failed — server down or socket unreachable; run hs_ctl.sh health"}, indent=2))' "$RC"
      exit "$RC"
    fi
    printf '%s' "$OUT" | python3 "$SCRIPT_DIR/hs_nodes_summary.py" "${EXTRA[@]}"
    ;;

  policy-get)
    require_supported_series
    timeout --kill-after=5 "${TMO}" "$BIN" -c "$CFG" policy get -o json
    ;;

  live-policy-check)
    require_supported_series
    FARGS=()
    if [[ $# -ge 2 && "$1" == "--file" ]]; then FARGS+=(--file "$2"); fi
    set +e
    OUT="$(timeout --kill-after=5 "${TMO}" "$BIN" -c "$CFG" policy get -o json 2>&1)"
    RC=$?
    set -e
    if [[ "$RC" != "0" ]]; then
      python3 -c 'import json,sys; print(json.dumps({"ok":False,"loaded":False,"rc":int(sys.argv[1]),"error":"policy get failed — either NO policy is active (policy.path empty or invalid policy.mode on 0.29 -> server runs ALLOW-ALL despite /health 200!) or socket/server unreachable. Inspect stderr_tail.","stderr_tail":sys.argv[2][-1500:]}, indent=2))' "$RC" "$OUT"
      exit 1
    fi
    printf '%s' "$OUT" | python3 "$SCRIPT_DIR/live_policy_summary.py" "${FARGS[@]}"
    ;;

  *)
    echo "unknown hs_ctl verb: $VERB (note: mutating verbs are intentionally NOT in hs_ctl.sh)" >&2
    exit 64
    ;;
esac
