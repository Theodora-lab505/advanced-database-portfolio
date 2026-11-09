-- =====================================================================
-- MIT 8103 Portfolio 2: bulk data generation for performance testing
-- Case study : KoboTrust Digital (same schema as Portfolio 1)
-- Database   : kobotrust_perf (built from the Portfolio 1 scripts first)
--
-- Adds ~50,000 customers, ~75,000 accounts and ~1,000,000 transactions
-- (~1.85 million double-entry ledger rows) covering Jan 2024 to Sep 2026.
-- The data obeys every Portfolio 1 constraint: balanced DR/CR legs,
-- no overdrafts, a correct balance_after on every ledger row, and
-- stored balances equal to the ledger.
--
-- setseed() makes the "random" data identical on every run, so the
-- before/after measurements are repeatable.
-- =====================================================================
\set ON_ERROR_STOP on
\timing on

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM customers WHERE bvn LIKE '3%') THEN
        RAISE EXCEPTION 'Bulk data is already loaded. Rebuild with run_portfolio2.ps1.';
    END IF;
END $$;

SELECT setseed(0.8103);

BEGIN;

-- Bulk-load technique: the per-row deferred DR=CR trigger would run 1.85
-- million times. It is switched off inside this transaction only, and the
-- same rule is checked set-based (one query) before COMMIT. If the check
-- fails, the whole load is rolled back.
ALTER TABLE ledger_entries DISABLE TRIGGER ledger_must_balance;

-- ---------------------------------------------------------------------
-- 1. Customers (50,000)
-- ---------------------------------------------------------------------
INSERT INTO customers (bvn, first_name, last_name, email, phone, date_of_birth,
                       kyc_tier, address_line, city, state_code, created_at)
SELECT '3' || lpad(i::text, 10, '0'),
       (ARRAY['Chinedu','Ngozi','Emeka','Adaeze','Tunde','Funmilayo','Ibrahim','Aisha','Musa','Zainab',
              'Obinna','Chioma','Segun','Yetunde','Bola','Kelechi','Uche','Amaka','Femi','Halima',
              'Sani','Hauwa','Ifeanyi','Nkechi','Dapo','Ronke','Tobi','Bisi','Kunle','Efosa',
              'Osas','Ebere','Yakubu','Fatima','Abdullahi','Grace','Blessing','David','Joy','Samuel'])
           [1 + floor(random() * 40)::int],
       (ARRAY['Okafor','Okonkwo','Adeyemi','Bello','Musa','Eze','Nwosu','Ibrahim','Abubakar','Ogunleye',
              'Balogun','Okeke','Obi','Lawal','Mohammed','Adebayo','Ogundipe','Chukwu','Nwachukwu','Ojo',
              'Akande','Usman','Danjuma','Ekwueme','Igwe','Oyelaran','Bakare','Salami','Garba','Yusuf',
              'Aliyu','Edet','Effiong','Umeh','Anyanwu','Osagie','Idahosa','Oyebanji','Okoro','Uzoma'])
           [1 + floor(random() * 40)::int],
       'customer' || i || '@bulk.example',
       '+2347' || lpad(i::text, 9, '0'),
       DATE '1960-01-01' + floor(random() * 16000)::int,
       x.tier,
       CASE WHEN x.tier > 1 THEN (1 + floor(random() * 150))::int || ' '
            || (ARRAY['Market','Church','Station','Hospital','Airport','Unity','Broad','Garden'])
               [1 + floor(random() * 8)::int] || ' Road' END,
       CASE WHEN x.tier > 1 THEN (ARRAY['Ikeja','Wuse','Ibadan','Port Harcourt','Kano','Enugu','Awka','Kaduna'])[x.s] END,
       (ARRAY['LA','FC','OY','RI','KN','EN','AN','KD'])[x.s],
       TIMESTAMPTZ '2024-01-01 08:00+01' + random() * INTERVAL '355 days'
  FROM generate_series(1, 50000) AS i
 CROSS JOIN LATERAL (
        -- "+ 0 * i" correlates the subquery with i, so random() runs once per row
        SELECT CASE WHEN r < 0.55 THEN 1 WHEN r < 0.90 THEN 2 ELSE 3 END AS tier,
               -- Lagos (s = 1) is weighted to about 35% of customers
               CASE WHEN r2 < 0.35 THEN 1 ELSE 2 + floor(r2 * 100)::int % 7 END AS s
          FROM (SELECT random() + 0 * i AS r, random() + 0 * i AS r2) z
       ) x;

