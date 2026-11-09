-- =====================================================================
-- MIT 8103 Portfolio 2: workload definition and benchmark harness
--
-- The seven business queries are stored ONCE in perf.queries. Both the
-- EXPLAIN ANALYZE capture and the timing benchmark read them from there,
-- so the "before" and "after" runs execute exactly the same SQL.
-- =====================================================================
\set ON_ERROR_STOP on

DROP SCHEMA IF EXISTS perf CASCADE;
CREATE SCHEMA perf;

CREATE TABLE perf.queries (
    qid          TEXT PRIMARY KEY,
    title        TEXT NOT NULL,
    business_use TEXT NOT NULL,
    sql          TEXT NOT NULL
);

CREATE TABLE perf.results (
    phase         TEXT        NOT NULL,          -- 'before' / 'after'
    qid           TEXT        NOT NULL REFERENCES perf.queries,
    median_ms     NUMERIC     NOT NULL,
    min_ms        NUMERIC     NOT NULL,
    max_ms        NUMERIC     NOT NULL,
    planning_ms   NUMERIC     NOT NULL,
    buffers       BIGINT      NOT NULL,          -- shared blocks hit + read (8 KB each)
    rows_out      BIGINT      NOT NULL,
    access_paths  TEXT        NOT NULL,          -- scan nodes chosen by the planner
    measured_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (phase, qid)
);

-- ---------------------------------------------------------------------
-- The workload
-- ---------------------------------------------------------------------
INSERT INTO perf.queries (qid, title, business_use, sql) VALUES
('Q1', 'Account statement (latest 20 entries)',
 'Mobile app "transaction history" screen. Runs on every app open.',
$q$SELECT le.created_at, t.reference, t.txn_type, le.entry_type, le.amount, le.balance_after
  FROM accounts a
  JOIN ledger_entries le ON le.account_id = a.account_id
  JOIN transactions  t  ON t.txn_id     = le.txn_id
 WHERE a.account_number = '4000040000'
 ORDER BY le.created_at DESC
 LIMIT 20$q$),

('Q2', 'Daily outflow for KYC limit check',
 'Runs inside EVERY transfer, to compare the total sent today with kyc_tiers.daily_transfer_limit.',
$q$SELECT COALESCE(SUM(le.amount), 0) AS sent_today
  FROM ledger_entries le
 WHERE le.account_id = (SELECT account_id FROM accounts WHERE account_number = '4000040000')
   AND le.entry_type = 'DR'
   AND le.created_at >= TIMESTAMPTZ '2026-08-12 00:00+01'
   AND le.created_at <  TIMESTAMPTZ '2026-08-13 00:00+01'$q$),

('Q3', 'Look up a transaction by reference',
 'Customer support / dispute desk. Control query: already served by the UNIQUE index from Portfolio 1.',
$q$SELECT txn_id, txn_type, status, amount, channel, created_at
  FROM transactions
 WHERE reference = 'WDR-20251021-B00500000'$q$),

('Q4a', 'Daily channel report (non-sargable filter)',
 'Operations end-of-day report, written with a cast on the column: created_at::date = ...',
$q$SELECT channel, txn_type, count(*) AS txns, SUM(amount) AS volume
  FROM transactions
 WHERE created_at::date = DATE '2026-06-15'
 GROUP BY channel, txn_type
 ORDER BY channel, txn_type$q$),

('Q4b', 'Daily channel report (sargable rewrite)',
 'Same report, rewritten as a half-open range on the raw column so an index can be used.',
$q$SELECT channel, txn_type, count(*) AS txns, SUM(amount) AS volume
  FROM transactions
 WHERE created_at >= TIMESTAMPTZ '2026-06-15 00:00+01'
   AND created_at <  TIMESTAMPTZ '2026-06-16 00:00+01'
 GROUP BY channel, txn_type
 ORDER BY channel, txn_type$q$),

('Q5', 'Six-month volume report',
 'Management/regulatory report. Touches about a quarter of all transactions.',
$q$SELECT date_trunc('month', created_at) AS month, txn_type,
       count(*) AS txns, SUM(amount) AS volume
  FROM transactions
 WHERE created_at >= TIMESTAMPTZ '2026-01-01 00:00+01'
   AND created_at <  TIMESTAMPTZ '2026-07-01 00:00+01'
 GROUP BY 1, 2
 ORDER BY 1, 2$q$),

('Q6', 'Failed transactions dashboard (September)',
 'Operations/fraud dashboard, refreshed every minute. Only ~2.4% of transactions are FAILED.',
$q$SELECT reference, txn_type, amount, channel, failure_reason, created_at
  FROM transactions
 WHERE status = 'FAILED'
   AND created_at >= TIMESTAMPTZ '2026-09-01 00:00+01'
 ORDER BY created_at DESC
 LIMIT 50$q$),

