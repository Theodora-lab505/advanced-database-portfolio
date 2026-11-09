-- =====================================================================
-- MIT 8103 Portfolio 3, part 2: isolation levels and write skew
-- Two sessions (A, B) scripted through dblink; the local session observes.
-- Run via run_portfolio3.ps1.
-- =====================================================================
\ir _open_sessions.sql

\echo '=================================================================='
\echo ' I1. READ COMMITTED: non-repeatable read'
\echo '     A reads Emeka''s balance twice in one transaction; B commits a'
\echo '     transfer to Emeka in between. A sees two different values.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN ISOLATION LEVEL READ COMMITTED');
SELECT demo.ask('A', $$SELECT balance FROM accounts WHERE account_number = '3010000002'$$);
SELECT demo.ask('B', $$SELECT status, detail FROM transfer_funds('3010000003', '3010000002', 5000, 'MOBILE', 'I1')$$);
SELECT demo.ask('A', $$SELECT balance FROM accounts WHERE account_number = '3010000002'$$);
SELECT demo.run('A', 'COMMIT');
\echo ''

\echo '=================================================================='
\echo ' I2. REPEATABLE READ: one snapshot for the whole transaction'
\echo '     Same steps. A keeps seeing the balance and row count from its'
\echo '     first read (no non-repeatable read, no phantom rows).'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT demo.ask('A', $$SELECT a.balance, count(le.*) AS ledger_rows FROM accounts a LEFT JOIN ledger_entries le USING (account_id) WHERE a.account_number = '3010000002' GROUP BY a.balance$$);
SELECT demo.ask('B', $$SELECT status, detail FROM transfer_funds('3010000003', '3010000002', 5000, 'MOBILE', 'I2')$$);
SELECT demo.ask('A', $$SELECT a.balance, count(le.*) AS ledger_rows FROM accounts a LEFT JOIN ledger_entries le USING (account_id) WHERE a.account_number = '3010000002' GROUP BY a.balance$$);
SELECT demo.run('A', 'COMMIT');
\echo 'After COMMIT, A starts a new snapshot and sees B''s transfer:'
SELECT demo.ask('A', $$SELECT a.balance, count(le.*) AS ledger_rows FROM accounts a LEFT JOIN ledger_entries le USING (account_id) WHERE a.account_number = '3010000002' GROUP BY a.balance$$);
\echo ''

\echo '=================================================================='
\echo ' Setup for write skew: Adaeze and Emeka (both KYC Tier 2, daily limit'
\echo ' 200,000) each get a second account funded with 300,000.'
\echo '=================================================================='
INSERT INTO accounts (account_number, customer_id, product_code)
SELECT v.acct, c.customer_id, 'SAV01'
  FROM (VALUES ('3010000008', '22200000001'), ('3010000009', '22200000002')) v(acct, bvn)
  JOIN customers c ON c.bvn = v.bvn;
SELECT 'setup: opened 3010000008 (Adaeze) and 3010000009 (Emeka), deposit txn ids '
       || post_transfer_unchecked('9000000001', '3010000008', 300000, 'DEP-WS-SETUP-1', 'DEPOSIT') || ', '
       || post_transfer_unchecked('9000000001', '3010000009', 300000, 'DEP-WS-SETUP-2', 'DEPOSIT');
\echo ''

\echo '=================================================================='
\echo ' I3a. WRITE SKEW under READ COMMITTED (application-side limit check)'
\echo '      Adaeze sends 150,000 from EACH of her two accounts at the same'
\echo '      moment. Each request checks "sent today + 150,000 <= 200,000",'
\echo '      sees 0, and posts. The two writes touch DIFFERENT rows, so no lock'
\echo '      conflict happens and both commit: 300,000 sent against a 200,000 limit.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN ISOLATION LEVEL READ COMMITTED');
SELECT demo.run('B', 'BEGIN ISOLATION LEVEL READ COMMITTED');
SELECT demo.ask('A', $$SELECT customer_sent_today(customer_id) AS sent_today FROM customers WHERE bvn = '22200000001'$$);
SELECT demo.ask('B', $$SELECT customer_sent_today(customer_id) AS sent_today FROM customers WHERE bvn = '22200000001'$$);
SELECT demo.ask('A', $$SELECT post_transfer_unchecked('3010000001', '3010000002', 150000, 'WS-RC-A') AS txn_id$$);
SELECT demo.ask('B', $$SELECT post_transfer_unchecked('3010000008', '3010000003', 150000, 'WS-RC-B') AS txn_id$$);
SELECT demo.run('A', 'COMMIT');
SELECT demo.run('B', 'COMMIT');
SELECT format('  RESULT: Adaeze sent %s today; her limit is %s  -> %s',
              customer_sent_today(c.customer_id), k.daily_transfer_limit,
              CASE WHEN customer_sent_today(c.customer_id) > k.daily_transfer_limit
                   THEN 'LIMIT BROKEN (write skew)' ELSE 'within limit' END)
  FROM customers c JOIN kyc_tiers k USING (kyc_tier) WHERE c.bvn = '22200000001';
