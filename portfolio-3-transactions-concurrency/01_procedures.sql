-- =====================================================================
-- MIT 8103 Portfolio 3: Transactions and Concurrency
-- Case study : KoboTrust Digital (database `kobotrust`, Portfolio 1 schema)
-- Run after the Portfolio 1 scripts 01-03.
--
-- Contents
--   1. transfer_funds()            the concurrency-safe transfer used in production
--   2. customer_sent_today()       KYC daily-limit helper
--   3. post_transfer_unchecked()   low-level posting with NO business checks
--   4. app_withdraw_naive()        ANTI-PATTERN: writes back a balance read earlier
--      app_transfer_naive()        ANTI-PATTERN: same, for the pgbench stress test
--   5. kobotrust_app role grants   least privilege for the application
--   6. demo.*                      dblink helpers to script two sessions (A and B)
-- =====================================================================
\set ON_ERROR_STOP on

CREATE SEQUENCE IF NOT EXISTS txn_ref_seq;

-- ---------------------------------------------------------------------
-- 2. Total sent today (successful TRANSFER debits) across ALL of a
--    customer's accounts. The KYC daily limit is per customer, not per account.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION customer_sent_today(p_customer_id BIGINT)
RETURNS NUMERIC LANGUAGE sql STABLE AS $$
    SELECT COALESCE(SUM(le.amount), 0)
      FROM ledger_entries le
      JOIN accounts a     ON a.account_id = le.account_id
      JOIN transactions t ON t.txn_id     = le.txn_id
     WHERE a.customer_id = p_customer_id
       AND le.entry_type = 'DR'
       AND t.txn_type    = 'TRANSFER'
       AND t.status      = 'SUCCESS'
       AND le.created_at >= date_trunc('day', now())
$$;

