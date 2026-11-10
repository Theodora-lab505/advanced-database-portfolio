# Portfolio 4: NoSQL and Advanced Data Models

**Case study:** KoboTrust Digital, with the **same data** as Portfolios 1–3, migrated from PostgreSQL
**NoSQL DBMS:** MongoDB 9.0.4 (document store), single-member replica set `kobotrust-rs` on `127.0.0.1:27018`
**Data:** 50,006 customers · 74,914 accounts · 999,917 transactions · 1,952,218 ledger legs

This portfolio redesigns the KoboTrust database for a document store, migrates the Portfolio 2 data
set into it, and tests it with the same workload as before. It shows four NoSQL data models in use and
ends with a judgement on where each one suits a bank and where it does not.

| File | Purpose |
|---|---|
| [01_export_from_postgres.sql](01_export_from_postgres.sql) | Reshapes the relational rows into documents (Extended JSON) with `COPY` |
| [02_create_collections.js](02_create_collections.js) | Collections with `$jsonSchema` + `$expr` validators, and the TTL index |
| [03_queries_indexes.js](03_queries_indexes.js) | The Portfolio 2 workload with `explain("executionStats")`, before and after indexes; storage sizes |
| [04_transactions.js](04_transactions.js) | Multi-document ACID transactions, aborts, idempotency, write conflicts, validators |
| [05_stress_worker.js](05_stress_worker.js) | One concurrent transfer worker (the runner starts 8) |
| [06_verify.js](06_verify.js) | Ledger reconciliation (the MongoDB equivalent of `v_balance_audit`) |
| [07_graph_keyvalue.js](07_graph_keyvalue.js) | Graph traversal (`$graphLookup`), key-value access, aggregation with `$lookup` |
| [08_sample_documents.js](08_sample_documents.js) | Prints sample documents |
| [common.js](common.js) | Shared helpers, including **`transferFunds()`** |
| [start_replica_set.ps1](start_replica_set.ps1), [run_portfolio4.ps1](run_portfolio4.ps1) | Start the replica set; run everything (about 3.5 minutes) |

---

## 1. Data models covered

| Model | Where it is used in KoboTrust | Implemented with |
|---|---|---|
| **Document** | Customer profile with its accounts and beneficiaries; one transaction with its ledger legs | `customers`, `transactions` collections (§2) |
| **Key-value** | Per-customer daily KYC usage counter, looked up by a single key | `kyc_usage` collection, `_id = "<customer_id>:<day>"`, TTL index (§6.1) |
| **Graph** | Following money between accounts for anti-money-laundering (AML) checks | `$graphLookup` over the transfer edges (§6.2) |
| **Column-family** | High-volume statement history | Designed for Apache Cassandra, not implemented (§6.3) |

## 2. The document model

### 2.1 From 11 tables to 5 collections

| Relational (Portfolio 1) | Document (MongoDB) | Decision |
|---|---|---|
| `customers` + `states` | `customers` | State name **embedded**: it is tiny and almost never changes |
| `accounts` + `account_products` | `customers.accounts[]` | **Embedded**: an account is only ever used through its customer, and the list is **bounded** (validator `maxItems: 10`) |
| `beneficiaries` + `banks` | `customers.beneficiaries[]` | **Embedded**: only ever read with the customer |
| `transactions` + `ledger_entries` | `transactions` with `legs[]` | Legs **embedded**: a transaction always has exactly its own legs, so the double entry is written **in one document, atomically** |
| `staff`, `banks` (for transfers) | embedded snapshots in the transaction | Who approved a reversal is recorded **as it was at that moment** |
| `kyc_tiers` | `kyc_tiers` | **Referenced**: limits change by regulation, and 3 documents are read on every transfer |
| GL accounts | `gl_accounts` | Separate: GL accounts have no customer |
| — | `kyc_usage` | New key-value collection (§6.1) |
| `audit_log` | not migrated | The change-stream / oplog is MongoDB's equivalent (Portfolio 5) |

**Why transactions are *not* embedded in the customer document.** A customer's transaction history
grows without limit, while a MongoDB document has a hard **16 MB maximum** and is rewritten whenever it
changes. The rule I followed is to **embed what is bounded and read together, and reference what grows
or is shared.** In this data set an account has on average 20 ledger entries (at most 43) over about
two years. But a business account making 3,000 transfers a month, at about 500 bytes per embedded entry
(1.5 MB a month), would reach the 16 MB limit in under a year.

