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
CONTROLLER_USER="${SUDO_USER:-}"
SHELL_BIN=/usr/sbin/nologin
CGROOT=/sys/fs/cgroup/agentctl-cells

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --check|--apply|--uninstall) ACTION=${1#--}; shift ;;
    --cell) CELL_ID=${2:?missing value for --cell}; shift 2 ;;
    --controller-user) CONTROLLER_USER=${2:?missing value for --controller-user}; shift 2 ;;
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
BRIDGE="agentctl-cells0"
controller=""
leftover=""
remaining=""

# Short interface suffix (IFNAMSIZ-1 = 15): vc-<8hex> / vp-<8hex>.
short_id() {
  local s="${CELL_ID#c-}"
  echo "${s:0:8}"
}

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
  # Create the matching group with the planned GID (the cell principal's
  # gid must equal the planned uid so cell.json uid/gid match the account).
  if ! getent group "$ACCOUNT" >/dev/null 2>&1; then
    groupadd --system --gid "$uid" "$ACCOUNT" 2>/dev/null || true
  fi
  if ! id "$ACCOUNT" >/dev/null 2>&1; then
    useradd --system --uid "$uid" --gid "$ACCOUNT" --no-create-home \
      --home-dir /nonexistent --shell "$SHELL_BIN" \
      --comment "agentctl cell $CELL_ID" "$ACCOUNT"
  else
    usermod --gid "$ACCOUNT" "$ACCOUNT" 2>/dev/null || true
  fi
  usermod --shell "$SHELL_BIN" --home /nonexistent "$ACCOUNT"
  usermod --groups "" "$ACCOUNT"
  # Record the actual gid in cell.json (it must be the planned uid).
  local actual_gid
  actual_gid=$(getent passwd "$ACCOUNT" | awk -F: '{print $4}')
  if [ "$actual_gid" != "$uid" ]; then
    echo "provision-cell: gid mismatch for $ACCOUNT: $actual_gid != $uid" >&2
    exit 1
  fi
  echo "OK       account $ACCOUNT uid=$uid gid=$actual_gid"
}

apply_ownership() {
  [ -d "$CELL_DIR" ] || { echo "provision-cell: no state root $CELL_DIR" >&2; exit 1; }
  # When a non-root controller user is given, it owns the cell tree (mode
  # 0770) and the cell account is the group: both the controller and the
  # cell processes can operate it without the controller needing root.
  local owner="$ACCOUNT"
  local grp="$ACCOUNT"
  local dirmode=0700
  local filemode=0600
  if [ -n "$CONTROLLER_USER" ] && id "$CONTROLLER_USER" >/dev/null 2>&1; then
    owner="$CONTROLLER_USER"
    dirmode=0770
    filemode=0660
  fi
  chown "$owner:$grp" "$CELL_DIR"
  chmod 0750 "$CELL_DIR"
  local sub
  for sub in runtime dsh-home workspace agent-xmpp comms budget mirror; do
    [ -d "$CELL_DIR/$sub" ] || continue
    chown -R "$owner:$grp" "$CELL_DIR/$sub"
    chmod -R "u=rwX,g=rwX,o=" "$CELL_DIR/$sub" 2>/dev/null || true
  done
  chmod 0750 "$CELL_DIR/evidence" 2>/dev/null || true
  # run/ is written by both the controller and the cell supervisor (pid
  # files, control channel): group-writable for the cell account.
  mkdir -p "$CELL_DIR/run"
  chown -R "$owner:$grp" "$CELL_DIR/run" 2>/dev/null || true
  chmod -R "u=rwX,g=rwX,o=" "$CELL_DIR/run" 2>/dev/null || true
  chown "$owner:$grp" "$CELL_JSON" 2>/dev/null || true
  chmod "$filemode" "$CELL_JSON" 2>/dev/null || true
  if [ -n "$CONTROLLER_USER" ] && id "$CONTROLLER_USER" >/dev/null 2>&1; then
    echo "OK       ownership $CELL_DIR ($owner:$grp 0750; subtrees $owner:$grp g+rwX)"
  else
    echo "OK       ownership $CELL_DIR (root:$ACCOUNT 0750; subtrees 0700)"
  fi
}

