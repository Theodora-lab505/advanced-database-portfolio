-- =====================================================================
-- MIT 8103 Portfolio 2: capture EXPLAIN (ANALYZE, BUFFERS) plans
-- Usage: psql -d kobotrust_perf -v phase=before -f 03_capture_plans.sql
--        psql -d kobotrust_perf -v phase=after  -f 03_capture_plans.sql
--
-- Timings for the before/after comparison come from perf.bench(), which
-- run_portfolio2.ps1 calls once per query in a fresh session (README §5.1).
-- =====================================================================
\set ON_ERROR_STOP on
\if :{?phase}
\else
    \echo 'Pass the phase name: -v phase=before  (or after)'
    \quit
\endif

\echo '=================================================================='
\echo ' Execution plans, phase =' :phase
\echo '=================================================================='
\pset border 2
\pset format aligned
\pset footer off

-- For each read query: print its title, its SQL, then its plan.
-- \gexec runs every column of every row as a separate statement, left to right.
SELECT format('SELECT %L AS "query"', qid || ': ' || title),
       format('SELECT %L AS "sql"', sql),
       'EXPLAIN (ANALYZE, BUFFERS) ' || sql
  FROM perf.queries
 WHERE qid LIKE 'Q%'
 ORDER BY qid
\gexec