-- ---------------------------------------------------------------------
-- 2. Accounts: every customer has a wallet, and about half also have savings/current
-- ---------------------------------------------------------------------
INSERT INTO accounts (account_number, customer_id, product_code, opened_at)
SELECT '40' || lpad(row_number() OVER (ORDER BY c.customer_id, p.k)::text, 8, '0'),
       c.customer_id, p.product, c.created_at + p.k * INTERVAL '1 hour'
  FROM customers c
 CROSS JOIN LATERAL (
        SELECT 1 AS k, 'WAL01' AS product
        UNION ALL
        SELECT 2, CASE WHEN c.kyc_tier = 3 AND random() < 0.5 THEN 'CUR01' ELSE 'SAV01' END
         WHERE random() + 0 * c.customer_id < 0.5
       ) p
 WHERE c.bvn LIKE '3%';

-- Number the new accounts 1..N so a random integer can pick one
CREATE TEMP TABLE acct_map AS
SELECT row_number() OVER (ORDER BY account_id)::int AS n, account_id, opened_at
  FROM accounts WHERE account_number LIKE '40%';
ALTER TABLE acct_map ADD PRIMARY KEY (n);

SELECT count(*) AS n_accounts FROM acct_map \gset
SELECT account_id AS gl_cash FROM accounts WHERE account_number = '9000000001' \gset
SELECT account_id AS gl_nip  FROM accounts WHERE account_number = '9000000002' \gset

-- ---------------------------------------------------------------------
-- 3. Stage the transactions (before IDs are assigned)
-- ---------------------------------------------------------------------
CREATE TEMP TABLE stage (
    ts             TIMESTAMPTZ,
    txn_type       TEXT,
    status         TEXT,
    amount         NUMERIC(18,2),
    channel        TEXT,
    dr_id          BIGINT,
    cr_id          BIGINT,
    ext_bank       CHAR(3),
    ext_acct       CHAR(10),
    failure_reason TEXT,
    narration      TEXT
);

-- 3a. Opening deposit for every new account (NGN 1m to 3m)
INSERT INTO stage
SELECT m.opened_at + INTERVAL '2 hours', 'DEPOSIT', 'SUCCESS',
       round((1000000 + random() * 2000000)::numeric, -3), 'BRANCH',
       :gl_cash, m.account_id, NULL, NULL, NULL, 'Opening deposit'
  FROM acct_map m;

