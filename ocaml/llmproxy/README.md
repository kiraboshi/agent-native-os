# llmproxy (OCaml)

An OCaml implementation of the in-house LLM gateway described in
[`docs/llmproxy.md`](../../docs/llmproxy.md). It is a drop-in replacement for
`src/llmproxy.py`: same CLI, same state directory layout (providers.json,
pricing.json, keys.json, ledger.jsonl), same ledger record format and the
same HTTP surface (`/health`, `/p/<provider>/...`, transparent pass-through
with SSE relay and usage metering).

## Building

Dependencies: OCaml ≥ 5.4, dune ≥ 3.16, eio, eio_main, cohttp-eio, tls-eio,
ca-certs, mirage-crypto-rng.unix, yojson, digestif, cmdliner, unix, str,
domain-name.

```sh
dune build              # builds _build/default/bin/main.exe
dune exec test/test_proxy.exe   # local fake-provider test suite
```

With Nix, build from the pinned nixpkgs source in the repo's dev
environment (`nixpkgs.ocamlPackages_latest.buildDunePackage`) or add it to
the repo's Nix packaging.

## Usage

```sh
llmproxy --state DIR provider add trymorse \
  --base-url https://inference.trymorse.ai/v1 \
  --api-key-env TRYMORSE_API_KEY --discover
llmproxy --state DIR key issue --principal my-agent --provider trymorse
llmproxy --state DIR serve --host 127.0.0.1 --port 18080
```

The state directory defaults to `$LLMPROXY_STATE` or
`/var/lib/agent-native-os/llmproxy` (mode 0700, files 0600).

## Differences from the Python version

- The proxy buffers each upstream response before relaying it (still byte
  identical, with `Transfer-Encoding` handled by cohttp); SSE chunks arrive
  at the client once the upstream has finished rather than incrementally.
- Model discovery (`--discover` / `provider refresh`) shells out to `curl`
  rather than using Python's `urllib`.
- Provider state written by this binary is a subset of the Python schema
  (`key_source`, `models_url` handling, per-model `set_at`/`tier` fields are
  not persisted); reading Python-written state works, and the ledger is
  format-compatible in both directions.
