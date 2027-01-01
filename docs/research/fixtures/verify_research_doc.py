#!/usr/bin/env python3
"""Complete offline (and optional live-link) verification for `docs/research/crypto-wallet-integration.md`.

Single command (from repo root or any cwd):

    python3 -B docs/research/fixtures/verify_research_doc.py

What it verifies:
  1. Encoding, Unicode (NFC, no control/replacement/mojibake chars, explicit typographic/math allowlist),
     markers (only the 12 `<!-- FIXTURE: rel -->` HTML comments; no unresolved template directives,
     scratch generator paths, or draft keywords outside inline code).
  2. CommonMark fenced code blocks (including indented fences in lists) balanced; non-fixture JSON/Python/SH
     blocks syntax-checked (`json.loads`, `ast.parse`, `bash -n`); CommonMark backtick code spans outside
     fences all paired (no stray runs, no span spilling across >=2 blank-paragraph line breaks).
  3. GFM table unescaped-pipe counts consistent per table (pipes inside code spans must be escaped `\\|`).
  4. Headings: single H1, H2 sections `0..18` then Appendix A and Appendix B, unique numbered H3 sections
     whose parent H2 exists; internal `§` cross-reference targets exist (external spec/draft/statute refs
     excluded with coverage assertion so the filter cannot silently skip everything).
  5. Links & citations: frontmatter `doc:` links resolve to `docs/<name>.md`; relative markdown links and
     `#anchor` slugs resolve; backticked `docs/research/fixtures/...` paths exist; repo `path:line` citations
     point to existing files with valid line bounds (plus curated line-content spot checks); PR/URL IDs for
     legislation and AP2 have no stale broken identifiers.
  5b. Reconciled document set (`check_document_set`): static format, links and anchors across
      `treasury-bank.md`, `crypto-wallet-integration.md`, the retired bridge redirect, both fixture and
      plugin READMEs, and root README local links; frontmatter `doc:` links; two-canonical-doc authority
      and cross-link graph; bridge tombstone carries zero normative tables; no `{sN_text}` template tokens
      and all three verbatim user prompts present; `ChainAdapter` AST surface (exact 3 attributes + 13
      methods) matches documented surface in `treasury-bank.md` section 10.2; `CurrencySpec` dataclass
      defaults, `CHAIN_SPECS`, and `MAX_SATS` AST values match docs; CSV-only vault builder boundary
      (no `OP_CHECKLOCKTIMEVERIFY` in `coin.py`/`adapter.py`); `CurrencySpec` validated before master-key
      load and DB open; current test counts consistent (120 Python / 29 plugin JS / 11 fixture Node,
      12 embedded blocks = 5 JS runtime + 5 OCaml lib + 1 OCaml test + 1 SQL); Appendix A fill-in rows
      and canonical 16-row status table match the exact fixed status partition.
  6. Embedded fixture code: all 12 `<!-- FIXTURE: rel -->` blocks byte-identical to committed fixture files,
     AND re-executed from extracted Markdown text staged into a fresh temporary directory (copying only
     non-embedded harness/dune files): Node tests, OCaml dune build+test and abstract-type compiler shield,
     and PostgreSQL concurrency/invariant checks on an isolated Unix-socket-only server — plus line-by-line
     match of the doc's "Verbatim observed summary" block against actual PostgreSQL runner stdout with the
     scheduling-dependent PASS 2 `split=(a,b)` normalized to a canonical token during membership comparison
     while explicitly asserting `a + b == 7` on the actual runner PASS 2 line (all other lines exact).
     Also runs canonical `run_reference_tests.py` from repo root (verifying `dune clean` leaves no `_build`),
     custom-coin OpenSSL vectors, x402 EIP-191/secp256k1 vector recovery (`verify_x402_vector.py`), and the
     bwrap sibling-mount reproducer in both modes (asserting `ABSENT`, not just exit code 0).
  7. Leaves zero `_build` / `__pycache__` / `.pyc` artifacts under `docs/research/fixtures/`.

Options:
  --external-links   Also verify live external citation URLs over HTTP from the research document and
                     treasury companion docs (excluding unrelated root README links; strict on
                     404/410/5xx/timeouts, retries 429 sequentially, only explicitly expected
                     auth/bot-gated endpoints may return 401/403), assert all four stack PR URLs
                     resolve HTTP 200, and check `scheme_exact_evm.md` live sha256 against `spec_sha256`.
  --run-walkthrough  Also extract the self-contained Option 2 bash block from `docs/treasury-bank.md`
                     section 8 and execute it live on Bitcoin Core regtest for both `--chain-adapter
                     bitcoin` and `custom` (asserting full-reserve solvency and clean temp-dir removal).
  --sync-embedded    Maintenance mode: rewrite the 12 embedded FIXTURE blocks from fixture files first,
                     then run the full verification suite on the updated document.
  --skip-execution   Run only static checks (items 1-5, 5b cross-doc consistency, and byte/vector checks),
                     skipping Node/dune/PG execution.
"""
from __future__ import annotations

import argparse
import ast
from collections import Counter
from dataclasses import dataclass
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
from urllib.parse import urlsplit

FIXTURES = Path(__file__).resolve().parent
REPO = FIXTURES.parents[2]
DOC = FIXTURES.parent / "crypto-wallet-integration.md"
BRIDGE_DOC = FIXTURES.parent / "treasury-chain-adapter-reconciliation.md"
TREASURY_DOC = REPO / "docs" / "treasury-bank.md"
FX_README = FIXTURES / "wallet-reference-prototype" / "README.md"
PLUGIN_README = REPO / "dsh" / "plugins" / "dsh-treasury" / "README.md"
ROOT_README = REPO / "README.md"
FX = FIXTURES / "wallet-reference-prototype"

assert DOC.is_file(), f"missing doc: {DOC}"
assert (FX / "README.md").is_file(), f"missing fixtures root: {FX}"

EXPECTED_EMBEDDED = {
    "js/guard.mjs",
    "js/tool-schemas.mjs",
    "js/tools.mjs",
    "js/http-uds-json.mjs",
    "js/wire-transport.mjs",
    "ocaml/lib/wallet_core.mli",
    "ocaml/lib/wallet_core.ml",
    "ocaml/lib/approval.mli",
    "ocaml/lib/approval.ml",
    "ocaml/lib/core.ml",
    "ocaml/test/test_wallet_core.ml",
    "sql/schema.sql",
}

NON_EMBEDDED_HARNESS = [
    "run_reference_tests.py",
    "sql/run_pg_verify.py",
    "js/mock-walletd.mjs",
    "js/verify.test.mjs",
    "js/wire-e2e.test.mjs",
    "ocaml/dune-project",
    "ocaml/lib/dune",
    "ocaml/test/dune",
]

ALLOWED_NON_ASCII = set("—–§→≤≥×↔…·ΣΔ≠≈±⁻¹σ")

# 401/403 responses accepted only on explicitly auth-gated vendor API endpoints or documented bot-block hosts.
ALLOWED_AUTH_OR_BOT_HOSTS = {
    "api.cdp.coinbase.com",
    "api.stripe.com",
    "doi.org",
    "dl.acm.org",
    "www.dl.acm.org",
    "www.austrac.gov.au",
    "www.asic.gov.au",
    "solana.com",
    "www.solana.com",
}


@dataclass
class FenceBlock:
    start: int  # 1-based line of opening fence
    end: int    # 1-based line of closing fence
    lang: str
    body: str
    meta: str   # line immediately above opening fence


