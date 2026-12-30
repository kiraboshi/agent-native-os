---
type: research
title: Nix OCaml environment on this host — durable guidance
description: Research notes for building and using ocaml/llmproxy with Nix on this host.
tags: [nix, ocaml, env, dune, host]
links:
  llmproxy: [doc:docs/reference/llmproxy]
status: current
last_verified: 2026-12-30
---

# Nix OCaml environment on this host — durable guidance

Research notes for building and using the `ocaml/llmproxy` project with Nix on
the host (Debian 13, user `kirakira`, Nix 2.36.1, **no** system
ocaml/opam/dune, read-only host Nix cache). Evidence was gathered on
2026-12-30 from the pinned nixpkgs store path
`/nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source` (`.version` = `26.05`,
`ocamlPackages_latest` = `ocamlPackages_5_4`, OCaml 5.4.1) and the env join
`/nix/store/jbg91fcpdmgvp3qpk0rphl45vl76mv36-ocaml-env`.

## 1. Nix OCaml environment on this host

### Facts about the host

- `nix --version` = 2.36.1; `/tmp` is wiped between bash calls, so pass Nix
  expressions via a **heredoc** (or keep them in the workspace), never via a
  `/tmp` file.
- The host Nix cache/daemon is read-only. Every `nix build` / `nix eval` /
  `nix-instantiate` needs throwaway cache dirs:

  ```sh
  export NIX_CACHE_HOME=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
  ```

- The pinned nixpkgs source is a store path, not a flake input in the
  workspace: `NP=/nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source`.
- `dune` also warns `Cache directories could not be created: Read-only file
  system` for `~/.cache/dune`; it disables its cache and still builds (exit 0).
  Set `DUNE_CACHE=disabled` to silence it.

### The nix expression (heredoc form)

This builds a `symlinkJoin` dev env with the OCaml toolchain and every library
in the transitive closure that ships an OCaml site-lib. Run it from the repo
root (or anywhere — `NP` is absolute):

```sh
export NIX_CACHE_HOME=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
NP=/nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source

nix-build --no-out-link -E '
let
  pkgs = import '"$NP"' {
    config = { permittedInsecurePackages = [
      "ocaml5.4.1-mirage-crypto-2.1.0"
      "ocaml5.4.1-mirage-crypto-rng-2.1.0"
      "ocaml5.4.1-mirage-crypto-ec-2.1.0"
      "ocaml5.4.1-mirage-crypto-pk-2.1.0"
    ]; };
  };
  oc = pkgs.ocamlPackages_latest;          # OCaml 5.4.1, dune 3.21.1
  roots = with oc; [
    ocaml dune_3 findlib merlin            # note: `findlib`, NOT `ocamlfind`
    eio eio_main eio_linux eio_posix uring # eio_linux needs `uring`
    cohttp-eio tls tls-eio ca-certs
    yojson cmdliner alcotest digestif
    mirage-crypto mirage-crypto-rng mirage-crypto-pk mirage-crypto-ec
    x509 cstruct bigstringaf domain-name
  ];
  # Close over all propagated deps (closePropagation takes a list and returns
  # the flat closure), keep only packages that ship an OCaml site-lib, then
  # join everything so one store path holds bin/ + site-lib/.
  closed = pkgs.lib.closePropagation roots;
  unique = builtins.attrValues
    (builtins.listToAttrs (map (d: { name = d.name; value = d; }) closed));
  withSiteLib = builtins.filter (d:
    builtins.pathExists "${d}/lib/ocaml/5.4.1/site-lib") unique;
in pkgs.symlinkJoin { name = "ocaml-env"; paths = roots ++ withSiteLib; }
'
```

Notes on the expression:

- `mirage-crypto` 2.1.0 in this nixpkgs is flagged `knownVulnerabilities`
  (`CVE-2026-87732`), and so are `mirage-crypto-rng`, `-ec`, `-pk`. The package
  names that `permittedInsecurePackages` must match are
  `ocaml5.4.1-mirage-crypto-2.1.0` etc. (version in the name matters). This is
  a deliberate, recorded acceptance of the CVE; see §2.
