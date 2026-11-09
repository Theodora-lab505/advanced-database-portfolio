-- =====================================================================
-- MIT 8103 Portfolio 1: Database Design and Modelling
-- Case study : KoboTrust Digital (simulated Nigerian digital bank)
-- DBMS       : PostgreSQL 16
-- Run        : psql -U postgres -d kobotrust -f 01_schema.sql
-- Re-runnable: drops and recreates every object.
-- =====================================================================

DROP VIEW  IF EXISTS v_balance_audit;
DROP TABLE IF EXISTS audit_log, ledger_entries, transactions, beneficiaries,
                     accounts, customers, staff, account_products, banks,
                     kyc_tiers, states CASCADE;
DROP FUNCTION IF EXISTS trg_check_txn_balanced() CASCADE;
DROP FUNCTION IF EXISTS trg_audit_accounts() CASCADE;
DROP FUNCTION IF EXISTS trg_ledger_append_only() CASCADE;

-- ---------------------------------------------------------------------
-- Reference (lookup) tables
-- ---------------------------------------------------------------------

CREATE TABLE states (
    state_code  CHAR(2)      PRIMARY KEY,
    state_name  VARCHAR(40)  NOT NULL UNIQUE
);

-- CBN-style tiered KYC: limits depend on the tier, not on the customer,
-- so they live here (removes a transitive dependency, see README §5).
CREATE TABLE kyc_tiers (
    kyc_tier              SMALLINT       PRIMARY KEY CHECK (kyc_tier BETWEEN 1 AND 3),
    description           VARCHAR(100)   NOT NULL,
    daily_transfer_limit  NUMERIC(18,2)  NOT NULL CHECK (daily_transfer_limit > 0),
    max_balance           NUMERIC(18,2)  CHECK (max_balance > 0)   -- NULL = no cap
);

CREATE TABLE banks (
    bank_code  CHAR(3)      PRIMARY KEY,         -- 3-digit Nigerian bank code
    bank_name  VARCHAR(80)  NOT NULL UNIQUE
);

CREATE TABLE account_products (
    product_code          VARCHAR(10)   PRIMARY KEY,
    product_name          VARCHAR(60)   NOT NULL,
    account_class         VARCHAR(10)   NOT NULL
                          CHECK (account_class IN ('WALLET','SAVINGS','CURRENT','INTERNAL')),
    annual_interest_rate  NUMERIC(5,2)  NOT NULL DEFAULT 0
                          CHECK (annual_interest_rate BETWEEN 0 AND 100)
);

CREATE TABLE staff (
    staff_id   INT          GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name  VARCHAR(100) NOT NULL,
    email      VARCHAR(120) NOT NULL UNIQUE,
    role       VARCHAR(20)  NOT NULL
               CHECK (role IN ('SUPPORT','OPERATIONS','COMPLIANCE','ADMIN')),
    is_active  BOOLEAN      NOT NULL DEFAULT TRUE
);

-- ---------------------------------------------------------------------
-- Core entities
-- ---------------------------------------------------------------------

