#!/usr/bin/env bash
# One-command reproducible verification of the headscale-ops agent team and guardrails.
# Never touches a live ~/.dsh profile or any production Headscale path.
#
# Options:
#   --dsl-dir <path>              agent-system-dsl checkout (default: $AGENT_DSL_DIR or known local checkout)
#   --real-binaries-dir <dir>     dir with headscale_0.29.9_linux_amd64 & headscale_0.30.0-beta.1_linux_amd64
#   --fetch-test-binaries <dir>   download official pinned test binaries into <dir> and SHA-256 verify first
#   --skip-runtime-check          skip DSH in-process and agent-dsl check runtime tests

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_OPS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUNDLE_DIR="$HS_OPS_DIR/bundle"
DSL_DIR="${AGENT_DSL_DIR:-/home/kirakira/Documents/deepseek-harness/default-workspace/dsh-agent-system-dsl}"
REAL_BINS_DIR="${HS_TEST_BINS_DIR:-}"
FETCH_DIR=""
SKIP_RUNTIME=0
SKIP_FETCH=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dsl-dir) DSL_DIR="$2"; shift 2 ;;
    --real-binaries-dir) REAL_BINS_DIR="$2"; shift 2 ;;
    --fetch-test-binaries) FETCH_DIR="$2"; shift 2 ;;
    --skip-runtime-check) SKIP_RUNTIME=1; shift ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
done

B29_NAME="headscale_0.29.9_linux_amd64"
B30_NAME="headscale_0.30.0-beta.1_linux_amd64"

if [[ -n "$FETCH_DIR" ]]; then
  mkdir -p "$FETCH_DIR"
  chmod 0700 "$FETCH_DIR"
  for pair in "0.29.9:$B29_NAME" "0.30.0-beta.1:$B30_NAME"; do
    ver="${pair%%:*}"
    name="${pair#*:}"
    if [[ ! -f "$FETCH_DIR/$name" ]]; then
      curl -fsSL --max-time 120 -o "$FETCH_DIR/$name" \
        "https://github.com/juanfont/headscale/releases/download/v${ver}/$name"
      chmod 0755 "$FETCH_DIR/$name"
    fi
    curl -fsSL --max-time 30 -o "$FETCH_DIR/checksums-${ver}.txt" \
      "https://github.com/juanfont/headscale/releases/download/v${ver}/checksums.txt"
    (cd "$FETCH_DIR" && grep -E " ${name}\$" "checksums-${ver}.txt" | sha256sum -c -)
  done
  REAL_BINS_DIR="$FETCH_DIR"
fi

if [[ -n "$REAL_BINS_DIR" ]]; then
  for n in "$B29_NAME" "$B30_NAME"; do
    [[ -f "$REAL_BINS_DIR/$n" ]] || { echo "missing $REAL_BINS_DIR/$n" >&2; exit 2; }
  done
fi

echo "==> 1/6 agent-dsl validate & drift check"
node "$DSL_DIR/bin/agent-dsl.js" validate "$HS_OPS_DIR/agent-team.yml" --json
node "$DSL_DIR/bin/agent-dsl.js" build "$HS_OPS_DIR/agent-team.yml" -o "$BUNDLE_DIR" --check

echo "==> 2/6 bash syntax checks"
bash -n "$HS_OPS_DIR/scripts/hs_ctl.sh"
bash -n "$HS_OPS_DIR/scripts/wrappers/apply-policy.sh"
bash -n "$HS_OPS_DIR/scripts/wrappers/apply-release.sh"

echo "==> 3/6 offline unit tests + wrapper sandbox tests"
PYTHONWARNINGS="ignore::ResourceWarning" python3 -m unittest discover -s "$HS_OPS_DIR/scripts/tests" -p 'test_offline.py'
PYTHONWARNINGS="ignore::ResourceWarning" python3 -m unittest discover -s "$HS_OPS_DIR/scripts/tests" -p 'test_wrappers.py'

if [[ -n "$REAL_BINS_DIR" ]]; then
  echo "==> 4/6 real-binary integration tests (0.29.9 & 0.30.0-beta.1)"
  HS_TEST_BINS_DIR="$REAL_BINS_DIR" PYTHONWARNINGS="ignore::ResourceWarning" \
    python3 -m unittest discover -s "$HS_OPS_DIR/scripts/tests" -p 'test_real_binaries.py' -v
else
  echo "==> 4/6 real-binary integration tests SKIPPED (pass --real-binaries-dir or --fetch-test-binaries)"
fi

if [[ "$SKIP_RUNTIME" == "1" ]]; then
  echo "==> 5/6, 6/6 runtime checks SKIPPED (--skip-runtime-check)"
  exit 0
fi

RT_NM="${DSH_RUNTIME_NODE_MODULES:-/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules}"
DSD_BIN="${DSH_BIN:-/home/kirakira/.local/share/deepseek-harness/runtime/bin/dsh}"

if [[ -d "$RT_NM/@deepseek-ai/cordis" ]]; then
  echo "==> 5/6 in-process DSH runtime mount test (scripted LLM adapter, zero API calls)"
  DSH_RUNTIME_NODE_MODULES="$RT_NM" node --test "$HS_OPS_DIR/scripts/tests/test_runtime_bundle.mjs"
else
  echo "==> 5/6 in-process runtime test SKIPPED (runtime node_modules not found at $RT_NM)"
fi

if [[ -x "$DSD_BIN" ]]; then
  echo "==> 6/6 isolated runtime agent-dsl check (scratch DSH_HOME, never touches live profiles)"
  TMP_HOME="$(mktemp -d)"
  cleanup() { rm -rf "$TMP_HOME"; }
  trap cleanup EXIT
  export DSH_HOME="$TMP_HOME"
  "$DSD_BIN" --profile hsopscheck --from-default-profile web --dump-config > "$TMP_HOME/dump.yml" 2>"$TMP_HOME/err.log"
  PROF="$TMP_HOME/profiles/hsopscheck"
  PKG="$("${PYTHON_BIN:-python3}" -c "import json; print(json.load(open('$BUNDLE_DIR/package.json'))['name'])")"
  mkdir -p "$PROF/node_modules/@local"
  ln -s "$BUNDLE_DIR" "$PROF/node_modules/$PKG"
  PKG="$PKG" BDIR="$BUNDLE_DIR" PROF_PKG="$PROF/package.json" python3 - <<'PY'
import json, os
p = os.environ["PROF_PKG"]
pkg = os.environ["PKG"]
d = json.load(open(p))
d.setdefault("dependencies", {})[pkg] = "link:" + os.environ["BDIR"]
b = d["dsh"]["profile"]["bundles"]
if pkg not in b:
    b.append(pkg)
json.dump(d, open(p, "w"), indent=2)
PY
  CHECK_OUT="$(node "$DSL_DIR/bin/agent-dsl.js" check "$HS_OPS_DIR/agent-team.yml" --dsh "$DSD_BIN" --profile hsopscheck --json)"
  echo "$CHECK_OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["ok"] and not d["errors"], d; print("agent-dsl check OK (warnings:", [w["code"] for w in d["warnings"]], ")")'
  rm -rf "$TMP_HOME"
  trap - EXIT
fi

echo "ALL VERIFICATION PASSED"