- `ocamlPackages_latest` is `ocamlPackages_5_4`; the site-lib directory is
  therefore `lib/ocaml/5.4.1/site-lib` (hard-coded in the filter — update it if
  nixpkgs moves to another OCaml).
- The expression above was evaluated with `nix-instantiate --eval --strict`
  on 2026-12-30: the closure has 71 derivations, 69 of them with a
  `lib/ocaml/5.4.1/site-lib`, and the `symlinkJoin` derivation is
  `/nix/store/nnjx7j2fnh5hiflgh245qc3szb704qi9-ocaml-env.drv` (a different
  hash from the previously built `/nix/store/jbg91fcp…-ocaml-env` because the
  roots list differs slightly; either is a valid env for the same library set
  as long as `OCAMLPATH` points at its site-lib). `closePropagation` takes a
  **list** and returns the flat closure.
- Package attribute names that matter (verified with `nix-instantiate --eval`):
  `oc.findlib` exists, `oc.ocamlfind` does **not**; `oc.dune_3` exists (there is
  no `oc.dune`); `oc.eio` exists but `oc.eio.utils` does not; `oc.uring`
  exists. `mirage-crypto-rng.unix` is a sub-library inside the
  `mirage-crypto-rng` package (`META` has `package "unix"`), not a separate
  attr.
- `symlinkJoin` only merges `bin/` into the join's `bin/`; the env join has no
  `etc/` and no `findlib.conf`. Its `nix-support/` is just the pkg-config
  wrapper fragment. That is why the next section exports `OCAMLPATH`.

### Env vars to export

```sh
ENV=/nix/store/jbg91fcpdmgvp3qpk0rphl45vl76mv36-ocaml-env   # result of the nix-build above
export PATH="$ENV/bin:$PATH"
export OCAMLPATH="$ENV/lib/ocaml/5.4.1/site-lib"
```

- `PATH` is needed for `dune`, `ocaml`, `ocamlc`, etc.
- `OCAMLPATH` is **required**: the original findlib package's
  `etc/findlib.conf` (in the separate `ocaml5.4.1-findlib-1.9.8` store path)
  has `path="...ocaml.../lib/ocaml:...findlib.../site-lib"`, pointing at the
  original store paths, not at the join. Without `OCAMLPATH`, `dune build`
  fails with `Error: Library "yojson" not found.` (reproduced; see §2).

### How to add a missing package

