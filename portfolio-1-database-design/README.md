# Portfolio 1: Database Design and Modelling

**Case study:** KoboTrust Digital, a simulated Nigerian digital bank (see the [root README](../README.md#1-selected-case-study)).
**DBMS:** PostgreSQL 16

| File | Purpose |
|---|---|
| [01_schema.sql](01_schema.sql) | Tables, keys, constraints, triggers and the reconciliation view (re-runnable) |
| [02_seed_reference.sql](02_seed_reference.sql) | Lookup data: states, KYC tiers, banks, products, staff, internal GL accounts |
| [03_seed_sample.sql](03_seed_sample.sql) | Six customers, seven accounts, twelve hand-checkable transactions |
| [04_constraint_tests.sql](04_constraint_tests.sql) | 29 negative tests, the deferred double-entry test, the audit test and consistency checks |
| [evidence/](evidence/) | Captured output and screenshots |

---

## 1. Requirements that drove the design

A bank's database has one job above all: **no money is created, lost or counted twice.** That
requirement shaped the main decisions:

1. **Double-entry ledger.** Every successful transaction writes at least one debit (DR) leg and one
   credit (CR) leg of equal total. Money moves between accounts. It is never simply "added".
2. **Deposits and withdrawals also have two sides.** The other side is one of the bank's internal
   general-ledger (GL) accounts (cash settlement, NIP settlement), so the whole bank always nets to zero.
3. **Nothing is edited after posting.** A mistake is corrected with a REVERSAL transaction that
   points at the original. Ledger rows are append-only.
4. **Failures are kept.** A failed transfer is stored (status `FAILED` plus a reason) for disputes
   and fraud monitoring. It has no ledger legs, so it changes no balance.
5. **Regulatory data.** Each customer has a BVN (Bank Verification Number) and a CBN-style KYC tier
   that sets their transfer and balance limits.

## 2. ER Diagram

GitHub renders the diagram below. Notation: crow's foot. `|o` means zero or one, `||` means exactly
one, `o{` means zero or many.

```mermaid
erDiagram
    STATES            ||--o{ CUSTOMERS       : "located in"
    KYC_TIERS         ||--o{ CUSTOMERS       : "classifies"
    CUSTOMERS         |o--o{ ACCOUNTS        : "owns (GL accounts have no owner)"
    ACCOUNT_PRODUCTS  ||--o{ ACCOUNTS        : "defines"
    CUSTOMERS         ||--o{ BENEFICIARIES   : "saves"
    BANKS             ||--o{ BENEFICIARIES   : "holds"
    BANKS             |o--o{ TRANSACTIONS    : "external destination of"
    STAFF             |o--o{ TRANSACTIONS    : "initiates (reversals)"
    TRANSACTIONS      |o--o| TRANSACTIONS    : "reverses"
    TRANSACTIONS      ||--o{ LEDGER_ENTRIES  : "posted as"
    ACCOUNTS          ||--o{ LEDGER_ENTRIES  : "debited or credited by"

    STATES {
        char state_code PK
        varchar state_name UK
    }
    KYC_TIERS {
        smallint kyc_tier PK "1 to 3"
        varchar description
        numeric daily_transfer_limit
        numeric max_balance "NULL means no cap"
    }
    BANKS {
        char bank_code PK "3-digit code"
        varchar bank_name UK
    }
    ACCOUNT_PRODUCTS {
        varchar product_code PK
        varchar product_name
        varchar account_class "WALLET SAVINGS CURRENT INTERNAL"
        numeric annual_interest_rate
    }
    STAFF {
        int staff_id PK
        varchar full_name
        varchar email UK
        varchar role
        boolean is_active
    }
    CUSTOMERS {
        bigint customer_id PK
        char bvn UK "11 digits"
        varchar first_name
        varchar last_name
        varchar email UK
        varchar phone UK "+234 format"
        date date_of_birth
        smallint kyc_tier FK
        varchar address_line
        varchar city
        char state_code FK
        varchar status
        timestamptz created_at
    }
    ACCOUNTS {
        bigint account_id PK
        char account_number UK "10-digit NUBAN"
        bigint customer_id FK "NULL for GL"
        varchar product_code FK
        char currency
        numeric balance "controlled redundancy"
        varchar status
        timestamptz opened_at
        timestamptz closed_at
    }
    BENEFICIARIES {
        bigint customer_id PK,FK
        char bank_code PK,FK
        char account_number PK
        varchar account_name
        varchar nickname
        timestamptz added_at
    }
    TRANSACTIONS {
        bigint txn_id PK
        varchar reference UK "idempotency key"
        varchar txn_type
        varchar status
        numeric amount
        varchar channel
        varchar narration
        char external_bank_code FK
        char external_account_number
        bigint reverses_txn_id FK,UK "recursive"
        int initiated_by_staff FK
        varchar failure_reason
        timestamptz created_at
        timestamptz completed_at
    }
    LEDGER_ENTRIES {
        bigint entry_id PK
        bigint txn_id FK
        bigint account_id FK
        char entry_type "DR or CR"
        numeric amount
        numeric balance_after "statement snapshot"
        timestamptz created_at
    }
    AUDIT_LOG {
        bigint audit_id PK
        varchar table_name
        bigint record_id "polymorphic, no FK"
        varchar action
        jsonb old_data
        jsonb new_data
        text changed_by
        timestamptz changed_at
    }
```

**Reading the key relationships**

- **TRANSACTIONS and ACCOUNTS are many-to-many.** One transfer touches two accounts, and one account
  takes part in many transactions. `LEDGER_ENTRIES` is the associative entity that resolves this, and
  it carries its own attributes (DR/CR, amount, balance after).
- **CUSTOMERS to ACCOUNTS is optional on the customer side.** That is how one table holds both
  customer accounts and the bank's internal GL accounts.
- **TRANSACTIONS reverses TRANSACTIONS** is a recursive one-to-one relationship. A reversal points at
  exactly one original, and `UNIQUE` on `reverses_txn_id` means an original can be reversed only once.
- **AUDIT_LOG** has no foreign key on purpose. `record_id` can refer to a row in any table, and an
  audit entry must survive even if the row it describes is later closed or removed.

## 3. Relational Schema and Keys

Notation: **PK** primary key, *FK* foreign key, (CK) other candidate key enforced as `UNIQUE`.

| Relation | Attributes |
|---|---|
| states | **state_code**, state_name (CK) |
| kyc_tiers | **kyc_tier**, description, daily_transfer_limit, max_balance |
| banks | **bank_code**, bank_name (CK) |
| account_products | **product_code**, product_name, account_class, annual_interest_rate |
| staff | **staff_id**, full_name, email (CK), role, is_active |
| customers | **customer_id**, bvn (CK), first_name, last_name, email (CK), phone (CK), date_of_birth, *kyc_tier* → kyc_tiers, address_line, city, *state_code* → states, status, created_at |
| accounts | **account_id**, account_number (CK), *customer_id* → customers, *product_code* → account_products, currency, balance, status, opened_at, closed_at |
| beneficiaries | **customer_id, bank_code, account_number**, account_name, nickname, added_at. *customer_id* → customers, *bank_code* → banks |
| transactions | **txn_id**, reference (CK), txn_type, status, amount, channel, narration, *external_bank_code* → banks, external_account_number, *reverses_txn_id* → transactions (also CK), *initiated_by_staff* → staff, failure_reason, created_at, completed_at |
| ledger_entries | **entry_id**, *txn_id* → transactions, *account_id* → accounts, entry_type, amount, balance_after, created_at. (txn_id, account_id, entry_type) is a CK |
| audit_log | **audit_id**, table_name, record_id, action, old_data, new_data, changed_by, changed_at |

### Key choices

| Decision | Reason |
|---|---|
| **Surrogate keys** (`GENERATED ALWAYS AS IDENTITY`) on customers, accounts and transactions | BVNs, NUBANs and references are business data. They can be mis-captured and corrected, and a correction must not ripple through every foreign key. Small integers also make joins and indexes cheaper (Portfolio 2). |
| **Natural keys kept as `UNIQUE`** (bvn, account_number, reference, email, phone) | The surrogate key does not replace the business rule. One person still gets exactly one customer record per BVN. |
| **Natural PKs on lookup tables** (state_code, bank_code, product_code) | These codes are stable, short and meaningful, so a surrogate adds nothing. |
| **Composite PK on beneficiaries** | A beneficiary only exists in the context of the customer who saved it. The triple stops the same destination being saved twice by the same customer. |
| **`transactions.reference` is UNIQUE** | It is the idempotency key. If the mobile app retries a request after a timeout, the second insert fails instead of moving the money twice. |
| **`ON DELETE RESTRICT` on accounts → customers, `CASCADE` on beneficiaries** | Financial records must not disappear with a customer. Banks close customers, they don't delete them. Saved beneficiaries, though, are only a convenience list. |

## 4. Constraints and Business Rules

| Rule | How it is enforced | Test # in `04_constraint_tests.sql` |
|---|---|---|
| BVN is 11 digits, phone is `+234…`, NUBAN is 10 digits | `CHECK` with regex | 2, 3 |
| One customer per BVN, email and phone | `UNIQUE` | 1, 4 |
| Only valid KYC tiers, states, products, banks | `FOREIGN KEY` | 5, 6, 14, 27 |
| Customer accounts cannot go below zero | `CHECK chk_no_overdraft`. GL accounts are exempt because the cash GL is the mirror of customer deposits | 12 |
| An account has an owner **if and only if** it is not a GL account | `CHECK ((customer_id IS NULL) = (product_code = 'GL'))` | 10, 11 |
| `CLOSED` status ⇔ `closed_at` is set | `CHECK` (biconditional) | 13 |
| Amounts are positive | `CHECK (amount > 0)` on transactions and ledger | 16 |
| A REVERSAL points to its original, and only a REVERSAL does | `CHECK` biconditional | 18, 19 |
| A transaction can be reversed only once | `UNIQUE (reverses_txn_id)` | 20 |
| External bank and account number come as a pair | `CHECK` | 21 |
| `FAILED` ⇔ a failure reason is given | `CHECK` | 22 |
| **Total DR = total CR per transaction** | Deferred constraint trigger `ledger_must_balance`, checked at `COMMIT` | Part B |
| **Ledger is append-only** | `BEFORE UPDATE OR DELETE` trigger `ledger_append_only` | 24, 25 |
| Status/product changes on accounts are audited | `AFTER UPDATE` trigger writes JSONB before/after images to `audit_log` | Part C |
| Stored balances agree with the ledger | View `v_balance_audit` (detective control) | Part D |

### Why some rules need triggers

A `CHECK` constraint can only see the **one row** being written. "DR equals CR" is a rule across
**several rows**, and it is only true once *both* legs exist. If it were checked straight after the
first leg, every correct posting would fail. The trigger is therefore declared
`DEFERRABLE INITIALLY DEFERRED`, so PostgreSQL holds the check until `COMMIT`. If the legs don't
balance, the whole transaction is rolled back, header included. Part B of the test script shows this:
the one-legged `INSERT` is accepted, `COMMIT` raises the error, and afterwards the transaction header
does not exist.

### Sign convention

Balances are stored as **credits minus debits** for every account. Customer accounts (the bank's
liabilities) are therefore positive. The cash/deposit settlement GL (`9000000001`) is negative, because
it is debited every time cash comes in. Because every transaction balances, `SUM(balance)` over all
accounts is always **0.00**, which is the trial balance checked in Part D.

## 5. Normalisation

The design was taken to **Third Normal Form, and in fact BCNF**, with two documented, deliberate
redundancies (§5.5).

### 5.1 Starting point (un-normalised)

A naive "bank statement" record, as you might receive it in a spreadsheet export:

```
Statement(account_number, customer_name, bvn, phone, kyc_tier, daily_limit, state, product_name,
          interest_rate, { txn_ref, date, type, amount, dr_or_cr, counterparty_account,
                           counterparty_bank_code, counterparty_bank_name } )
```

The `{ … }` group repeats once per transaction, which is a repeating group.

### 5.2 First Normal Form

**Rule:** atomic values, no repeating groups.

- The transaction group was moved into its own relation, keyed by transaction plus account. This is
  the origin of `transactions` and `ledger_entries`.
- `customer_name` was split into `first_name` and `last_name`, so each column holds one value.
- Each customer has one phone and one email in this scope. A customer with several phones would need
  a separate `customer_phones` table, not a comma-separated list.

### 5.3 Second Normal Form

**Rule:** no non-key attribute depends on only *part* of a composite key.

After 1NF, the ledger relation had the composite key `(txn_ref, account_number)`, but:

- `date`, `type` and `amount` depend on `txn_ref` alone.
- `customer_name` and `product_name` depend on `account_number` alone.

These partial dependencies were removed. Transaction facts went to `transactions`, account facts went
to `accounts`, and `ledger_entries` keeps only what depends on **both** (DR/CR, the amount on that
leg, the balance after it). Adding the surrogate keys `txn_id` and `entry_id` came afterwards. It does
not hide a 2NF problem, because `(txn_id, account_id, entry_type)` is still declared `UNIQUE`, and every
attribute depends on that whole key.

**Beneficiaries, a case that needs care.** In `beneficiaries(customer_id, bank_code, account_number,
account_name, …)` it looks as if `account_name` depends only on `(bank_code, account_number)`, which
would be a partial dependency. It does not, because of what the column means. It stores **the name
returned by the NIP name-enquiry when this customer saved the beneficiary**. That is a snapshot, and
two customers can hold different snapshots of the same external account (for example, before and
after a name change). KoboTrust does not own other banks' account master data, so there is no table
the name could be normalised into. The full key therefore determines `account_name`, and the relation
is in 2NF.

### 5.4 Third Normal Form and BCNF

**Rule (3NF):** no non-key attribute depends on another non-key attribute (no transitive dependencies).
**BCNF:** every determinant is a candidate key.

Transitive dependencies found and removed:

| Dependency chain | Problem if left in place | Fix |
|---|---|---|
| customer_id → kyc_tier → daily_transfer_limit, max_balance | When the CBN changes Tier 1 limits, every Tier 1 customer row would need updating (update anomaly) | `kyc_tiers` table |
| account_id → product_code → product_name, interest_rate | Changing the savings rate would mean updating every savings account | `account_products` table |
| customer_id → state_code → state_name | Spelling "Federal Capital Territory" in thousands of rows | `states` table |
| txn_id → external_bank_code → bank_name | Bank renamed after a merger → inconsistent history | `banks` table |

**BCNF check.** In every relation, the only determinants are candidate keys. In `customers`, for
example, `customer_id`, `bvn`, `email` and `phone` each determine the whole row, and each is declared
`PRIMARY KEY` or `UNIQUE`.

**Considered and rejected:** `city → state_code`. This is not a real functional dependency in Nigeria,
because the same city or town name occurs in more than one state. So `city` stays on `customers` and is
not split into its own table.

### 5.5 Controlled redundancy (deliberate denormalisation)

| Redundant data | Derivable from | Why it is kept | How it is kept correct |
|---|---|---|---|
| `accounts.balance` | `SUM(CR) − SUM(DR)` over that account's ledger entries | A balance check happens on **every** transfer. Summing an account's whole history each time gets slower as the ledger grows. Reading one row stays constant-time. | Updated in the same database transaction as the ledger legs, and checked by the `v_balance_audit` view (Part D3 expects zero differences) |
| `ledger_entries.balance_after` | Running total of the ledger | Customer statements show the balance after each line. A stored snapshot avoids window functions over the full history, and it matches what the customer was shown at the time. | Written once and never updated (append-only trigger) |

Normalisation is a tool, not a goal. Here the redundancy pays for itself, and an automatic control
(the reconciliation view) catches any drift.

## 6. How to Run and Test

From this folder, with PostgreSQL 16 installed (see [SETUP.md](../SETUP.md)):

```powershell
createdb -U postgres kobotrust
psql -U postgres -d kobotrust -f 01_schema.sql
psql -U postgres -d kobotrust -f 02_seed_reference.sql
psql -U postgres -d kobotrust -f 03_seed_sample.sql
cmd /c "psql -U postgres -d kobotrust -f 04_constraint_tests.sql > evidence\04_constraint_tests_output.txt 2>&1"
```

**What a correct run looks like:**

- **Part A:** all 29 rows say `PASS`, and the summary shows `passed = 29, failed = 0`.
- **Part B:** an `ERROR: Transaction … is unbalanced: DR=500 CR=0` at `COMMIT`, then a count of `0`.
- **Part C:** one audit row (`ACTIVE` → `FROZEN`), then `audit_rows_added = 0`.
- **Part D:** the balances match the comment at the end of `03_seed_sample.sql`, `trial_balance = 0.00`, and D3/D4 return 0 rows.

## 7. Evidence Checklist

Save these to [evidence/](evidence/):

- [x] [`04_constraint_tests_output.txt`](evidence/04_constraint_tests_output.txt): full output of the test script
- [x] [`p1_er_diagram.png`](evidence/p1_er_diagram.png): the ER diagram above, rendered as an image
- [x] [`p1_database_objects.png`](evidence/p1_database_objects.png): output of [05_catalog_summary.sql](05_catalog_summary.sql), showing the 11 tables with row counts, 61 constraints, 3 triggers and the view, read from the system catalog
- [x] [`p1_constraint_tests.png`](evidence/p1_constraint_tests.png): Part A, 29/29 PASS
- [x] [`p1_deferred_commit_error.png`](evidence/p1_deferred_commit_error.png): Part B, error at COMMIT, then 0 rows (atomic rollback)
- [x] [`p1_audit_trigger.png`](evidence/p1_audit_trigger.png): Part C, freeze audited, balance-only change not audited
- [x] [`p1_trial_balance.png`](evidence/p1_trial_balance.png): Part D1–D3, balances, trial balance 0.00, no reconciliation differences

The PNGs were produced from real `psql` output captured on 2026-11-09, rendered to images with headless
Microsoft Edge. The IDs in Parts B and C (`Transaction 30`, `audit_id 2`) are higher than in a first run
because PostgreSQL identity sequences are **not** transactional. A rolled-back `INSERT` still uses up its
number, so gaps in surrogate keys are normal and must never be relied on for meaning.

## 8. Design Notes for Later Portfolios

- **No secondary indexes yet** (only the indexes created automatically for PK/UNIQUE). Portfolio 2
  adds indexes on `ledger_entries(account_id)`, `transactions(created_at)` and others, and measures
  the before/after effect with `EXPLAIN ANALYZE` on a bulk-generated data set.
- **The seed posting helper is not safe under concurrency.** Two simultaneous transfers from the same
  account could both pass a balance check. Portfolio 3 replaces it with a transfer procedure that uses
  row locking (`SELECT … FOR UPDATE`) in a consistent lock order to avoid deadlocks, and it
  demonstrates the lost-update problem it prevents.
- **KYC limits are modelled but not enforced yet.** Enforcing `daily_transfer_limit` needs a
  per-day aggregate at transfer time, so it belongs in the Portfolio 3 transfer procedure.
- **Known limits of trigger-based rules:** `TRUNCATE` bypasses row-level triggers, and a superuser
  can disable triggers. In production, the application role would get `INSERT`/`SELECT` only on
  `ledger_entries`, with no `UPDATE`, `DELETE` or `TRUNCATE` privileges.
