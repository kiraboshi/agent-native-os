#!/usr/bin/env bash
# provision-cell.sh — one-time root setup for one cell (spec/cell.md §4).
#
# Creates the cell's Linux principal (agentctl-cell-<id>), gives it ownership
# of its state root, creates its network namespace (loopback-only by default),
# and prepares its cgroup v2 node. Idempotent; mirrors the
# provision-service-account.sh contract.
#
# Usage:
#   scripts/provision-cell.sh --check --cell c-<8hex>
#   sudo scripts/provision-cell.sh --apply --cell c-<8hex>
#   sudo scripts/provision-cell.sh --uninstall --cell c-<8hex>
#
# Exit codes: 0 success/healthy, 1 failure/drift, 2 usage, 3 NEEDS_ROOT.
set -euo pipefail

DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CELL_ID=""
ACTION=""
SHELL_BIN=/usr/sbin/nologin
CGROOT=/sys/fs/cgroup/agentctl-cells

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --check|--apply|--uninstall) ACTION=${1#--}; shift ;;
    --cell) CELL_ID=${2:?missing value for --cell}; shift 2 ;;
    --help|-h) usage ;;
    *) echo "provision-cell: unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$ACTION" ] && [ -n "$CELL_ID" ] || usage
if ! [[ "$CELL_ID" =~ ^c-[0-9a-f]{8}$ ]]; then
  echo "provision-cell: invalid cell id: $CELL_ID (want c-<8hex>)" >&2
  exit 1
fi

ACCOUNT="agentctl-cell-${CELL_ID}"
CELL_DIR="$DIR/cells/$CELL_ID"
NETNS="cell-${CELL_ID}"
CGROUP="$CGROOT/cell-${CELL_ID}.slice"
CELL_JSON="$CELL_DIR/cell.json"