CREATE TABLE customers (
    customer_id    BIGINT       GENERATED ALWAYS AS IDENTITY PRIMARY KEY,  -- surrogate key
    bvn            CHAR(11)     NOT NULL UNIQUE CHECK (bvn ~ '^[0-9]{11}$'), -- natural candidate key
    first_name     VARCHAR(50)  NOT NULL,
    last_name      VARCHAR(50)  NOT NULL,
    email          VARCHAR(120) NOT NULL UNIQUE CHECK (email LIKE '%_@_%._%'),
    phone          VARCHAR(14)  NOT NULL UNIQUE CHECK (phone ~ '^\+234[0-9]{10}$'),
    date_of_birth  DATE         NOT NULL CHECK (date_of_birth > DATE '1900-01-01'),
    kyc_tier       SMALLINT     NOT NULL DEFAULT 1 REFERENCES kyc_tiers (kyc_tier),
    address_line   VARCHAR(150),
    city           VARCHAR(60),
    state_code     CHAR(2)      REFERENCES states (state_code),
    status         VARCHAR(10)  NOT NULL DEFAULT 'ACTIVE'
                   CHECK (status IN ('ACTIVE','SUSPENDED','CLOSED')),
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- Customer accounts AND the bank's internal general-ledger (GL) accounts.
-- GL accounts (product 'GL') have no owner. They are the other side of
-- deposits, withdrawals and outward inter-bank transfers, so that every
-- transaction is double-entry.
CREATE TABLE accounts (
    account_id      BIGINT        GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    account_number  CHAR(10)      NOT NULL UNIQUE CHECK (account_number ~ '^[0-9]{10}$'), -- NUBAN
    customer_id     BIGINT        REFERENCES customers (customer_id) ON DELETE RESTRICT,
    product_code    VARCHAR(10)   NOT NULL REFERENCES account_products (product_code),
    currency        CHAR(3)       NOT NULL DEFAULT 'NGN',
    balance         NUMERIC(18,2) NOT NULL DEFAULT 0,
    status          VARCHAR(10)   NOT NULL DEFAULT 'ACTIVE'
                    CHECK (status IN ('ACTIVE','FROZEN','CLOSED')),
    opened_at       TIMESTAMPTZ   NOT NULL DEFAULT now(),
    closed_at       TIMESTAMPTZ,
    -- An account has an owner if and only if it is not a GL account
    CONSTRAINT chk_owner_vs_gl     CHECK ((customer_id IS NULL) = (product_code = 'GL')),
    -- Customer accounts can never be overdrawn
    CONSTRAINT chk_no_overdraft    CHECK (customer_id IS NULL OR balance >= 0),
    CONSTRAINT chk_closed_after    CHECK (closed_at IS NULL OR closed_at >= opened_at),
    CONSTRAINT chk_closed_status   CHECK ((status = 'CLOSED') = (closed_at IS NOT NULL))
);

CREATE TABLE beneficiaries (
    customer_id     BIGINT       NOT NULL REFERENCES customers (customer_id) ON DELETE CASCADE,
    bank_code       CHAR(3)      NOT NULL REFERENCES banks (bank_code),
    account_number  CHAR(10)     NOT NULL CHECK (account_number ~ '^[0-9]{10}$'),
    account_name    VARCHAR(100) NOT NULL,
    nickname        VARCHAR(40),
    added_at        TIMESTAMPTZ  NOT NULL DEFAULT now(),
    PRIMARY KEY (customer_id, bank_code, account_number)   -- composite key
);

-- One row per business event (a transfer, a deposit, etc.).
CREATE TABLE transactions (
    txn_id                   BIGINT        GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reference                VARCHAR(30)   NOT NULL UNIQUE,  -- idempotency / customer-facing ref
    txn_type                 VARCHAR(12)   NOT NULL
                             CHECK (txn_type IN ('DEPOSIT','WITHDRAWAL','TRANSFER','REVERSAL')),
    status                   VARCHAR(10)   NOT NULL DEFAULT 'PENDING'
                             CHECK (status IN ('PENDING','SUCCESS','FAILED','REVERSED')),
    amount                   NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    channel                  VARCHAR(10)   NOT NULL
                             CHECK (channel IN ('MOBILE','WEB','USSD','POS','BRANCH','SYSTEM')),
    narration                VARCHAR(140),
    external_bank_code       CHAR(3)       REFERENCES banks (bank_code),
    external_account_number  CHAR(10),
    reverses_txn_id          BIGINT        UNIQUE REFERENCES transactions (txn_id), -- recursive FK
    initiated_by_staff       INT           REFERENCES staff (staff_id),
    failure_reason           VARCHAR(100),
    created_at               TIMESTAMPTZ   NOT NULL DEFAULT now(),
    completed_at             TIMESTAMPTZ,
    -- A REVERSAL must point at the transaction it reverses, and only a REVERSAL may
    CONSTRAINT chk_reversal_link  CHECK ((txn_type = 'REVERSAL') = (reverses_txn_id IS NOT NULL)),
    -- External destination is all-or-nothing
    CONSTRAINT chk_external_pair  CHECK ((external_bank_code IS NULL) = (external_account_number IS NULL)),
    CONSTRAINT chk_failure_reason CHECK ((status = 'FAILED') = (failure_reason IS NOT NULL)),
    CONSTRAINT chk_completed      CHECK (completed_at IS NULL OR completed_at >= created_at)
);

-- Double-entry ledger: every successful transaction produces equal DR and CR legs.
CREATE TABLE ledger_entries (
    entry_id       BIGINT        GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    txn_id         BIGINT        NOT NULL REFERENCES transactions (txn_id),
    account_id     BIGINT        NOT NULL REFERENCES accounts (account_id),
    entry_type     CHAR(2)       NOT NULL CHECK (entry_type IN ('DR','CR')),
    amount         NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    balance_after  NUMERIC(18,2) NOT NULL,    -- historical snapshot for statements
    created_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    CONSTRAINT uq_entry UNIQUE (txn_id, account_id, entry_type)
);

CREATE TABLE audit_log (
    audit_id    BIGINT       GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name  VARCHAR(40)  NOT NULL,
    record_id   BIGINT       NOT NULL,
    action      VARCHAR(6)   NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
    old_data    JSONB,
    new_data    JSONB,
    changed_by  TEXT         NOT NULL DEFAULT current_user,
    changed_at  TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Business rules that need more than a CHECK constraint
-- ---------------------------------------------------------------------

-- Rule 1: total DR = total CR for every transaction.
-- A CHECK constraint sees one row only, so this is a DEFERRED constraint
-- trigger. It runs at COMMIT, after both legs have been inserted.
CREATE FUNCTION trg_check_txn_balanced() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_dr NUMERIC;
    v_cr NUMERIC;
BEGIN
    SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'DR'), 0),
           COALESCE(SUM(amount) FILTER (WHERE entry_type = 'CR'), 0)
      INTO v_dr, v_cr
      FROM ledger_entries
     WHERE txn_id = NEW.txn_id;

    IF v_dr <> v_cr THEN
        RAISE EXCEPTION 'Transaction % is unbalanced: DR=% CR=%', NEW.txn_id, v_dr, v_cr;
    END IF;
    RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER ledger_must_balance
    AFTER INSERT ON ledger_entries
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION trg_check_txn_balanced();