-- 3b. 925,000 activity transactions, 1 Jan 2025 to 30 Sep 2026
--   60% intra-bank transfer, 15% deposit, 12% POS withdrawal, 13% NIP transfer
--   3% of the debit-side transactions fail (stored, but no ledger legs)
INSERT INTO stage
SELECT g.ts, k.txn_type,
       CASE WHEN k.can_fail AND g.r_fail < 0.03 THEN 'FAILED' ELSE 'SUCCESS' END,
       CASE WHEN k.txn_type = 'DEPOSIT' THEN g.amount * 5 ELSE g.amount END,
       k.channel, k.dr_id, k.cr_id, k.ext_bank,
       CASE WHEN k.ext_bank IS NOT NULL THEN lpad(floor(g.r_ext * 1e10)::bigint::text, 10, '0') END,
       CASE WHEN k.can_fail AND g.r_fail < 0.03 THEN 'INSUFFICIENT_FUNDS' END,
       k.narration
  FROM (SELECT i,
               random() AS r_kind,
               random() AS r_fail,
               random() AS r_ext,
               random() AS r_chan,
               1 + floor(random() * :n_accounts)::int       AS a1,
               1 + floor(random() * (:n_accounts - 1))::int AS a2_raw,
               TIMESTAMPTZ '2025-01-01 00:00+01' + random() * INTERVAL '638 days' AS ts,
               round((500 + random() * 19500)::numeric, 2) AS amount
          FROM generate_series(1, 925000) AS i) g
  JOIN acct_map m1 ON m1.n = g.a1
  -- second account is always different from the first
  JOIN acct_map m2 ON m2.n = g.a2_raw + (g.a2_raw >= g.a1)::int
 CROSS JOIN LATERAL (
        SELECT CASE WHEN g.r_kind < 0.60 THEN 'TRANSFER'
                    WHEN g.r_kind < 0.75 THEN 'DEPOSIT'
                    WHEN g.r_kind < 0.87 THEN 'WITHDRAWAL'
                    ELSE 'TRANSFER' END AS txn_type,
               NOT (g.r_kind >= 0.60 AND g.r_kind < 0.75) AS can_fail,   -- deposits never fail
               CASE WHEN g.r_kind < 0.60 THEN m1.account_id
                    WHEN g.r_kind < 0.75 THEN :gl_cash
                    ELSE m1.account_id END AS dr_id,
               CASE WHEN g.r_kind < 0.60 THEN m2.account_id
                    WHEN g.r_kind < 0.75 THEN m1.account_id
                    WHEN g.r_kind < 0.87 THEN :gl_cash
                    ELSE :gl_nip END AS cr_id,
               CASE WHEN g.r_kind >= 0.87
                    THEN (ARRAY['044','058','011','033','057'])[1 + floor(g.r_ext * 5)::int] END AS ext_bank,
               CASE WHEN g.r_kind >= 0.75 AND g.r_kind < 0.87 THEN 'POS'
                    WHEN g.r_kind >= 0.60 AND g.r_kind < 0.75
                         THEN (ARRAY['BRANCH','MOBILE','USSD'])[1 + floor(g.r_chan * 3)::int]
                    ELSE (ARRAY['MOBILE','MOBILE','WEB','USSD'])[1 + floor(g.r_chan * 4)::int] END AS channel,
               CASE WHEN g.r_kind < 0.60 THEN 'Transfer'
                    WHEN g.r_kind < 0.75 THEN 'Deposit'
                    WHEN g.r_kind < 0.87 THEN 'POS cash-out'
                    ELSE 'NIP transfer' END AS narration
       ) k;

-- ---------------------------------------------------------------------
-- 4. Transactions: IDs assigned in time order, so txn_id grows with created_at
-- ---------------------------------------------------------------------
SELECT COALESCE(max(txn_id), 0)   AS txn_base   FROM transactions   \gset
SELECT COALESCE(max(entry_id), 0) AS entry_base FROM ledger_entries \gset

CREATE TEMP TABLE stage_n AS
SELECT :txn_base + row_number() OVER (ORDER BY ts) AS txn_id, s.*
  FROM stage s;

INSERT INTO transactions (txn_id, reference, txn_type, status, amount, channel, narration,
                          external_bank_code, external_account_number, failure_reason,
                          created_at, completed_at)
OVERRIDING SYSTEM VALUE
SELECT txn_id,
       CASE txn_type WHEN 'DEPOSIT' THEN 'DEP' WHEN 'WITHDRAWAL' THEN 'WDR' ELSE 'TRF' END
           || '-' || to_char(ts, 'YYYYMMDD') || '-B' || lpad(txn_id::text, 8, '0'),
       txn_type, status, amount, channel, narration, ext_bank, ext_acct, failure_reason,
       ts, ts + INTERVAL '2 seconds'
  FROM stage_n
 ORDER BY txn_id;

