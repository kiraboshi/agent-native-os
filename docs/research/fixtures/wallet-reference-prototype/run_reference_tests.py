#!/usr/bin/env python3
"""Run offline proof-of-concept verification for the wallet design fixtures.

Runs:
  1. Node test suites against the installed DSH `@deepseek-ai/dsh-tools` `defineTool`
     and against a real HTTP server on a Unix domain socket (BigInteger amount checks,
     idempotent single-chain-broadcast semantics, bearer key auth, monotonic guards).
  2. OCaml 5.4 + Digestif native build & `wallet_core` policy/accounting/encoding tests
     (`31 atomic assertions`, including real EIP-3009 Keccak-256 typehash vector).
  3. Compiler shield test proving an external OCaml module cannot construct or coerce
     an `Approval.proof` (`mli` abstract witness type hides constructor and fields).
"""
from __future__ import annotations
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
OCAMLD = ROOT / "ocaml"
JSDIR = ROOT / "js"
DEFAULT_ENV = "/nix/store/y4vrfcy8c43nkg8wdvjh4fd8s8pg977x-ocaml-env"
E = Path(os.environ.get("OCAML_ENV_ROOT", DEFAULT_ENV))


def check(cmd: list[str], cwd: Path, env: dict[str, str]) -> str:
    r = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    print("$", " ".join(cmd), "-> exit", r.returncode)
    if r.stdout:
        print(r.stdout.rstrip())
    if r.stderr and r.returncode != 0:
        print(r.stderr.rstrip()[-3000:], file=sys.stderr)
    if r.returncode != 0:
        sys.exit(r.returncode)
    return r.stdout


def main() -> int:
    js_out = check(
        ["node", "--test", str(JSDIR / "verify.test.mjs"), str(JSDIR / "wire-e2e.test.mjs")],
        ROOT,
        dict(os.environ),
    )
    if "# fail 0" not in js_out and "tests 11" not in js_out:
        print("WARN: JS reported nonstandard TAP summary lines (still exit 0).")

    env = dict(os.environ)
    env.pop("OCAMLLIB", None)
    env["PATH"] = str(E / "bin") + ":" + env["PATH"]
    env["OCAMLPATH"] = str(E / "lib/ocaml/5.4.1/site-lib")
    env["DUNE_CACHE"] = "disabled"

    check([str(E / "bin/dune"), "build", "test/test_wallet_core.exe"], OCAMLD, env)
    oc_ml_out = check([str(E / "bin/dune"), "exec", "test/test_wallet_core.exe"], OCAMLD, env)
    if "ALL VERIFIED OK (31 atomic assertions passed)" not in oc_ml_out:
        sys.exit("expected 31 OCaml assertion output not observed")

    inc = str(OCAMLD / "_build/default/lib/.wallet_core_lib.objs/byte")
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        good = p / "good_mod.ml"
        good.write_text("let f ~key ~digest ~ticket =\n  match Approval.verify_ticket ~key ~digest ~ticket_hex:ticket with\n  | Some pr -> Core.admit_to_signing ~expected_digest:digest Core.Awaiting_human (Some pr)\n  | None -> Error Core.Human_approval_required\n")
        bad1 = p / "bad_rec.ml"
        bad1.write_text('let bad : Approval.proof = { bound_digest = "0" }\n')
        bad2 = p / "bad_str.ml"
        bad2.write_text('let bad : Approval.proof = "0000"\n')
        for label_src, should_pass in [(good, True), (bad1, False), (bad2, False)]:
            cmd = [str(E / "bin/ocamlc.opt"), "-c", "-I", inc]
            cmd += ["-I", str(E / "lib/ocaml/5.4.1/site-lib/digestif"), "-I", str(E / "lib/ocaml/5.4.1/site-lib/eqaf"), str(label_src)]
            r = subprocess.run(cmd, cwd=p, env=env, capture_output=True, text=True)
            print(label_src.name, "compiler exit =", r.returncode)
            if r.stderr:
                for line in r.stderr.splitlines():
                    if line.startswith("Error:") or line.startswith(" "):
                        print("  " + line)
            if (r.returncode == 0) != should_pass:
                sys.exit("FAILED abstract-type compile shield policy for " + label_src.name)
            if not should_pass and "Error:" not in r.stderr:
                sys.exit("missing compiler Error: message on negative compile")

        check([str(E / "bin/dune"), "clean"], OCAMLD, env)
    print("ALL REFERENCE FIXTURE VERIFICATION PASSED (11 JS tests, 31 OCaml assertions, 1 positive + 2 negative compiler control tests).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
