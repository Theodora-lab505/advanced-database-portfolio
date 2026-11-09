-- =====================================================================
-- Portfolio 1: constraint and business-rule tests
-- Proves that the schema REJECTS invalid data for the stated reason,
-- and that the sample data is internally consistent.
--
-- Run after 03_seed_sample.sql:
--   cmd /c "psql -U postgres -d kobotrust -f 04_constraint_tests.sql > evidence\04_constraint_tests_output.txt 2>&1"
--
-- The script changes no data. Every negative test runs inside a
-- sub-transaction that is always rolled back, so it can be re-run.
-- =====================================================================

\echo '=================================================================='
\echo ' PART A: negative tests (each statement MUST be rejected)'
\echo '=================================================================='

-- Helper: run p_sql and report whether it failed with the expected SQLSTATE.
--   23502 not_null_violation   23503 foreign_key_violation
--   23505 unique_violation     23514 check_violation
--   P0001 raised by a trigger (RAISE EXCEPTION)
-- If the statement is ACCEPTED, the helper raises its own error ('ZZ000')
-- so the change is rolled back anyway, and the test is reported as FAIL.
CREATE FUNCTION pg_temp.expect_error(p_sql TEXT, p_expected TEXT)
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
    v_state TEXT;
    v_msg   TEXT;
BEGIN
    BEGIN
        EXECUTE p_sql;
        RAISE EXCEPTION 'statement was accepted' USING ERRCODE = 'ZZ000';
    EXCEPTION WHEN OTHERS THEN
        v_state := SQLSTATE;
        v_msg   := SQLERRM;
    END;

    IF v_state = p_expected THEN
        RETURN format('PASS [%s] %s', v_state, v_msg);
    ELSIF v_state = 'ZZ000' THEN
        RETURN 'FAIL invalid data was ACCEPTED';
    ELSE
        RETURN format('FAIL expected %s, got [%s] %s', p_expected, v_state, v_msg);
    END IF;
END $$;

