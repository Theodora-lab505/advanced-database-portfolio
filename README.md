# MIT 8103 Advanced Database Systems — Practical Portfolio

| | |
|---|---|
| **Student** | Ngozi-Ibeh Theodora |
| **Student ID** | 301927459 |
| **Programme** | Master of Information Technology, MIVA Open University |
| **Session** | 2026/2027, First Semester |
| **Case study** | KoboTrust Digital: a simulated Nigerian fintech / digital bank |

---

## 1. Selected Case Study

**Organisation:** KoboTrust Digital (simulated). This is a fictional, CBN-style licensed digital bank
that gives retail customers wallets, savings and current accounts, which they use through mobile, web
and USSD channels.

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
| Compliance officers | KYC tier management, audit trails, regulatory reporting |
| Finance / reconciliation | Audit stored balances against the ledger and run trial balances |

**Major data stored:** customers (with BVN and KYC tier), accounts and account products, transactions,
double-entry ledger entries, beneficiaries, partner banks, staff, and an audit log.

**Key operations supported:**

1. Open a customer account and assign a KYC tier
2. Deposit, withdraw and transfer funds (intra-bank and inter-bank)
3. Reverse failed or disputed transactions
4. Retrieve account statements and transaction history
5. Audit account balances against the ledger (reconciliation)
6. Enforce KYC limits and keep an audit trail of sensitive changes

The same case study runs through all five portfolios.

---

## 2. Repository Structure

```
advanced-database-portfolio/
├── portfolio-1-database-design/         ER diagram, schema, constraints, normalisation
├── portfolio-2-query-optimisation/      queries, EXPLAIN ANALYZE plans, indexing
├── portfolio-3-transactions-concurrency/ commit/rollback, isolation, locking, deadlocks
├── portfolio-4-nosql/                   MongoDB document model of the same bank
├── portfolio-5-distributed-cloud/       replication, sharding, consistency, deployment
├── docs/                                AI-use declaration, references, reflection notes
├── SETUP.md                             tool installation and how to run everything
└── README.md
```

| Portfolio | Topic | Marks | Status |
|---|---|---|---|
| 1 | Database Design and Modelling | 7 | Implemented and tested (29/29 constraint tests pass) |
| 2 | Query Processing and Optimisation | 7 | Implemented and measured (1M transactions; up to 5,512× faster, 44% write cost) |
| 3 | Transactions and Concurrency | 7 | Implemented and tested (two-session demos + 8-client stress test, 0 anomalies with `transfer_funds()`) |
| 4 | NoSQL and Advanced Data Models | 7 | Implemented and tested (1M-transaction migration to MongoDB; document, key-value, graph; column-family design) |
| 5 | Distributed and Cloud Database Exercise | 6 | Implemented and tested (MongoDB 3-node replica set with failover, PostgreSQL streaming replication, sharding and cloud design) |

## 3. Technology

| Purpose | Tool |
|---|---|
| Relational DBMS (Portfolios 1–3) | PostgreSQL 16 |
| NoSQL (Portfolio 4) | MongoDB 9.0 (mongosh 2.14, Database Tools) |
| Distributed/cloud (Portfolio 5) | MongoDB replica set / Atlas, PostgreSQL streaming replication |
| Diagrams | Mermaid (rendered by GitHub) |

See [SETUP.md](SETUP.md) for installation and run instructions.

## 4. Academic Integrity

AI tool use is declared in [docs/AI_USE_DECLARATION.md](docs/AI_USE_DECLARATION.md).