-- Rule 1b: the ledger is append-only. Posted entries are never edited or
-- deleted; a mistake is corrected by posting a REVERSAL transaction. This
-- also closes the gap where deleting one leg would unbalance a transaction
-- without firing Rule 1.
CREATE FUNCTION trg_ledger_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'ledger_entries is append-only: % is not allowed (post a REVERSAL instead)', TG_OP;
END $$;

CREATE TRIGGER ledger_append_only
    BEFORE UPDATE OR DELETE ON ledger_entries
    FOR EACH ROW EXECUTE FUNCTION trg_ledger_append_only();

-- Rule 2: audit sensitive account changes (status/product), e.g. freezing an account.
-- Balance changes are not audited here because the ledger already records them.
CREATE FUNCTION trg_audit_accounts() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO audit_log (table_name, record_id, action, old_data, new_data)
    VALUES ('accounts', NEW.account_id, TG_OP, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NULL;
END $$;

CREATE TRIGGER audit_account_changes
    AFTER UPDATE OF status, product_code ON accounts
    FOR EACH ROW
    WHEN (OLD.status IS DISTINCT FROM NEW.status
          OR OLD.product_code IS DISTINCT FROM NEW.product_code)
    EXECUTE FUNCTION trg_audit_accounts();

-- ---------------------------------------------------------------------
-- Reconciliation view: stored balance vs balance derived from the ledger.
-- accounts.balance is deliberate, controlled redundancy (README §5.5).
-- This view proves it is still correct.
-- ---------------------------------------------------------------------
CREATE VIEW v_balance_audit AS
SELECT a.account_id,
       a.account_number,
       a.balance AS stored_balance,
       COALESCE(SUM(CASE le.entry_type WHEN 'CR' THEN le.amount ELSE -le.amount END), 0)
           AS ledger_balance,
       a.balance - COALESCE(SUM(CASE le.entry_type WHEN 'CR' THEN le.amount ELSE -le.amount END), 0)
           AS difference
  FROM accounts a
  LEFT JOIN ledger_entries le ON le.account_id = a.account_id
 GROUP BY a.account_id;

-- Note: secondary indexes (e.g. on ledger_entries.account_id) are left out
-- on purpose. Portfolio 2 adds them and measures the effect with EXPLAIN ANALYZE.
