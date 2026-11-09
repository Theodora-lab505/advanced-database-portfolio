-- =====================================================================
-- Portfolio 1: sample operational data
-- A small, hand-checkable data set. Portfolio 2 generates bulk data for
-- performance testing.
-- Run after 02_seed_reference.sql
-- =====================================================================

-- ---------------------------------------------------------------------
-- Customers (fictional people; BVNs and phone numbers are not real)
-- ---------------------------------------------------------------------
INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth,
                       kyc_tier, address_line, city, state_code, created_at) VALUES
    ('22200000001', 'Adaeze',  'Okonkwo', 'adaeze.okonkwo@mail.example', '+2348030000001', '1994-03-12', 2, '12 Allen Avenue',      'Ikeja',         'LA', '2026-09-01'),
    ('22200000002', 'Emeka',   'Nwosu',   'emeka.nwosu@mail.example',   '+2348030000002', '1988-07-25', 2, '4 Ogui Road',          'Enugu',         'EN', '2026-09-02'),
    ('22200000003', 'Fatima',  'Bello',   'fatima.bello@mail.example',  '+2348030000003', '1990-11-03', 3, '7 Aminu Kano Crescent', 'Wuse II',      'FC', '2026-09-03'),
    ('22200000004', 'Tunde',   'Adeyemi', 'tunde.adeyemi@mail.example', '+2348030000004', '2001-01-19', 1, NULL,                   NULL,            'OY', '2026-09-05'),
    ('22200000005', 'Ngozi',   'Eze',     'ngozi.eze@mail.example',     '+2348030000005', '1985-05-30', 3, '22 Aba Road',           'Port Harcourt', 'RI', '2026-09-06'),
    ('22200000006', 'Ibrahim', 'Musa',    'ibrahim.musa@mail.example',  '+2348030000006', '1999-09-09', 1, NULL,                   NULL,            'KN', '2026-09-10');

-- ---------------------------------------------------------------------
-- Customer accounts (Ngozi has two: savings + wallet)
-- ---------------------------------------------------------------------
INSERT INTO accounts (account_number, customer_id, product_code, opened_at)
SELECT v.acct, c.customer_id, v.product, v.opened::timestamptz
  FROM (VALUES
        ('3010000001', '22200000001', 'WAL01', '2026-09-01'),
        ('3010000002', '22200000002', 'WAL01', '2026-09-02'),
        ('3010000003', '22200000003', 'CUR01', '2026-09-03'),
        ('3010000004', '22200000004', 'WAL01', '2026-09-05'),
        ('3010000005', '22200000005', 'SAV01', '2026-09-06'),
        ('3010000006', '22200000005', 'WAL01', '2026-09-06'),
        ('3010000007', '22200000006', 'WAL01', '2026-09-10')
       ) AS v(acct, bvn, product, opened)
  JOIN customers c ON c.bvn = v.bvn;

-- ---------------------------------------------------------------------
-- Saved beneficiaries
-- ---------------------------------------------------------------------
INSERT INTO beneficiaries (customer_id, bank_code, account_number, account_name, nickname)
SELECT c.customer_id, v.bank, v.acct, v.name, v.nick
  FROM (VALUES
        ('22200000003', '999', '3010000001', 'Adaeze Okonkwo', 'Ada'),
        ('22200000003', '999', '3010000004', 'Tunde Adeyemi',  NULL),
        ('22200000002', '058', '0123456789', 'Chidi Nwosu',    'Brother Chidi')
       ) AS v(bvn, bank, acct, name, nick)
  JOIN customers c ON c.bvn = v.bvn;