**The reference became the `_id`.** In PostgreSQL the transaction had a surrogate key *and* a `UNIQUE`
reference. Here the business reference *is* the primary key. That makes idempotency automatic, because
a retried insert with the same reference fails on `_id`, and it saves an index.

### 2.2 What the documents look like

```js
// customers (abridged): one read returns the customer, every account and balance
{ _id: 5, bvn: "22200000005", name: { first: "Ngozi", last: "Eze" },
  contact: { email: "...", phone: "+2348030000005" }, kyc_tier: 3,
  address: { line: "22 Aba Road", city: "Port Harcourt", state: { code: "RI", name: "Rivers" } },
  accounts: [ { account_number: "3010000006", product: { code: "WAL01", class: "WALLET", ... },
                balance: NumberDecimal("199764.00"), status: "ACTIVE", ... },
              { account_number: "3010000005", product: { code: "SAV01", class: "SAVINGS", ... }, ... } ] }

// transactions: the event and its double-entry legs in ONE document
{ _id: "TRF-20261006-0001", pg_txn_id: 7, type: "TRANSFER", status: "SUCCESS",
  amount: NumberDecimal("50000.00"), channel: "MOBILE",
  from_account: "3010000002", to_account: "9000000002",
  external: { bank: { code: "058", name: "Guaranty Trust Bank" }, account_number: "0123456789" },
  legs: [ { account_number: "3010000002", customer_id: 2, entry: "DR", amount: ..., balance_after: ... },
          { account_number: "9000000002",                 entry: "CR", amount: ..., balance_after: ... } ] }
```

Full examples: [10_sample_documents.txt](evidence/10_sample_documents.txt) and [p4_document_model.png](evidence/p4_document_model.png).

**Money is `Decimal128`, never a JavaScript number.** Binary floating point cannot represent 0.10
exactly. The validator rejects an amount stored as a double (test T6).

### 2.3 Schema-flexible, not schema-less

The validators in [02_create_collections.js](02_create_collections.js) enforce the Portfolio 1 rules on
every insert and update:

| Portfolio 1 rule (PostgreSQL) | MongoDB validator |
|---|---|
| `CHECK` BVN 11 digits, phone `+234…`, NUBAN 10 digits | `$jsonSchema` `pattern` |
| `NOT NULL`, data types, `CHECK (... IN (...))` | `required`, `bsonType`, `enum` |
| `chk_no_overdraft` | `$expr: $allElementsTrue(accounts.balance >= 0)` |
| `chk_failure_reason` (FAILED ⇔ reason) | `$expr` |
| **DR = CR per transaction**: a *deferred constraint trigger* over several rows | **`$expr` on one document**: the legs are embedded, so a plain validator can check it |
| `UNIQUE` (bvn, phone, email, account number, reference) | unique indexes; `_id` for the reference |
| Foreign keys | **No equivalent.** The application (`transferFunds`) must check that accounts exist |

The last row is the biggest trade-off: MongoDB has no referential integrity between collections.

## 3. Migration from PostgreSQL

| Step | Result |
|---|---|
| Export (`COPY` of `json_build_object`, one document per line) | 4 files, 675 MB |
| `mongoimport`, 4 insertion workers | 50,006 customers in 1.0 s; **999,917 transactions in 17.2 s; 0 rejected by the validators** |
| Reconciliation ([04_migration_verify.txt](evidence/04_migration_verify.txt)) | Every count equals PostgreSQL. **74,914 accounts checked, 0 mismatches, trial balance ₦0.00** |

### 3.1 A finding: why the first export took 227 minutes

The first version exported with `SELECT` and psql's `FETCH_COUNT` setting, so that the 636 MB result
would not have to fit in memory. It took **227 minutes**. `FETCH_COUNT` makes psql read through a
**cursor**, and PostgreSQL plans cursor queries for a fast *first* row (`cursor_tuple_fraction = 0.1`,
"expect to fetch only 10%"), not for the shortest *total* time. Comparing the two plans with
`EXPLAIN DECLARE … CURSOR` showed different join strategies. Rewritten as `COPY (…) TO STDOUT`, which
streams the result with a normal plan, the export took **107 seconds** and produced a **byte-identical
file** (checked with `md5sum`). One caveat: `COPY`'s text format escapes backslashes, so I checked that
the data contains none.

