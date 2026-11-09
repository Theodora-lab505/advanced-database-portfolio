-- =====================================================================
-- MIT 8103 Portfolio 2: targeted indexes
-- Each index is justified by a query in perf.queries (see README §4).
-- =====================================================================
\set ON_ERROR_STOP on
\timing on

-- I1 (Q1 statement, Q2 KYC limit check)
-- Composite: equality column first (account_id), range/sort column second
-- (created_at). INCLUDE adds entry_type and amount to the leaf pages, so Q2
-- can be answered from the index alone (an index-only scan) without visiting
-- the 275 MB table. It also indexes the foreign key ledger_entries.account_id.
CREATE INDEX ix_ledger_account_time
    ON ledger_entries (account_id, created_at)
    INCLUDE (entry_type, amount);

-- I2 (Q4b daily report, Q7 monthly review; Q5 is the test of when NOT to use it)
CREATE INDEX ix_txn_created_at
    ON transactions (created_at);

-- I3 (Q6 failed-transactions dashboard)
-- A PARTIAL index: only the ~2.4% of rows with status = 'FAILED' are stored,
-- so it is far smaller than I2 and stays cheap to maintain. The planner can
-- use it only when the query's WHERE clause implies status = 'FAILED'.
CREATE INDEX ix_txn_failed_created_at
    ON transactions (created_at)
    WHERE status = 'FAILED';

-- Not created: an expression index for Q4a's created_at::date.
-- Casting timestamptz to date depends on the session TimeZone, so it is only
-- STABLE, not IMMUTABLE, and PostgreSQL refuses to index it:
--   CREATE INDEX ON transactions ((created_at::date));
--   ERROR: functions in index expression must be marked IMMUTABLE
-- The correct fix is the query rewrite in Q4b, not an index.

ANALYZE ledger_entries;
ANALYZE transactions;
-- Make all pages "all-visible" so index-only scans need no heap visits
VACUUM ledger_entries;

\timing off
\pset border 2
\echo 'Index sizes (the storage cost of each index)'
SELECT c.relname AS index_name,
       t.relname AS table_name,
       pg_size_pretty(pg_relation_size(c.oid)) AS index_size,
       pg_size_pretty(pg_relation_size(t.oid)) AS table_size,
       round(100.0 * pg_relation_size(c.oid) / pg_relation_size(t.oid), 1) AS pct_of_table
  FROM pg_index i
  JOIN pg_class c ON c.oid = i.indexrelid
  JOIN pg_class t ON t.oid = i.indrelid
 WHERE t.relname IN ('ledger_entries', 'transactions')
 ORDER BY t.relname, c.relname;

\echo ''
\echo 'Demonstration: the expression index for Q4a is rejected'
\set ON_ERROR_STOP off
CREATE INDEX ix_should_fail ON transactions ((created_at::date));
\set ON_ERROR_STOP on