def parse_fences(lines: list[str]) -> tuple[list[FenceBlock], set[int]]:
    blocks: list[FenceBlock] = []
    mask: set[int] = set()
    fence: tuple[str, int, str, str, int, str] | None = None
    buf: list[str] = []
    for i, line in enumerate(lines, 1):
        if fence is None:
            m = re.match(r"^(\s*)(`{3,}|~{3,})(.*)$", line)
            if m:
                ticks = m.group(2)
                info = m.group(3).strip()
                if ticks[0] == "`" and "`" in info:
                    continue
                lang = info.split()[0] if info else ""
                prev = lines[i - 2] if i >= 2 else ""
                fence = (ticks[0], len(ticks), m.group(1), lang, i, prev)
                buf = []
                mask.add(i)
        else:
            ch, ln, ind, lang, st, prev = fence
            mask.add(i)
            if re.match(r"^\s*" + re.escape(ch) + "{" + str(ln) + r",}\s*$", line):
                clean = []
                for x in buf:
                    k = 0
                    while k < min(len(x), len(ind)) and x[k] == " ":
                        k += 1
                    clean.append(x[k:])
                blocks.append(FenceBlock(st, i, lang, "\n".join(clean), prev))
                fence = None
            else:
                buf.append(line)
    assert fence is None, f"unclosed code fence opened at line {fence[4]}"  # type: ignore[index]
    return blocks, mask


def parse_code_spans(text: str) -> tuple[str, list[tuple[int, int]], list[int]]:
    """CommonMark-style equal-length backtick-run pairing on non-fence text.

    Returns (text_with_code_spans_blanked, list_of_(start,end)_spans, list_of_stray_offsets).
    Blanked positions are replaced with spaces except newlines, preserving line/column positions.
    """
    tokens = re.split(r"(`+)", text)
    offsets: list[int] = []
    pos = 0
    for tok in tokens:
        offsets.append(pos)
        pos += len(tok)

    spans: list[tuple[int, int]] = []
    strays: list[int] = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok.startswith("`"):
            k = len(tok)
            j = i + 2
            while j < len(tokens):
                if tokens[j].startswith("`") and len(tokens[j]) == k:
                    break
                j += 2
            if j < len(tokens):
                spans.append((offsets[i], offsets[j] + len(tokens[j])))
                i = j + 1
                continue
            strays.append(offsets[i])
        i += 1

    chars = list(text)
    for s, e in spans:
        for p in range(s, e):
            if chars[p] != "\n":
                chars[p] = " "
    return "".join(chars), spans, strays


def github_slug(heading_title: str) -> str:
    s = heading_title.strip().lower()
    s = s.replace("*", "").replace("`", "")
    out = []
    for ch in s:
        if ch == " " or ch == "-":
            out.append("-")
        elif ch == "_" or ch.isalnum():
            out.append(ch)
    return "".join(out)


def unescaped_pipes(line: str) -> int:
    return len(re.findall(r"(?<!\\)\|", line))


def sync_embedded(text: str) -> str:
    lines = text.splitlines()
    blocks, _ = parse_fences(lines)
    updates: list[tuple[int, int, list[str]]] = []
    for b in blocks:
        m = re.fullmatch(r"<!-- FIXTURE:\s*([^ ]+)\s*-->", b.meta)
        if m:
            rel = m.group(1)
            src = (FX / rel).read_text(encoding="utf-8").rstrip("\n")
            new_body_lines = src.split("\n")
            # Opening fence is line b.start (1-based) -> 0-based body start index is b.start;
            # closing fence is line b.end (1-based) -> 0-based exclusive body end is b.end - 1.
            updates.append((b.start, b.end - 1, new_body_lines))
    for i0, i1, body_lines in sorted(updates, reverse=True):
        lines[i0:i1] = body_lines
    return "\n".join(lines) + "\n"


def run_cmd(cmd: list[str], cwd: Path, env: dict[str, str] | None = None, timeout: int = 300) -> str:
    print("$", " ".join(str(c) for c in cmd), f"(cwd={cwd})", flush=True)
    r = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    print(f"  -> exit {r.returncode}")
    if r.stdout:
        print(r.stdout.rstrip())
    if r.returncode != 0:
        if r.stderr:
            print(r.stderr[-4000:], file=sys.stderr)
        raise SystemExit(f"command failed with exit {r.returncode}: {cmd}")
    return r.stdout


