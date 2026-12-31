# agentctl → OCaml migration split and PR plan

Status: implemented in OCaml (`ocaml/agentctl`); `bin/agentctl`, the
`agentos-task@.service` unit and the DSH `dsh-cell-agentctl` plugin all prefer
the OCaml binary (the plugin falls back to the Python worker only when no OCaml
binary is built or an explicit worker is configured). `src/agentosd.py` now invokes the same
controller binary (OCaml preferred, `bin/agentctl`) and appends host audit
events through `agentctl audit append`. The Python `src/agentctl.py`,
`src/agentctl_cell.py` and `src/agentctl_cell_api.py` remain as the fallback
path (`bin/agentctl` and the DSH plugin fall back when the OCaml binary is not
built) and as the differential test harness: running
`src/test_agentctl_cell.py` against the OCaml binary passes all CLI tests
except cases that need a built llmproxy binary. Parity is checked by that
harness; the OCaml `dune runtest` suite is the primary suite.

Original plan (below) proposed. Scope: `bin/agentctl`, `src/agentctl.py`, `src/agentctl_cell.py`,
`src/agentctl_cell_api.py`, and their DSH/systemd consumers.

## Goal and non-goals

The goal is one maintained implementation for the controller's durable state,
policy, audit, and lifecycle decisions, with the same external contracts:

- `agentctl` CLI arguments, exit codes, stdout/stderr, and JSON documents.
- Existing state roots (`runtime/sessions`, `hosts`, `cells`, `audit` chains,
  `cell.json`, `state.json`, `scopes`/ledger files where present).
- `agentctl_cell_api.py` JSON-lines requests and responses.
- DSH's `dsh-cell-agentctl` tool and `agentctl-cell` skill.
- Systemd's `agentos-task@.service` invocation.

The migration is not a reason to change the privilege model or the DSH boundary.
External tools remain executable contracts: Prosody, `prosodyctl`, msgboard,
DSH, llmproxy, Xvfb, Chromium, CUA, `setpriv`, `bwrap`, `nsenter`, `nft`, cgroups,
and the root provisioning scripts.

## Current shape (verified)

| Area | Location | Size / role |
|---|---|---|
| Controller CLI and sessions | `src/agentctl.py` | 3,514 lines; host/session lifecycle, CUA/exec, audit, approval, demo, task, toolchain |
| Cell subsystem | `src/agentctl_cell.py` | 5,047 lines; spec, allocation, cell.json, isolation, comms, DSH, bootstrap, quota, mirror/bridge, evidence, API |
| In-process API worker | `src/agentctl_cell_api.py` | 37 lines; JSON-lines adapter around `cell_api()` |
| Python tests | `src/test_agentctl_cell.py`, `src/test_agentctl_policy.py` | 2,259 lines; includes root/VM-only scenarios |
| DSH consumer | `dsh/plugins/dsh-cell-agentctl/index.js` | Spawns the Python API worker and exposes the `cell` tool |
| Systemd consumer | `systemd/agentos-task@.service` | Runs `python3 src/agentctl.py ... task` |

The controller has two mostly separable layers:

1. **Pure/durable controller core**: host resolution, state records, allocation,
   spec validation, policy, hash chains, audit verification, evidence reports,
   JSON output, and command semantics.
2. **Host executor**: spawning/killing processes, UID/GID changes, namespaces,
   cgroups, nftables, sockets, HTTP probes, and root-only provisioning.

The existing `cell_api()` already isolates the DSH-facing action contract; the
CLI and the API both dispatch into the same handlers. That is the natural seam.

## Proposed OCaml layout

Add `ocaml/agentctl/` as a dune package beside `ocaml/agentkb` and
`ocaml/llmproxy`:

