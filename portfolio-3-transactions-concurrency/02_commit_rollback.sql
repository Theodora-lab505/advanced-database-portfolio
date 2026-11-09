-- =====================================================================
-- MIT 8103 Portfolio 3, part 1: COMMIT, ROLLBACK, errors and SAVEPOINTs
-- Single session, connected as the application role kobotrust_app.
-- Every statement is echoed before its result (ECHO queries).
-- =====================================================================
\set ECHO queries
\pset border 2
\pset footer off

\echo '=================================================================='
\echo ' C1. COMMIT: a transfer becomes permanent'
\echo '=================================================================='
SELECT account_number, balance FROM accounts
 WHERE account_number IN ('3010000003', '3010000001') ORDER BY 1;

BEGIN;
SELECT pg_current_xact_id() AS c1_xid \gset
SELECT * FROM transfer_funds('3010000003', '3010000001', 10000, 'MOBILE', 'Invoice 17 payment', 'TRF-C1-COMMIT');
COMMIT;

SELECT pg_xact_status(:'c1_xid'::xid8) AS c1_transaction_status;
SELECT account_number, balance FROM accounts
 WHERE account_number IN ('3010000003', '3010000001') ORDER BY 1;
SELECT t.reference, le.entry_type, a.account_number, le.amount, le.balance_after
  FROM transactions t
  JOIN ledger_entries le ON le.txn_id = t.txn_id
  JOIN accounts a ON a.account_id = le.account_id
 WHERE t.reference = 'TRF-C1-COMMIT' ORDER BY le.entry_type DESC;

\echo '=================================================================='
\echo ' C2. ROLLBACK: the application cancels; every change is undone'
\echo '=================================================================='
BEGIN;
SELECT pg_current_xact_id() AS c2_xid \gset
SELECT * FROM transfer_funds('3010000003', '3010000002', 50000, 'WEB', 'Supplier payment', 'TRF-C2-ROLLBACK');
-- Inside the transaction the change is visible to this session only:
SELECT account_number, balance FROM accounts
 WHERE account_number IN ('3010000003', '3010000002') ORDER BY 1;
ROLLBACK;

SELECT pg_xact_status(:'c2_xid'::xid8) AS c2_transaction_status;
SELECT account_number, balance FROM accounts
 WHERE account_number IN ('3010000003', '3010000002') ORDER BY 1;
SELECT count(*) AS rows_with_reference_trf_c2 FROM transactions WHERE reference = 'TRF-C2-ROLLBACK';

\echo '=================================================================='
\echo ' C3. An error aborts the WHOLE transaction (atomicity)'
\echo '=================================================================='
\echo 'Step 1 succeeds, step 2 breaks chk_no_overdraft. After the error PostgreSQL'
\echo 'refuses every further statement, and COMMIT is turned into ROLLBACK.'
BEGIN;
SELECT * FROM transfer_funds('3010000003', '3010000002', 5000, 'WEB', 'Part 1 of 2', 'TRF-C3-PART1');
UPDATE accounts SET balance = balance - 1000000 WHERE account_number = '3010000004';
SELECT 'this statement is ignored' AS note;
COMMIT;

SELECT count(*) AS rows_with_reference_trf_c3 FROM transactions WHERE reference = 'TRF-C3-PART1';

\echo '=================================================================='
\echo ' C4. SAVEPOINTs: a payroll batch where one payment fails'
\echo '=================================================================='
\echo 'Fatima pays three salaries in ONE transaction. The second beneficiary'
\echo 'account does not exist. ROLLBACK TO SAVEPOINT undoes only that payment.'
BEGIN;
SAVEPOINT pay_adaeze;
SELECT * FROM transfer_funds('3010000003', '3010000001', 85000, 'WEB', 'Salary Nov 2026', 'PAY-NOV-ADAEZE');
RELEASE SAVEPOINT pay_adaeze;
SAVEPOINT pay_unknown;
SELECT * FROM transfer_funds('3010000003', '3019999999', 85000, 'WEB', 'Salary Nov 2026', 'PAY-NOV-UNKNOWN');
ROLLBACK TO SAVEPOINT pay_unknown;
SAVEPOINT pay_emeka;
SELECT * FROM transfer_funds('3010000003', '3010000002', 85000, 'WEB', 'Salary Nov 2026', 'PAY-NOV-EMEKA');
RELEASE SAVEPOINT pay_emeka;
COMMIT;

SELECT reference, status, amount FROM transactions WHERE reference LIKE 'PAY-NOV-%' ORDER BY reference;

\echo '=================================================================='
\echo ' C5. Business failures are COMMITTED as FAILED records, not raised'
\echo '=================================================================='
\echo 'Tunde is KYC Tier 1 (daily limit 50,000) with a balance of 40,000.'
SELECT * FROM transfer_funds('3010000004', '3010000001', 30000, 'USSD', 'Rent part 1', 'TRF-C5-RENT1');
SELECT * FROM transfer_funds('3010000004', '3010000001', 25000, 'USSD', 'Rent part 2', 'TRF-C5-RENT2');
\echo 'Ibrahim has a zero balance:'
SELECT * FROM transfer_funds('3010000007', '3010000001', 1000, 'USSD', NULL, 'TRF-C5-NOFUNDS');
\echo 'Emeka''s account is frozen by Compliance, then a transfer to it is attempted:'
UPDATE accounts SET status = 'FROZEN' WHERE account_number = '3010000002';
SELECT * FROM transfer_funds('3010000005', '3010000002', 1000, 'WEB', NULL, 'TRF-C5-FROZEN');
UPDATE accounts SET status = 'ACTIVE' WHERE account_number = '3010000002';
\echo 'Idempotency: the app times out and retries TRF-C5-RENT1. It must NOT pay twice:'
SELECT * FROM transfer_funds('3010000004', '3010000001', 30000, 'USSD', 'Rent part 1', 'TRF-C5-RENT1');

SELECT t.reference, t.status, t.failure_reason, count(le.entry_id) AS ledger_legs
  FROM transactions t LEFT JOIN ledger_entries le ON le.txn_id = t.txn_id
 WHERE t.reference LIKE 'TRF-C5-%'
 GROUP BY t.txn_id ORDER BY t.txn_id;
SELECT account_number, balance FROM accounts WHERE account_number = '3010000004';
\echo 'The freeze/unfreeze was captured by the Portfolio 1 audit trigger:'
SELECT action, old_data ->> 'status' AS old_status, new_data ->> 'status' AS new_status, changed_by
  FROM audit_log ORDER BY audit_id;

\echo '=================================================================='
\echo ' Consistency after all of the above'
\echo '=================================================================='
SELECT (SELECT SUM(balance) FROM accounts)                          AS trial_balance,
       (SELECT count(*) FROM v_balance_audit WHERE difference <> 0) AS balance_mismatches;