def check_static(text: str) -> None:
    print("\n[1/6] Unicode, markers, and encoding checks")
    assert text.endswith("\n") and not text.endswith("\n\n"), "document must end with exactly one newline"
    assert unicodedata.normalize("NFC", text) == text, "document is not NFC-normalized"
    assert "\r" not in text and "\t" not in text, "unexpected CR or TAB characters"
    for ch in text:
        cp = ord(ch)
        if cp < 32 and ch != "\n":
            raise AssertionError(f"unexpected control character U+{cp:04X}")
        if 0x7F <= cp < 0xA0:
            raise AssertionError(f"unexpected C1 control character U+{cp:04X}")
        if cp > 127:
            assert ch in ALLOWED_NON_ASCII, f"non-ASCII character outside allowlist: U+{cp:04X} {ch!r} ({unicodedata.name(ch, '?')})"
            if ch == "\ufffd":
                raise AssertionError("replacement character U+FFFD present")

    lines = text.splitlines()
    blocks, mask = parse_fences(lines)

    for bad in ("â€", "Ã—", "Ã©", "Â§", "ï¿½"):
        assert bad not in text, f"mojibake marker {bad!r} present"
    # Outside fenced code blocks and outside inline code spans, only the 12 FIXTURE marker comments may exist.
    pre_prose = "\n".join("" if i in mask else l for i, l in enumerate(lines, 1))
    stripped_for_comments, _, _ = parse_code_spans(pre_prose)
    assert stripped_for_comments.count("<!--") == 12 and stripped_for_comments.count("-->") == 12, (
        "unexpected HTML comment outside code spans or non-12 FIXTURE marker count"
    )
    assert len(re.findall(r"(?m)^<!-- FIXTURE: [^ ]+ -->$", text)) == 12
    assert "<<<" not in text and ">>>" not in text, "unresolved template directive markers present"

    for scratch in (
        ".frags", ".docbuild", ".research-scratch", ".session-recovered",
        ".js-verify", ".ocaml-verify", "crypto-wallet-agent-payments-research.md",
        "<!-- FILE:", "<!-- SEC",
    ):
        assert scratch not in text, f"scratch/generator reference left in doc: {scratch}"

    prose_lines = ["" if i in mask else l for i, l in enumerate(lines, 1)]
    prose_joined = "\n".join(prose_lines)
    stripped, spans, strays = parse_code_spans(prose_joined)
    assert not strays, f"unpaired backtick code-span runs at offsets {strays[:5]}"
    for s, e in spans:
        nl_count = stripped[s:e].count("\n")
        assert nl_count <= 1, f"inline code span spans {nl_count + 1} lines (likely unclosed backtick): ...{stripped[s:e][:120]!r}"

    marker_re = re.compile(r"\b(TODO|FIXME|TBD|PLACEHOLDER|XXX)\b")
    for idx, l in enumerate(stripped.split("\n"), 1):
        assert not marker_re.search(l), f"draft marker keyword on line {idx}: {lines[idx-1][:120]}"

    lowered_prose = stripped.lower()
    for garble in (
        "amaele", "sepa unlin", "open drooled", "replicativ", "shieldedced", "harr p", "anti-hip",
        "affter", "unpaymented", "unequip aggressive", "quartz unique", "unk erne l",
        "moonshot/injection", "rootsockets", "bind july", "nutrition", "ernst monotonic",
        "group locker", "§10.5", "buzz small charges", "auctionid", "picker.spender",
        "politeness poll", "od injection",
    ):
        assert garble.lower() not in lowered_prose, f"leftover token garble {garble!r} in prose"
    for bad_id in ("C2006A00043", "F2025L01091", "ap2-protocol.org/specification/", "63 zeros"):
        assert bad_id not in text, f"stale/incorrect identifier or URL left: {bad_id}"
    assert "C2006A00169" in text and "F2025L01026" in text
    print(f"  PASS Unicode/NFC/markers; {len(blocks)} fenced blocks; {len(spans)} inline code spans cleanly paired")

    print("\n[2/6] Embedded block byte-identity and non-fixture syntax checks")
    fx_blocks: dict[str, str] = {}
    expected_lang = {".mjs": "javascript", ".ml": "ocaml", ".mli": "ocaml", ".sql": "sql"}
    for b in blocks:
        m = re.fullmatch(r"<!-- FIXTURE:\s*([^ ]+)\s*-->", b.meta)
        if m:
            rel = m.group(1)
            assert rel not in fx_blocks, f"duplicate FIXTURE block for {rel}"
            assert rel in EXPECTED_EMBEDDED, f"unexpected FIXTURE block {rel}"
            ext = Path(rel).suffix
            assert b.lang == expected_lang[ext], f"wrong fence language for {rel}: {b.lang}"
            fixture_text = (FX / rel).read_text(encoding="utf-8")
            assert fixture_text.endswith("\n")
            assert b.body == fixture_text.rstrip("\n"), f"embedded block differs from fixture file: {rel}"
            fx_blocks[rel] = b.body
        else:
            if b.lang == "json":
                json.loads(b.body)
            elif b.lang == "python":
                ast.parse(b.body)
            elif b.lang in ("sh", "bash"):
                r = subprocess.run(["bash", "-n"], input=b.body, text=True, capture_output=True)
                assert r.returncode == 0, f"bash -n failed on sh block L{b.start}-{b.end}: {r.stderr}"
    assert set(fx_blocks) == EXPECTED_EMBEDDED, f"embedded set mismatch: {set(fx_blocks) ^ EXPECTED_EMBEDDED}"
    print(f"  PASS all {len(fx_blocks)} FIXTURE blocks byte-identical to fixture files; JSON/Python/SH syntax OK")

    print("\n[3/6] GFM tables and heading / section cross-reference checks")
    in_t = False
    hdr_p = 0
    hdr_ln = 0
    tables_checked = 0
    for i, l in enumerate(lines, 1):
        if i in mask:
            in_t = False
            continue
        s = l.strip()
        if s.startswith("|") and s.endswith("|"):
            n = unescaped_pipes(s)
            if not in_t:
                in_t = True
                hdr_p = n
                hdr_ln = i
                tables_checked += 1
            else:
                assert n == hdr_p, f"GFM table pipe mismatch at L{i} ({n} unescaped pipes vs header L{hdr_ln} {hdr_p}): {s[:120]}"
        else:
            in_t = False

    h1s = [l for i, l in enumerate(lines, 1) if i not in mask and re.match(r"^# ", l)]
    assert len(h1s) == 1, f"expected single H1, found {h1s}"
    h2_list: list[str] = []
    h3_nums: dict[str, int] = {}
    for i, l in enumerate(lines, 1):
        if i in mask:
            continue
        m2 = re.match(r"^## (.+)$", l)
        if m2:
            h2_list.append(m2.group(1).strip())
        m3 = re.match(r"^### (\d+\.\d+)(?:\s|$)", l)
        if m3:
            num = m3.group(1)
            assert num not in h3_nums, f"duplicate H3 section number {num} at L{i} and L{h3_nums.get(num)}"
            h3_nums[num] = i
    expected_h2_numbers = [str(n) for n in range(19)]
    actual_h2_numbers = []
    for title in h2_list:
        m = re.match(r"^(\d+)\.\s", title)
        if m:
            actual_h2_numbers.append(m.group(1))
    assert actual_h2_numbers == expected_h2_numbers, f"H2 section numbers wrong: {actual_h2_numbers}"
    assert h2_list[-2].startswith("Appendix A") and h2_list[-1].startswith("Appendix B"), "Appendices A and B must be last H2s"
    assert len(h2_list) == 21, f"unexpected extra H2 headings: {len(h2_list)}"
    for num in h3_nums:
        assert num.split(".")[0] in expected_h2_numbers, f"orphan H3 {num}"

    external_before = re.compile(
        r"(?:\bspec(?:/[\w.]+\.md)?|\bx402(?:\s+v2)?\s+spec|\bspec|draft(?:-01)?|"
        r"Rules(?:\s+Part\s+\d+)?|Transitional\s+Rules(?:\s+Part\s+\d+)?|NUT-\d+)\s*$",
        re.I,
    )
    internal_refs_checked = 0
    for i, l in enumerate(stripped.split("\n"), 1):
        orig = lines[i - 1]
        for m in re.finditer(r"§+([0-9]+(?:\.[0-9]+)?(?:\s*(?:,|&|–|—|and)\s*[0-9]+(?:\.[0-9]+)?)*)", l):
            if l[m.end():m.end() + 1] == "(":
                continue  # statutory subsection §14(2)
            before = l[max(0, m.start() - 40):m.start()]
            if external_before.search(before):
                continue
            internal_refs_checked += 1
            for n in re.findall(r"\d+(?:\.\d+)?", m.group(1)):
                if "." in n:
                    assert n in h3_nums, f"internal ref §{n} on L{i} has no matching ### {n} heading"
                else:
                    assert n in expected_h2_numbers, f"internal ref §{n} on L{i} has no matching ## {n}. heading"
    assert internal_refs_checked >= 35, f"suspiciously few internal § refs checked ({internal_refs_checked}) — check filter"
    print(f"  PASS {tables_checked} GFM tables pipe-consistent; H2 0..18 + Appendices A/B; {len(h3_nums)} H3 numbers unique; {internal_refs_checked} internal § refs resolve")

    print("\n[4/6] Frontmatter, local links, fixture paths, and file:line citation checks")
    assert lines[0] == "---"
    fm_end = lines.index("---", 1)
    fm_text = "\n".join(lines[1:fm_end])
    assert re.search(r"^type:\s*research\s*$", fm_text, re.M)
    doc_refs = re.findall(r"doc:([A-Za-z0-9_./-]+)", fm_text)
    assert doc_refs, "frontmatter should declare doc: links"
    for ref in doc_refs:
        assert (REPO / "docs" / f"{ref}.md").is_file(), f"frontmatter doc:{ref} target missing"

    raw_prose_lines = ["" if i in mask else l for i, l in enumerate(lines, 1)]
    local_links = 0
    ext_link_targets: list[str] = []
    md_link_re = re.compile(r"(?<!!)\[([^\]]*)\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
    for i, l in enumerate(raw_prose_lines, 1):
        for m in md_link_re.finditer(l):
            target = m.group(2)
            if target.startswith(("http://", "https://")):
                ext_link_targets.append(target)
                continue
            local_links += 1
            path_part, _, frag = target.partition("#")
            dest = DOC if not path_part else (DOC.parent / path_part).resolve()
            assert dest.exists(), f"local link on L{i} does not exist: {target} -> {dest}"
            if frag:
                target_text = dest.read_text(encoding="utf-8")
                target_slugs = {github_slug(mo.group(1)) for mo in (re.match(r"^#{1,4}\s+(.+)$", x) for x in target_text.splitlines()) if mo}
                assert frag in target_slugs, f"anchor #{frag} not found in {dest}"
        if "](" in l:
            assert l.rfind("](") < l.rfind(")"), f"unclosed markdown link parenthesis on L{i}"

    fixture_paths = set()
    for m in re.finditer(r"docs/research/fixtures/[A-Za-z0-9_./-]+", "\n".join(raw_prose_lines)):
        p = m.group(0).rstrip(".")
        fixture_paths.add(p)
        assert (REPO / p).exists(), f"referenced fixture path does not exist: {p}"
    assert len(fixture_paths) >= 8, f"expected >=8 referenced fixture paths checked, got {len(fixture_paths)}"

    cite_pat = re.compile(r"([A-Za-z0-9_.\-/]+\.(?:py|ml|mli|md|sh|ts|js|mjs|sql|yml|yaml|json|service|toml)):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)")
    repo_cites: dict[str, list[tuple[int, int]]] = {}
    for i, l in enumerate(raw_prose_lines, 1):
        for m in cite_pat.finditer(l):
            p = m.group(1)
            if not p.startswith(("src/", "ocaml/", "scripts/", "spec/", "docs/", "systemd/", "dsh/")):
                continue
            mx = max(int(x) for part in m.group(2).split(",") for x in part.split("-") if x)
            repo_cites.setdefault(p, []).append((i, mx))
    assert len(repo_cites) >= 25, f"expected >=25 cited repo files, got {len(repo_cites)}"
    for p, refs in repo_cites.items():
        fp = REPO / p
        assert fp.is_file(), f"cited repo file missing: {p}"
        nlines = len(fp.read_text(encoding="utf-8").splitlines())
        for ln, mx in refs:
            assert mx <= nlines, f"L{ln} cites {p}:{mx} beyond file length {nlines}"

    spot_checks = [
        ("src/agentosd.py", 205, "def audit(self, event"),
        ("src/agentosd.py", 207, '"audit", "append"'),
        ("src/agentosd.py", 420, 'if agent["role"] == "profile":'),
        ("src/agentosd.py", 431, 'agent_id = str(req.get("agent_id")'),
        ("src/agentosd.py", 666, 'self._json_agentctl(["exec"'),
        ("src/agentosd.py", 671, 'return {"ok": True, "result": res'),
        ("src/agentosd.py", 685, "def grant_add("),
        ("src/agentosd.py", 119, "CREATE TABLE IF NOT EXISTS grants ("),
        ("src/agentos.py", 311, 'return 0 if resp.get("ok") else 1'),
        ("dsh/plugins/dsh-cell-agentctl/index.js", 33, "export const name = 'tool-cell'"),
        ("dsh/plugins/dsh-cell-agentctl/index.js", 193, "ctx.tools.register(defineTool({"),
        ("dsh/plugins/dsh-cell-agentctl/index.js", 236, "if (args.confirm !== cid)"),
        ("dsh/plugins/dsh-cell-agentctl/index.js", 248, "ctx.inject(['skills']"),
        ("ocaml/agentctl/lib/api_worker.ml", 124, "Cell_lifecycle.provision_result ~cell_id:cid ~action ~rc:0"),
        ("ocaml/agentctl/lib/api_worker.ml", 137, "Cell_exec_service.run"),
        ("ocaml/agentctl/lib/cell_exec_service.ml", 58, "Unix.waitpid"),
        ("ocaml/agentctl/lib/cell_exec_contract.ml", 7, '("ok", `Bool (rc = 0))'),
        ("ocaml/agentctl/lib/json_util.ml", 31, 'List.mem_assoc "ok" f'),
        ("ocaml/llmproxy/lib/store.ml", 123, '("api_key", `String p.api_key)'),
        ("ocaml/agentkb/lib/redact.ml", 88, "let re_labelled"),
    ]
    for rel, lineno, needle in spot_checks:
        content = (REPO / rel).read_text(encoding="utf-8").splitlines()
        assert needle in content[lineno - 1], f"spot-check failed {rel}:{lineno} expected {needle!r}, got {content[lineno-1]!r}"
    print(f"  PASS frontmatter {len(doc_refs)} doc: refs, {local_links} local md links, {len(fixture_paths)} fixture paths, {len(repo_cites)} cited repo files (bounds) + {len(spot_checks)} line-content spot checks")

    print("\n[5/6] AGW layout table, 195-byte body hex, and JSON field consistency checks")
    vec = json.loads((FIXTURES / "custom-coin-test-vectors.json").read_text(encoding="utf-8"))["agcoin_v1"]
    fields = vec["canonical_fields"]
    assert len(fields) == 18
    for f in fields:
        assert "encoding" in f and "name" in f and "start" in f and "end" in f
    hdr = "| Byte range `[start,end)` | Size | Field name | Encoding | Exact value |"
    assert lines.count(hdr) == 1
    hi = lines.index(hdr)
    assert lines[hi + 1].startswith("|---|")
    rows = []
    r = hi + 2
    while r < len(lines) and lines[r].startswith("|"):
        rows.append(lines[r])
        r += 1
    assert len(rows) == len(fields) == 18
    prev_end = 0
    for row, f in zip(rows, fields):
        cells = [c.strip() for c in row.strip("|").split("|")]
        assert len(cells) == 5
        mspan = re.fullmatch(r"`(\d+)\.\.(\d+)`", cells[0])
        assert mspan, f"bad byte range cell {cells[0]}"
        s0, e0 = int(mspan.group(1)), int(mspan.group(2))
        assert s0 == prev_end == f["start"] and e0 == f["end"], f"non-contiguous/mismatched field {f['name']}"
        prev_end = e0
        assert int(cells[1]) == e0 - s0
        assert cells[2] == f"`{f['name']}`"
        assert cells[3] == f["encoding"]
        if "text" in f:
            exp_val = repr(f["text"])
        elif "value" in f:
            exp_val = f"{f['value']} (`0x{f['value']:x}`)"
        else:
            exp_val = f"`{f['hex']}`"
        assert cells[4] == exp_val, f"value mismatch for {f['name']}: {cells[4]} != {exp_val}"
    assert prev_end == 195
    body_bytes = bytes.fromhex(vec["body_hex"])
    assert len(body_bytes) == 195
    hex_blocks = re.findall(r"```text\n([0-9a-f]{390})\n```", text)
    assert len(hex_blocks) == 1 and hex_blocks[0] == vec["body_hex"], "doc body hex block differs from JSON body_hex"
    assert hashlib.sha256(body_bytes).hexdigest() in text, "sha256 of AGW body missing from doc"
    print("  PASS 18 contiguous AGW fields match JSON, 195-byte body hex and sha256 verified")

    # Return extracted blocks, external URLs, and inline-code-stripped prose for later steps
    return fx_blocks, ext_link_targets, stripped


EXPECTED_CHAIN_METHODS = [
    "assert_chain",
    "block_height",
    "ensure_watch_wallet",
    "track_address",
    "sync_tracked_addresses",
    "list_tracked_utxos",
    "gettxout",
    "mempool_has",
    "tx_in_known_wallet",
    "tx_confirmations",
    "test_mempool_accept",
    "broadcast_tx",
    "broadcast_signed_topup_psbt",
]

EXPECTED_APPENDIX_STATUS = {
    1: "Open", 2: "Confirmed", 3: "Partial", 4: "Open", 5: "Open",
    6: "Partial", 7: "Derived", 8: "Confirmed", 9: "Partial", 10: "Partial",
    11: "Partial", 12: "Default", 13: "Default", 14: "Open", 15: "Default", 16: "Open",
}

VERBATIM_USER_PROMPTS = [
    "What are the best practices for holding personal cryptocurrency in 2026",
    "Can we build our own hardware wallet from commodity parts",
    "I love the idea of building our own. It would be great if we could use a hardware wallet to control the total budget of the age native OS and then pay into agent owns keys from the from the hardware wallet with some sort of interface so it essentially is the physical bank account for the for this system and resources can be allocated by me or sub-resources can also use their key as a bank account for set of downstream agents it requires us quite nicely",
]


def _target_slugs(dest: Path) -> set[str]:
    text = dest.read_text(encoding="utf-8")
    return {
        github_slug(m.group(1))
        for m in (re.match(r"^#{1,4}\s+(.+)$", x) for x in text.splitlines())
        if m
    }


def _check_companion_markdown(path: Path) -> tuple[list[str], str, int]:
    text = path.read_text(encoding="utf-8")
    assert text.endswith("\n") and not text.endswith("\n\n"), f"{path.name}: trailing newline rule"
    assert unicodedata.normalize("NFC", text) == text, f"{path.name}: not NFC"
    assert "\r" not in text and "\t" not in text, f"{path.name}: CR or TAB present"
    for ch in text:
        cp = ord(ch)
        assert not (cp < 32 and ch != "\n"), f"{path.name}: control char U+{cp:04X}"
        assert not (0x7F <= cp < 0xA0), f"{path.name}: C1 control char U+{cp:04X}"

    lines = text.splitlines()
    _, mask = parse_fences(lines)
    pre_prose = "\n".join("" if i in mask else l for i, l in enumerate(lines, 1))
    stripped, spans, strays = parse_code_spans(pre_prose)
    assert not strays, f"{path.name}: unpaired backtick runs at {strays[:3]}"
    for s, e in spans:
        assert stripped[s:e].count("\n") <= 1, f"{path.name}: inline code span crosses paragraph"

    in_t = False
    hp = 0
    hl = 0
    for i, l in enumerate(lines, 1):
        if i in mask:
            in_t = False
            continue
        st = l.strip()
        if st.startswith("|") and st.endswith("|"):
            n = unescaped_pipes(st)
            if not in_t:
                in_t = True
                hp, hl = n, i
            else:
                assert n == hp, f"{path.name}: GFM table pipe mismatch at L{i} ({n} vs {hp} at L{hl})"
        else:
            in_t = False

    h1s = [l for i, l in enumerate(lines, 1) if i not in mask and l.startswith("# ")]
    assert len(h1s) == 1, f"{path.name}: expected 1 H1, got {len(h1s)}"

    if lines[0] == "---":
        fm_end = lines.index("---", 1)
        fm_text = "\n".join(lines[1:fm_end])
        doc_refs = re.findall(r"doc:([A-Za-z0-9_./-]+)", fm_text)
        for ref in doc_refs:
            assert (REPO / "docs" / f"{ref}.md").is_file(), f"{path.name}: missing doc:{ref} target"

    md_link_re = re.compile(r"(?<!\!)\[([^\]]*)\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
    ext_links: list[str] = []
    local_links = 0
    for i, l in enumerate(lines, 1):
        if i in mask:
            continue
        for m in md_link_re.finditer(l):
            target = m.group(2)
            if target.startswith(("http://", "https://")):
                ext_links.append(target)
                continue
            local_links += 1
            path_part, _, frag = target.partition("#")
            dest = path if not path_part else (path.parent / path_part).resolve()
            assert dest.exists(), f"{path.name} L{i}: local link missing: {target} -> {dest}"
            if frag:
                assert frag in _target_slugs(dest), f"{path.name} L{i}: anchor #{frag} not found in {dest}"
        sl = stripped.split("\n")[i - 1]
        if "](" in sl:
            assert sl.rfind("](") < sl.rfind(")"), f"{path.name} L{i}: unclosed markdown link"

    cite_pat = re.compile(r"([A-Za-z0-9_.\-/]+\.(?:py|ml|mli|md|sh|ts|js|mjs|sql|yml|yaml|json|service|toml)):(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*)")
    for i, l in enumerate(pre_prose.split("\n"), 1):
        for m in cite_pat.finditer(l):
            p = m.group(1)
            if not p.startswith(("src/", "ocaml/", "scripts/", "spec/", "docs/", "systemd/", "dsh/")):
                continue
            fp = REPO / p
            assert fp.is_file(), f"{path.name} L{i}: cited file missing {p}"
            mx = max(int(x) for part in m.group(2).split(",") for x in part.split("-") if x)
            nlines = len(fp.read_text(encoding="utf-8").splitlines())
            assert mx <= nlines, f"{path.name} L{i}: {p}:{mx} beyond file length {nlines}"

    return ext_links, stripped, local_links


def _safe_int_arith(node: ast.AST) -> int:
    if isinstance(node, ast.Constant) and type(node.value) is int:
        return node.value
    if isinstance(node, ast.BinOp):
        l, r = _safe_int_arith(node.left), _safe_int_arith(node.right)
        if isinstance(node.op, ast.Mult):
            return l * r
        if isinstance(node.op, ast.Add):
            return l + r
    raise AssertionError(f"unsupported integer AST expression: {ast.dump(node)}")


def check_document_set() -> tuple[list[str], str]:
    """Static verification of the reconciled canonical document set and code-contract pins."""
    print("\n[cross-doc] Reconciled document set, authority, Protocol/CurrencySpec, and Appendix A checks")
    for f in (TREASURY_DOC, DOC, BRIDGE_DOC, FX_README, PLUGIN_README, ROOT_README):
        assert f.is_file(), f"missing document in reconciled set: {f}"

    t_text = TREASURY_DOC.read_text(encoding="utf-8")
    r_text = DOC.read_text(encoding="utf-8")
    b_text = BRIDGE_DOC.read_text(encoding="utf-8")
    fx_text = FX_README.read_text(encoding="utf-8")
    pl_text = PLUGIN_README.read_text(encoding="utf-8")

    companion_ext: list[str] = []
    companion_prose: list[str] = []
    for f in (TREASURY_DOC, BRIDGE_DOC, FX_README, PLUGIN_README, ROOT_README):
        ext, stripped, _loc = _check_companion_markdown(f)
        if f != ROOT_README:
            companion_ext.extend(ext)
            companion_prose.append(stripped)

    for f, needles in (
        (TREASURY_DOC, []),
        (DOC, ["doc:treasury-bank"]),
        (BRIDGE_DOC, ["doc:treasury-bank", "doc:research/crypto-wallet-integration"]),
    ):
        txt = f.read_text(encoding="utf-8")
        for n in needles:
            assert n in txt.split("---", 2)[1], f"{f.name} frontmatter missing {n}"

    b_lines = b_text.splitlines()
    assert len(b_lines) <= 55, f"bridge tombstone grew to {len(b_lines)} lines (expected <=55)"
    assert "**Retired redirect — not a normative document.**" in b_text
    b_fm_end = b_lines.index("---", 1)
    assert not any(l.lstrip().startswith("|") for l in b_lines[b_fm_end + 1:]), (
        "bridge tombstone must not contain normative GFM tables"
    )
    assert "Node tests" not in b_text and "Python tests" not in b_text

    assert re.search(r"\]\(research/crypto-wallet-integration\.md#165-canonical-post-stack-landing-plan-and-merged-pr-record\)", t_text)
    assert "../treasury-bank.md" in r_text and r_text.count("](../treasury-bank.md") >= 4
    assert "](treasury-chain-adapter-reconciliation.md)" in r_text
    assert "../../../treasury-bank.md" in fx_text and "../../crypto-wallet-integration.md" in fx_text
    assert "../../../docs/treasury-bank.md" in pl_text

    for txt in (t_text, r_text, b_text, fx_text, pl_text):
        assert not re.search(r"\{s\d+_text\}", txt), "unsubstituted {sN_text} placeholder found"
    for prompt in VERBATIM_USER_PROMPTS:
        assert f'> "{prompt}"' in r_text, f"verbatim user prompt missing from research 9.1: {prompt[:50]}"

    adapter_src = (REPO / "src" / "treasury" / "adapter.py").read_text(encoding="utf-8")
    adapter_ast = ast.parse(adapter_src)
    ca_cls = next((n for n in adapter_ast.body if isinstance(n, ast.ClassDef) and n.name == "ChainAdapter"), None)
    assert ca_cls is not None, "ChainAdapter class missing in adapter.py"
    attrs = [n.target.id for n in ca_cls.body if isinstance(n, ast.AnnAssign) and isinstance(n.target, ast.Name)]
    meths = [n.name for n in ca_cls.body if isinstance(n, ast.FunctionDef)]
    assert attrs == ["hrp", "network", "chain_rpc_name"], f"ChainAdapter attrs mismatch: {attrs}"
    assert meths == EXPECTED_CHAIN_METHODS, f"ChainAdapter methods mismatch: {meths}"

    t_102_start = t_text.index("### 10.2 The `ChainAdapter` protocol in code")
    t_103_start = t_text.index("### 10.3 ", t_102_start)
    t_102 = t_text[t_102_start:t_103_start]
    for m in meths:
        assert f"{m}(" in t_102, f"treasury-bank 10.2 does not document {m}(...) call signature"
    assert re.search(r"3-attribute,\s*13-method", t_102)
    assert "3 attributes and 13 methods" in r_text

    coin_src = (REPO / "src" / "treasury" / "coin.py").read_text(encoding="utf-8")
    for src_name, src in (("adapter.py", adapter_src), ("coin.py", coin_src)):
        assert "OP_CHECKLOCKTIMEVERIFY" not in src and "0xB1" not in src, (
            f"{src_name} now references OP_CHECKLOCKTIMEVERIFY/0xB1 — update documented CSV-only helper boundary"
        )
    assert "0xB2" in coin_src, "expected OP_CHECKSEQUENCEVERIFY (0xB2) in coin.py"
    assert "def csv_vault(" in adapter_src

    cs_cls = next((n for n in adapter_ast.body if isinstance(n, ast.ClassDef) and n.name == "CurrencySpec"), None)
    assert cs_cls is not None, "CurrencySpec dataclass missing"
    module_consts: dict[str, object] = {}
    for n in adapter_ast.body:
        if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name):
            try:
                module_consts[n.targets[0].id] = ast.literal_eval(n.value)
            except (ValueError, TypeError):
                pass
    cs_defaults: dict[str, object] = {}
    for n in cs_cls.body:
        if isinstance(n, ast.AnnAssign) and isinstance(n.target, ast.Name) and n.value is not None:
            if isinstance(n.value, ast.Name):
                cs_defaults[n.target.id] = module_consts[n.value.id]
            else:
                cs_defaults[n.target.id] = ast.literal_eval(n.value)
    expected_cs = {
        "base_decimals": 8, "ledger_model": "utxo",
        "signature_scheme": "bip340-schnorr-secp256k1", "address_format": "bech32m",
        "script_model": "bitcoin-script-csv-cltv", "credit_confirmations": 1,
        "network": "regtest", "chain_rpc_name": "regtest", "hrp": "bcrt",
        "unit_label": "sats", "reference_node": "bitcoind-31.1",
    }
    for k, val in expected_cs.items():
        assert cs_defaults.get(k) == val, f"CurrencySpec default {k}={cs_defaults.get(k)!r} != {val!r}"

    chain_src = (REPO / "src" / "treasury" / "chain.py").read_text(encoding="utf-8")
    chain_ast = ast.parse(chain_src)
    chain_specs_node = next(
        n.value for n in chain_ast.body
        if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "CHAIN_SPECS" for t in n.targets)
    )
    chain_specs = ast.literal_eval(chain_specs_node)
    assert chain_specs == {
        "regtest": {"hrp": "bcrt", "rpc_chain": "regtest"},
        "signet": {"hrp": "tb", "rpc_chain": "signet"},
        "testnet": {"hrp": "tb", "rpc_chain": "test"},
        "main": {"hrp": "bc", "rpc_chain": "main"},
    }, f"CHAIN_SPECS changed: {chain_specs}"
    for k, d in chain_specs.items():
        pair = f"`{k}` (`{d['hrp']}`/`{d['rpc_chain']}`)"
        assert pair in t_text, f"treasury-bank missing CHAIN_SPECS mapping {pair}"

    util_ast = ast.parse((REPO / "src" / "treasury" / "util.py").read_text(encoding="utf-8"))
    max_sats_node = next(
        n.value for n in util_ast.body
        if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "MAX_SATS" for t in n.targets)
    )
    max_sats = _safe_int_arith(max_sats_node)
    assert max_sats == 2_100_000_000_000_000
    for txt in (t_text, r_text):
        assert (f"{max_sats:_}" in txt or f"{max_sats:,}" in txt) and "not a total-supply parameter" in txt

    cli_src = (REPO / "src" / "treasury" / "cli.py").read_text(encoding="utf-8")
    f_start = cli_src.index("def build_service_from_args(")
    f_end = cli_src.index("\ndef ", f_start + 10)
    f_body = cli_src[f_start:f_end]
    i_spec = f_body.index("spec = CurrencySpec(")
    i_mk = f_body.index("load_master_key(")
    i_db = f_body.index("ledger = Ledger(")
    assert i_spec < i_mk < i_db, "CurrencySpec must be validated before master key load and DB open"

    ledger_src = (REPO / "src" / "treasury" / "ledger.py").read_text(encoding="utf-8")
    assert 'u["confirmations"] < 1' in ledger_src and "unexplained_vanished_outpoints" in ledger_src

    assert "# 120 Python tests:" in t_text and "# 29 DSH plugin tests" in t_text
    assert "# 99 Python tests" not in t_text and "9 Node tests" not in t_text
    assert "11/11 Node tests" in r_text and "**JS (11 tests)" in fx_text

    app_start = r_text.index("## Appendix A —")
    status_hdr = "| Row | Status bucket | What is confirmed or applied today | What still needs user input |"
    assert r_text.count(status_hdr) == 1, "canonical Appendix A status table header must appear once"
    sh_pos = r_text.index(status_hdr, app_start)
    before_status = r_text[app_start:sh_pos]
    fill_rows = [l for l in before_status.splitlines() if re.match(r"^\| \d+ \|", l)]
    assert len(fill_rows) == 16, f"expected 16 fill-in rows before status table, got {len(fill_rows)}"
    for idx, row in enumerate(fill_rows, 1):
        cells = [c.strip() for c in row.strip("|").split("|")]
        assert len(cells) == 5 and cells[0] == str(idx), f"bad fill-in row {idx}: {row[:80]}"
    assert "CurrencySpec.title" not in r_text, "nonexistent CurrencySpec.title field referenced"

    after_hdr = r_text[sh_pos:].splitlines()
    assert after_hdr[1].replace(" ", "") == "|---|---|---|---|"
    srows = []
    for l in after_hdr[2:]:
        if l.startswith("| #"):
            srows.append(l)
        else:
            break
    assert len(srows) == 16, f"expected 16 canonical status rows, got {len(srows)}"
    for idx, row in enumerate(srows, 1):
        cells = [c.strip() for c in row.strip("|").split("|")]
        assert len(cells) == 4 and cells[0] == f"#{idx}", f"bad status row {idx}: {row[:80]}"
        assert cells[1] == EXPECTED_APPENDIX_STATUS[idx], (
            f"Appendix A #{idx} bucket {cells[1]!r} != expected {EXPECTED_APPENDIX_STATUS[idx]!r}"
        )
        assert len(cells[2]) > 20 and len(cells[3]) > 20, f"status row #{idx} has thin explanation cells"

    extra_spots = [
        ("src/treasury/service.py", 480, 'raise TreasuryError("mempool_rejected"'),
        ("src/treasury/service.py", 510, "def _broadcast_and_settle_unlocked"),
        ("src/treasury/service.py", 539, "def _recover_single_payout_unlocked"),
        ("src/treasury/service.py", 572, 'raise TreasuryError("mempool_rejected"'),
        ("src/treasury/service.py", 580, 'raise TreasuryError("utxo_spent_externally"'),
        ("src/treasury/signers.py", 82, "sighash_type=coin.SIGHASH_DEFAULT"),
        ("src/treasury/chain.py", 343, 'raise TreasuryError("txid_mismatch"'),
        ("src/treasury/chain.py", 358, 'raise TreasuryError("broadcast_rejected"'),
        ("src/treasury/server.py", 276, 'raise TreasuryError("not_found"'),
        ("src/treasury/server.py", 471, 'raise TreasuryError("not_found"'),
        ("src/treasury/cli.py", 305, "def _maybe_write_out_token"),
        ("src/treasury/cli.py", 338, 'elif action in ("create-token", "issue-token"):'),
        ("src/agentctl_cell.py", 2660, "TRYMORSE_API_KEY"),
        ("src/agentctl_cell.py", 3675, "def _quota_state_dir"),
        ("scripts/provision-cell.sh", 357, "-- *"),
        ("src/agentctl.py", 842, "netpid"),
    ]
    for rel, lineno, needle in extra_spots:
        content = (REPO / rel).read_text(encoding="utf-8").splitlines()
        assert needle in content[lineno - 1], f"cross-doc spot-check failed {rel}:{lineno}: {content[lineno-1]!r}"

    leftovers = list(FIXTURES.rglob("_build")) + list(FIXTURES.rglob("__pycache__")) + list(FIXTURES.rglob("*.pyc"))
    assert not leftovers, f"build/cache artifacts present under fixtures: {[str(p) for p in leftovers]}"

    print(
        f"  PASS companion Markdown/format/link/table/citation checks across canonical docs; "
        f"{len(attrs)} attrs + {len(meths)} ChainAdapter methods AST-verified and documented; "
        f"CurrencySpec/CHAIN_SPECS/MAX_SATS/CSV-only/CLI-order pins verified; "
        f"16 fill-in rows + 16 exact status rows verified; {len(extra_spots)} extra code line spot checks; "
        f"0 fixture cache artifacts"
    )
    return companion_ext, "\n".join(companion_prose)