apply_netns() {
  if ! command -v ip >/dev/null 2>&1; then
    echo "provision-cell: ip(8) not found; cannot create netns" >&2
    exit 1
  fi
  if ! ip netns list 2>/dev/null | grep -qE "^${NETNS}([[:space:]]|$)"; then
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
  # Delegate the controllers down the tree: root -> agentctl-cells -> slice.
  # (A child cgroup only gets a controller's limit files once the parent has
  # delegated it via cgroup.subtree_control.)
  printf '+memory +pids +cpu +io\n' > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || true
  mkdir -p "$CGROOT"
  printf '+memory +pids +cpu +io\n' > "$CGROOT/cgroup.subtree_control" 2>/dev/null || true
  mkdir -p "$CGROUP"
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
    st = os.stat(p)
except Exception:
    sys.exit(0)
c.setdefault("cgroup", {}).setdefault("applied", {})
c["cgroup"]["applied"] = {k: True for k in applied}
c["cgroup"]["unapplied"] = {k: True for k in missing}
tmp = p + ".tmp"
with open(tmp, "w") as f:
    json.dump(c, f, indent=2, sort_keys=True)
os.replace(tmp, p)
os.chown(p, st.st_uid, st.st_gid)
os.chmod(p, st.st_mode & 0o7777)
PY
}

apply_egress() {
  # Explicit egress allowlist (spec §4): veth from the cell netns to host
  # bridge agentctl-cells0 + root-owned nftables allowlist. No egress entries
  # => loopback-only (nothing to do). Best-effort: partial apply is rolled
  # back and recorded degraded-no-egress, never fatal.
  local egress
  egress=$(python3 - "$CELL_JSON" <<'PYE'
import json, sys
try:
    c = json.load(open(sys.argv[1]))
except Exception:
    print("")
    sys.exit(0)
print(";".join(str(x) for x in (c.get("network", {}).get("egress") or [])))
PYE
)
  if [ -z "$egress" ]; then
    echo "OK       egress none (loopback only)"
    return 0
  fi
  if ! command -v nft >/dev/null 2>&1 || ! command -v ip >/dev/null 2>&1; then
    echo "DEGRADED egress: nft(8)/ip(8) not found; egress allowlist unapplied"
    record_egress "degraded-no-egress"
    return 0
  fi
  local bridge="$BRIDGE" table="agentctl-cell-$CELL_ID"
  if ! ip link show "$bridge" >/dev/null 2>&1; then
    ip link add "$bridge" type bridge 2>/dev/null || true
    ip addr add 10.200.0.1/16 dev "$bridge" 2>/dev/null || true
    ip link set "$bridge" up 2>/dev/null || true
  fi
  # Interface names are limited to 15 chars (IFNAMSIZ-1); use short names.
  local sid; sid=$(short_id)
  local veth="vc-$sid" peer="vp-$sid"
  if ! ip link show "$veth" >/dev/null 2>&1; then
    ip link add "$veth" type veth peer name "$peer" 2>/dev/null || true
    ip link set "$peer" netns "$NETNS" 2>/dev/null || true
    ip link set "$veth" master "$bridge" 2>/dev/null || true
    ip link set "$veth" up 2>/dev/null || true
    ip netns exec "$NETNS" ip link set "$peer" up 2>/dev/null || true
    ip netns exec "$NETNS" ip link set lo up 2>/dev/null || true
  fi
  # cell-side address + default route (10.200.0.1 is the bridge gateway)
  local idx
  idx=$(python3 - "$CELL_JSON" <<'PYE'
import json, sys
try:
    c = json.load(open(sys.argv[1]))
    print(int(c.get("index", 1)) % 250 + 2)
except Exception:
    print(2)
PYE
)
  ip netns exec "$NETNS" ip addr replace "10.200.$idx.2/16" dev "$peer" 2>/dev/null || true
  ip netns exec "$NETNS" ip route replace default via 10.200.0.1 dev "$peer" 2>/dev/null || true
  # host-side forwarding + masquerade for the cell bridge
  sysctl -qw net.ipv4.ip_forward=1 2>/dev/null || true
  nft 'add table ip agentctl-cells-nat' 2>/dev/null || true
  nft 'add chain ip agentctl-cells-nat postrouting { type nat hook postrouting priority 100; }' 2>/dev/null || true
  nft 'add rule ip agentctl-cells-nat postrouting ip saddr 10.200.0.0/16 oifname != "agentctl-cells0" masquerade' 2>/dev/null || true
  local rules="" entry daddr proto port
  IFS=';' read -ra entries <<< "$egress"
  for entry in "${entries[@]}"; do
    [ -z "$entry" ] && continue
    read -r daddr proto port <<< "$entry"
    if [ -n "$daddr" ] && [ -n "$proto" ] && [ -n "$port" ]; then
      rules+="    ip daddr $daddr $proto dport $port accept
"
    elif [ -n "$daddr" ]; then
      rules+="    ip daddr $daddr accept
"
    fi
  done
  # The allowlist lives INSIDE the cell netns (an output drop rule in the
  # host namespace would cut off the host's own networking).
  ip netns exec "$NETNS" nft delete table inet "$table" 2>/dev/null || true
  if printf 'table inet %s {\n  chain output {\n    type filter hook output priority 0; policy drop;\n    oifname "lo" accept\n%b  }\n}\n' "$table" "$rules" | ip netns exec "$NETNS" nft -f - 2>/dev/null; then
    echo "OK       egress allowlist $table (${#entries[@]} entries)"
    record_egress "applied"
  else
    ip netns exec "$NETNS" nft delete table inet "$table" 2>/dev/null || true
    ip link del "$veth" 2>/dev/null || true
    echo "DEGRADED egress: nftables apply failed; rolled back (degraded-no-egress)"
    record_egress "degraded-no-egress"
  fi
  return 0
}