CREATE TEMP TABLE test_results AS
SELECT t.test_no, t.rule, pg_temp.expect_error(t.sql, t.expected) AS result
  FROM (VALUES
    -- ---------------- customers ----------------
    (1, 'BVN is unique (natural candidate key)',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth)
           VALUES ('22200000001','Dup','Bvn','dup.bvn@mail.example','+2348039999901','1990-01-01')$q$, '23505'),
    (2, 'BVN must be exactly 11 digits',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth)
           VALUES ('2220000ABC1','Bad','Bvn','bad.bvn@mail.example','+2348039999902','1990-01-01')$q$, '23514'),
    (3, 'Phone must be in +234 international format',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth)
           VALUES ('22299999903','Bad','Phone','bad.phone@mail.example','08039999903','1990-01-01')$q$, '23514'),
    (4, 'Email is unique',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth)
           VALUES ('22299999904','Dup','Email','adaeze.okonkwo@mail.example','+2348039999904','1990-01-01')$q$, '23505'),
    (5, 'KYC tier must exist in kyc_tiers (FK)',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth, kyc_tier)
           VALUES ('22299999905','Bad','Tier','bad.tier@mail.example','+2348039999905','1990-01-01', 4)$q$, '23503'),
    (6, 'State code must exist in states (FK)',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth, state_code)
           VALUES ('22299999906','Bad','State','bad.state@mail.example','+2348039999906','1990-01-01','ZZ')$q$, '23503'),
    (7, 'First name is mandatory',
        $q$INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth)
           VALUES ('22299999907', NULL,'Name','no.name@mail.example','+2348039999907','1990-01-01')$q$, '23502'),
    (8, 'Customer with accounts cannot be deleted (ON DELETE RESTRICT)',
        $q$DELETE FROM customers WHERE bvn = '22200000001'$q$, '23503'),

    -- ---------------- accounts ----------------
    (9, 'Account number (NUBAN) is unique',
        $q$INSERT INTO accounts (account_number, customer_id, product_code)
           SELECT '3010000001', customer_id, 'WAL01' FROM customers WHERE bvn = '22200000006'$q$, '23505'),
    (10, 'Customer product must have an owner (chk_owner_vs_gl)',
        $q$INSERT INTO accounts (account_number, customer_id, product_code)
           VALUES ('3019999999', NULL, 'WAL01')$q$, '23514'),
    (11, 'GL account must NOT have an owner (chk_owner_vs_gl)',
        $q$INSERT INTO accounts (account_number, customer_id, product_code)
           SELECT '9009999999', customer_id, 'GL' FROM customers WHERE bvn = '22200000001'$q$, '23514'),
    (12, 'Customer account cannot be overdrawn (chk_no_overdraft)',
        $q$UPDATE accounts SET balance = balance - 40001 WHERE account_number = '3010000004'$q$, '23514'),
    (13, 'CLOSED status requires closed_at (chk_closed_status)',
        $q$UPDATE accounts SET status = 'CLOSED' WHERE account_number = '3010000007'$q$, '23514'),
    (14, 'Product code must exist (FK)',
        $q$INSERT INTO accounts (account_number, customer_id, product_code)
           SELECT '3019999998', customer_id, 'XYZ' FROM customers WHERE bvn = '22200000006'$q$, '23503'),

    -- ---------------- transactions ----------------
    (15, 'Transaction reference is unique (idempotency)',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel)
           VALUES ('DEP-20261001-0001','DEPOSIT', 100, 'BRANCH')$q$, '23505'),
    (16, 'Amount must be positive',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel)
           VALUES ('TEST-ZERO','TRANSFER', 0, 'MOBILE')$q$, '23514'),
    (17, 'Channel must be a known channel',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel)
           VALUES ('TEST-CHAN','TRANSFER', 100, 'ATM')$q$, '23514'),
    (18, 'A REVERSAL must name the transaction it reverses',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel)
           VALUES ('TEST-REV','REVERSAL', 100, 'SYSTEM')$q$, '23514'),
    (19, 'Only a REVERSAL may point at another transaction',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel, reverses_txn_id)
           SELECT 'TEST-LINK','TRANSFER', 100, 'MOBILE', txn_id
             FROM transactions WHERE reference = 'DEP-20261001-0001'$q$, '23514'),
    (20, 'A transaction can be reversed only once (UNIQUE reverses_txn_id)',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel, reverses_txn_id)
           SELECT 'TEST-REV-AGAIN','REVERSAL', 30000, 'SYSTEM', txn_id
             FROM transactions WHERE reference = 'TRF-20261009-0001'$q$, '23505'),
    (21, 'External bank code and account number go together',
        $q$INSERT INTO transactions (reference, txn_type, amount, channel, external_bank_code)
           VALUES ('TEST-EXT','TRANSFER', 100, 'MOBILE','058')$q$, '23514'),
    (22, 'A FAILED transaction must give a failure reason',
        $q$INSERT INTO transactions (reference, txn_type, status, amount, channel)
           VALUES ('TEST-FAIL','TRANSFER','FAILED', 100, 'MOBILE')$q$, '23514'),

    -- ---------------- ledger ----------------
    (23, 'Ledger entry type must be DR or CR',
        $q$INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after)
           SELECT t.txn_id, a.account_id, 'XX', 10, 0
             FROM transactions t, accounts a
            WHERE t.reference = 'DEP-20261001-0001' AND a.account_number = '3010000001'$q$, '23514'),
    (24, 'Ledger is append-only: UPDATE blocked',
        $q$UPDATE ledger_entries SET amount = 1
            WHERE txn_id = (SELECT txn_id FROM transactions WHERE reference = 'DEP-20261001-0001')$q$, 'P0001'),
    (25, 'Ledger is append-only: DELETE blocked',
        $q$DELETE FROM ledger_entries
            WHERE txn_id = (SELECT txn_id FROM transactions WHERE reference = 'DEP-20261001-0001')$q$, 'P0001'),

    -- ---------------- other tables ----------------
    (26, 'Beneficiary composite key is unique',
        $q$INSERT INTO beneficiaries (customer_id, bank_code, account_number, account_name)
           SELECT customer_id, '999', '3010000001', 'Adaeze Okonkwo' FROM customers WHERE bvn = '22200000003'$q$, '23505'),
    (27, 'Beneficiary bank must exist (FK)',
        $q$INSERT INTO beneficiaries (customer_id, bank_code, account_number, account_name)
           SELECT customer_id, '123', '0000000001', 'Nobody' FROM customers WHERE bvn = '22200000003'$q$, '23503'),
    (28, 'Staff role must be a known role',
        $q$INSERT INTO staff (full_name, email, role) VALUES ('Test Person','t@kobotrust.example','MANAGER')$q$, '23514'),
    (29, 'KYC tier number must be 1 to 3',
        $q$INSERT INTO kyc_tiers VALUES (4, 'Tier 4', 1000, NULL)$q$, '23514')
  ) AS t(test_no, rule, sql, expected);

\pset format aligned
\pset border 2
SELECT test_no AS "#", rule, result FROM test_results ORDER BY test_no;

SELECT count(*)                                       AS total_tests,
       count(*) FILTER (WHERE result LIKE 'PASS%')    AS passed,
       count(*) FILTER (WHERE result LIKE 'FAIL%')    AS failed
  FROM test_results;