('Q7', 'Top 10 customer accounts by outflow (August)',
 'Compliance: unusual-activity review. Join of four tables with aggregation.',
$q$SELECT a.account_number, c.first_name || ' ' || c.last_name AS customer,
       count(*) AS debits, SUM(le.amount) AS total_out
  FROM transactions t
  JOIN ledger_entries le ON le.txn_id = t.txn_id AND le.entry_type = 'DR'
  JOIN accounts  a ON a.account_id  = le.account_id
  JOIN customers c ON c.customer_id = a.customer_id
 WHERE t.created_at >= TIMESTAMPTZ '2026-08-01 00:00+01'
   AND t.created_at <  TIMESTAMPTZ '2026-09-01 00:00+01'
   AND t.status = 'SUCCESS'
 GROUP BY a.account_number, c.first_name, c.last_name
 ORDER BY total_out DESC
 LIMIT 10$q$),

('W1', 'Write cost: post 5,000 transfers (10,000 ledger rows)',
 'Measures what extra indexes cost on the write path. Rolled back after every run.',
$q$WITH t AS (
    INSERT INTO transactions (reference, txn_type, status, amount, channel, created_at, completed_at)
    SELECT 'BENCH-' || g, 'TRANSFER', 'SUCCESS', 1000, 'MOBILE',
           TIMESTAMPTZ '2026-10-01 12:00+01' + g * INTERVAL '1 second',
           TIMESTAMPTZ '2026-10-01 12:00+01' + g * INTERVAL '1 second'
      FROM generate_series(1, 5000) g
    RETURNING txn_id, created_at)
INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after, created_at)
SELECT t.txn_id, 3 + (t.txn_id % 70000) + leg.k, leg.et, 1000, 0, t.created_at
  FROM t CROSS JOIN (VALUES (0, 'DR'), (1, 'CR')) AS leg(k, et)$q$);

-- ---------------------------------------------------------------------
-- perf.bench(phase, qid): 1 warm-up run plus p_runs measured runs of
-- EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON), keeping the median.
--   * TIMING OFF removes per-node clock calls; total execution time is still measured
--   * the median ignores one-off outliers (e.g. a cold cache on the first run)
--   * each run is inside a sub-transaction that is always rolled back,
--     so W1's inserts never persist
-- ---------------------------------------------------------------------
CREATE FUNCTION perf.bench(p_phase TEXT, p_qid TEXT, p_runs INT DEFAULT 7)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    v_sql   TEXT;
    v_json  JSON;
    v_last  JSONB;
    v_times NUMERIC[] := '{}';
BEGIN
    SELECT sql INTO STRICT v_sql FROM perf.queries WHERE qid = p_qid;

    FOR i IN 0 .. p_runs LOOP
        BEGIN
            EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON) ' || v_sql INTO v_json;
            RAISE EXCEPTION USING ERRCODE = 'ZZ001', MESSAGE = 'rollback benchmark run';
        EXCEPTION WHEN SQLSTATE 'ZZ001' THEN
            NULL;   -- writes undone; v_json keeps its value
        END;
        IF i > 0 THEN   -- run 0 is the warm-up
            v_last  := (v_json::jsonb) -> 0;
            v_times := v_times || (v_last ->> 'Execution Time')::numeric;
        END IF;
    END LOOP;

    INSERT INTO perf.results (phase, qid, median_ms, min_ms, max_ms, planning_ms,
                              buffers, rows_out, access_paths)
    SELECT p_phase, p_qid,
           round((SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY x) FROM unnest(v_times) x)::numeric, 3),
           (SELECT min(x) FROM unnest(v_times) x),
           (SELECT max(x) FROM unnest(v_times) x),
           (v_last ->> 'Planning Time')::numeric,
           COALESCE((v_last #>> '{Plan,Shared Hit Blocks}')::bigint, 0)
             + COALESCE((v_last #>> '{Plan,Shared Read Blocks}')::bigint, 0),
           (v_last #>> '{Plan,Actual Rows}')::bigint,
           COALESCE((SELECT string_agg(DISTINCT
                        (n ->> 'Node Type')
                        || COALESCE(' on ' || (n ->> 'Relation Name'), '')
                        || COALESCE(' using ' || (n ->> 'Index Name'), ''), '; ')
                       FROM jsonb_path_query(v_last -> 'Plan', 'strict $.**') AS n
                      WHERE jsonb_typeof(n) = 'object'
                        AND n ->> 'Node Type' LIKE '%Scan%'
                        AND (n ? 'Relation Name' OR n ? 'Index Name')), '-')
    ON CONFLICT (phase, qid) DO UPDATE
       SET median_ms = EXCLUDED.median_ms, min_ms = EXCLUDED.min_ms, max_ms = EXCLUDED.max_ms,
           planning_ms = EXCLUDED.planning_ms, buffers = EXCLUDED.buffers,
           rows_out = EXCLUDED.rows_out, access_paths = EXCLUDED.access_paths,
           measured_at = now();
END $$;

\echo 'Workload defined:'
SELECT qid, title FROM perf.queries ORDER BY qid;