## 4. Transactions

### 4.1 Replica set required

Multi-document transactions are recorded in the replica set's operation log (oplog). The MongoDB
Windows service on port 27017 is a standalone server, and test T0 shows it **refusing** a transaction.
So [start_replica_set.ps1](start_replica_set.ps1) runs a separate `mongod --replSet kobotrust-rs` as a
user process, without admin rights. Portfolio 5 grows it to three members.

### 4.2 `transferFunds()` ([common.js](common.js))

Each transfer is one `session.withTransaction()` with `readConcern: snapshot` and `writeConcern: majority`:

1. **Idempotency:** the reference is the `_id`, so a retry returns `DUPLICATE`.
2. **KYC limit:** an atomic *conditional* `$inc` on the key-value counter. It matches only if
   `sent + amount <= limit`.
3. **Debit:** `findOneAndUpdate` that matches only if the account is `ACTIVE` **and** `balance >= amount`,
   so there is no read-then-write gap and no lost update.
4. **Credit:** `findOneAndUpdate`, which matches only if the account is `ACTIVE`.
5. **Insert** the transaction document with both legs and the `balance_after` values returned by steps 3–4.

Any business failure throws, the whole transaction aborts, and a `FAILED` document is then written.
Unlike the PostgreSQL schema, **the failed document keeps who tried to send to whom** (`from_account`,
`to_account`). The relational design from Portfolio 1 stores a failed transfer with no ledger legs and
therefore no record of the source account. That is a gap found by redesigning the model.

### 4.3 Results ([06_transactions_output.txt](evidence/06_transactions_output.txt))

| Test | Result |
|---|---|
| **T0** Standalone server | Transaction refused. Replica set primary used instead |
| **T1** Commit | Fatima → Adaeze ₦10,000. Both balances change; one document with DR and CR legs |
| **T2** Business failures | Limit exceeded, insufficient funds and unknown account are each **aborted, then recorded `FAILED`** with no legs. Ibrahim's KYC counter had been incremented inside the transaction; the abort rolled back the increment **and** the upsert, so his counter document does not exist |
| **T3** Idempotency | The retry returns `DUPLICATE`; Tunde is debited once |
| **T4** Abort and isolation | Inside the transaction Fatima's balance is ₦1,415,000; **another client sees ₦2,415,000** (no dirty read); after `abortTransaction()` it is ₦2,415,000 |
| **T5** Concurrent writers | The second transaction to touch Emeka's document gets **`WriteConflict` (code 112) after 6 ms**, labelled **`TransientTransactionError`**. After A commits, B's retry succeeds: ₦350,000 − 100 − 200 = ₦349,700 |
| **T6** Validators | Unbalanced legs, FAILED without a reason, an amount stored as a double, a balance of −1, and a non-+234 phone number are all rejected (code 121, with the failing rule named). A duplicate account number is rejected by the unique index (11000) |

### 4.4 PostgreSQL locks vs MongoDB write conflicts

| | PostgreSQL (Portfolio 3) | MongoDB (this portfolio) |
|---|---|---|
| Second writer to the same row/document | **Waits** for the lock | **Fails immediately** (`WriteConflict`) |
| Who retries | Nobody needs to; the waiter continues | The client retries the **whole** transaction (`withTransaction` does it automatically) |
| Deadlocks | Possible; prevented by lock order | Not possible: nothing waits |
| Cost under heavy contention | Waiting time | **Repeated work** |

### 4.5 Stress test: 8 concurrent workers, 20 s ([07](evidence/07_stress_workers.txt), [08](evidence/08_stress_verify.txt))

The same workload as the Portfolio 3 `pgbench` test: random transfers between the six funded sample
accounts, from 8 concurrent clients.

| | PostgreSQL `transfer_funds()` (P3) | MongoDB `transferFunds()` |
|---|---:|---:|
| Transfers completed | 1,654 | 874 |
| Attempts needed | 1,654 (no retries) | **2,704** (465 transfers retried, 53%) |
| Deadlocks / errors | 0 / 0 | 0 / 0 |
| Accounts where stored ≠ ledger | **0** | **0** |
| Trial balance | ₦0.00 | **₦0.00** |
| KYC counter = ledger total sent, per customer | n/a | **exact for all 5 senders** |