-- ---------------------------------------------------------------------
-- 5. Ledger: a DR and a CR leg per successful transaction. balance_after is
--    a running total per account (window function), starting from the
--    balance each account already had (non-zero only for the GL accounts).
-- ---------------------------------------------------------------------
INSERT INTO ledger_entries (entry_id, txn_id, account_id, entry_type, amount, balance_after, created_at)
OVERRIDING SYSTEM VALUE
SELECT :entry_base + row_number() OVER (ORDER BY l.txn_id, l.leg),
       l.txn_id, l.account_id, l.entry_type, l.amount,
       a.balance + SUM(CASE l.entry_type WHEN 'CR' THEN l.amount ELSE -l.amount END)
                   OVER (PARTITION BY l.account_id ORDER BY l.txn_id, l.leg
                         ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),
       l.ts
  FROM (SELECT txn_id, 1 AS leg, dr_id AS account_id, 'DR' AS entry_type, amount, ts
          FROM stage_n WHERE status = 'SUCCESS'
        UNION ALL
        SELECT txn_id, 2, cr_id, 'CR', amount, ts
          FROM stage_n WHERE status = 'SUCCESS') l
  JOIN accounts a ON a.account_id = l.account_id;

-- Restart the identity sequences after the explicitly supplied IDs
SELECT setval(pg_get_serial_sequence('transactions', 'txn_id'),     (SELECT max(txn_id)   FROM transactions));
SELECT setval(pg_get_serial_sequence('ledger_entries', 'entry_id'), (SELECT max(entry_id) FROM ledger_entries));

-- ---------------------------------------------------------------------
-- 6. Stored balances = previous balance + net ledger movement.
--    chk_no_overdraft is checked on every one of these rows.
-- ---------------------------------------------------------------------
UPDATE accounts a
   SET balance = a.balance + d.delta
  FROM (SELECT account_id,
               SUM(CASE entry_type WHEN 'CR' THEN amount ELSE -amount END) AS delta
          FROM ledger_entries
         WHERE entry_id > :entry_base
         GROUP BY account_id) d
 WHERE d.account_id = a.account_id;

-- ---------------------------------------------------------------------
-- 7. Set-based check of the rule the disabled trigger enforces, then re-enable it
-- ---------------------------------------------------------------------
DO $$
DECLARE v_bad BIGINT;
BEGIN
    SELECT count(*) INTO v_bad
      FROM (SELECT txn_id FROM ledger_entries GROUP BY txn_id
            HAVING SUM(CASE entry_type WHEN 'DR' THEN amount ELSE -amount END) <> 0) x;
    IF v_bad > 0 THEN
        RAISE EXCEPTION '% unbalanced transactions: bulk load rolled back', v_bad;
    END IF;
    RAISE NOTICE 'Double-entry check passed: every transaction has DR = CR';
END $$;

ALTER TABLE ledger_entries ENABLE TRIGGER ledger_must_balance;

COMMIT;

-- Refresh planner statistics and the visibility map (needed for index-only scans)
VACUUM ANALYZE;

\echo ''
\echo '================ Data volume after bulk load ================'
\pset border 2
SELECT 'customers'      AS table_name, count(*) AS row_count, pg_size_pretty(pg_total_relation_size('customers'))      AS total_size FROM customers
UNION ALL SELECT 'accounts',       count(*), pg_size_pretty(pg_total_relation_size('accounts'))       FROM accounts
UNION ALL SELECT 'transactions',   count(*), pg_size_pretty(pg_total_relation_size('transactions'))   FROM transactions
UNION ALL SELECT 'ledger_entries', count(*), pg_size_pretty(pg_total_relation_size('ledger_entries')) FROM ledger_entries;

\echo 'Transaction mix'
SELECT txn_type, status, count(*) AS txns,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct
  FROM transactions GROUP BY txn_type, status ORDER BY txns DESC;

\echo 'Integrity after load (all three must be 0)'
SELECT (SELECT SUM(balance) FROM accounts)                               AS trial_balance,
       (SELECT count(*) FROM v_balance_audit WHERE difference <> 0)      AS balance_mismatches,
       (SELECT count(*) FROM accounts WHERE customer_id IS NOT NULL AND balance < 0) AS overdrawn_accounts;
