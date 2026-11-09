-- =====================================================================
-- MIT 8103 Portfolio 2: planner experiments (run after 04_create_indexes.sql)
-- Each experiment changes ONE thing and shows the plan before and after.
-- =====================================================================
\set ON_ERROR_STOP on
\pset border 2
\pset footer off

\echo '=================================================================='
\echo ' E1. Why does Q5 use an index for 26% of the table?'
\echo '=================================================================='
\echo 'Physical correlation: 1.0 means rows are stored on disk in created_at order,'
\echo 'so an index range scan reads one contiguous slice of the table.'
SELECT attname, correlation
  FROM pg_stats
 WHERE tablename = 'transactions' AND attname IN ('created_at', 'txn_id', 'status');

\echo ''
\echo '=================================================================='
\echo ' E2. Q5 sort spills to disk under the default work_mem (4MB)'
\echo '=================================================================='
\echo '--- E2a: work_mem = 4MB (default)'
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT date_trunc('month', created_at) AS month, txn_type, count(*), SUM(amount)
  FROM transactions
 WHERE created_at >= TIMESTAMPTZ '2026-01-01 00:00+01'
   AND created_at <  TIMESTAMPTZ '2026-07-01 00:00+01'
 GROUP BY 1, 2 ORDER BY 1, 2;

\echo '--- E2b: work_mem = 64MB for this session only'
SET work_mem = '64MB';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT date_trunc('month', created_at) AS month, txn_type, count(*), SUM(amount)
  FROM transactions
 WHERE created_at >= TIMESTAMPTZ '2026-01-01 00:00+01'
   AND created_at <  TIMESTAMPTZ '2026-07-01 00:00+01'
 GROUP BY 1, 2 ORDER BY 1, 2;
RESET work_mem;

\echo ''
\echo '=================================================================='
\echo ' E3. Q7: was the planner right to keep a hash join + full ledger scan?'
\echo '=================================================================='
\echo 'Compare total shared buffers (pages touched) on the top line of each plan.'
\echo '--- E3a: planner default (hash join)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT a.account_number, SUM(le.amount) AS total_out
  FROM transactions t
  JOIN ledger_entries le ON le.txn_id = t.txn_id AND le.entry_type = 'DR'
  JOIN accounts a ON a.account_id = le.account_id
 WHERE t.created_at >= TIMESTAMPTZ '2026-08-01 00:00+01'
   AND t.created_at <  TIMESTAMPTZ '2026-09-01 00:00+01'
   AND t.status = 'SUCCESS' AND a.customer_id IS NOT NULL
 GROUP BY a.account_number ORDER BY total_out DESC LIMIT 10;

\echo '--- E3b: hash joins disabled, forcing index nested loops via uq_entry'
SET enable_hashjoin = off;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT a.account_number, SUM(le.amount) AS total_out
  FROM transactions t
  JOIN ledger_entries le ON le.txn_id = t.txn_id AND le.entry_type = 'DR'
  JOIN accounts a ON a.account_id = le.account_id
 WHERE t.created_at >= TIMESTAMPTZ '2026-08-01 00:00+01'
   AND t.created_at <  TIMESTAMPTZ '2026-09-01 00:00+01'
   AND t.status = 'SUCCESS' AND a.customer_id IS NOT NULL
 GROUP BY a.account_number ORDER BY total_out DESC LIMIT 10;
RESET enable_hashjoin;

\echo ''
\echo '=================================================================='
\echo ' E4. Partial index is only usable when the query implies its predicate'
\echo '=================================================================='
\echo '--- E4a: status = FAILED  -> partial index ix_txn_failed_created_at'
EXPLAIN (COSTS OFF)
SELECT reference FROM transactions
 WHERE status = 'FAILED' AND created_at >= TIMESTAMPTZ '2026-09-01 00:00+01';
\echo '--- E4b: status = SUCCESS -> partial index cannot be used'
EXPLAIN (COSTS OFF)
SELECT reference FROM transactions
 WHERE status = 'SUCCESS' AND created_at >= TIMESTAMPTZ '2026-09-01 00:00+01';
