# rulings (OCaml)

OCaml port of the scoped-constitution prototype from `gbasin/rulings`
(`proto/scoped-constitution`): a scope tree, record-v2 rulings with policy
(immutable / narrowable / overridable), a closed-vocabulary rule language,
three-valued conformance (`rulings_conform`), a CLI and a stdio MCP server.

The reference implementation lives in the `kiraboshi/rulings` fork; this
library is standalone in `agent-native-os` and has no Node dependency.

## Building

Dependencies: OCaml ≥ 5.0, dune ≥ 3.16, yojson, cmdliner, digestif, unix, str.

```sh
. scripts/ocaml-env.sh          # from the repo root
cd ocaml/rulings
dune build
```

Run the CLI:

```sh
dune exec ./bin/main.exe -- --help
dune exec ./bin/main.exe -- scope add root --parent null --owner alice --repo /path/to/ledger
dune exec ./bin/main.exe -- conform --repo /path/to/ledger --base HEAD~1 --head HEAD --json
```

Run the tests (9 tests mirroring `test/scoped.test.mjs`):

```sh
RULINGS_BIN=$PWD/_build/default/bin/main.exe dune exec ./test/test_rulings.exe
```

## Commands

Every command takes `--repo DIR` after the subcommand (default `.`).

- `rulings scope add <name> --parent <scope|null> --owner <person> [--approver <person>]`
  add a scope to `<repo>/scopes.yaml`.
- `rulings scope list [--json]` — list scopes.
- `rulings scope effective --scope <name> [--json]` — the chain and the
  effective set (rulings in force, overridden, narrowed) for a scope.
- `rulings record <file.json> [--json] [--scope S] [--type ruling|law] [--policy P] [--overrides ID] [--narrows ID]`
  write a record-v2 ruling to `<repo>/rulings/<id>.md`; validates scope,
  owner and law guards.
- `rulings conform [--scope S] [--base REV] [--head REV] [--change-class C] [--no-checks] [--timeout-ms N] [--json]`
  conformance of a git range; exit code 0 conforms / conforms_with_obligations,
  1 blocked, 2 error.
- `rulings check` — validate the scope tree, ruling guards and immutable
  headers of existing rulings.
- `rulings evidence record [--revision REV]` — write a non-binding
  `evidence/conformance/<date>-<sha12>.json` verdict.
- `rulings mcp` — JSON-RPC 2.0 over stdio, exposing `rulings_conform`. The
  server's `--repo` is the governance ledger (`scopes.yaml`, `rulings/`); the
  tool's `repo` argument is the project repository whose change is checked
  (`project_root`). `timeout_ms` must be a positive integer.

## Layout

- `lib/scope.ml` — scope tree, record-v2 parsing, effective set, guards.
- `lib/record.ml` — record-v2 rendering, parsing, body immutability.
- `lib/rules.ml` — rule language parser and evaluator.
- `lib/conform.ml` — change building, scope inference, verdicts.
- `bin/main.ml` — CLI and MCP server.
- `test/test_rulings.ml` — tests.
