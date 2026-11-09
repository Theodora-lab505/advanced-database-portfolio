-- =====================================================================
-- MIT 8103 Portfolio 3, part 3: the lost-update problem and three fixes
-- Run via run_portfolio3.ps1.
-- =====================================================================
\ir _open_sessions.sql

\echo '=================================================================='
\echo ' L1. LOST UPDATE under READ COMMITTED (read, compute in app, write back)'
\echo '     Tunde has 40,000. Two POS withdrawals (30,000 and 25,000) arrive'
\echo '     together. Each one reads 40,000, decides there is enough money,'
\echo '     and writes back "balance = 40,000 - amount".'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.ask('A', $$SELECT balance FROM accounts WHERE account_number = '3010000004'$$);
SELECT demo.run('B', 'BEGIN');
SELECT demo.ask('B', $$SELECT balance FROM accounts WHERE account_number = '3010000004'$$);
SELECT demo.ask('A', $$SELECT app_withdraw_naive('3010000004', 30000, 40000, 'LU-RC-A') AS result$$);
SELECT demo.run('A', 'COMMIT');
SELECT demo.ask('B', $$SELECT app_withdraw_naive('3010000004', 25000, 40000, 'LU-RC-B') AS result$$);
SELECT demo.run('B', 'COMMIT');
\echo '  RESULT: 55,000 was paid out of an account holding 40,000.'
\echo '  The stored balance shows 15,000 and hides it; the ledger shows the truth:'
SELECT format('  stored_balance=%s  ledger_balance=%s  difference=%s',
              stored_balance, ledger_balance, difference)
  FROM v_balance_audit WHERE account_number = '3010000004';
\echo '  chk_no_overdraft never fired, because every value written was positive.'
\echo ''

\echo '=================================================================='
\echo ' L2. Fix 1: REPEATABLE READ detects the conflict'
\echo '     Emeka has 350,000. Withdrawals of 300,000 and 100,000, same steps.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT demo.ask('A', $$SELECT balance FROM accounts WHERE account_number = '3010000002'$$);
SELECT demo.run('B', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT demo.ask('B', $$SELECT balance FROM accounts WHERE account_number = '3010000002'$$);
SELECT demo.ask('A', $$SELECT app_withdraw_naive('3010000002', 300000, 350000, 'LU-RR-A') AS result$$);
SELECT demo.run('A', 'COMMIT');
SELECT demo.ask('B', $$SELECT app_withdraw_naive('3010000002', 100000, 350000, 'LU-RR-B') AS result$$);
SELECT demo.run('B', 'ROLLBACK');
\echo '  B retries from the start in a new transaction and now sees the real balance:'
SELECT demo.run('B', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT demo.ask('B', $$SELECT balance FROM accounts WHERE account_number = '3010000002'$$);
SELECT demo.ask('B', $$SELECT app_withdraw_naive('3010000002', 100000, 50000, 'LU-RR-B2') AS result$$);
SELECT demo.run('B', 'ROLLBACK');
SELECT format('  stored_balance=%s  ledger_balance=%s  difference=%s',
              stored_balance, ledger_balance, difference)
  FROM v_balance_audit WHERE account_number = '3010000002';
\echo ''

\echo '=================================================================='
\echo ' L3. Fix 2: pessimistic locking with SELECT ... FOR UPDATE'
\echo '     Fatima has 2,425,000. Withdrawals of 2,000,000 and 1,000,000.'
\echo '     B''s read waits until A finishes, then returns the NEW balance.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.ask('A', $$SELECT balance FROM accounts WHERE account_number = '3010000003' FOR UPDATE$$);
SELECT demo.run('B', 'BEGIN');
SELECT demo.send('B', $$SELECT balance FROM accounts WHERE account_number = '3010000003' FOR UPDATE$$);
SELECT demo.waits();
SELECT demo.ask('A', $$SELECT app_withdraw_naive('3010000003', 2000000, 2425000, 'LU-FU-A') AS result$$);
SELECT demo.run('A', 'COMMIT');
SELECT demo.collect('B');
SELECT demo.ask('B', $$SELECT app_withdraw_naive('3010000003', 1000000, 425000, 'LU-FU-B') AS result$$);
SELECT demo.run('B', 'COMMIT');
SELECT format('  stored_balance=%s  ledger_balance=%s  difference=%s',
              stored_balance, ledger_balance, difference)
  FROM v_balance_audit WHERE account_number = '3010000003';
\echo ''

\echo '=================================================================='
\echo ' L4. Fix 3 (production): transfer_funds() - lock, re-check, then a'
\echo '     RELATIVE update (balance = balance - x). Fatima now has 425,000;'
\echo '     two transfers of 300,000 and 200,000 are sent at the same time.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.ask('A', $$SELECT status, detail FROM transfer_funds('3010000003', '3010000001', 300000, 'WEB', 'L4 A')$$);
SELECT demo.send('B', $$SELECT status, detail FROM transfer_funds('3010000003', '3010000002', 200000, 'WEB', 'L4 B')$$);
SELECT demo.waits();
SELECT demo.run('A', 'COMMIT');
SELECT demo.collect('B');
SELECT format('  stored_balance=%s  ledger_balance=%s  difference=%s',
              stored_balance, ledger_balance, difference)
  FROM v_balance_audit WHERE account_number = '3010000003';
\echo ''

\echo '=================================================================='
\echo ' Reconciliation: which accounts disagree with the ledger?'
\echo ' Only Tunde''s, the one account where the anti-pattern ran unprotected.'
\echo '=================================================================='
SELECT format('  %s  stored=%s  ledger=%s  difference=%s',
              account_number, stored_balance, ledger_balance, difference)
  FROM v_balance_audit WHERE difference <> 0;

SELECT demo.close('A');
SELECT demo.close('B');