-- ---------------------------------------------------------------------
-- 1. transfer_funds: one call = one atomic, isolated transfer.
--
--   Concurrency design (README §2):
--   a) Both account rows are locked with SELECT ... FOR UPDATE in a FIXED
--      ORDER (lowest account_id first). Two opposite transfers therefore
--      queue on the same first lock instead of deadlocking.
--   b) The sending CUSTOMER's row is then locked (FOR NO KEY UPDATE). All
--      transfers from any of that customer's accounts are serialised, so two
--      concurrent transfers cannot both pass the daily-limit check
--      (prevents write skew).
--   c) Checks are made AFTER the locks are held, on fresh data.
--   d) The balance changes are relative (balance = balance - x), never a
--      value computed earlier by the application.
--   e) The reference is an idempotency key: a retry with the same
--      reference returns the original result instead of paying twice.
--
--   Business failures (insufficient funds, limit, frozen account) are
--   RECORDED as status FAILED and returned, not raised, so they are kept
--   for disputes/fraud monitoring. Programming errors (unknown account,
--   bad amount) raise an exception and roll the caller's transaction back.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION transfer_funds(
    p_from_account TEXT,
    p_to_account   TEXT,
    p_amount       NUMERIC,
    p_channel      TEXT DEFAULT 'MOBILE',
    p_narration    TEXT DEFAULT NULL,
    p_reference    TEXT DEFAULT NULL
) RETURNS TABLE (txn_id BIGINT, reference TEXT, status TEXT, detail TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    v_ref     TEXT := COALESCE(p_reference,
                     'TRF-' || to_char(now(), 'YYYYMMDD') || '-' || lpad(nextval('txn_ref_seq')::text, 8, '0'));
    v_from    accounts%ROWTYPE;
    v_to      accounts%ROWTYPE;
    v_tier    kyc_tiers%ROWTYPE;
    v_sent    NUMERIC;
    v_reason  TEXT;
    v_txn     BIGINT;
    v_from_bal NUMERIC;
    v_to_bal   NUMERIC;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Transfer amount must be positive, got %', p_amount;
    END IF;
    IF p_from_account = p_to_account THEN
        RAISE EXCEPTION 'Cannot transfer to the same account %', p_from_account;
    END IF;
    -- Under REPEATABLE READ the limit check would read a snapshot taken
    -- before the customer lock was granted, and could miss a transfer that
    -- committed while we waited. READ COMMITTED takes a fresh snapshot per
    -- statement, and SERIALIZABLE detects the conflict, so both are safe.
    IF current_setting('transaction_isolation') = 'repeatable read' THEN
        RAISE EXCEPTION 'transfer_funds must run at READ COMMITTED or SERIALIZABLE';
    END IF;

    -- (e) Idempotency: already processed?
    RETURN QUERY
        SELECT t.txn_id, t.reference::text, t.status::text,
               'DUPLICATE: reference already processed, original result returned'
          FROM transactions t WHERE t.reference = v_ref;
    IF FOUND THEN RETURN; END IF;

    -- (a) Lock both accounts, lowest account_id first
    PERFORM 1 FROM accounts
     WHERE account_number IN (p_from_account, p_to_account)
     ORDER BY account_id
       FOR UPDATE;

    SELECT * INTO v_from FROM accounts WHERE account_number = p_from_account;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unknown account %', p_from_account; END IF;
    SELECT * INTO v_to FROM accounts WHERE account_number = p_to_account;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unknown account %', p_to_account; END IF;
    IF v_from.customer_id IS NULL THEN
        RAISE EXCEPTION 'GL account % cannot send customer transfers', p_from_account;
    END IF;

    -- (b) Serialise all transfers from this customer
    PERFORM 1 FROM customers WHERE customer_id = v_from.customer_id FOR NO KEY UPDATE;

    -- (c) Business checks on fresh, locked data
    SELECT k.* INTO v_tier
      FROM customers c JOIN kyc_tiers k ON k.kyc_tier = c.kyc_tier
     WHERE c.customer_id = v_from.customer_id;
    v_sent := customer_sent_today(v_from.customer_id);

    v_reason := CASE
        WHEN v_from.status <> 'ACTIVE' OR v_to.status <> 'ACTIVE'  THEN 'ACCOUNT_NOT_ACTIVE'
        WHEN v_sent + p_amount > v_tier.daily_transfer_limit        THEN 'DAILY_LIMIT_EXCEEDED'
        WHEN v_from.balance < p_amount                              THEN 'INSUFFICIENT_FUNDS'
    END;

    BEGIN
        IF v_reason IS NOT NULL THEN
            INSERT INTO transactions (reference, txn_type, status, amount, channel, narration,
                                      failure_reason, completed_at)
            VALUES (v_ref, 'TRANSFER', 'FAILED', p_amount, p_channel, p_narration, v_reason, now())
            RETURNING transactions.txn_id INTO v_txn;
            RETURN QUERY SELECT v_txn, v_ref, 'FAILED'::text,
                format('%s (sent today %s, limit %s, balance %s)',
                       v_reason, v_sent, v_tier.daily_transfer_limit, v_from.balance);
            RETURN;
        END IF;

        -- (d) Relative updates on the rows we hold locked
        UPDATE accounts SET balance = balance - p_amount
         WHERE account_id = v_from.account_id RETURNING balance INTO v_from_bal;
        UPDATE accounts SET balance = balance + p_amount
         WHERE account_id = v_to.account_id   RETURNING balance INTO v_to_bal;

        INSERT INTO transactions (reference, txn_type, status, amount, channel, narration, completed_at)
        VALUES (v_ref, 'TRANSFER', 'SUCCESS', p_amount, p_channel, p_narration, now())
        RETURNING transactions.txn_id INTO v_txn;

        INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after)
        VALUES (v_txn, v_from.account_id, 'DR', p_amount, v_from_bal),
               (v_txn, v_to.account_id,   'CR', p_amount, v_to_bal);
    EXCEPTION WHEN unique_violation THEN
        -- Two concurrent calls with the same reference: the loser's changes
        -- in this block are undone and the winner's result is returned.
        RETURN QUERY
            SELECT t.txn_id, t.reference::text, t.status::text,
                   'DUPLICATE: concurrent retry, original result returned'
              FROM transactions t WHERE t.reference = v_ref;
        RETURN;
    END;

    RETURN QUERY SELECT v_txn, v_ref, 'SUCCESS'::text,
        format('from balance %s, to balance %s', v_from_bal, v_to_bal);
END $$;

-- ---------------------------------------------------------------------
-- 3. Low-level posting with NO locking strategy and NO business checks.
--    Used in the write-skew demo, where the "application" does its own
--    limit check first (the unsafe way).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION post_transfer_unchecked(
    p_from_account TEXT, p_to_account TEXT, p_amount NUMERIC, p_reference TEXT,
    p_type TEXT DEFAULT 'TRANSFER'
) RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE v_txn BIGINT; v_f BIGINT; v_t BIGINT; v_fb NUMERIC; v_tb NUMERIC;
BEGIN
    UPDATE accounts SET balance = balance - p_amount WHERE account_number = p_from_account
    RETURNING account_id, balance INTO v_f, v_fb;
    UPDATE accounts SET balance = balance + p_amount WHERE account_number = p_to_account
    RETURNING account_id, balance INTO v_t, v_tb;
    INSERT INTO transactions (reference, txn_type, status, amount, channel, completed_at)
    VALUES (p_reference, p_type, 'SUCCESS', p_amount, 'MOBILE', now())
    RETURNING txn_id INTO v_txn;
    INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after)
    VALUES (v_txn, v_f, 'DR', p_amount, v_fb), (v_txn, v_t, 'CR', p_amount, v_tb);
    RETURN v_txn;