1. Add the attr to `roots` in the expression (use `oc.<attr>`; verify the attr
   exists first with:

   ```sh
   nix-instantiate --eval --strict -E "let pkgs = import $NP {}; oc = pkgs.ocamlPackages_latest; in oc ? <attr>"
   ```

   If it is a sub-library (e.g. `Mirage_crypto_rng_unix`), it lives in the
   parent package's `META`; do not add a separate root, just list the
   sub-library name in the dune `libraries` stanza.
2. Rebuild (next section). The new env has a **new** store path; update `ENV`
   (or re-read it from `nix-build` output).
3. Keep the roots list complete for the project's dune `libraries`; the
   `closePropagation` + site-lib filter picks up transitive OCaml deps such as
   `uring` (required by `eio_linux`) and `logs`, `fmt`, `ptime`, etc.

### How to rebuild

```sh
export NIX_CACHE_HOME=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
nix-build --no-out-link -E '<expression from above>'
```

- The `NIX_CACHE_HOME`/`XDG_CACHE_HOME` export is the workaround for the
  read-only host Nix cache; without it the build fails before evaluation.
- Rebuilding is fast when the store already has the derivations (the env join
  itself is a new derivation and is rebuilt cheaply).
- To keep a stable path in the workspace, use `nix-build -o result-ocaml-env`
  (the repo `.gitignore` already ignores `result-*`), then `ENV=$PWD/result-ocaml-env`.

### How to verify

```sh
cd ocaml/llmproxy
export PATH="$ENV/bin:$PATH" OCAMLPATH="$ENV/lib/ocaml/5.4.1/site-lib"
dune build                                   # builds _build/default/bin/main.exe
dune exec test/test_proxy.exe                # local fake-provider test suite
```

Verified on 2026-12-30: with `PATH` + `OCAMLPATH` set, `dune build` exits 0 and
produces `_build/default/bin/main.exe` (only the dune cache warning is
printed). Without `OCAMLPATH`, the same command fails with
`Error: Library "yojson" not found.`

### Making it durable

The repo already has a `flake.nix` (agent toolchain: python, ffmpeg, xvfb,
cua-driver, unkernel, sandbox-config, devShell) but it does **not** contain the
OCaml toolchain, and there is no `shell.nix`/`default.nix`. Two options, in
order of preference:

1. **Checked-in script `scripts/ocaml-env.sh`** (recommended, smallest change):
   contains the heredoc expression, exports the cache vars, runs
   `nix-build -o result-ocaml-env`, then `export PATH` and `OCAMLPATH` for the
   caller (source it: `. scripts/ocaml-env.sh`). It keeps the store path
   discoverable at build time instead of hard-coding a hash, and works in every
   worktree. Add `result-ocaml-env` to `.gitignore` (already covered by
   `result-*`).
2. **Flake `devShells.${system}.ocaml`** (or a package `ocaml-env`): add the
   expression as a `devShell` in the existing `flake.nix`, using the flake's
   own `nixpkgs` input (`ocamlPackages_latest`), and run `nix develop .#ocaml`.
   This is the most "repo-native" form, but it couples the OCaml dev env to the
   agent-toolchain flake and its `flake.lock` (which currently pins nixpkgs
   `08188e72…`; the store source here is `7a1qaz…`, so the versions may
   differ). A `devShell` also needs `nix develop` to work with the read-only
   cache, which is the same `NIX_CACHE_HOME` workaround.

Whichever is chosen, the env path must be treated as a **fixed path**: every
rebuild yields a new store path, so scripts should resolve it from
`result-ocaml-env` or from the `nix-build` output, not hard-code the hash.

## 2. Symptoms -> fix

| Symptom | Cause | Fix |
|---|---|---|
| `Error: Library "yojson" not found.` (or any library) while `dune` is on `PATH` | `OCAMLPATH` not exported; the join has no `etc/findlib.conf` and findlib's own config points at the original store paths | `export OCAMLPATH="$ENV/lib/ocaml/5.4.1/site-lib"`; verify with `ls $ENV/lib/ocaml/5.4.1/site-lib/yojson/META` |
| `Error: Library "uring" not found.` / `Library uring not found` | `eio_linux` depends on `uring`, which was not in the env's roots (and not in the closed set) | Add `uring` (or rely on `closePropagation` of `eio_linux`) to the expression and rebuild; `uring` is an attr `oc.uring` and has a site-lib |
| `Library X not found` for a sub-library such as `mirage-crypto-rng.unix` | It is a sub-library of `mirage-crypto-rng`, not a separate package | Keep the parent in the env; list `mirage-crypto-rng.unix` in dune `libraries`; do not add `mirage-crypto-rng-unix` (no such attr) |
| Nix build fails with "read-only file system" / cannot create cache | Host Nix cache/daemon is read-only | `export NIX_CACHE_HOME=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)` before every nix command |
| Nix eval fails with `attribute 'ocamlfind' missing` / `attribute 'dune' missing` | Attribute naming in this nixpkgs | Use `oc.findlib` (no `ocamlfind`) and `oc.dune_3` (no `oc.dune`); check with `oc ? attr` |
| Build refuses `mirage-crypto` as insecure | `knownVulnerabilities` on `ocaml5.4.1-mirage-crypto-2.1.0` (and `-rng`, `-ec`, `-pk`) | Add the exact names to `config.permittedInsecurePackages` in the `import nixpkgs` call; record the CVE acceptance |
| `dune` prints `Cache directories could not be created: Read-only file system; disabling cache` | `~/.cache/dune` not writable | Harmless; set `DUNE_CACHE=disabled` to silence |
| A rebuilt env's `PATH`/`OCAMLPATH` points at a path that no longer exists | Rebuild produced a new store path | Re-resolve `ENV` from `nix-build` output / `result-ocaml-env`; never hard-code the hash |
| Nix expression lost between calls | `/tmp` is wiped between bash calls | Pass the expression via heredoc, or keep it in `scripts/ocaml-env.sh` |

## 3. Existing repo convention

Checked in a worktree of this repository (`lead-llm-proxy`):

- `flake.nix` exists and is the source of truth for the **agent toolchain**
  (`agent-toolchain`, `sandbox-config`, `unkernel-*`, `mount-e2e`,
  `qemu-mount-test`, and a `devShells.default` with python/ffmpeg/imagemagick/
  xvfb/xfwm4/bubblewrap/dbus/at-spi/cua-driver). It pins nixpkgs
  `nixos-unstable` (`flake.lock` rev `08188e72…`). It has **no** OCaml
  packages and no OCaml devShell. No `shell.nix`/`default.nix`.
- `scripts/` holds provisioning/demo shell scripts
  (`provision-host.sh`, `provision-cell.sh`, `provision-service-account.sh`,
  `run-demo.sh`, `run-hardened-demo.sh`, `run-nested-host-demo.sh`) — all
  self-contained bash; a new `scripts/ocaml-env.sh` fits this convention.
- `ocaml/llmproxy/README.md` already says: "With Nix, build from the pinned
  nixpkgs source in the repo's dev environment (`nixpkgs.ocamlPackages_latest.buildDunePackage`)
  or add it to the repo's Nix packaging." It lists the dune deps (`eio`,
  `eio_main`, `cohttp-eio`, `tls-eio`, `ca-certs`, `mirage-crypto-rng.unix`,
  `yojson`, `digestif`, `cmdliner`, `unix`, `str`, `domain-name`).
