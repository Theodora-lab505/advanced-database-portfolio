# MIT 8103 Advanced Database Systems — Practical Portfolio

| | |
|---|---|
| **Student** | Ngozi-Ibeh Theodora |
| **Student ID** | 301927459 |
| **Programme** | Master of Information Technology, MIVA Open University |
| **Course** | MIT 8103 Advanced Database Systems (practical portfolio, 40 marks) |
| **Session** | 2026/2027, First Semester |
| **Case study** | KoboTrust Digital: a simulated Nigerian fintech / digital bank |
| **Repository** | https://github.com/Theodora-lab505/advanced-database-portfolio (private; the assessor is added as a collaborator) |
| **Summary document** | `Ngozi-Ibeh_Theodora_301927459_Documentation` (submitted on the LMS) |

---

## Contents

1. [Results at a glance](#1-results-at-a-glance)
2. [Selected case study](#2-selected-case-study)
3. [Repository structure](#3-repository-structure)
4. [Technology and test environment](#4-technology-and-test-environment)
5. [Portfolio summaries](#5-portfolio-summaries)
6. [Design decisions that run through the portfolio](#6-design-decisions-that-run-through-the-portfolio)
7. [How to run everything](#7-how-to-run-everything)
8. [Evidence index](#8-evidence-index)
9. [Limitations and what was not done](#9-limitations-and-what-was-not-done)
10. [Development history](#10-development-history)
11. [References](#11-references)
12. [AI use declaration](#12-ai-use-declaration)
13. [Academic integrity and data](#13-academic-integrity-and-data)

---

## 1. Results at a glance

| # | Portfolio | Marks | Status | Headline result |
|---|---|---:|---|---|
| 1 | [Database Design and Modelling](portfolio-1-database-design/README.md) | 7 | Implemented and tested | 11 tables in BCNF, double-entry ledger, **29/29 constraint tests pass**, trial balance ₦0.00 |
| 2 | [Query Processing and Optimisation](portfolio-2-query-optimisation/README.md) | 7 | Implemented and measured | 1M transactions; three indexes made key queries **231× to 5,512× faster**, at a measured **44% write cost** |
| 3 | [Transactions and Concurrency](portfolio-3-transactions-concurrency/README.md) | 7 | Implemented and tested | 8-client stress test: safe `transfer_funds()` **0 deadlocks, 0 mismatches**; unsafe pattern 23 deadlocks, 7/7 accounts wrong |
| 4 | [NoSQL and Advanced Data Models](portfolio-4-nosql/README.md) | 7 | Implemented and tested | 1.05M records migrated to MongoDB with **0 rejected, 0 mismatches**; document, key-value and graph models run; column-family designed |
| 5 | [Distributed and Cloud Database Exercise](portfolio-5-distributed-cloud/README.md) | 6 | Implemented and tested | Primary killed under load: new primary in **11.5 s, no committed transfer lost**; PostgreSQL hot standby, sync commit, promotion; sharding and cloud design |

Every number in this README comes from a saved output file in an `evidence/` folder (see [§8](#8-evidence-index)).

---

## 2. Selected case study

**Organisation:** KoboTrust Digital (simulated). A fictional, CBN-style licensed digital bank that gives
retail customers wallets, savings and current accounts, used through mobile, web and USSD channels.

**Nature of the business/system:** KoboTrust holds customer money and moves it. Customers fund their
accounts by deposit, send money to other KoboTrust customers or to other Nigerian banks (NIP transfers),
and withdraw cash at POS agents. Every naira that moves must be recorded exactly once, must balance,
and must be traceable for regulators and dispute resolution.

**Users of the database:**

| User | How they use the data |
|---|---|
| Customers (through the mobile/web/USSD apps) | View balances and history, transfer funds, manage beneficiaries |
| Customer-support staff | Look up customers and transactions, handle disputes |
| Operations staff | Reverse failed or disputed transactions, freeze accounts |
| Compliance officers | KYC tier management, audit trails, regulatory reporting, anti-money-laundering checks |
| Finance / reconciliation | Audit stored balances against the ledger and run trial balances |

**Major data stored:** customers (with BVN and KYC tier), accounts and account products, transactions,
double-entry ledger entries, beneficiaries, partner banks, staff, states, and an audit log.

**Key operations supported:**

1. Open a customer account and assign a KYC tier
2. Deposit, withdraw and transfer funds (intra-bank and inter-bank) within KYC daily limits
3. Reverse failed or disputed transactions
4. Retrieve account statements and transaction history
5. Audit account balances against the ledger (reconciliation and trial balance)
6. Keep an audit trail of sensitive changes

**Why this case study suits the course:** a bank stresses every topic in the brief. Correctness of money
needs strong constraints (P1); statements and limit checks must be fast at volume (P2); many customers
move money at once (P3); profiles and app screens suit documents while the ledger does not (P4); and a
bank cannot lose data or go offline when a server fails (P5). The **same schema and data** run through
all five portfolios.

---

## 3. Repository structure

```
advanced-database-portfolio/
├── README.md                              this file: overview, results, how to run, AI declaration
├── SETUP.md                               tool installation (Git, PostgreSQL 16, MongoDB 9)
├── docs/
│   └── AI_USE_DECLARATION.md              the AI use declaration (same text as §12)
├── portfolio-1-database-design/
│   ├── 01_schema.sql                      11 tables, keys, constraints, triggers, v_balance_audit
│   ├── 02_seed_reference.sql              states, KYC tiers, banks, products, staff, GL accounts
│   ├── 03_seed_sample.sql                 6 customers, 7 accounts, 12 hand-checkable transactions
│   ├── 04_constraint_tests.sql            29 negative tests + deferred double-entry + audit tests
│   ├── 05_catalog_summary.sql             tables, constraints, triggers from the system catalog
│   └── evidence/                          test output, ER diagram, screenshots
├── portfolio-2-query-optimisation/
│   ├── 01_bulk_data.sql                   1M transactions / 1.95M ledger rows (fixed seed)
│   ├── 02_define_queries.sql              9-query workload + perf.bench() timing harness
│   ├── 03_capture_plans.sql               EXPLAIN (ANALYZE, BUFFERS) for every query
│   ├── 04_create_indexes.sql              three targeted indexes
│   ├── 05_experiments.sql                 four single-variable planner experiments
│   ├── 06_report.sql                      before/after comparison
│   ├── run_portfolio2.ps1                 rebuilds and re-measures everything (~8 min)
│   └── evidence/
├── portfolio-3-transactions-concurrency/
│   ├── 01_procedures.sql                  transfer_funds(), unsafe "naive" versions, app role, demo helpers
│   ├── 02_commit_rollback.sql             COMMIT, ROLLBACK, SAVEPOINT, idempotency
│   ├── 03_isolation_levels.sql            READ COMMITTED vs REPEATABLE READ; write skew vs SERIALIZABLE
│   ├── 04_lost_update.sql                 lost update and three fixes
│   ├── 05_locking_deadlocks.sql           lock waits, lock_timeout, deadlock and lock ordering
│   ├── 06/07_stress_*.pgbench, 08_stress_verify.sql   8-client stress test and reconciliation
│   ├── run_portfolio3.ps1                 runs every demo (~1 min)
│   └── evidence/
├── portfolio-4-nosql/
│   ├── 01_export_from_postgres.sql        relational rows → MongoDB Extended JSON (COPY)
│   ├── 02_create_collections.js           collections, $jsonSchema + $expr validators, TTL index
│   ├── 03_queries_indexes.js              workload with explain("executionStats") before/after
│   ├── 04_transactions.js                 multi-document ACID transactions, write conflicts
│   ├── 05_stress_worker.js, 06_verify.js  concurrent workers and ledger reconciliation
│   ├── 07_graph_keyvalue.js               $graphLookup (AML), key-value counter, $lookup
│   ├── 08_sample_documents.js, common.js  sample documents; shared transferFunds()
│   ├── start_replica_set.ps1, run_portfolio4.ps1      replica set start-up; full run (~3.5 min)
│   └── evidence/                          (export/ is generated and git-ignored, 675 MB)
└── portfolio-5-distributed-cloud/
    ├── 01_rs_status.js … 04_majority_loss.js          replica set status, consistency, failover, majority loss
    ├── 05_pg_primary.sql, 06_pg_standby.sql, 07_ping.pgbench   PostgreSQL replication checks and latency test
    ├── run_mongo_replication.ps1, run_pg_replication.ps1, run_portfolio5.ps1   runners (~7 min)
    └── evidence/
```

Each portfolio folder has its own **README** with the full design, results, analysis and screenshot list.

---

## 4. Technology and test environment

| Purpose | Tool |
|---|---|
| Relational DBMS (Portfolios 1–3, 5) | PostgreSQL 16.15 (default configuration), psql, pgbench, dblink |
| NoSQL DBMS (Portfolios 4–5) | MongoDB 9.0.4, mongosh 2.14.1, MongoDB Database Tools 100.20 |
| Distributed (Portfolio 5) | MongoDB 3-member replica set; PostgreSQL streaming replication (pg_basebackup) |
| Scripting | SQL, PL/pgSQL, JavaScript (mongosh), Windows PowerShell 5.1 |
| Diagrams | Mermaid (rendered by GitHub) |
| Version control | Git 2.56, private GitHub repository |

**Hardware:** Windows 11 laptop, Intel Core Ultra 7 155U, 15.5 GB RAM, SSD. All database processes listen on
`127.0.0.1` / `localhost` only.

**Measurement note:** this laptop's CPU slows down (throttles) under sustained load, which made one early
benchmark look twice as slow as it was. Benchmarks therefore run one query per fresh session after a 15 s
cooldown, and the analysis relies mainly on **hardware-independent measures**: pages (buffers) read in
PostgreSQL and documents examined in MongoDB.

---

## 5. Portfolio summaries

### Portfolio 1: Database Design and Modelling (7 marks)

**Aim:** a relational design in which money can never be created, lost or counted twice.

- **ER model and schema:** 11 tables (`states`, `kyc_tiers`, `banks`, `account_products`, `staff`, `customers`,
  `accounts`, `beneficiaries`, `transactions`, `ledger_entries`, `audit_log`), shown as a Mermaid ER diagram.
- **Keys:** surrogate identity keys; business keys (BVN, NUBAN account number, transaction reference) kept as
  `UNIQUE`. The reference doubles as an idempotency key.
- **Double-entry ledger:** every successful transaction has equal debit and credit legs. Deposits and
  withdrawals balance against internal GL accounts, so the whole bank nets to ₦0.00.
- **Rules beyond CHECK:** "debits = credits" spans several rows, so it is a `DEFERRABLE INITIALLY DEFERRED`
  constraint trigger checked at `COMMIT`. The ledger is **append-only**; mistakes are corrected with a REVERSAL.
  An audit trigger records sensitive changes.
- **Normalisation:** from an un-normalised bank statement through 1NF, 2NF and 3NF to BCNF, with two
  deliberate, controlled redundancies (`accounts.balance`, checked by `v_balance_audit`, and `balance_after`).

**Results:** all **29 negative tests** reject invalid data for the stated reason (unbalanced posting, overdraft,
invalid BVN, edits to posted ledger rows, and more); the trial balance is ₦0.00 and the balance audit shows 0
differences. → [P1 README](portfolio-1-database-design/README.md)

### Portfolio 2: Query Processing and Optimisation (7 marks)

**Aim:** find out, with measurements, which queries are slow at realistic volume, why, and what fixing them costs.

- **Data:** 50,006 customers, 74,914 accounts, 999,917 transactions and 1,952,218 ledger rows, generated with a
  fixed seed and passing every Portfolio 1 rule.
- **Method:** a 9-query workload; `EXPLAIN (ANALYZE, BUFFERS)` before and after; median of 7 timed runs; four
  single-variable planner experiments.

| Query | Before | After | Why |
|---|---:|---:|---|
| KYC daily-limit check (runs inside every transfer) | 99.2 ms, 20,128 pages | **0.018 ms, 8 pages** | Covering composite index → index-only scan (5,512×) |
| Account statement | 110.1 ms | 0.164 ms | Composite index (account, time) (671×) |
| Failed-transactions dashboard | 89.2 ms | 0.020 ms | Partial index at 2.5% of a full index's size (4,458×) |
| Daily report with `created_at::date` | 106.1 ms | 103.3 ms | The cast makes the index unusable |
| Same report as a date range | 96.7 ms | 0.418 ms | The **rewrite** was the fix (231×) |
| Monthly top outflows | 308 ms | 336 ms | No gain; forcing the index read 8× more pages — the planner was right |
| Write 10,000 ledger rows | 155.6 ms | 223.4 ms | **44% slower**: the cost of maintaining indexes |

Other findings: a six-month report used an index for 26% of the table because of physical correlation; its
sort spilled to disk at the default `work_mem` (190 → 129 ms with 64 MB). → [P2 README](portfolio-2-query-optimisation/README.md)

### Portfolio 3: Transactions and Concurrency (7 marks)

**Aim:** show what goes wrong when transactions overlap, and build a transfer that stays correct under load.

- **Method:** two real database sessions driven step by step through `dblink`, connected as the least-privilege
  role `kobotrust_app`, so every interleaving is repeatable.
- **Atomicity:** ROLLBACK and a failed step undo everything; SAVEPOINTs let a payroll batch skip one bad payment.
- **Isolation:** READ COMMITTED showed a non-repeatable read; REPEATABLE READ kept one snapshot.
- **Lost update:** ₦55,000 paid out of an account holding ₦40,000; only the ledger revealed it.
- **Write skew:** a Tier 2 customer sent ₦300,000 against a ₦200,000 daily limit from two accounts at once.
  SERIALIZABLE aborted one (40001); the production fix locks the customer row (`FOR UPDATE`).
- **Deadlock:** opposite transfers deadlocked; locking accounts in id order makes them queue instead.

**Stress test, 8 clients × 20 s:**

| | Unsafe (read, compute, write back) | `transfer_funds()` |
|---|---:|---:|
| Transfers completed | 242 | **1,654** |
| Deadlocks | 23 | **0** |
| Accounts where stored ≠ ledger | 7 of 7 | **0** |
| Trial balance | ₦671 (money created) | **₦0.00** |

The safe version was also faster, because each deadlock costs a 1-second stall. → [P3 README](portfolio-3-transactions-concurrency/README.md)

### Portfolio 4: NoSQL and Advanced Data Models (7 marks)

**Aim:** redesign KoboTrust for a document store, migrate the same data, and judge where each model fits.

- **Migration:** 11 tables → 5 collections. `COPY` export (675 MB), `mongoimport` of 999,917 transactions in
  17.2 s with **0 rejected** by validators; every count matches PostgreSQL; 74,914 accounts reconciled, **0 mismatches**.
- **Document model:** customers embed their accounts; transactions embed their debit/credit legs, so a
  `$jsonSchema` + `$expr` validator enforces double entry on **one document**. Money is `Decimal128`.
- **Queries:** account statement 999,917 → **20** documents examined with a multikey index; home screen is one
  document read instead of a three-table join.
- **Transactions:** multi-document ACID transactions need a replica set (a standalone server refused them). A
  second writer gets `WriteConflict` immediately and retries, where PostgreSQL makes it wait. 8-worker stress
  test: 874 transfers, 0 mismatches, trial balance ₦0.00.
- **Key-value:** per-customer daily-limit counter with a TTL index — atomic check-and-increment, no lock.
- **Graph:** `$graphLookup` found a planted money-laundering ring (A → B → C → A).
- **Column-family:** an Apache Cassandra design for statement history (design only).

**Recommendation:** polyglot persistence — the ledger stays in PostgreSQL; MongoDB serves profiles, KYC
documents and app read models. → [P4 README](portfolio-4-nosql/README.md)

### Portfolio 5: Distributed and Cloud Database Exercise (6 marks)

**Aim:** replication, availability, consistency, sharding and cloud deployment for the bank.

- **MongoDB replica set** (3 members, one hidden and delayed 30 s): initial sync, write concerns, read
  preferences, causal consistency.
- **Failover under load:** primary killed mid-transfer → new primary in **11.5 s**, writes resumed after 16 s
  with no client change, **0 ledger mismatches** (all writes used `w: "majority"`).
- **A trap found by accident:** a delayed member that votes turned a majority write into **29.9 s**.
- **Loss of majority:** the primary stepped down by itself, refusing writes while still serving reads (CAP:
  consistency over availability).
- **PostgreSQL streaming replication:** 728 MB base backup in 13.5 s; under 2 ms lag; read-only standby;
  synchronous commit 0.29 → 0.51 ms per commit for zero data loss; promotion to timeline 2 showed **split brain**.
- **Design:** shard-key analysis (a per-account `statement_entries` collection keeps the busiest query on one
  shard; zone sharding for data residency) and a cloud architecture with RPO/RTO targets, Nigerian data
  residency (NDPA 2023) and security controls. → [P5 README](portfolio-5-distributed-cloud/README.md)

---

## 6. Design decisions that run through the portfolio

| Decision | Where | Reason |
|---|---|---|
| Double-entry ledger, append-only | P1 → all | Money is moved, never created; every change is traceable; balances can be audited |
| Stored balance kept, but audited | P1, P3, P4, P5 | Fast reads; `v_balance_audit` / `06_verify.js` prove it equals the ledger after every experiment |
| Transaction reference as idempotency key | P1, P3, P4, P5 | A retried request after a timeout cannot post twice |
| Lock the customer row, lock accounts in id order | P3 | Prevents write skew on KYC limits and prevents deadlocks |
| Index only what the workload needs | P2, P4 | Every index slows writes; each one is tied to a measured query |
| Ledger in PostgreSQL, read models in MongoDB | P4 | Relational constraints and blocking locks are safest for money; documents suit profiles and screens |
| `w: "majority"` and synchronous commit for money | P5 | No acknowledged transfer can be lost in a failover |

---

## 7. How to run everything

**Prerequisites:** see [SETUP.md](SETUP.md). PostgreSQL 16 on `localhost:5432` with a `kobotrust` database
and the `postgres` password in `%APPDATA%\postgresql\pgpass.conf`; MongoDB 9, mongosh and Database Tools for
Portfolios 4–5.

Run in order — each portfolio builds on the previous one's data:

```powershell
# Portfolio 1: schema, data, tests
cd portfolio-1-database-design
psql -U postgres -d kobotrust -f 01_schema.sql
psql -U postgres -d kobotrust -f 02_seed_reference.sql
psql -U postgres -d kobotrust -f 03_seed_sample.sql
psql -U postgres -d kobotrust -f 04_constraint_tests.sql

# Portfolio 2: builds kobotrust_perf (1M transactions) and measures (~8 min)
cd ..\portfolio-2-query-optimisation;        .\run_portfolio2.ps1

# Portfolio 3: concurrency demos and stress test (~1 min)
cd ..\portfolio-3-transactions-concurrency;  .\run_portfolio3.ps1

# Portfolio 4: replica set, migration, queries, transactions (~3.5 min)
cd ..\portfolio-4-nosql;                     .\start_replica_set.ps1; .\run_portfolio4.ps1

# Portfolio 5: replication, failover, PostgreSQL standby (~7 min)
cd ..\portfolio-5-distributed-cloud;         .\run_portfolio5.ps1
```

Every runner rebuilds its data from scratch and overwrites its `evidence/` files, so results can be
reproduced and compared. The P4 replica set runs as a user process and must be restarted after a reboot
(`start_replica_set.ps1`). The P5 scripts add and remove the extra MongoDB members and the PostgreSQL
standby themselves, leaving the system as they found it.

---

## 8. Evidence index

| Portfolio | Text output | Screenshots |
|---|---|---|
| 1 | [04_constraint_tests_output.txt](portfolio-1-database-design/evidence/04_constraint_tests_output.txt), [05_catalog_summary_output.txt](portfolio-1-database-design/evidence/05_catalog_summary_output.txt) | ER diagram, constraint tests, deferred-commit error, audit trigger, trial balance, database objects |
| 2 | [00 environment](portfolio-2-query-optimisation/evidence/00_test_environment.txt) · [01 bulk load](portfolio-2-query-optimisation/evidence/01_bulk_load_output.txt) · [03 plans before](portfolio-2-query-optimisation/evidence/03_plans_before.txt) · [05 plans after](portfolio-2-query-optimisation/evidence/05_plans_after.txt) · [06 experiments](portfolio-2-query-optimisation/evidence/06_experiments_output.txt) · [07 comparison](portfolio-2-query-optimisation/evidence/07_comparison_report.txt) | Bulk-load integrity, Q1/Q2 plans before/after, sargability (Q4a vs Q4b), partial index, comparison |
| 3 | [02 commit/rollback](portfolio-3-transactions-concurrency/evidence/02_commit_rollback_output.txt) · [03 isolation](portfolio-3-transactions-concurrency/evidence/03_isolation_levels_output.txt) · [04 lost update](portfolio-3-transactions-concurrency/evidence/04_lost_update_output.txt) · [05 locks/deadlocks](portfolio-3-transactions-concurrency/evidence/05_locking_deadlocks_output.txt) · [06](portfolio-3-transactions-concurrency/evidence/06_stress_naive_verify.txt)/[07](portfolio-3-transactions-concurrency/evidence/07_stress_safe_verify.txt) stress | Commit/rollback, savepoints, RC vs RR, write skew, lost update, deadlock, stress test |
| 4 | [03 import](portfolio-4-nosql/evidence/03_import_output.txt) · [04 migration verify](portfolio-4-nosql/evidence/04_migration_verify.txt) · [05 queries](portfolio-4-nosql/evidence/05_queries_indexes_output.txt) · [06 transactions](portfolio-4-nosql/evidence/06_transactions_output.txt) · [07](portfolio-4-nosql/evidence/07_stress_workers.txt)/[08](portfolio-4-nosql/evidence/08_stress_verify.txt) stress · [09 graph/KV](portfolio-4-nosql/evidence/09_graph_keyvalue_output.txt) · [10 samples](portfolio-4-nosql/evidence/10_sample_documents.txt) | Document model, validators, migration, explain, transactions, stress test, graph and key-value |
| 5 | [01 grow](portfolio-5-distributed-cloud/evidence/01_replica_set_grow.txt) · [02 consistency](portfolio-5-distributed-cloud/evidence/02_consistency_output.txt) · [03 failover](portfolio-5-distributed-cloud/evidence/03_failover_writer.txt) · [03b delayed member](portfolio-5-distributed-cloud/evidence/03b_delayed_member_caveat.txt) · [04 majority loss](portfolio-5-distributed-cloud/evidence/04_majority_loss.txt) · [06 PostgreSQL](portfolio-5-distributed-cloud/evidence/06_pg_replication.txt) | Initial sync, consistency, failover under load, delayed member and majority loss, PG streaming, sync commit/promotion/split brain |

**About the screenshots:** they show the real output of the runner scripts, saved to the `.txt` files above
and rendered as terminal-style images with headless Microsoft Edge. Each image is footed with its capture
time, machine name and student name.

---

## 9. Limitations and what was not done

- **Sharding was not run hands-on.** The MongoDB router `mongos` was not part of the installed package, and an
  unsigned copy extracted from the archive was blocked by Windows, so I chose to keep sharding as a design (P5 §4).
- **Cassandra** (column-family) is a design only; it was not installed (P4 §6.3).
- **Single machine:** all replicas run on one laptop, so real network latency between zones (1–2 ms per round
  trip) is missing from the synchronous-commit figures.
- **Throughput varies** between runs because of CPU throttling; correctness results (0 mismatches, ₦0.00)
  never varied.
- **Model gaps:** the KYC tier's `max_balance` cap is modelled but not enforced, and transfers between a
  customer's own accounts count towards the daily limit.
- **No cloud account was used:** the cloud deployment (P5 §5) is an architecture design, not a live deployment.

---

## 10. Development history

The work was committed in stages, each portfolio being run and its evidence saved before the next began:

| Stage | Commits |
|---|---|
| Setup | Repository structure, case study, setup guide |
| P1 | Schema → reference data → constraint tests → ER diagram and normalisation → screenshots |
| P2 | Bulk data → workload and harness → indexes and experiments → evidence → analysis |
| P3 | `transfer_funds()` → demos → stress test → evidence → write-up |
| P4 | MongoDB install → export → collections and validators → queries and transactions → stress/graph/KV → evidence → analysis |
| P5 | Replica set → PostgreSQL replication → evidence → sharding and cloud design |

See `git log` for the full history.

---

## 11. References

1. Elmasri, R. and Navathe, S.B. (2016) *Fundamentals of Database Systems*. 7th edn. Pearson.
2. Kleppmann, M. (2017) *Designing Data-Intensive Applications*. O'Reilly Media.
3. PostgreSQL Global Development Group (2026) *PostgreSQL 16 Documentation*. https://www.postgresql.org/docs/16/
4. MongoDB, Inc. (2026) *MongoDB Manual*. https://www.mongodb.com/docs/manual/
5. Federal Republic of Nigeria (2023) *Nigeria Data Protection Act, 2023*.

---

## 12. AI use declaration

### 12.1 Tool used

Claude (Anthropic), used through the Claude Code extension in Visual Studio Code.

### 12.2 What the AI tool was used for

- Installing and configuring the tools: PostgreSQL 16, MongoDB 9 (server, mongosh, Database Tools) and Git, and
  setting up the private GitHub repository.
- Drafting the SQL, PL/pgSQL and JavaScript scripts: schemas, seed and bulk data, constraint tests, the
  benchmark harness, `transfer_funds()`, the concurrency demonstrations, the MongoDB collections, validators,
  transactions and replication tests.
- Drafting the PowerShell runner scripts, which rebuild each portfolio and capture its output.
- Running the scripts on my laptop and capturing the evidence files and screenshots.
- Drafting the README write-ups and the LMS summary document.
- Diagnosing problems found during the runs (for example the CPU-throttled benchmark, the slow cursor export,
  the delayed voting member, and several script bugs).

**My own contribution:** choosing the case study; directing the work and making the decisions at each step
(for example, keeping sharding design-only rather than running an unsigned binary); reviewing the scripts,
outputs and write-ups; and the individual technical reflection in the summary document, which is written by me.

### 12.3 How the output was reviewed, tested and verified

**Checks built into the work.** No result was accepted on the AI's word; every claim comes from a real run:

- **Automated tests:** the 29 P1 constraint tests must each be rejected for the stated reason.
- **Reconciliation after every experiment:** stored balances compared with the ledger (`v_balance_audit` in
  PostgreSQL, `06_verify.js` in MongoDB) — 0 mismatches and a ₦0.00 trial balance after the bulk load,
  stress tests, migration and failover.
- **Measured, not estimated:** every performance figure comes from `EXPLAIN (ANALYZE, BUFFERS)`,
  `explain("executionStats")` or pgbench output saved in `evidence/`.
- **Data integrity:** the slow and fast exports produced identical md5 checksums.
- **Reproducibility:** each runner rebuilds its portfolio from scratch so results can be re-checked.
- **AI errors that running exposed and were corrected:** a README claim that did not match the evidence
  (corrected to the measured value), an operator-precedence bug in a SQL test (`IS NOT TRUE`), a wrong pgbench
  argument, and a PowerShell function that called itself.

---

## 13. Academic integrity and data

- All data is **synthetic**, generated by the scripts with a fixed random seed. No real customer data, BVNs,
  phone numbers or account numbers were used.
- No passwords are stored in this repository. The PostgreSQL password is read from the local `pgpass.conf`, and
  the application role gets a new random password on each P3 run.
- AI tool use is declared in full in [§12](#12-ai-use-declaration) and [docs/AI_USE_DECLARATION.md](docs/AI_USE_DECLARATION.md).