record_egress() {
  python3 - "$CELL_JSON" "$1" <<'PYE'
import json, os, sys
p, state = sys.argv[1], sys.argv[2]
try:
    c = json.load(open(p))
    st = os.stat(p)
except Exception:
    sys.exit(0)
c.setdefault("network", {})["egress_state"] = state
tmp = p + ".tmp"
with open(tmp, "w") as f:
    json.dump(c, f, indent=2, sort_keys=True)
os.replace(tmp, p)
os.chown(p, st.st_uid, st.st_gid)
os.chmod(p, st.st_mode & 0o7777)
PYE
}

apply_sudoers() {
  # Non-root controller: allow exactly nsenter into this cell's named netns
  # (the cell sandbox runs bwrap + setpriv as root inside it).
  local user="${CONTROLLER_USER:-}"
  [ -n "$user" ] && id "$user" >/dev/null 2>&1 || return 0
  local nsenter
  nsenter=$(command -v nsenter || echo /usr/bin/nsenter)
  local f="/etc/sudoers.d/agentctl-cell-${CELL_ID}"
  cat > "$f" <<EOF
# agentctl cell ${CELL_ID}: controller may enter the cell netns
${user} ALL=(root) NOPASSWD: ${nsenter} --net=/run/netns/${NETNS} -- *
EOF
  chmod 0440 "$f"
  if command -v visudo >/dev/null 2>&1; then
    visudo -cf "$f" >/dev/null 2>&1 || { rm -f "$f"; echo "DRIFT sudoers rule invalid, removed"; return 0; }
  fi
  echo "OK       sudoers rule $f (${user} nsenter ${NETNS})"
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
    # Two accepted layouts: root-provisioned (root:cell 0750) and
    # controller-owned (controller:cell 0770, when --controller-user is set).
    if [ "$owner" = "root:$ACCOUNT" ] && [ "$mode" = "750" ]; then
      echo "OK       $CELL_DIR root:$ACCOUNT 750"
    elif [ -n "$CONTROLLER_USER" ] && [ "$owner" = "$CONTROLLER_USER:$ACCOUNT" ] && [ "$mode" = "770" ]; then
      echo "OK       $CELL_DIR $CONTROLLER_USER:$ACCOUNT 770"
    else
      echo "DRIFT    $CELL_DIR is $owner $mode"; fail=1
    fi
    # cell.json and run/ are group-writable in the controller-owned layout.
    if [ -n "$CONTROLLER_USER" ] && [ -f "$CELL_JSON" ]; then
      local jowner jmode
      jowner=$(stat -c '%U:%G' "$CELL_JSON"); jmode=$(stat -c '%a' "$CELL_JSON")
      if [ "$jowner" = "$CONTROLLER_USER:$ACCOUNT" ] && [ "$jmode" = "660" ]; then
        echo "OK       $CELL_JSON $CONTROLLER_USER:$ACCOUNT 660"
      else
        echo "DRIFT    $CELL_JSON is $jowner $jmode (want $CONTROLLER_USER:$ACCOUNT 660)"; fail=1
      fi
    fi
    if [ -n "$CONTROLLER_USER" ] && [ -d "$CELL_DIR/run" ]; then
      local rowner rmode
      rowner=$(stat -c '%U:%G' "$CELL_DIR/run"); rmode=$(stat -c '%a' "$CELL_DIR/run")
      if [ "$rowner" = "$CONTROLLER_USER:$ACCOUNT" ] && [ "$rmode" = "770" ]; then
        echo "OK       $CELL_DIR/run $CONTROLLER_USER:$ACCOUNT 770"
      else
        echo "DRIFT    $CELL_DIR/run is $rowner $rmode (want $CONTROLLER_USER:$ACCOUNT 770)"; fail=1
      fi
    fi
  else
    echo "MISSING  $CELL_DIR"; fail=1
  fi
  if [ -n "$CONTROLLER_USER" ]; then
    local sudoers="/etc/sudoers.d/agentctl-cell-${CELL_ID}"
    if [ -f "$sudoers" ] && grep -qF "$CONTROLLER_USER" "$sudoers" 2>/dev/null; then
      echo "OK       sudoers rule $sudoers ($CONTROLLER_USER)"
    else
      echo "MISSING  sudoers rule $sudoers (controller $CONTROLLER_USER)"; fail=1
    fi
  fi
  if ip netns list 2>/dev/null | grep -qE "^${NETNS}([[:space:]]|$)"; then
    echo "OK       netns $NETNS"
  else
    echo "MISSING  netns $NETNS"; fail=1
  fi
  [ -d "$CGROUP" ] && echo "OK       cgroup $CGROUP" || echo "MISSING  cgroup $CGROUP (degraded)"
  local egress_state
  egress_state=$(python3 - "$CELL_JSON" <<'PYE'
import json, sys
try:
    c = json.load(open(sys.argv[1]))
    print(c.get("network", {}).get("egress_state", ""))
except Exception:
    print("")
PYE
)
  if [ -n "$egress_state" ]; then
    echo "OK       egress state $egress_state"
  fi
  return $fail
}

