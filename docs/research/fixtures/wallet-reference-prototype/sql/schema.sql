\set ON_ERROR_STOP on
-- Reference PostgreSQL 15+ schema for walletd: hierarchical budget limits, immutable settlement
-- journal, and atomic idempotent single-quote reservation, validated by run_pg_verify.py.
-- Amounts below are atomic USDC minor units (6 decimals) inside hard policy caps (< 10^18 minor).
-- For arbitrary 18-decimal ERC-20 / custom-ledger balances, use NUMERIC(78,0) + Zarith in OCaml.

CREATE TABLE budget_groups (
  group_id        TEXT PRIMARY KEY CHECK (length(group_id) BETWEEN 1 AND 128),
  parent_group_id TEXT REFERENCES budget_groups(group_id),
  limit_minor     BIGINT NOT NULL CHECK (limit_minor >= 0),
  spent_minor     BIGINT NOT NULL DEFAULT 0 CHECK (spent_minor >= 0),
  reserved_minor  BIGINT NOT NULL DEFAULT 0 CHECK (reserved_minor >= 0),
  CONSTRAINT budget_cap_never_overdrawn
    CHECK (spent_minor >= 0 AND reserved_minor >= 0 AND spent_minor + reserved_minor <= limit_minor)
);

CREATE TABLE principal_keys (
  key_id          TEXT PRIMARY KEY,
  group_id        TEXT NOT NULL REFERENCES budget_groups(group_id),
  principal_ref   TEXT NOT NULL,                 -- derived from authenticated key hash, NEVER body args
  secret_hash_hex CHAR(64) NOT NULL UNIQUE CHECK (secret_hash_hex ~ '^[0-9a-f]{64}$'),
  role            TEXT NOT NULL CHECK (role IN ('read', 'request_pay')),  -- NO approval role for agent API keys
  expires_at      TIMESTAMPTZ NOT NULL,
  revoked_at      TIMESTAMPTZ
);

CREATE TABLE quotes (
  quote_id          TEXT PRIMARY KEY CHECK (quote_id ~ '^[A-Za-z0-9_-]+$'),
  owner_key_id      TEXT NOT NULL REFERENCES principal_keys(key_id),
  group_path        TEXT[] NOT NULL CHECK (cardinality(group_path) >= 1),  -- server-owned path, never client arg
  idem_hex          CHAR(64) NOT NULL CHECK (idem_hex ~ '^[0-9a-f]{64}$'),  -- deterministic client-request digest
  quote_digest_hex  CHAR(64) NOT NULL UNIQUE CHECK (quote_digest_hex ~ '^[0-9a-f]{64}$'),
  network           TEXT NOT NULL,
  asset_contract    TEXT NOT NULL,
  pay_to            TEXT NOT NULL,
  amount_atomic     BIGINT NOT NULL CHECK (amount_atomic > 0),
  fee_cap_atomic    BIGINT NOT NULL DEFAULT 0 CHECK (fee_cap_atomic >= 0),
  quote_state       TEXT NOT NULL CHECK (quote_state IN
                    ('AWAITING_HUMAN', 'QUOTED', 'APPROVED_UNCONSUMED', 'SIGNING', 'RECONCILING',
                     'SETTLED', 'ISSUED_REJECTED', 'EXPIRED_UNSPENT')),
  expires_at        TIMESTAMPTZ NOT NULL,
  CONSTRAINT quote_idempotency_per_owner UNIQUE (owner_key_id, idem_hex)
);

CREATE TABLE payment_holds (
  hold_id        TEXT PRIMARY KEY,
  quote_id       TEXT NOT NULL UNIQUE REFERENCES quotes(quote_id),  -- AT MOST ONE reservation per quote, forever
  leaf_group_id  TEXT NOT NULL REFERENCES budget_groups(group_id),
  held_minor     BIGINT NOT NULL CHECK (held_minor > 0),
  hold_state     TEXT NOT NULL CHECK (hold_state IN ('held', 'consumed', 'released')),
  expires_at     TIMESTAMPTZ NOT NULL
);

-- Immutable double-entry ledger: written ONLY when external/settlement value actually moved
-- (not when budget is merely reserved). Pipe-sign convention is consistent per account chart.
CREATE TABLE journal_entries (
  journal_id       TEXT NOT NULL CHECK (length(journal_id) BETWEEN 3 AND 64),
  line_no          SMALLINT NOT NULL CHECK (line_no >= 0),
  asset_class      TEXT NOT NULL,
  account_name     TEXT NOT NULL CHECK (length(account_name) BETWEEN 1 AND 64),
  delta_minor      BIGINT NOT NULL CHECK (delta_minor <> 0),
  created_at       TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (journal_id, line_no),
  CONSTRAINT one_leg_per_account_per_journal UNIQUE (journal_id, account_name)
);