\echo ''

\echo '=================================================================='
\echo ' I3b. The same race under SERIALIZABLE (Emeka this time)'
\echo '      PostgreSQL''s Serializable Snapshot Isolation tracks what each'
\echo '      transaction read. It finds the read/write dependency cycle and'
\echo '      aborts one of the two with SQLSTATE 40001.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN ISOLATION LEVEL SERIALIZABLE');
SELECT demo.run('B', 'BEGIN ISOLATION LEVEL SERIALIZABLE');
SELECT demo.ask('A', $$SELECT customer_sent_today(customer_id) AS sent_today FROM customers WHERE bvn = '22200000002'$$);
SELECT demo.ask('B', $$SELECT customer_sent_today(customer_id) AS sent_today FROM customers WHERE bvn = '22200000002'$$);
SELECT demo.ask('A', $$SELECT post_transfer_unchecked('3010000002', '3010000003', 150000, 'WS-SER-A') AS txn_id$$);
SELECT demo.ask('B', $$SELECT post_transfer_unchecked('3010000009', '3010000006', 150000, 'WS-SER-B') AS txn_id$$);
SELECT demo.run('A', 'COMMIT');
SELECT demo.run('B', 'COMMIT');
SELECT demo.run('B', 'ROLLBACK');
SELECT format('  RESULT: Emeka sent %s today; his limit is %s  -> %s',
              customer_sent_today(c.customer_id), k.daily_transfer_limit,
              CASE WHEN customer_sent_today(c.customer_id) > k.daily_transfer_limit
                   THEN 'LIMIT BROKEN' ELSE 'within limit (B must retry, and its retry would be refused)' END)
  FROM customers c JOIN kyc_tiers k USING (kyc_tier) WHERE c.bvn = '22200000002';
\echo ''

\echo '=================================================================='
\echo ' I3c. The production fix at READ COMMITTED: transfer_funds() locks the'
\echo '      CUSTOMER row before checking the limit ("materialising the'
\echo '      conflict"). Emeka has 150,000 left today and sends 30,000 from each'
\echo '      account: the second request must wait, then see the first.'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN');
SELECT demo.ask('A', $$SELECT status, detail FROM transfer_funds('3010000002', '3010000003', 30000, 'MOBILE', 'WS fix A')$$);
SELECT demo.send('B', $$SELECT status, detail FROM transfer_funds('3010000009', '3010000006', 30000, 'MOBILE', 'WS fix B')$$);
SELECT demo.waits();
SELECT demo.run('A', 'COMMIT');
SELECT demo.collect('B');
SELECT format('  RESULT: Emeka sent %s today; limit %s  -> %s',
              customer_sent_today(c.customer_id), k.daily_transfer_limit,
              CASE WHEN customer_sent_today(c.customer_id) > k.daily_transfer_limit
                   THEN 'LIMIT BROKEN' ELSE 'within limit' END)
  FROM customers c JOIN kyc_tiers k USING (kyc_tier) WHERE c.bvn = '22200000002';
\echo ''

\echo '=================================================================='
\echo ' I4. Guard rail: transfer_funds refuses to run at REPEATABLE READ'
\echo '=================================================================='
SELECT demo.run('A', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT demo.ask('A', $$SELECT status FROM transfer_funds('3010000005', '3010000006', 100, 'WEB', 'I4')$$);
SELECT demo.run('A', 'ROLLBACK');

SELECT demo.close('A');
SELECT demo.close('B');