```text
ocaml/agentctl/
  dune-project
  agentctl.opam
  lib/
    types.ml          # host/session/cell records, spec, status, API envelopes
    paths.ml          # root/runtime/host/cell path resolution; SUN_LEN checks
    json.ml           # JSON boundary helpers and stable output
    audit.ml          # hash-chained JSONL append/verify/archive
    alloc.ml          # flocked registry, index/UID/display/port allocation
    spec.ml           # TOML subset and validation/defaults
    cell_state.ml     # cell.json read/write, atomic updates, health calculations
    policy.ml         # account/network/lifecycle/approval policy decisions
    evidence.ml       # evidence reports, snapshots, clone metadata
    exec.ml           # process spawning and probes behind a small interface
    dsh_api.ml        # HTTP/JSON DSH session/prompt client
    host_exec.ml      # setpriv/bwrap/nsenter/cgroup/nft/provision execution
    service.ml        # command-level orchestration (create/start/stop/status/...)
    api.ml            # JSON-lines worker dispatcher
  bin/main.ml         # cmdliner CLI; compatibility wrapper calls it
  test/
    test_alloc.ml
    test_audit.ml
    test_spec.ml
    test_cell_state.ml
    test_api.ml
    test_cli_compat.ml
```

Suggested dependency baseline: OCaml 5.4, dune 3.16+, `yojson`, `cmdliner`,
`digestif`, `unix`, `str`, plus `eio`/`eio_main` if socket and HTTP operations
are moved into the library. Keep `eio` out of the pure modules so allocation,
audit, spec, and state tests remain fast and deterministic.

## Concrete split

### P0 — pure state and policy (first migration)

Move these behind OCaml types and tests while keeping the Python process as the
executor:

- Host root/runtime resolution and `configure_host` semantics:
  `src/agentctl.py:95-189`.
- Session and host records plus atomic `state.json` writes:
  `src/agentctl.py:552-946`, `src/agentctl.py:2225-2319`.
- Audit chain append/verify/archive and canonical hashing:
  `src/agentctl.py:345-540`.
- Cell spec loading/validation/default template and spec digest:
  `src/agentctl_cell.py:251-293`, `360-404`.
- Allocation registry lock, index/UID/display/port plan, and cap:
  `src/agentctl_cell.py:140-250`.
- Cell `cell.json` read/write and health/status calculations:
  `src/agentctl_cell.py:294-359`, `576-679`.
- Policy decisions that do not spawn processes: service-account access
  decisions, network/egress policy selection, lifecycle/lease checks, budget
  calculations, and approval validation.
- Evidence/report composition and clone/snapshot metadata:
  `src/agentctl_cell.py:3607-3674`, `4091-4207`.

Exit criteria: OCaml tests cover the same JSON fixtures and error codes; a
small OCaml executable can read a Python-created state root and reproduce
`show`, `list`, `status`, `audit verify`, `gc`, and `evidence` calculations
without writing a process.

### P1 — command semantics and API adapter

Implement the pure command layer and the `agentctl cell` JSON contract:

- CLI option parsing and dispatch: `src/agentctl.py:3290-3501`.
- Cell action dispatch and sub-action rules: `src/agentctl_cell.py:4968-5047`.
- Direct API request validation, action mapping, output wrapping, and
  JSON-lines framing: `src/agentctl_cell.py:4859-4965`,
  `src/agentctl_cell_api.py:1-37`.
- Stable JSON and error envelopes for `create`, `list`, `show`, `status`,
  `destroy`, `gc`, `audit`, `mirror`, `quota`, `evidence`, `snapshot`, `clone`,
  `fleet`, and `doctor` where no process is required.
- DSH HTTP/session/prompt client and cell `exec` argv construction:
  `src/agentctl_cell.py:4619-4857`.

Exit criteria: the OCaml API worker is a drop-in replacement for
`agentctl_cell_api.py` for every action implemented in P0/P1; a differential
test runner compares parsed JSON and exit codes against Python on the same
scratch state root.

### P2 — host executor behind an interface

Introduce `exec.ml`/`host_exec.ml` and move process and OS operations into it:

- `create`/`start`/`stop`/`destroy` session processes:
  `src/agentctl.py:1103-2187`.