def check_walkthrough() -> None:
    """Extract Option 2 bash block from treasury-bank.md and execute on live regtest for both adapters."""
    print("\n[walkthrough] Extracting and executing treasury-bank Option 2 script on live regtest (bitcoin + custom)")
    lines = TREASURY_DOC.read_text(encoding="utf-8").splitlines()
    blocks, _ = parse_fences(lines)
    opt2_h3 = next((i + 1 for i, l in enumerate(lines) if l.startswith("### Option 2:")), None)
    assert opt2_h3 is not None, "Option 2 heading missing from treasury-bank.md"
    cand = [b for b in blocks if b.start > opt2_h3 and b.lang in ("sh", "bash")]
    assert cand, "no bash block found under Option 2"
    body = cand[0].body
    assert "trap cleanup EXIT INT TERM" in body and "CHAIN_ADAPTER" in body
    for kind in ("bitcoin", "custom"):
        env = dict(os.environ, CHAIN_ADAPTER=kind)
        r = subprocess.run(["bash", "-c", body], cwd=REPO, env=env, capture_output=True, text=True, timeout=180)
        assert r.returncode == 0, f"walkthrough failed for {kind} (rc={r.returncode}):\n{r.stdout}\n{r.stderr[-3000:]}"
        assert "post-mining solvency_ok: True" in r.stdout
        expected_meta = "currency_meta= False" if kind == "bitcoin" else "currency_meta= True"
        assert expected_meta in r.stdout, f"unexpected health currency flag for {kind}: {r.stdout}"
        assert "tok_" not in r.stdout, "raw bearer token leaked into walkthrough stdout"
        made_dirs = set()
        for l in r.stdout.splitlines():
            if l.startswith("600 /tmp/trd-walk.") and l.endswith("/master.key"):
                made_dirs.add(str(Path(l.split()[1]).parent))
        assert len(made_dirs) == 1, f"could not identify temp dir from walkthrough output: {r.stdout}"
        for d in made_dirs:
            assert not Path(d).exists(), f"walkthrough temp dir not cleaned up: {d}"
        print(f"  PASS walkthrough --chain-adapter {kind} exited 0, solvency exact, no token in stdout, temp dir removed")