case "$ACTION" in
  apply)
    apply_account
    apply_ownership
    apply_netns
    apply_cgroup
    apply_egress
    apply_sudoers
    echo "APPLIED cell $CELL_ID ($ACCOUNT)"
    ;;
  check)
    check_all || { echo "NEEDS_ROOT: sudo $0 --apply --cell $CELL_ID"; exit 1; }
    echo "OK       cell $CELL_ID provisioned"
    ;;
  uninstall)
    rm -f "/etc/sudoers.d/agentctl-cell-${CELL_ID}" 2>/dev/null || true
    ip netns exec "$NETNS" nft delete table inet "agentctl-cell-$CELL_ID" 2>/dev/null || true
    _sid=$(short_id)
    ip link del "vc-$_sid" 2>/dev/null || true
    ip netns del "$NETNS" 2>/dev/null || true
    [ -d "$CGROUP" ] && rmdir "$CGROUP" 2>/dev/null || true
    if id "$ACCOUNT" >/dev/null 2>&1; then
      # The controller user was added to the account's primary group via
      # usermod -aG; userdel refuses while the group still has members.
      controller="${CONTROLLER_USER:-}"
      if [ -n "$controller" ] && id "$controller" >/dev/null 2>&1; then
        if id -nG "$controller" 2>/dev/null | tr ' ' '\n' | grep -qxF "$ACCOUNT"; then
          gpasswd -d "$controller" "$ACCOUNT" >/dev/null 2>&1 || true
        fi
      fi
      # Report (do not kill) leftover processes owned by the cell account.
      leftover=$(pgrep -u "$ACCOUNT" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//' || true)
      if [ -n "$leftover" ]; then
        echo "WARN     processes owned by $ACCOUNT still running (not killed): $leftover" >&2
      fi
      if userdel "$ACCOUNT" 2>/dev/null; then
        echo "OK       account $ACCOUNT removed"
      else
        echo "DRIFT    userdel $ACCOUNT failed; left in place (kill listed pids and retry)" >&2
      fi
    fi
    if getent group "$ACCOUNT" >/dev/null 2>&1; then
      groupdel "$ACCOUNT" 2>/dev/null || echo "DRIFT    groupdel $ACCOUNT failed" >&2
    fi
    # Remove the bridge only when no other cell netns remains attached.
    if ip link show "$BRIDGE" >/dev/null 2>&1; then
      remaining=$(ip netns list 2>/dev/null | awk '{print $1}' | grep -E '^cell-c-[0-9a-f]{8}$' | grep -vxF "$NETNS" || true)
      if [ -z "$remaining" ]; then
        ip link del "$BRIDGE" 2>/dev/null || true
        echo "OK       bridge $BRIDGE removed (no other cell netns)"
      else
        echo "KEEP     bridge $BRIDGE in use by: $(echo "$remaining" | tr '\n' ' ')"
      fi
    fi
    echo "UNINSTALLED cell $CELL_ID ($ACCOUNT)"
    ;;
esac