- `setpriv`, `bwrap`, `nsenter`, cgroup, netns, nftables, and service-account
  preflight: `src/agentctl.py:1284-1743`, `src/agentctl_cell.py:1173-1800`.
- Cell comms, supervisor, DSH start/stop, bootstrap, mirror/bridge listeners,
  quota proxy start/stop, provision, reprovision, and clone:
  `src/agentctl_cell.py:2161-2890`, `2995-3165`, `3415-4025`, `4026-4207`.
- Approval server/client and demo/evidence process orchestration:
  `src/agentctl.py:2402-3090`.

The interface should be explicit, for example:

```ocaml
type runner = {
  run : argv:string list -> env:string list -> timeout_ms:int -> result;
  spawn : argv:string list -> env:string list -> log:string -> pid;
  kill_group : pid:int -> signal:int -> unit;
  port_open : host:string -> port:int -> bool;
  http_json : method_:string -> url:string -> body:string option -> result;
}
```

Pure policy returns a decision/plan; the runner performs it. This keeps tests
able to use a fake runner and makes every external side effect auditable.

Exit criteria: process-level tests pass on a disposable host, including the
existing root/VM scenarios; no controller logic remains in Python for migrated
commands.

### P3 — cutover and removal

- Build `ocaml/agentctl/bin/main.exe` and make `bin/agentctl` exec it.
- Replace the DSH plugin's worker with the OCaml JSON-lines worker (or point
  `apiScript` at it) while retaining the same request/response shape.
- Change `systemd/agentos-task@.service` to the OCaml binary after a
  compatibility run.
- Run a shadow period: both implementations read the same state root; the
  Python implementation remains the executor until all command families have
  differential parity.
- Remove `src/agentctl.py`, `src/agentctl_cell.py`,
  `src/agentctl_cell_api.py`, and Python-only tests only after no caller
  references them. Keep compatibility tests as OCaml or host-level tests.

## PR plan

1. **PR 1 — design and contract fixtures**
   - Add this note and machine-readable command/API fixtures.
   - Define the JSON compatibility contract and scratch-root test harness.
   - No runtime cutover.

2. **PR 2 — OCaml pure core: paths, records, spec, allocation, audit**
   - Add `ocaml/agentctl/lib/{types,paths,spec,alloc,audit,cell_state}.ml`.
   - Port tests from the hermetic Python cases.
   - Validate against Python-written state roots and audit chains.

3. **PR 3 — OCaml API worker and read/control commands**
   - Add `api.ml`, `service.ml`, and the JSON-lines executable.
   - Implement `list/show/status/audit/mirror/quota/evidence/gc/fleet/doctor`
     semantics and DSH HTTP/prompt/exec client.
   - Keep Python as the default runtime; add differential tests.

4. **PR 4 — host executor interface and session lifecycle**
   - Add `exec.ml`/`host_exec.ml`, fake-runner tests, and OCaml
     create/start/stop/destroy.
   - Run the hardened and service-account scenarios on the disposable VM.

5. **PR 5 — cell lifecycle and comms**
   - Move cell create/destroy/gc, provision/start/stop/bootstrap, comms,
     quota, clone/reprovision, mirror/bridge, and supervisor handling.
   - Keep the Python worker available as a rollback path.

6. **PR 6 — cutover**
   - Switch `bin/agentctl`, the DSH plugin worker, and the systemd unit.
   - Update README/spec references and plugin docs.
   - Remove Python implementation and Python-only test harnesses after a
     clean release run.

## Why not one giant port

A single PR would mix three different risks: durable format compatibility,
command/API compatibility, and privileged process execution. The split keeps
the first two testable without root and makes the host-executor change the only
PR that can affect isolation behavior. It also lets the DSH plugin move to the
OCaml worker before the session controller is fully migrated, which is the
lowest-risk way to reduce Node/Python maintenance in practice.

## Immediate next step

Start with PR 1: freeze the current CLI/API JSON fixtures and port the pure
allocation/audit/spec modules. Those modules are small, deterministic, and
already have Python tests, so they establish the OCaml compatibility baseline
without touching live sessions or cell isolation.
