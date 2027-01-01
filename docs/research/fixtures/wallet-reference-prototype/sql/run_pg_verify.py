#!/usr/bin/env python3
"""Verify wallet finance DDL & concurrent atomic invariants on an ISOLATED temporary PostgreSQL server.

Safety:
  - Uses temporary dirs under `/tmp` mode 0700 and a Unix-domain socket directory; never touches shared DBs.
  - Starts `postgres` with `-h ''` (empty listen_addresses -> NO TCP listening sockets at all).
  - Stops postgres cleanly on every exit path and deletes only its own validated temporary directory.
"""
from __future__ import annotations

import concurrent.futures
import contextlib
import hashlib
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
PG_BASE = Path(os.environ.get("PG_BIN_DIR", "/nix/store/3hkywg3jivjsv3a5a1my2rd1xlbhnm00-postgresql-17.12/bin"))
DB_PORT = 28543


def hex64(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def run_sql(sock_dir: str, sql_text: str) -> tuple[int, str, str]:
    args = [
        str(PG_BASE / "psql"), "-X", "-h", sock_dir, "-p", str(DB_PORT),
        "-U", "postgres", "-d", "postgres", "-A", "-t", "-q", "-v", "ON_ERROR_STOP=1",
    ]
    p = subprocess.run(args, input=sql_text, text=True, capture_output=True, timeout=45)
    return p.returncode, p.stdout.strip(), p.stderr.strip()


def must_sql(sock_dir: str, sql_text: str) -> str:
    rc, out, err = run_sql(sock_dir, sql_text)
    if rc != 0:
        raise RuntimeError(f"expected SQL success, rc={rc}, stderr={err}\nSQL:\n{sql_text}")
    return out

def must_fail(sock_dir: str, sql_text: str, expected_substr: str) -> str:
    rc, _out, err = run_sql(sock_dir, sql_text)
    if rc == 0:
        raise RuntimeError("expected SQL failure but succeeded: " + sql_text)
    if expected_substr not in err:
        raise RuntimeError(f"missing error {expected_substr!r}; got: {err}")
    return err


@contextlib.contextmanager
def isolated_postgres():
    env_path = str(PG_BASE) + ":" + os.environ.get("PATH", "")
    prev_path = os.environ.get("PATH", "")
    base = tempfile.mkdtemp(prefix="pgw-verify-", dir="/tmp")
    assert os.path.realpath(base).startswith("/tmp/pgw-verify-")
    sock_dir = os.path.join(base, "s")
    data_dir = os.path.join(base, "d")
    log_path = os.path.join(base, "pg.log")
    os.chmod(base, 0o700)
    os.mkdir(sock_dir, 0o700)
    started = False
    try:
        os.environ["PATH"] = env_path
        subprocess.run(
            [str(PG_BASE / "initdb"), "-D", data_dir, "-U", "postgres", "-E", "UTF8",
             "--no-locale", "--auth-local=trust", "--auth-host=reject"],
            check=True, capture_output=True, text=True, timeout=60,
        )
        opts = f"-h '' -k {sock_dir} -p {DB_PORT} -c dynamic_shared_memory_type=posix -c max_connections=100"
        # -o string lets shell parse `-h ''` as an explicit empty hostname argument.
        r = subprocess.run([
            str(PG_BASE / "pg_ctl"), "start", "-w", "-t", "40",
            "-D", data_dir, "-l", log_path, "-o", opts,
        ], capture_output=True, text=True, timeout=60)
        if r.returncode != 0:
            raise RuntimeError("postgres start failed: " + log_open(log_path) + r.stderr)
        started = True
        with socket.socket() as s:
            s.settimeout(1)
            if s.connect_ex(("127.0.0.1", DB_PORT)) == 0:
                raise RuntimeError("isolated postgres unexpectedly listening on TCP")
        schema_sql = (HERE / "schema.sql").read_text(encoding="utf-8")
        must_sql(sock_dir, schema_sql)
        yield sock_dir
    finally:
        if started:
            subprocess.run([
                str(PG_BASE / "pg_ctl"), "stop", "-m", "immediate", "-w", "-t", "20", "-D", data_dir,
            ], capture_output=True, text=True, timeout=30)
        os.environ["PATH"] = prev_path
        real_target = os.path.realpath(base)
        assert real_target.startswith("/tmp/pgw-verify-"), real_target
        shutil.rmtree(real_target, ignore_errors=True)


def log_open(path: str) -> str:
    return Path(path).read_text(errors="replace")[-2000:] if os.path.exists(path) else ""

def race_call(sock_dir: str, qid: str) -> tuple[bool, str]:
    rc, out, err = run_sql(sock_dir, f"SELECT reserve_quote_by_id('{qid}')")
    return rc == 0, out if rc == 0 else err


def seed_quotes_for_group(sdir: str, prefix: str, group_id: str, key_id: str, path_sql: str, amount: str, count: int) -> list[str]:
    ids = []
    sql_lines = []
    for i in range(count):
        qid = f"q{prefix}{i:04d}"
        ids.append(qid)
        sql_lines.append(
            "INSERT INTO quotes (quote_id, owner_key_id, group_path, idem_hex, quote_digest_hex, network, asset_contract, pay_to, amount_atomic, quote_state, expires_at) "
            f"VALUES ('{qid}', '{key_id}', {path_sql}::text[], '{hex64('idem' + qid)}', '{hex64('digest' + qid)}', "
            f"'eip155:84532', '0x036cbd53842c5426634e7929541ec2318f3dcf7e', '0x209693bc6afc0c5328ba36faf03c514ef312287c', {amount}, 'QUOTED', clock_timestamp() + interval '10 minutes');"
        )
    must_sql(sdir, "\n".join(sql_lines))
    return ids

def run_parallel_qids(sdir: str, qids: list[str], pool_workers: int = 24) -> list[tuple[bool, str]]:
    with concurrent.futures.ThreadPoolExecutor(max_workers=pool_workers) as ex:
        futures = [ex.submit(race_call, sdir, q) for q in qids]
        return [f.result() for f in futures]


def test_nested_budgets(store: str) -> None:
    must_sql(store, """
INSERT INTO budget_groups (group_id, parent_group_id, limit_minor) VALUES
  ('top_root', NULL, 500000), ('child_pool', 'top_root', 4800),
  ('shared_top', NULL, 700), ('sub_a', 'shared_top', 50000), ('sub_b', 'shared_top', 50000);
INSERT INTO principal_keys (key_id, group_id, principal_ref, secret_hash_hex, role, expires_at) VALUES
  ('pk-child', 'child_pool', 'principal:child', '%s', 'request_pay', clock_timestamp() + interval '1 day'),
  ('pk-a', 'sub_a', 'principal:a', '%s', 'request_pay', clock_timestamp() + interval '1 day'),
  ('pk-b', 'sub_b', 'principal:b', '%s', 'request_pay', clock_timestamp() + interval '1 day');
""" % (hex64("tok-child"), hex64("tok-a"), hex64("tok-b")))

    child_qids = seed_quotes_for_group(store, "child", "child_pool", "pk-child",
                                      "ARRAY['top_root','child_pool']", "100", 60)
    outcomes = run_parallel_qids(store, child_qids)
    successes = sum(1 for ok_, _ in outcomes if ok_)
    for ok_, info in outcomes:
        if not ok_:
            assert "budget_exceeded" in info, "unexpected failure cause: " + info
    assert successes == 48, f"expected exactly 48 child-cap successes, got {successes}"
    r = int(must_sql(store, "SELECT reserved_minor FROM budget_groups WHERE group_id='child_pool'"))
    rr = int(must_sql(store, "SELECT reserved_minor FROM budget_groups WHERE group_id='top_root'"))
    nh = int(must_sql(store, "SELECT count(*) FROM payment_holds"))
    assert r == rr == 48 * 100 and nh == 48, (r, rr, nh)
    print("PASS 1: 60 concurrent holds vs 4800 child cap -> exactly 48 succeed (child limit enforced even with ample parent cap)")

    a_qids = seed_quotes_for_group(store, "AA", "sub_a", "pk-a", "ARRAY['shared_top','sub_a']", "100", 15)
    b_qids = seed_quotes_for_group(store, "BB", "sub_b", "pk-b", "ARRAY['shared_top','sub_b']", "100", 15)
    all_out = run_parallel_qids(store, a_qids + b_qids)
    a_ok = sum(1 for ok_, _ in all_out[:len(a_qids)] if ok_)
    b_ok = sum(1 for ok_, _ in all_out[len(a_qids):] if ok_)
    assert a_ok + b_ok == 7, f"sibling pools bypassed shared outer root cap: ({a_ok},{b_ok})"
    for ok_, info in all_out:
        if not ok_:
            assert "budget_exceeded" in info, "unexpected failure: " + info
    print(f"PASS 2: 30 concurrent holds split across sibling pools -> total successes = 7 (= shared root 700 cap), split=({a_ok},{b_ok})")

def test_idempotency_and_key_revocation(store: str) -> None:
    tok_iso_hash = hex64("tok-iso")
    tok_rev_hash = hex64("revoked-token")
    seed_rev = f"""
INSERT INTO budget_groups (group_id, parent_group_id, limit_minor) VALUES ('iso_root', NULL, 1000);
INSERT INTO principal_keys (key_id, group_id, principal_ref, secret_hash_hex, role, expires_at)
VALUES ('pk-iso', 'iso_root', 'principal:iso', '{tok_iso_hash}', 'request_pay', clock_timestamp() + interval '1 day');
INSERT INTO principal_keys (key_id, group_id, principal_ref, secret_hash_hex, role, expires_at, revoked_at)
VALUES ('pk-revoked', 'iso_root', 'principal:revoked', '{tok_rev_hash}', 'request_pay', clock_timestamp() + interval '1 day', clock_timestamp());
"""
    must_sql(store, seed_rev)
    qids = seed_quotes_for_group(store, "idem", "iso_root", "pk-iso", "ARRAY['iso_root']", "250", 1)
    outs = run_parallel_qids(store, qids * 24)
    assert all(ok_ for ok_, _ in outs), "an idempotent duplicate on sparse pool failed"
    assert len({result_str for _, result_str in outs}) == 1
    holds_for_q = int(must_sql(store, f"SELECT count(*) FROM payment_holds WHERE quote_id='{qids[0]}'"))
    reserved_root = int(must_sql(store, "SELECT reserved_minor FROM budget_groups WHERE group_id='iso_root'"))
    assert holds_for_q == 1 and reserved_root == 250
    print("PASS 3: 24 concurrent calls on one quote all succeeded and produced ONE hold with exact budget reserved=250")

    rev_qids = seed_quotes_for_group(store, "rev", "iso_root", "pk-revoked", "ARRAY['iso_root']", "50", 1)
    ok_rev, info_rev = race_call(store, rev_qids[0])
    assert not ok_rev and "principal_key_revoked_or_expired" in info_rev, info_rev
    print("PASS 4: pre-revoked principal key is refused a new budget hold")


def test_double_entry_immutable_journal(store: str) -> None:
    entry_sql = f"""
INSERT INTO journal_entries (journal_id, line_no, asset_class, account_name, delta_minor)
VALUES
 ('jmt_ok_1', 0, 'USDC', 'treasury_cash_asset', -100),
 ('jmt_ok_1', 1, 'USDC', 'external_merchant', 100);
"""
    must_sql(store, entry_sql)
    unbal_sql = f"""
INSERT INTO journal_entries (journal_id, line_no, asset_class, account_name, delta_minor)
VALUES
 ('jmt_bad_1', 0, 'USDC', 'treasury_cash_asset', -500),
 ('jmt_bad_1', 1, 'USDC', 'external_merchant', 450);
"""
    must_fail(store, unbal_sql, "journal_batch_not_balanced")
    count_after = int(must_sql(store, "SELECT count(*) FROM journal_entries"))
    assert count_after == 2, f"unbalanced insert persisted partial rows: count={count_after}"
    cross_asset_sql = """
INSERT INTO journal_entries (journal_id, line_no, asset_class, account_name, delta_minor)
VALUES
 ('jmt_x_asset_bad', 0, 'USDC', 'treasury_cash_asset', -100),
 ('jmt_x_asset_bad', 1, 'BTC', 'external_merchant', 100);
"""
    must_fail(store, cross_asset_sql, "journal_batch_not_balanced")
    partial_asset_sql = """
INSERT INTO journal_entries (journal_id, line_no, asset_class, account_name, delta_minor)
VALUES
 ('jmt_partial_asset_bad', 0, 'USDC', 'treasury_cash_asset', -50),
 ('jmt_partial_asset_bad', 1, 'USDC', 'external_merchant', 50),
 ('jmt_partial_asset_bad', 2, 'BTC', 'btc_hot_wallet', -25),
 ('jmt_partial_asset_bad', 3, 'BTC', 'btc_fee_reserve', 20);
"""
    must_fail(store, partial_asset_sql, "journal_batch_not_balanced")
    ok_multi_asset_sql = """
BEGIN;
INSERT INTO journal_entries (journal_id, line_no, asset_class, account_name, delta_minor)
VALUES
 ('jmt_ok_multi_asset', 0, 'USDC', 'treasury_cash_asset', -70),
 ('jmt_ok_multi_asset', 1, 'USDC', 'external_merchant', 70),
 ('jmt_ok_multi_asset', 2, 'BTC', 'btc_hot_wallet', -300),
 ('jmt_ok_multi_asset', 3, 'BTC', 'btc_fee_reserve', 300);
ROLLBACK;
"""
    must_sql(store, ok_multi_asset_sql)
    count_after_multi = int(must_sql(store, "SELECT count(*) FROM journal_entries"))
    assert count_after_multi == 2, f"cross-asset negative/rollback checks persisted rows: count={count_after_multi}"

    up_sql = "UPDATE journal_entries SET delta_minor = 999"
    must_fail(store, up_sql, "financial_journal_is_immutable")
    del_sql = "DELETE FROM journal_entries"
    must_fail(store, del_sql, "financial_journal_is_immutable")
    overflow_sql = "SELECT (9223372036854775807::bigint + 1)"
    must_fail(store, overflow_sql, "bigint out of range")
    print("PASS 5: balanced journal committed; unbalanced batch rolled back 100%; UPDATE and DELETE on journal forbidden; PG bigint overflow raises")


def main() -> int:
    with isolated_postgres() as store:
        test_nested_budgets(store)
        test_idempotency_and_key_revocation(store)
        test_double_entry_immutable_journal(store)
    print("ALL POSTGRES VERIFICATION CHECKS PASSED (server stopped cleanly, all temporary data deleted).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