- `AGENTS.md` covers the git worktree/PR workflow, broker quick start, and
  "isolated testing" (pointing to the Test VM). It has no Nix/OCaml section.
- `README.md` §"Nix flake toolchain" (around lines 322–366) documents the
  flake: `flake.nix` + `flake.lock` are the source of truth for the agent's
  program environment; `nix flake check --no-build` evaluates; `agentctl
  toolchain build` builds as root. `docs/reference/research/` already contains another
  research note (`ocaml-type-system-skill.md`).
- Test VM (`vms/agent-native-os/README.md` in the owner home): Nix 2.36.1 is
  installed in the guest (multi-user daemon, socket
  `nix-daemon.socket`); root uses the local store directly, so
  `nix-daemon.service` may show `inactive` until a non-root Nix client
  triggers socket activation. The checkout is `/opt/agent-native-os` (no
  `.git`), the flake's `path:./vendor/cua-driver` input sees the vendored
  binary, and the pinned Playwright Chromium store path was imported from the
  host store (not produced by the guest flake). Snapshots: `clean-baseline`,
  `nix-install`. The guest is **not** where this OCaml env was built; the
  host worktree was.

Convention conclusion: there is a repo-level Nix convention (flake for the
agent toolchain, shell scripts under `scripts/`), and a documented pattern
for a research note under `docs/reference/research/`. There is no existing OCaml env
script or OCaml flake output.

## 4. Recommendation: skill vs repo doc + checked-in script

**A new skill is not warranted; a repo doc + checked-in
`scripts/ocaml-env.sh` (or an `ocaml` devShell in the existing flake) is
enough.** Reasons:

- The knowledge is project-local and version-pinned to this nixpkgs store
  path / OCaml 5.4.1. It belongs next to the code (`docs/reference/research/` +
  `scripts/`), where the `ocaml/llmproxy` build lives, not in a global skill
  catalog.
- The host facts (read-only Nix cache, `/tmp` wiped between bash calls,
  pinned nixpkgs path) are host/environment notes, not a reusable task
  procedure. `AGENTS.md` / `README.md` already carry host notes; adding a
  short "Nix OCaml dev env" subsection there (or linking this doc) is
  lighter than a skill.
- A skill would duplicate the exact commands and quickly go stale when the
  nixpkgs store path or OCaml version changes. A script that resolves the
  path from `nix-build` output stays correct across rebuilds.
- The repo's existing convention is already "flake + scripts + docs"; a new
  skill would break that pattern and add maintenance.

If a skill is ever wanted, it should only point at this doc and
`scripts/ocaml-env.sh` — not restate the expression. For now: write the
script, reference it from `ocaml/llmproxy/README.md`, and keep this doc as the
rationale/evidence trail.