END $$;

-- ---------------------------------------------------------------------
-- 4. ANTI-PATTERNS, kept only to demonstrate the lost-update problem.
--    The application read the balance earlier (p_seen_*), computed the new
--    value itself, and writes that value back: balance = seen - amount.
--    If another transaction changed the balance in between, its change is
--    overwritten (LOST).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app_withdraw_naive(
    p_account TEXT, p_amount NUMERIC, p_seen_balance NUMERIC, p_reference TEXT
) RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE v_txn BIGINT; v_acct BIGINT; v_gl BIGINT; v_glb NUMERIC;
BEGIN
    IF p_seen_balance < p_amount THEN
        RETURN format('REJECTED: balance %s is less than %s', p_seen_balance, p_amount);
    END IF;
    UPDATE accounts SET balance = p_seen_balance - p_amount        -- the bug
     WHERE account_number = p_account RETURNING account_id INTO v_acct;
    UPDATE accounts SET balance = balance + p_amount
     WHERE account_number = '9000000001' RETURNING account_id, balance INTO v_gl, v_glb;
    INSERT INTO transactions (reference, txn_type, status, amount, channel, completed_at)
    VALUES (p_reference, 'WITHDRAWAL', 'SUCCESS', p_amount, 'POS', now()) RETURNING txn_id INTO v_txn;
    INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after)
    VALUES (v_txn, v_acct, 'DR', p_amount, p_seen_balance - p_amount),
           (v_txn, v_gl,   'CR', p_amount, v_glb);
    RETURN format('PAID %s, balance written = %s', p_amount, p_seen_balance - p_amount);
END $$;

CREATE OR REPLACE FUNCTION app_transfer_naive(
    p_from_account TEXT, p_to_account TEXT, p_amount NUMERIC,
    p_seen_from NUMERIC, p_seen_to NUMERIC
) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE v_txn BIGINT; v_f BIGINT; v_t BIGINT;
BEGIN
    UPDATE accounts SET balance = p_seen_from - p_amount               -- the bug
     WHERE account_number = p_from_account RETURNING account_id INTO v_f;
    UPDATE accounts SET balance = p_seen_to + p_amount                 -- the bug
     WHERE account_number = p_to_account RETURNING account_id INTO v_t;
    INSERT INTO transactions (reference, txn_type, status, amount, channel, completed_at)
    VALUES ('NAIVE-' || nextval('txn_ref_seq'), 'TRANSFER', 'SUCCESS', p_amount, 'MOBILE', now())
    RETURNING txn_id INTO v_txn;
    INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after)
    VALUES (v_txn, v_f, 'DR', p_amount, p_seen_from - p_amount),
           (v_txn, v_t, 'CR', p_amount, p_seen_to + p_amount);
END $$;

-- ---------------------------------------------------------------------
-- 5. Application role: least privilege.
--    It can read, insert and update, but has no DELETE anywhere and no
--    TRUNCATE on the ledger, so it cannot remove financial history.
--    (Its password is set by run_portfolio3.ps1, never stored in the repo.)
-- ---------------------------------------------------------------------
GRANT USAGE ON SCHEMA public TO kobotrust_app;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO kobotrust_app;
GRANT INSERT, UPDATE ON accounts, transactions, ledger_entries TO kobotrust_app;
GRANT INSERT ON audit_log TO kobotrust_app;           -- written by the audit trigger
GRANT UPDATE ON customers TO kobotrust_app;           -- needed for the FOR NO KEY UPDATE row lock
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO kobotrust_app;

-- ---------------------------------------------------------------------
-- 6. Demo helpers: one psql script drives two sessions (A and B) through
--    dblink, so the interleaving is exact and repeatable.
--      demo.run(s, sql)    run a statement in session s, wait for it
--      demo.ask(s, sql)    run a query in session s, return its rows as JSON
--      demo.send(s, sql)   start a statement WITHOUT waiting (it may block)
--      demo.collect(s)     wait for a sent statement and show its outcome
--      demo.waits()        who is waiting for whom (pg_stat_activity)
-- ---------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS dblink;
DROP SCHEMA IF EXISTS demo CASCADE;
CREATE SCHEMA demo;
CREATE TABLE demo.sessions (name TEXT PRIMARY KEY, pid INT);