-- ---------------------------------------------------------------------
-- Posting helper (session-only, in pg_temp; it disappears at disconnect).
-- It moves money from p_dr to p_cr and writes the transaction header plus
-- both ledger legs. Portfolio 3 replaces this with a proper concurrent-safe
-- transfer procedure.
-- ---------------------------------------------------------------------
CREATE FUNCTION pg_temp.post(
    p_ref       TEXT,
    p_type      TEXT,
    p_dr        TEXT,              -- account number to debit
    p_cr        TEXT,              -- account number to credit
    p_amount    NUMERIC,
    p_channel   TEXT,
    p_narr      TEXT,
    p_at        TIMESTAMPTZ,
    p_reverses  BIGINT  DEFAULT NULL,
    p_ext_bank  TEXT    DEFAULT NULL,
    p_ext_acct  TEXT    DEFAULT NULL,
    p_staff     INT     DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    v_txn     BIGINT;
    v_dr_id   BIGINT;  v_dr_bal NUMERIC;
    v_cr_id   BIGINT;  v_cr_bal NUMERIC;
BEGIN
    UPDATE accounts SET balance = balance - p_amount
     WHERE account_number = p_dr RETURNING account_id, balance INTO v_dr_id, v_dr_bal;
    UPDATE accounts SET balance = balance + p_amount
     WHERE account_number = p_cr RETURNING account_id, balance INTO v_cr_id, v_cr_bal;

    INSERT INTO transactions (reference, txn_type, status, amount, channel, narration,
                              external_bank_code, external_account_number,
                              reverses_txn_id, initiated_by_staff, created_at, completed_at)
    VALUES (p_ref, p_type, 'SUCCESS', p_amount, p_channel, p_narr,
            p_ext_bank, p_ext_acct, p_reverses, p_staff, p_at, p_at)
    RETURNING txn_id INTO v_txn;

    INSERT INTO ledger_entries (txn_id, account_id, entry_type, amount, balance_after, created_at)
    VALUES (v_txn, v_dr_id, 'DR', p_amount, v_dr_bal, p_at),
           (v_txn, v_cr_id, 'CR', p_amount, v_cr_bal, p_at);
END $$;

-- Deposits: DR cash GL, CR customer
SELECT pg_temp.post('DEP-20261001-0001', 'DEPOSIT', '9000000001', '3010000001',  150000, 'BRANCH', 'Cash deposit',          '2026-10-01 09:15+01');
SELECT pg_temp.post('DEP-20261001-0002', 'DEPOSIT', '9000000001', '3010000002',  400000, 'MOBILE', 'Card funding',          '2026-10-01 10:02+01');
SELECT pg_temp.post('DEP-20261002-0001', 'DEPOSIT', '9000000001', '3010000003', 2500000, 'WEB',    'Business inflow',       '2026-10-02 08:40+01');
SELECT pg_temp.post('DEP-20261002-0002', 'DEPOSIT', '9000000001', '3010000004',   40000, 'USSD',   'Agent cash-in',         '2026-10-02 13:20+01');
SELECT pg_temp.post('DEP-20261003-0001', 'DEPOSIT', '9000000001', '3010000005', 1000000, 'BRANCH', 'Savings lodgement',     '2026-10-03 11:00+01');

-- Intra-bank transfer: Fatima -> Adaeze
SELECT pg_temp.post('TRF-20261005-0001', 'TRANSFER', '3010000003', '3010000001', 75000, 'MOBILE', 'Payment for supplies', '2026-10-05 15:30+01');

-- Inter-bank (NIP) transfer: Emeka -> GTBank account, via the NIP settlement GL
SELECT pg_temp.post('TRF-20261006-0001', 'TRANSFER', '3010000002', '9000000002', 50000, 'MOBILE', 'To Brother Chidi', '2026-10-06 18:05+01',
                    p_ext_bank => '058', p_ext_acct => '0123456789');

-- Withdrawal at a POS agent: DR customer, CR cash GL
SELECT pg_temp.post('WDR-20261007-0001', 'WITHDRAWAL', '3010000001', '9000000001', 20000, 'POS', 'POS cash-out', '2026-10-07 12:45+01');

-- Own-account transfer: Ngozi savings -> Ngozi wallet
SELECT pg_temp.post('TRF-20261008-0001', 'TRANSFER', '3010000005', '3010000006', 200000, 'WEB', 'Move to wallet', '2026-10-08 09:10+01');

-- Transfer to the wrong beneficiary, then reversed by Operations after a dispute
SELECT pg_temp.post('TRF-20261009-0001', 'TRANSFER', '3010000003', '3010000004', 30000, 'MOBILE', 'Wrong beneficiary', '2026-10-09 16:00+01');
SELECT pg_temp.post('REV-20261010-0001', 'REVERSAL', '3010000004', '3010000003', 30000, 'SYSTEM', 'Reversal of TRF-20261009-0001', '2026-10-10 10:30+01',
                    p_reverses => (SELECT txn_id FROM transactions WHERE reference = 'TRF-20261009-0001'),
                    p_staff    => (SELECT staff_id FROM staff WHERE role = 'OPERATIONS'));
UPDATE transactions SET status = 'REVERSED' WHERE reference = 'TRF-20261009-0001';

-- Failed transfer (insufficient funds): recorded for audit, no ledger legs, no balance change
INSERT INTO transactions (reference, txn_type, status, amount, channel, narration, failure_reason, created_at, completed_at)
VALUES ('TRF-20261011-0001', 'TRANSFER', 'FAILED', 100000, 'USSD', 'To Emeka', 'INSUFFICIENT_FUNDS',
        '2026-10-11 20:00+01', '2026-10-11 20:00+01');

-- Quick check: expected balances
--   3010000001 205,000 | 3010000002 350,000 | 3010000003 2,425,000 | 3010000004 40,000
--   3010000005 800,000 | 3010000006 200,000 | 3010000007 0
--   9000000001 -4,070,000 | 9000000002 50,000 | all accounts sum to 0 (trial balance)
SELECT account_number, product_code, balance FROM accounts ORDER BY account_number;