def normalize_pg_summary_line(line: str) -> str:
    """Replace the scheduling-dependent PASS 2 `split=(a,b)` with a fixed canonical token."""
    return re.sub(r"split=\(\d+,\d+\)", "split=(A+B)", line)


def check_execution(fx_blocks: dict[str, str], external_links: bool) -> None:
    print("\n[6/6] Execution verification (canonical runner + Markdown-extracted staged run + PG + vectors + bwrap)")
    py = sys.executable

    # A. Canonical runner from repo root (documented README command).
    canon_out = run_cmd(
        [py, "-B", "docs/research/fixtures/wallet-reference-prototype/run_reference_tests.py"],
        cwd=REPO,
    )
    assert "ALL REFERENCE FIXTURE VERIFICATION PASSED" in canon_out
    assert "ALL VERIFIED OK (31 atomic assertions passed)" in canon_out
    assert "pass 11" in canon_out and "fail 0" in canon_out, f"expected 11 passing 0 failing Node tests, got:\n{canon_out[-1500:]}"

    # B. Stage extracted blocks from Markdown into a fresh temp dir; copy only non-embedded harness files.
    with tempfile.TemporaryDirectory(prefix="wallet-doc-extract-") as td:
        staged = Path(td)
        for rel, body in fx_blocks.items():
            dst = staged / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_text(body + "\n", encoding="utf-8")
        for rel in NON_EMBEDDED_HARNESS:
            src = FX / rel
            assert src.is_file(), f"missing non-embedded harness file {src}"
            dst = staged / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)

        # Verify staged embedded files really come from markdown extraction (not fixture overwrite).
        for rel, body in fx_blocks.items():
            assert (staged / rel).read_text(encoding="utf-8") == body + "\n"

        st_out = run_cmd([py, "-B", "run_reference_tests.py"], cwd=staged)
        assert "ALL REFERENCE FIXTURE VERIFICATION PASSED" in st_out
        assert "ALL VERIFIED OK (31 atomic assertions passed)" in st_out
        assert "pass 11" in st_out and "fail 0" in st_out

        pg_out = run_cmd([py, "-B", "run_pg_verify.py"], cwd=staged / "sql")
        assert "ALL POSTGRES VERIFICATION CHECKS PASSED" in pg_out

    # Compare doc's "Verbatim observed summary" block against actual staged PG runner stdout,
    # normalizing only the scheduling-dependent PASS 2 split=(a,b) while asserting a+b == 7 on actual stdout.
    text = DOC.read_text(encoding="utf-8")
    lines = text.splitlines()
    vidx = [i for i, l in enumerate(lines) if l.startswith("Verbatim observed summary")]
    assert len(vidx) == 1
    i = vidx[0] + 1
    while i < len(lines) and not lines[i].startswith("```"):
        i += 1
    assert i < len(lines), "missing fence after Verbatim observed summary"
    i += 1
    doc_pg_lines = []
    while i < len(lines) and not lines[i].startswith("```"):
        doc_pg_lines.append(lines[i])
        i += 1
    doc_pg_lines = [l for l in doc_pg_lines if l.strip()]
    assert len(doc_pg_lines) == 6 and sum(1 for l in doc_pg_lines if l.startswith("PASS ")) == 5
    actual_pg_lines_stripped = [l.strip() for l in pg_out.splitlines() if l.strip()]
    actual_pass2 = [l for l in actual_pg_lines_stripped if l.startswith("PASS 2:")]
    assert len(actual_pass2) == 1, f"expected exactly one PASS 2 summary line in PG stdout, got {actual_pass2}"
    m_split = re.search(r"split=\((\d+),(\d+)\)", actual_pass2[0])
    assert m_split is not None, f"actual PASS 2 line missing split=(a,b): {actual_pass2[0]!r}"
    assert int(m_split.group(1)) + int(m_split.group(2)) == 7, (
        f"actual PASS 2 split a+b != 7: {actual_pass2[0]!r}"
    )
    doc_pass2 = [l for l in doc_pg_lines if l.startswith("PASS 2:")]
    assert len(doc_pass2) == 1 and re.search(r"split=\(\d+,\d+\)", doc_pass2[0]), (
        f"doc PASS 2 summary line must show one concrete observed split=(a,b): {doc_pass2!r}"
    )
    actual_pg_lines = {normalize_pg_summary_line(l) for l in actual_pg_lines_stripped}
    for dl in doc_pg_lines:
        assert normalize_pg_summary_line(dl.strip()) in actual_pg_lines, (
            f"doc PG summary line (PASS 2 split normalized) not in actual runner stdout: {dl!r}"
        )
    print("  PASS doc 'Verbatim observed summary' block matches actual PostgreSQL stdout with PASS 2 split=(a,b) normalized and a+b == 7 asserted (6 lines)")

    # C. Custom coin vectors, x402 vector, and bwrap mount reproducer.
    vc_out = run_cmd([py, "-B", "verify_custom_coin_vectors.py"], cwd=FIXTURES)
    assert sum(1 for l in vc_out.splitlines() if l.startswith("PASS ")) >= 5, "expected >=5 custom vector PASS lines"

    vx_cmd = [py, "-B", "verify_x402_vector.py"] + (["--check-live-spec"] if external_links else [])
    vx_out = run_cmd(vx_cmd, cwd=FIXTURES)
    assert "ALL X402 TRANSACTION-PROOF VECTOR CHECKS PASSED" in vx_out

    if shutil.which("bwrap"):
        b1 = run_cmd([py, "-B", "repro_sibling_mount_visibility.py"], cwd=FIXTURES)
        assert "saw: 'TOY_SIBLING_TOKEN_VALUE'" in b1 and "saw: 'ABSENT'" in b1
        b2 = run_cmd([py, "-B", "repro_sibling_mount_visibility.py", "--require-hidden"], cwd=FIXTURES)
        assert "with --tmpfs over cells parent ordering rc= 0 saw: 'ABSENT'" in b2
    else:
        print("  NOTE: bwrap not installed on PATH; skipped bwrap namespace checks (repro script skips cleanly)")

    # D. Source-only hygiene of committed fixture tree.
    leftovers = (
        list(FIXTURES.rglob("_build"))
        + list(FIXTURES.rglob("__pycache__"))
        + list(FIXTURES.rglob("*.pyc"))
    )
    assert not leftovers, f"build/cache artifacts left in fixtures tree: {[str(p) for p in leftovers]}"
    print("  PASS canonical + extracted runners, PG summary block (normalized PASS 2 split), vectors, bwrap checks, and clean fixture tree")