if [ "$ACTION" = "apply" ] || [ "$ACTION" = "uninstall" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "NEEDS_ROOT: run this once with root privileges:"
    echo "  sudo $0 --$ACTION --cell $CELL_ID"
    exit 3
  fi
fi

# Planned UID comes from cell.json (allocation registry); refuse drift.
planned_uid() {
  python3 - "$CELL_JSON" <<'EOF'
import json, sys
try:
    c = json.load(open(sys.argv[1]))
    print(c["uid"])
except Exception:
    print("")
EOF
}

apply_account() {
  local uid
  uid=$(planned_uid)
  if ! [[ "$uid" =~ ^2[0-9]{4}$ ]] || [ "$uid" -lt 20000 ] || [ "$uid" -gt 29999 ]; then
    echo "provision-cell: cell.json uid missing or outside 20000-29999: '$uid'" >&2
    exit 1
  fi
  if ! id "$ACCOUNT" >/dev/null 2>&1; then
    useradd --system --uid "$uid" --no-create-home --home-dir /nonexistent \
      --shell "$SHELL_BIN" --comment "agentctl cell $CELL_ID" "$ACCOUNT"
  fi
  usermod --shell "$SHELL_BIN" --home /nonexistent "$ACCOUNT"
  usermod --groups "" "$ACCOUNT"
  echo "OK       account $ACCOUNT uid=$uid"
}

apply_ownership() {
  [ -d "$CELL_DIR" ] || { echo "provision-cell: no state root $CELL_DIR" >&2; exit 1; }
  chown root:"$ACCOUNT" "$CELL_DIR"
  chmod 0750 "$CELL_DIR"
  # cell-writable subtrees (0700, cell UID)
  local sub
  for sub in runtime dsh-home workspace agent-xmpp comms budget mirror; do
    [ -d "$CELL_DIR/$sub" ] || continue
    chown -R "$ACCOUNT:$ACCOUNT" "$CELL_DIR/$sub"
    chmod 0700 "$CELL_DIR/$sub"
  done
  chmod 0750 "$CELL_DIR/evidence" 2>/dev/null || true
  chown root:"$ACCOUNT" "$CELL_JSON" 2>/dev/null || true
  chmod 0640 "$CELL_JSON" 2>/dev/null || true
  echo "OK       ownership $CELL_DIR (root:$ACCOUNT 0750; subtrees 0700)"
}

apply_netns() {
  if ! command -v ip >/dev/null 2>&1; then
    echo "provision-cell: ip(8) not found; cannot create netns" >&2
    exit 1
  fi
  if ! ip netns list | grep -qx "$NETNS"; then
    ip netns add "$NETNS"
  fi
  ip -n "$NETNS" link set lo up
  echo "OK       netns $NETNS (loopback only)"
}

# Read one field from cell.json (controller-owned): $1 = dotted path.
cell_field() {
  python3 - "$CELL_JSON" "$1" <<'PY'
import json, sys
try:
    c = json.load(open(sys.argv[1]))
    v = c
    for k in sys.argv[2].split("."):
        v = v.get(k) if isinstance(v, dict) else None
    print("" if v is None else v)
except Exception:
    print("")
PY
}

# "8G" -> bytes
to_bytes() {
  python3 - "$1" <<'PY'
import sys
s = sys.argv[1].strip()
m = {"K": 1024, "M": 1024**2, "G": 1024**3, "T": 1024**4}
if s and s[-1] in m and s[:-1].isdigit():
    print(int(s[:-1]) * m[s[-1]])
else:
    print(s if s.isdigit() else "")
PY
}

apply_cgroup() {
  # Create the cell slice under agentctl-cells.slice and write the limits
  # from cell.json (spec/cell.md §4): memory.max/high (85%), swap.max=0,
  # pids.max, cpu.max, cpu.weight, io.max best-effort. Degrade contract
  # (§6.1): a missing controller/limit is recorded unapplied, never fatal.
  if [ ! -w /sys/fs/cgroup ]; then
    echo "DEGRADED cgroup: /sys/fs/cgroup not writable; limits unapplied"
    return 0
  fi
  mkdir -p "$CGROUP"
  # delegate controllers from the parent slice (best effort)
  printf '+memory +pids +cpu +io\n' > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || true
  local mem pids cpu applied=() missing=()
  mem=$(to_bytes "$(cell_field cgroup.memory_max)")
  pids=$(cell_field cgroup.pids_max)
  cpu=$(cell_field cgroup.cpu_max)
  if [ -n "$mem" ]; then
    if echo "$mem" > "$CGROUP/memory.max" 2>/dev/null; then applied+=(memory.max); else missing+=(memory.max); fi
    if echo $(( mem * 85 / 100 )) > "$CGROUP/memory.high" 2>/dev/null; then applied+=(memory.high); else missing+=(memory.high); fi
  fi
  if echo 0 > "$CGROUP/memory.swap.max" 2>/dev/null; then applied+=(memory.swap.max); else missing+=(memory.swap.max); fi
  if [ -n "$pids" ]; then
    if echo "$pids" > "$CGROUP/pids.max" 2>/dev/null; then applied+=(pids.max); else missing+=(pids.max); fi
  fi
  if [ -n "$cpu" ]; then
    if echo "$cpu" > "$CGROUP/cpu.max" 2>/dev/null; then applied+=(cpu.max); else missing+=(cpu.max); fi
  fi
  # io.max is host-dependent (no io controller here): record as unapplied
  missing+=(io.max)
  echo "OK       cgroup $CGROUP applied=[${applied[*]:-}] unapplied=[${missing[*]:-}]"
  python3 - "$CELL_JSON" "${applied[*]:-}" "${missing[*]:-}" <<'PY'
import json, os, sys
p, applied, missing = sys.argv[1], sys.argv[2].split(), sys.argv[3].split()
try:
    c = json.load(open(p))
except Exception:
    sys.exit(0)
c.setdefault("cgroup", {}).setdefault("applied", {})
c["cgroup"]["applied"] = {k: True for k in applied}
c["cgroup"]["unapplied"] = {k: True for k in missing}
tmp = p + ".tmp"
with open(tmp, "w") as f:
    json.dump(c, f, indent=2, sort_keys=True)
os.replace(tmp, p)
PY
}

check_all() {
  local fail=0
  if id "$ACCOUNT" >/dev/null 2>&1; then
    local uid gid shell groups
    uid=$(getent passwd "$ACCOUNT" | awk -F: '{print $3}')
    gid=$(getent passwd "$ACCOUNT" | awk -F: '{print $4}')
    shell=$(getent passwd "$ACCOUNT" | awk -F: '{print $7}')
    groups=$(id -nG "$ACCOUNT" 2>/dev/null || true)
    echo "OK       account $ACCOUNT uid=$uid gid=$gid shell=$shell groups=[$groups]"
    [ "$shell" = "$SHELL_BIN" ] || { echo "DRIFT    shell $shell"; fail=1; }
    [ "$uid" = "$(planned_uid)" ] || { echo "DRIFT    uid $uid != cell.json $(planned_uid)"; fail=1; }
  else
    echo "MISSING  account $ACCOUNT"; fail=1
  fi
  if [ -d "$CELL_DIR" ]; then
    local owner mode
    owner=$(stat -c '%U:%G' "$CELL_DIR"); mode=$(stat -c '%a' "$CELL_DIR")
    if [ "$owner" = "root:$ACCOUNT" ] && [ "$mode" = "750" ]; then
      echo "OK       $CELL_DIR root:$ACCOUNT 750"
    else
      echo "DRIFT    $CELL_DIR is $owner $mode"; fail=1
    fi
  else
    echo "MISSING  $CELL_DIR"; fail=1
  fi
  if ip netns list 2>/dev/null | grep -qx "$NETNS"; then
    echo "OK       netns $NETNS"
  else
    echo "MISSING  netns $NETNS"; fail=1
  fi
  [ -d "$CGROUP" ] && echo "OK       cgroup $CGROUP" || echo "MISSING  cgroup $CGROUP (degraded)"
  return $fail
}

case "$ACTION" in
  apply)
    apply_account
    apply_ownership
    apply_netns
    apply_cgroup
    echo "APPLIED cell $CELL_ID ($ACCOUNT)"
    ;;
  check)
    check_all || { echo "NEEDS_ROOT: sudo $0 --apply --cell $CELL_ID"; exit 1; }
    echo "OK       cell $CELL_ID provisioned"
    ;;
  uninstall)
    ip netns del "$NETNS" 2>/dev/null || true
    [ -d "$CGROUP" ] && rmdir "$CGROUP" 2>/dev/null || true
    if id "$ACCOUNT" >/dev/null 2>&1; then
      userdel "$ACCOUNT" || true
    fi
    echo "UNINSTALLED cell $CELL_ID ($ACCOUNT)"
    ;;
esac