**Both are correct under concurrency.** With 8 clients fighting over 6 accounts, MongoDB's optimistic
approach redoes about 3 attempts per transfer, while PostgreSQL's waiting approach never repeats work.
With realistic traffic spread over 75,000 accounts, conflicts would be rare and the difference would
largely disappear. Throughput varied between runs on this laptop (an earlier run: 1,423 transfers,
71 per second), for the CPU-throttling reason found in Portfolio 2. The correctness results never varied.

## 5. Queries and indexes ([05_queries_indexes_output.txt](evidence/05_queries_indexes_output.txt))

The same business questions as Portfolio 2, measured with `explain("executionStats")`. The documents
examined are the hardware-independent measure; the times come from the final run.

| Query | Docs examined before → after | Time before → after | Winning plan after |
|---|---:|---:|---|
| M1 Home screen (customer + all accounts) | 50,006 → **1** | 112 → 3 ms | `EXPRESS_IXSCAN[ux_account_number]` |
| M2 Statement, latest 20 (P2 Q1) | 999,917 → **20** | 3,147 → 5 ms | `LIMIT ← FETCH ← IXSCAN[ix_legs_account_time]` |
| M3 Lookup by reference (P2 Q3) | 1 → 1 | 3 → 3 ms | `EXPRESS_IXSCAN[_id_]` |
| M4 Daily channel report (P2 Q4b) | 999,917 → **1,393** | 1,746 → 13 ms | `GROUP ← FETCH ← IXSCAN[ix_created_at]` |
| M5 Failed dashboard (P2 Q6) | 999,917 → **50** | 1,611 → 7 ms | `IXSCAN[ix_failed_recent]` (partial) |
| M6 Customer by phone | 50,006 → 1 | 61 → 3 ms | `EXPRESS_IXSCAN[ux_phone]` |

**Multikey index:** `{ "legs.account_number": 1, created_at: -1 }` indexes **each leg** of each
transaction (an array field). One index entry per leg lets M2 find a single account's 20 newest
entries by reading exactly 20 keys and 20 documents, already in date order, so there is no sort stage.
This is the same equality-then-range design as `ix_ledger_account_time` in Portfolio 2.

**M1 is the clearest win for the document model.** In PostgreSQL the home screen needs `customers`,
`accounts` and `account_products` joined. Here it is **one document read**.

**Storage:** MongoDB uses 122 MB on disk for the transactions plus 94 MB of indexes, and 7 + 5 MB for
the customers: about 230 MB in total, against about 530 MB for the equivalent PostgreSQL tables. But the *uncompressed* documents are
**492 MB**, because every document repeats its field names. The saving comes from WiredTiger's
compression, not from the model. Building the indexes took 2.7–14 s each on 1 M documents.

## 6. Other NoSQL models

### 6.1 Key-value: the KYC daily counter ([09_graph_keyvalue_output.txt](evidence/09_graph_keyvalue_output.txt))

- `_id = "74:2026-11-10"` → `{ sent: 45000.00, expires_at: … }`. A read is one primary-key lookup
  (`EXPRESS_IXSCAN[_id_]`), and a **TTL index** deletes old counters automatically.
- **K2:** `updateOne({ _id, $expr: { sent + amount <= limit } }, { $inc: { sent: amount } })` accepted
  30,000 and 15,000 and **refused 10,000** (the total would be 55,000, over the 50,000 limit). The check
  and the increment are one atomic operation on one document, **so two concurrent requests cannot both
  pass**. That is the write-skew problem from Portfolio 3 (I3a), solved by data layout instead of a lock.
- In production this counter would usually live in **Redis**: in memory, with `INCRBY` and `EXPIRE`.

### 6.2 Graph: following the money (AML)

The transfers form a graph: accounts are nodes and transfers are directed edges. G1 plants a
**round-tripping ring** (A → B → C → A within minutes, plus a small B → D distraction). A `$graphLookup`
from A, using `ix_from_account_time` on `connectToField`, returned the full path **in 12 ms** and
raised `ALERT: funds that left 4000000101 came back to 4000000101 after 3 hops`.

G3 runs the same traversal on August's history: the busiest sender reached 5 accounts, then 1, then 0.
The randomly generated data has about 0.4 transfers per account per month, so the graph is sparse,
which is very different from the dense ring a real fraud check looks for.