def is_example_or_local_url(u: str) -> bool:
    try:
        sp = urlsplit(u)
    except ValueError:
        return True
    host = sp.hostname or ""
    if not host or "<" in u or ">" in u or "..." in u or u.endswith("@"):
        return True
    if host in {"localhost", "api.vendor.com", "external-ip", "api.example.com", "example.com"} or host.endswith(".local"):
        return True
    try:
        ip = ipaddress.ip_address(host)
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved or ip.is_multicast or ip.is_unspecified:
            return True
    except ValueError:
        pass
    return False


def check_external_links(ext_targets: list[str], code_stripped_prose: str) -> None:
    print("\n[external-links] Live HTTP verification of external citation URLs")
    urls = set(u.rstrip(".,;") for u in ext_targets)
    # Also check bare URLs in prose outside inline code spans.
    for l in code_stripped_prose.splitlines():
        for u in re.findall(r"https?://[^\s)\]<>`\"]+", l):
            urls.add(u.rstrip(".,;:"))

    skipped = sorted(u for u in urls if is_example_or_local_url(u))
    to_check = sorted(u for u in urls if not is_example_or_local_url(u))
    print(f"  Checking {len(to_check)} external URLs ({len(skipped)} local/placeholder/example URLs excluded, reported below)")
    for s in skipped:
        print("    skipped example/local URL:", s)

    import concurrent.futures
    import time

    ua = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"

    def fetch_code(u: str) -> int:
        cmd = ["curl", "-sS", "-L", "--max-time", "25", "--connect-timeout", "10", "-A", ua, "-o", "/dev/null", "-w", "%{http_code}", u]
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=35)
            s = r.stdout.strip()
            return int(s) if s.isdigit() else 0
        except Exception:
            return -1

    results: dict[str, int] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        for u, code in zip(to_check, ex.map(fetch_code, to_check)):
            results[u] = code

    # Sequential retries for rate-limited (429) or transient 0 responses.
    retry_urls = [u for u, c in results.items() if c == 429 or c == 0]
    for u in retry_urls:
        for delay in (4, 8):
            if results[u] != 429 and results[u] != 0:
                break
            time.sleep(delay)
            results[u] = fetch_code(u)
            print(f"  retry -> {results[u]} {u}")

    failures = []
    allowed_auth_bot: list[tuple[str, int]] = []
    for u in to_check:
        c = results[u]
        if 200 <= c < 400:
            continue
        host = urlsplit(u).hostname or ""
        if c in (401, 403) and host in ALLOWED_AUTH_OR_BOT_HOSTS:
            allowed_auth_bot.append((u, c))
        else:
            failures.append((u, c))

    assert "https://ap2-protocol.org/ap2/specification/" in to_check and results["https://ap2-protocol.org/ap2/specification/"] == 200
    for pr_num in (292, 293, 294, 296):
        pr_url = f"https://github.com/kiraboshi/agent-native-os/pull/{pr_num}"
        assert pr_url in to_check and results[pr_url] == 200, f"expected PR URL 200: {pr_url} (got {results.get(pr_url)})"

    print(f"  HTTP 200-399 OK: {sum(1 for c in results.values() if 200 <= c < 400)}/{len(to_check)}")
    for u, c in sorted(allowed_auth_bot):
        print(f"  HTTP {c} (expected auth/bot-gated): {u}")
    assert not failures, f"unexpected broken/inaccessible external URLs: {failures}"
    print("  PASS external URL checks (no 404/410/5xx/timeouts/unexpected 401/403 or persistent 429)")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--external-links", action="store_true", help="also run live external URL checks and live spec hash check")
    ap.add_argument("--sync-embedded", action="store_true", help="rewrite embedded FIXTURE blocks from fixture files before verifying")
    ap.add_argument("--skip-execution", action="store_true", help="only run static checks, skipping node/dune/postgres execution")
    ap.add_argument("--run-walkthrough", action="store_true", help="also extract and run treasury-bank Option 2 walkthrough for bitcoin and custom adapters on regtest")
    args = ap.parse_args()

    text = DOC.read_text(encoding="utf-8")
    if args.sync_embedded:
        updated = sync_embedded(text)
        if updated != text:
            DOC.write_text(updated, encoding="utf-8")
            print("Updated embedded FIXTURE blocks in doc from fixture files.")
            text = updated

    fx_blocks, ext_targets, code_stripped_prose = check_static(text)
    companion_ext, companion_prose = check_document_set()
    if not args.skip_execution:
        check_execution(fx_blocks, external_links=args.external_links)
    if args.run_walkthrough:
        check_walkthrough()
    if args.external_links:
        check_external_links(ext_targets + companion_ext, code_stripped_prose + "\n" + companion_prose)
    print("\nALL RESEARCH DOCUMENT VERIFICATION CHECKS PASSED" + (" (including external links)." if args.external_links else "."))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