CREATE OR REPLACE FUNCTION forbid_financial_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'financial_journal_is_immutable';
END;
$$;

CREATE TRIGGER journal_entries_immutable
BEFORE UPDATE OR DELETE ON journal_entries
FOR EACH ROW EXECUTE FUNCTION forbid_financial_mutation();

-- Per-statement trigger checks each (journal_id, asset_class) group touched by ONE INSERT statement.
CREATE OR REPLACE FUNCTION assert_journal_statement_balanced() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM (SELECT DISTINCT nt.journal_id AS jid FROM nt) touched
    JOIN journal_entries e ON e.journal_id = touched.jid
    GROUP BY e.journal_id, e.asset_class
    HAVING COUNT(*) < 2 OR COALESCE(SUM(e.delta_minor), 0) <> 0
  ) THEN
    RAISE EXCEPTION 'journal_batch_not_balanced';
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER journal_entries_balanced_per_statement
AFTER INSERT ON journal_entries
REFERENCING NEW TABLE AS nt
FOR EACH STATEMENT EXECUTE FUNCTION assert_journal_statement_balanced();

-- Single SQL statement = atomic transaction in PostgreSQL. Any exception inside rolls back
-- EVERY table write performed by earlier statements inside this function.
CREATE OR REPLACE FUNCTION reserve_quote_by_id(p_quote_id TEXT)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  q           RECORD;
  g           RECORD;
  existing_h  TEXT;
  sorted_gids TEXT[];
  locked_n    INT := 0;
  upd_n       INT;
BEGIN
  -- Serialize everything for THIS quote on its primary-key row.
  SELECT * INTO q FROM quotes WHERE quote_id = p_quote_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'quote_not_found';
  END IF;
  SELECT hold_id INTO existing_h FROM payment_holds WHERE quote_id = q.quote_id;
  IF FOUND THEN
    -- Already has a single immutable hold: idempotent return, never double-reserve!
    RETURN existing_h;
  END IF;
  IF q.expires_at <= clock_timestamp() THEN
    RAISE EXCEPTION 'quote_expired';
  END IF;
  IF q.quote_state NOT IN ('QUOTED', 'AWAITING_HUMAN') THEN
    RAISE EXCEPTION 'quote_not_in_reservable_state';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM principal_keys k
    WHERE k.key_id = q.owner_key_id AND k.role = 'request_pay'
      AND k.revoked_at IS NULL AND k.expires_at > clock_timestamp()
  ) THEN
    RAISE EXCEPTION 'principal_key_revoked_or_expired';
  END IF;
  sorted_gids := ARRAY(SELECT unnest(q.group_path) ORDER BY 1);
  FOR g IN
    SELECT * FROM budget_groups WHERE group_id = ANY(sorted_gids)
    ORDER BY group_id FOR UPDATE
  LOOP
    locked_n := locked_n + 1;
    -- PostgreSQL bigint operations RAISE on overflow rather than silently wrapping.
    IF g.reserved_minor > (g.limit_minor - g.spent_minor) THEN
      RAISE EXCEPTION 'budget_state_corrupt';
    END IF;
    IF ((g.limit_minor - g.spent_minor) - g.reserved_minor) < q.amount_atomic THEN
      RAISE EXCEPTION 'budget_exceeded';
    END IF;
  END LOOP;
  IF locked_n <> cardinality(q.group_path) THEN
    RAISE EXCEPTION 'budget_path_has_duplicate_or_missing_groups';
  END IF;
  UPDATE budget_groups SET reserved_minor = reserved_minor + q.amount_atomic
  WHERE group_id = ANY(sorted_gids);
  GET DIAGNOSTICS upd_n = ROW_COUNT;
  IF upd_n <> cardinality(q.group_path) THEN
    RAISE EXCEPTION 'unexpected_update_count';
  END IF;
  INSERT INTO payment_holds (hold_id, quote_id, leaf_group_id, held_minor, hold_state, expires_at)
  VALUES (
    'hold:' || q.quote_id, q.quote_id,
    q.group_path[cardinality(q.group_path)],
    q.amount_atomic, 'held',
    q.expires_at
  );
  UPDATE quotes SET quote_state = 'APPROVED_UNCONSUMED'
  WHERE quote_id = q.quote_id;
  RETURN 'hold:' || q.quote_id;
END;
$$;