CREATE FUNCTION demo.open(p_name TEXT, p_connstr TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE v_pid INT;
BEGIN
    IF p_name = ANY (COALESCE(dblink_get_connections(), '{}')) THEN
        PERFORM dblink_disconnect(p_name);
    END IF;
    PERFORM dblink_connect(p_name, p_connstr || ' application_name=session_' || p_name);
    SELECT pid INTO v_pid FROM dblink(p_name, 'SELECT pg_backend_pid()') AS t(pid INT);
    INSERT INTO demo.sessions VALUES (p_name, v_pid)
        ON CONFLICT (name) DO UPDATE SET pid = EXCLUDED.pid;
    RETURN format('[%s] connected as %s, backend pid %s', p_name,
                  (SELECT u FROM dblink(p_name, 'SELECT current_user::text') AS t(u TEXT)), v_pid);
END $$;

CREATE FUNCTION demo.close(p_name TEXT) RETURNS TEXT LANGUAGE plpgsql AS $$
BEGIN
    PERFORM dblink_disconnect(p_name);
    RETURN format('[%s] disconnected', p_name);
END $$;

CREATE FUNCTION demo.err(p_name TEXT) RETURNS TEXT LANGUAGE sql AS $$
    -- first line of the remote error, without the "ERROR:" prefix
    SELECT regexp_replace(split_part(dblink_error_message(p_name), E'\n', 1), '^ERROR:\s+', '')
$$;

CREATE FUNCTION demo.run(p_name TEXT, p_sql TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE v TEXT;
BEGIN
    v := dblink_exec(p_name, p_sql, false);
    IF v = 'ERROR' THEN
        RETURN format('[%s] %s%s=> ERROR: %s', p_name, p_sql, E'\n      ', demo.err(p_name));
    END IF;
    RETURN format('[%s] %s  => %s', p_name, p_sql, v);
END $$;

CREATE FUNCTION demo.ask(p_name TEXT, p_sql TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE v TEXT;
BEGIN
    SELECT string_agg(j, ' ') INTO v
      FROM dblink(p_name, 'SELECT row_to_json(q)::text FROM (' || p_sql || ') q', false) AS t(j TEXT);
    IF v IS NULL AND demo.err(p_name) NOT IN ('OK', '') THEN
        RETURN format('[%s] %s%s=> ERROR: %s', p_name, p_sql, E'\n      ', demo.err(p_name));
    END IF;
    RETURN format('[%s] %s%s=> %s', p_name, p_sql, E'\n      ', COALESCE(v, '(no rows)'));
END $$;

CREATE FUNCTION demo.send(p_name TEXT, p_sql TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
BEGIN
    -- SELECTs are wrapped so every result is a single text column
    PERFORM dblink_send_query(p_name,
        CASE WHEN p_sql ~* '^\s*select'
             THEN 'SELECT row_to_json(q)::text FROM (' || p_sql || ') q'
             ELSE p_sql END);
    PERFORM pg_sleep(0.5);   -- give it time to reach a lock wait, if it is going to block
    RETURN format('[%s] %s  => sent; %s', p_name, p_sql,
                  CASE WHEN dblink_is_busy(p_name) = 1 THEN 'STILL RUNNING (blocked)' ELSE 'finished' END);
END $$;

CREATE FUNCTION demo.collect(p_name TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE v TEXT; r TEXT;
BEGIN
    SELECT string_agg(x, ' ') INTO v FROM dblink_get_result(p_name, false) AS t(x TEXT);
    -- drain: dblink needs one more call that returns an empty set
    PERFORM * FROM dblink_get_result(p_name, false) AS t(x TEXT);
    r := demo.err(p_name);
    IF v IS NULL AND r NOT IN ('OK', '') THEN
        RETURN format('[%s] (sent statement) => ERROR: %s', p_name, r);
    END IF;
    RETURN format('[%s] (sent statement) => completed: %s', p_name, COALESCE(v, 'OK'));
END $$;

CREATE FUNCTION demo.waits() RETURNS SETOF TEXT LANGUAGE sql AS $$
    SELECT format('    pg_stat_activity: session %s (pid %s) state=%s wait=%s:%s blocked_by=%s',
                  s.name, a.pid, a.state, COALESCE(a.wait_event_type, '-'), COALESCE(a.wait_event, '-'),
                  COALESCE((SELECT string_agg(b.name, ',') FROM demo.sessions b
                             WHERE b.pid = ANY (pg_blocking_pids(a.pid))), 'nobody'))
      FROM demo.sessions s JOIN pg_stat_activity a ON a.pid = s.pid
     ORDER BY s.name
$$;
