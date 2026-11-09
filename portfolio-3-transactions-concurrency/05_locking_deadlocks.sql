-- =====================================================================
-- MIT 8103 Portfolio 3, part 4: row locks, lock timeouts and deadlocks
-- Run via run_portfolio3.ps1.
-- =====================================================================
\ir _open_sessions.sql

\echo '=================================================================='
\echo ' K1. Row lock wait, observed live, and lock_timeout'
\echo '     A updates Fatima''s account and keeps the transaction open.'
\echo '     B tries to update the same row with lock_timeout = 2s.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.run('A', $$UPDATE accounts SET balance = balance - 1000 WHERE account_number = '3010000003'$$);
SELECT demo.run('B', $$SET lock_timeout = '2s'$$);
SELECT demo.send('B', $$UPDATE accounts SET balance = balance + 1 WHERE account_number = '3010000003'$$);
SELECT demo.waits();
\echo '    ... the observer can also see the lock itself in pg_locks:'
SELECT format('    pg_locks: session %s %s %s granted=%s', s.name, l.locktype, l.mode, l.granted)
  FROM pg_locks l JOIN demo.sessions s ON s.pid = l.pid
 WHERE l.locktype IN ('transactionid', 'tuple')
 ORDER BY s.name, l.granted DESC;
SELECT pg_sleep(2);
SELECT demo.collect('B');
SELECT demo.run('B', $$RESET lock_timeout$$);
SELECT demo.run('A', 'ROLLBACK');
\echo ''

SELECT pg_stat_clear_snapshot();
SELECT deadlocks AS deadlocks_before FROM pg_stat_database WHERE datname = current_database() \gset
\echo '=================================================================='
\echo ' K2. DEADLOCK: two opposite transfers that lock accounts in arrival order'
\echo '     A: Fatima -> Adaeze 1,000      B: Adaeze -> Fatima 500'
\echo '     A locks Fatima, B locks Adaeze, then each needs the other''s row.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.run('B', 'BEGIN');
SELECT demo.run('A', $$UPDATE accounts SET balance = balance - 1000 WHERE account_number = '3010000003'$$);
SELECT demo.run('B', $$UPDATE accounts SET balance = balance - 500  WHERE account_number = '3010000001'$$);
SELECT demo.send('A', $$UPDATE accounts SET balance = balance + 1000 WHERE account_number = '3010000001'$$);
SELECT demo.waits();
SELECT demo.send('B', $$UPDATE accounts SET balance = balance + 500  WHERE account_number = '3010000003'$$);
\echo '    ... A waits for B and B waits for A. After deadlock_timeout (1s)'
\echo '    PostgreSQL''s deadlock detector finds the cycle and cancels one of them:'
SELECT pg_sleep(1.5);
SELECT demo.collect('A');
SELECT demo.collect('B');
SELECT demo.run('A', 'ROLLBACK');
SELECT demo.run('B', 'ROLLBACK');
SELECT pg_sleep(1);
SELECT pg_stat_clear_snapshot();
SELECT format('  pg_stat_database.deadlocks: %s -> %s', :deadlocks_before, deadlocks)
  FROM pg_stat_database WHERE datname = current_database();
\echo ''

SELECT deadlocks AS deadlocks_before FROM pg_stat_database WHERE datname = current_database() \gset
\echo '=================================================================='
\echo ' K3. The fix: transfer_funds() always locks the lower account_id first.'
\echo '     The same two opposite transfers now queue instead of deadlocking:'
\echo '     B waits for its FIRST lock while holding nothing, so no cycle forms.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.ask('A', $$SELECT status, detail FROM transfer_funds('3010000003', '3010000001', 1000, 'WEB', 'K3 A')$$);
SELECT demo.send('B', $$SELECT status, detail FROM transfer_funds('3010000001', '3010000003', 500, 'WEB', 'K3 B')$$);
SELECT demo.waits();
SELECT pg_sleep(1.5);
\echo '    ... still waiting after deadlock_timeout, with no deadlock reported:'
SELECT demo.waits();
SELECT demo.run('A', 'COMMIT');
SELECT demo.collect('B');
SELECT pg_sleep(1);
SELECT pg_stat_clear_snapshot();
SELECT format('  pg_stat_database.deadlocks: %s -> %s', :deadlocks_before, deadlocks)
  FROM pg_stat_database WHERE datname = current_database();
SELECT format('  trial balance = %s, mismatches = %s',
              (SELECT SUM(balance) FROM accounts),
              (SELECT count(*) FROM v_balance_audit WHERE difference <> 0));

SELECT demo.close('A');
SELECT demo.close('B');