**Suitability:** `$graphLookup` is fine for a few hops from a known starting account. Detecting
*arbitrary* rings across 75,000 accounts, or scoring paths by amount and time, is what a dedicated graph
database (for example Neo4j, using the Cypher query language) is built for:
`MATCH p = (a:Account)-[:SENT*3..5]->(a) RETURN p`.

### 6.3 Column-family: statement history in Apache Cassandra (design only)

Statement reads (Q1/M2) are the highest-volume query and only ever ask for "one account, newest first".
A column-family store models exactly that access pattern:

```sql
CREATE TABLE kobotrust.statement_by_account (
    account_number text,
    month          text,          -- '2026-08': bounds each partition's size
    created_at     timestamp,
    reference      text,
    entry          text,          -- 'DR' / 'CR'
    amount         decimal,
    balance_after  decimal,
    counterparty   text,
    PRIMARY KEY ((account_number, month), created_at, reference)
) WITH CLUSTERING ORDER BY (created_at DESC, reference ASC);
```

- The partition key `(account_number, month)` places one account-month on one node, already sorted
  newest first, so a statement page is one sequential read.
- Writes are append-only, which matches the ledger, and Cassandra spreads them over many nodes, so it
  scales out cheaply.
- **Trade-off:** there are no multi-row ACID transactions and no joins, and a table is designed for one
  query. A second question, such as all transfers on a given day, needs a second table with the same
  data written twice. Cassandra fits a *read-model copy* of the ledger, not the system of record.

## 7. Suitability: where each model fits KoboTrust

| Requirement | PostgreSQL (relational) | MongoDB (document) |
|---|---|---|
| Money moves exactly once; ledger balances | ✔ ACID by default, FKs, deferred constraints | ✔ with transactions **on a replica set**, plus validators; no FKs |
| Concurrency | Locks; waits; deadlocks possible (handled by lock order) | Optimistic; conflicts are retried; many retries on hot accounts |
| Varied data (KYC documents, device fingerprints, product terms) | Needs new columns/tables or `JSONB` | ✔ natural: each document can differ, validators keep the core fixed |
| Mobile home screen | 3-table join | ✔ one document read |
| Ad-hoc regulatory reporting across entities | ✔ SQL joins, mature tooling | `$lookup` works (A1: 6 s for August by state) but it is not the model's strength |
| Horizontal scale-out | Harder (sharding is external) | ✔ built-in sharding (Portfolio 5) |

**Recommendation for KoboTrust: polyglot persistence.**

- The **ledger and balances stay in PostgreSQL**, the system of record, because foreign keys, deferred
  constraints and blocking locks are the safest tools for money.
- **MongoDB** serves the **customer profile and KYC documents** and the **app's read model**, such as the
  home screen and statements, kept up to date from the ledger.
- **Redis** holds rate limits and counters.
- A **graph database** supports AML investigations.
- **Cassandra** could later hold years of statement history for a much larger bank.

## 8. How to run

```powershell
.\run_portfolio4.ps1             # about 3.5 min; -Reexport regenerates export\ from kobotrust_perf (+2 min)
```

The runner needs `kobotrust_perf` from Portfolio 2. It starts the replica set if it is not running,
recreates the `kobotrust` database in MongoDB, imports, verifies and runs every test. The `export\`
folder (675 MB) is git-ignored and regenerated on demand.

| Screenshot | Shows |
|---|---|
| [p4_document_model.png](evidence/p4_document_model.png) | A customer document and a transaction document |
| [p4_migration_import_verify.png](evidence/p4_migration_import_verify.png) | Import counts, 0 rejected, full reconciliation |
| [p4_queries_indexes_explain.png](evidence/p4_queries_indexes_explain.png) | Explain output before/after, index builds, storage |
| [p4_transactions_acid.png](evidence/p4_transactions_acid.png) | T0–T5: replica set requirement, commit, aborts, idempotency, isolation, WriteConflict |
| [p4_validators.png](evidence/p4_validators.png) | T6: each invalid document rejected and why |
| [p4_stress_test.png](evidence/p4_stress_test.png) | 8 workers, retries, reconciliation, KYC counters vs ledger |
| [p4_graph_keyvalue_analytics.png](evidence/p4_graph_keyvalue_analytics.png) | AML ring detection, key-value counter, `$lookup` aggregation |

The screenshots are real output from `run_portfolio4.ps1`, rendered as images with headless Microsoft Edge.