\echo ''
\echo '=================================================================='
\echo ' PART B: deferred double-entry rule (checked at COMMIT)'
\echo '=================================================================='
\echo 'Insert a transaction with only a DR leg. The INSERT itself succeeds'
\echo 'because the balance check is DEFERRABLE INITIALLY DEFERRED; the'
\echo 'error appears at COMMIT and the whole transaction is rolled back.'

BEGIN;
WITH t AS (
    INSERT INTO transactions (reference, txn_type, status, amount, channel, narration)
    VALUES ('TEST-UNBALANCED-1', 'TRANSFER', 'SUCCESS', 500, 'MOBILE', 'one-legged posting')
    RETURNING txn_id
)
INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after)
SELECT t.txn_id, a.account_id, 'DR', 500, a.balance - 500
  FROM t, accounts a
 WHERE a.account_number = '3010000001';
\echo '--> INSERT accepted so far. Now COMMIT (expect: ERROR ... is unbalanced):'
COMMIT;

\echo '--> Proof of atomic rollback: the transaction header must NOT exist (expect 0):'
SELECT count(*) AS rows_with_test_reference
  FROM transactions WHERE reference = 'TEST-UNBALANCED-1';


\echo ''
\echo '=================================================================='
\echo ' PART C: audit trigger on sensitive account changes'
\echo '=================================================================='
\echo 'Freeze an account, show the audit row written by the trigger, then'
\echo 'roll back so the sample data is unchanged.'

BEGIN;
UPDATE accounts SET status = 'FROZEN' WHERE account_number = '3010000004';
SELECT audit_id, table_name, record_id, action,
       old_data ->> 'status' AS old_status,
       new_data ->> 'status' AS new_status,
       changed_by
  FROM audit_log
 ORDER BY audit_id DESC
 LIMIT 1;
\echo '--> A balance-only change must NOT be audited (the ledger covers it). Rows added (expect 0):'
SELECT count(*) AS audit_rows_before FROM audit_log \gset
UPDATE accounts SET balance = balance + 0 WHERE account_number = '3010000004';
SELECT count(*) - :audit_rows_before AS audit_rows_added FROM audit_log;
ROLLBACK;


\echo ''
\echo '=================================================================='
\echo ' PART D: consistency checks on the sample data'
\echo '=================================================================='

\echo 'D1. Account balances (compare with the expected values in 03_seed_sample.sql)'
SELECT a.account_number,
       COALESCE(c.first_name || ' ' || c.last_name, '(internal GL)') AS owner,
       a.product_code,
       a.balance
  FROM accounts a
  LEFT JOIN customers c ON c.customer_id = a.customer_id
 ORDER BY a.account_number;

\echo 'D2. Trial balance: sum of all balances must be 0.00'
SELECT SUM(balance) AS trial_balance FROM accounts;

\echo 'D3. Stored balance vs ledger-derived balance (v_balance_audit): expect 0 rows'
SELECT * FROM v_balance_audit WHERE difference <> 0;

\echo 'D4. Every posted transaction has DR = CR: expect 0 rows'
SELECT t.reference,
       SUM(le.amount) FILTER (WHERE le.entry_type = 'DR') AS total_dr,
       SUM(le.amount) FILTER (WHERE le.entry_type = 'CR') AS total_cr
  FROM transactions t
  JOIN ledger_entries le ON le.txn_id = t.txn_id
 GROUP BY t.reference
HAVING SUM(le.amount) FILTER (WHERE le.entry_type = 'DR')
    IS DISTINCT FROM SUM(le.amount) FILTER (WHERE le.entry_type = 'CR');

\echo 'D5. Ledger legs by transaction status (SUCCESS/REVERSED have 2 legs, FAILED has 0)'
SELECT t.status,
       count(DISTINCT t.txn_id)  AS transactions,
       count(le.entry_id)        AS ledger_legs
  FROM transactions t
  LEFT JOIN ledger_entries le ON le.txn_id = t.txn_id
 GROUP BY t.status
 ORDER BY t.status;

\echo 'D6. Reversal chain (recursive FK transactions.reverses_txn_id)'
SELECT r.reference AS reversal, o.reference AS original, o.status AS original_status,
       r.amount, s.full_name AS approved_by
  FROM transactions r
  JOIN transactions o ON o.txn_id = r.reverses_txn_id
  LEFT JOIN staff s ON s.staff_id = r.initiated_by_staff;

\echo 'D7. Statement for account 3010000003 (balance_after snapshot from the ledger)'
SELECT le.created_at::date AS date, t.reference, t.txn_type, le.entry_type,
       le.amount, le.balance_after
  FROM ledger_entries le
  JOIN transactions t ON t.txn_id = le.txn_id
  JOIN accounts a     ON a.account_id = le.account_id
 WHERE a.account_number = '3010000003'
 ORDER BY le.entry_id;
