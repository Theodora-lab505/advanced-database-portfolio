-- =====================================================================
-- MIT 8103 Portfolio 2: before/after comparison report
-- =====================================================================
\pset border 2
\pset footer off

\echo '=================================================================='
\echo ' Before vs after indexes (each query: 1 warm-up + 7 runs, own session)'
\echo '  ms       = median execution time; best = fastest of the 7 runs'
\echo '  buffers  = 8 KB pages touched (hardware-independent)'
\echo '=================================================================='
SELECT q.qid,
       q.title,
       b.median_ms                                   AS before_ms,
       a.median_ms                                   AS after_ms,
       b.min_ms                                      AS before_best,
       a.min_ms                                      AS after_best,
       round(b.median_ms / NULLIF(a.median_ms, 0), 1) AS speedup,
       b.buffers                                     AS buffers_before,
       a.buffers                                     AS buffers_after
  FROM perf.queries q
  JOIN perf.results b ON b.qid = q.qid AND b.phase = 'before'
  JOIN perf.results a ON a.qid = q.qid AND a.phase = 'after'
 ORDER BY q.qid;

\echo ''
\echo 'Access paths chosen by the planner'
SELECT q.qid, b.access_paths AS before_paths, a.access_paths AS after_paths
  FROM perf.queries q
  JOIN perf.results b ON b.qid = q.qid AND b.phase = 'before'
  JOIN perf.results a ON a.qid = q.qid AND a.phase = 'after'
 ORDER BY q.qid;

\echo ''
\echo 'Storage cost of the new indexes'
SELECT c.relname AS index_name, t.relname AS table_name,
       pg_size_pretty(pg_relation_size(c.oid)) AS index_size,
       round(100.0 * pg_relation_size(c.oid) / pg_relation_size(t.oid), 1) AS pct_of_table
  FROM pg_class c
  JOIN pg_index i ON i.indexrelid = c.oid
  JOIN pg_class t ON t.oid = i.indrelid
 WHERE c.relname IN ('ix_ledger_account_time', 'ix_txn_created_at', 'ix_txn_failed_created_at')
 ORDER BY c.relname;
