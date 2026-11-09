# Portfolio 2: Query Processing and Optimisation

**Case study:** KoboTrust Digital (same schema as [Portfolio 1](../portfolio-1-database-design/README.md))
**DBMS:** PostgreSQL 16.15, default configuration · **Database:** `kobotrust_perf`

The goal was to find out, with measurements, which KoboTrust queries are slow at a realistic data
volume, why the planner runs them the way it does, and which indexes or rewrites fix them. I also
measured what those fixes cost.

| File | Purpose |
|---|---|
| [01_bulk_data.sql](01_bulk_data.sql) | Generates 1 million transactions (1.95 million ledger rows) that obey every Portfolio 1 constraint |
| [02_define_queries.sql](02_define_queries.sql) | The 9-query workload, stored once in `perf.queries`, and the `perf.bench()` timing function |
| [03_capture_plans.sql](03_capture_plans.sql) | `EXPLAIN (ANALYZE, BUFFERS)` for every query |
| [04_create_indexes.sql](04_create_indexes.sql) | The three indexes, each tied to a query |
| [05_experiments.sql](05_experiments.sql) | Four single-variable planner experiments |
| [06_report.sql](06_report.sql) | Before/after comparison |
| [run_portfolio2.ps1](run_portfolio2.ps1) | Runs everything from scratch in about 8 minutes, writing all output to [evidence/](evidence/) |

---

## 1. Test Data

A database with 12 transactions answers every query in under a millisecond, with or without indexes,
so the Portfolio 1 sample data cannot show anything about performance. `01_bulk_data.sql` adds a
realistic history:

| Table | Rows | Size on disk (incl. indexes) |
|---|---:|---:|
| customers | 50,006 | 15 MB |
| accounts | 74,914 | 23 MB |
| transactions | 999,917 | 217 MB |
| ledger_entries | 1,952,218 | 275 MB |

The mix is 65% transfers, 21% deposits, 11% POS withdrawals and 2.4% failed transactions, spread
from January 2024 to September 2026. Lagos holds about 35% of customers.

**How the load keeps the data valid:**

- `setseed()` fixes the random generator, so every run produces **identical data** and the before/after numbers are repeatable.
- Each account opens with a deposit large enough that no account can be overdrawn. The `chk_no_overdraft` constraint still checks every row.
- `balance_after` is calculated as a running total with a window function: `SUM(...) OVER (PARTITION BY account_id ORDER BY txn_id)`.
- The per-row DR=CR trigger would fire 1.95 million times, so it is **disabled inside the load transaction only**. The same rule is then checked with one set-based query before `COMMIT`, and any imbalance rolls back the whole load. The output shows `Double-entry check passed`, trial balance `0.00`, 0 balance mismatches and 0 overdrawn accounts ([01_bulk_load_output.txt](evidence/01_bulk_load_output.txt)).
- Inserting the 1.95 million ledger rows took about 90 s. Most of that time went on maintaining the `uq_entry` unique index and checking two foreign keys **for each row**. That is a first sign of the write cost measured in §6.

## 2. The Workload

Each query comes from a real KoboTrust operation, and the SQL is in [02_define_queries.sql](02_define_queries.sql).

| ID | Query | Who runs it, and how often |
|---|---|---|
| Q1 | Account statement: latest 20 ledger entries for one account | Mobile app history screen, every app open |
| Q2 | Total sent today by one account (DR legs, one day) | **Inside every transfer**, as the KYC daily-limit check |
| Q3 | Find a transaction by its reference | Support/dispute desk. This is the control: Portfolio 1 already indexed it |
| Q4a | Daily report by channel, filtered with `created_at::date = '2026-06-15'` | Operations, end of day |
| Q4b | The same report, filtered with a half-open range `>= '2026-06-15' AND < '2026-06-16'` | Rewrite of Q4a |
| Q5 | Monthly volume for six months (about 26% of all transactions) | Management/regulatory reporting |
| Q6 | Latest 50 failed transactions in September | Operations/fraud dashboard, every minute |
| Q7 | Top 10 accounts by money sent in August (4-table join and aggregate) | Compliance review |
| W1 | Insert 5,000 transfers (10,000 ledger rows), then roll back | Measures the write path |

## 3. Baseline: How the Planner Runs Them Without Help

Full plans: [03_plans_before.txt](evidence/03_plans_before.txt).

The only indexes are the ones Portfolio 1's primary keys and `UNIQUE` constraints created
automatically. Every query except Q3 therefore reads a whole table:

- **Q1 and Q2** each scan all 1.95 million ledger rows (about 20,000 pages, 160 MB) to find **31 rows
  for one account**. The plan reports `Rows Removed by Filter: 650739` per worker. PostgreSQL ran a
  **Parallel Seq Scan** with 2 workers, so the 100 ms is already split across three CPU cores.
- **Q4 to Q6** scan all 1 million transactions. For Q4 the result is 1,393 rows, or 0.14% of the table.
- **Q3 takes 0.008 ms**, because it uses `transactions_reference_key`, the B-tree that the `UNIQUE`
  constraint on `reference` created. This control shows the gap an index makes, before any tuning:
  about 12,000 times faster than the full scans.

## 4. The Indexes

[04_create_indexes.sql](04_create_indexes.sql):

| Index | Definition | For | Why this design |
|---|---|---|---|
| **I1** `ix_ledger_account_time` | `ledger_entries (account_id, created_at) INCLUDE (entry_type, amount)` | Q1, Q2 | **Equality column first, range column second.** That way all of one account's entries sit together in the B-tree, already sorted by time. `INCLUDE` stores `entry_type` and `amount` in the leaf pages, so Q2 never needs to read the table (an index-only scan). It also gives the `account_id` foreign key the index PostgreSQL does not create automatically. |
| **I2** `ix_txn_created_at` | `transactions (created_at)` | Q4b, Q7 | Date-range reports are the most common reporting pattern. |
| **I3** `ix_txn_failed_created_at` | `transactions (created_at) WHERE status = 'FAILED'` | Q6 | A **partial index**: it stores only the 2.4% of rows that are failed. It is **544 kB, compared with 22 MB** for I2 on the same column. |

**Rejected:** an expression index to rescue Q4a, `CREATE INDEX ON transactions ((created_at::date))`.
PostgreSQL refuses it with `ERROR: functions in index expression must be marked IMMUTABLE`, and the
error is shown in [04_create_indexes_output.txt](evidence/04_create_indexes_output.txt). Converting a
`timestamptz` to a `date` depends on the session's `TimeZone` setting: the same instant is 15 June in
Lagos but may be 16 June in Tokyo. The value is therefore not fixed, and an index on it could give
wrong answers. The correct fix is to change the query (Q4b), not to add an index.

## 5. Results

### 5.1 Method, and a problem found in the measurement itself

`perf.bench()` runs each query once as a warm-up, then 7 more times. It uses
`EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON)` and records:

- the **median** execution time;
- the **best** (fastest) time;
- the **buffers**, meaning the 8 KB pages touched;
- the access paths the planner chose.

Each run happens inside a sub-transaction that is always rolled back, so W1's inserts never persist.
Plan capture and benchmarking read the SQL from the same `perf.queries` table, so the before and after
runs execute exactly the same text.

**The first benchmark gave Q5 a median of 702 ms. A one-off `EXPLAIN ANALYZE` of the same query gave
292 ms.** I narrowed down the cause one variable at a time:

| Hypothesis | Test | Result |
|---|---|---|
| Parallel query disabled inside PL/pgSQL | Ran Q5 once inside a `DO` block | 297 ms, so this is not the cause |
| Sorting spilling to disk (`external merge`) | Repeated with `work_mem = 64MB`, giving an in-memory quicksort | Still slowed down after a few runs, so this is not the cause |
| Something specific to the session | Benchmarked Q5 several times in one session | Fast (about 290 ms) for about 8 runs, then about 630 ms for the rest of the session |
| **The CPU itself** | A pure-CPU loop (`sum(generate_series(1,3e6))`), 20 times, touching no tables | **586 ms rising to about 800 to 970 ms**. The hardware slows down under sustained load |

The test machine is an HP ProBook 440 G11 with an **Intel Core Ultra 7 155U**. This is a 15-watt laptop
chip with a short turbo budget and a mix of performance and efficiency cores. After a few seconds of
continuous load, Windows lowers the clock speed or moves the work onto a slower core.

The runner now benchmarks each query in a **fresh session after a 15-second cooling pause**, and the
report shows the best time as well as the median. **Buffers are the most reliable measure, because they
count pages read and do not depend on CPU speed.** With these changes, best and median agree within
about 5% for every query ([00_test_environment.txt](evidence/00_test_environment.txt)).

### 5.2 Before and after

From [07_comparison_report.txt](evidence/07_comparison_report.txt). Plans after:
[05_plans_after.txt](evidence/05_plans_after.txt).

| Query | Before (ms) | After (ms) | Speed-up | Pages before | Pages after | Access path after |
|---|---:|---:|---:|---:|---:|---|
| Q1 statement | 110.1 | 0.164 | **671×** | 20,376 | 162 | Bitmap Index Scan on I1 |
| Q2 KYC limit check | 99.2 | 0.018 | **5,512×** | 20,128 | **8** | **Index Only Scan** on I1 |
| Q3 lookup by reference | 0.008 | 0.008 | 1× | 4 | 4 | Unchanged (control) |
| Q4a daily report, `::date` | 106.1 | 103.3 | **1×** | 16,081 | 16,521 | **Still a Seq Scan** |
| Q4b daily report, range | 96.7 | 0.418 | **231×** | 16,081 | 31 | Index Scan on I2 |
| Q5 six-month report | 273.7 | 184.7 | 1.5× | 16,007 | 4,973 | Index Scan on I2 |
| Q6 failed dashboard | 89.2 | 0.020 | **4,458×** | 16,081 | 33 | Index Scan on I3 (partial) |
| Q7 top outflows | 308.3 | 336.1 | **none** (best 301.5 → 295.4) | 40,882 | 26,420 | Seq Scan on ledger_entries remains |
| **W1 write 10k ledger rows** | **155.6** | **223.4** | **44% slower** | 80,312 | 125,500 | (write path) |

## 6. Analysis

**Q2 is the result that matters most for the business.** It runs inside every transfer. Before the index,
each transfer read about 160 MB, using three CPU cores for about 100 ms, just to add up a handful of
rows. After the index it reads **8 pages and never touches the table**. This works because the
`INCLUDE` columns let PostgreSQL answer from the index alone, and the `VACUUM` after loading marked the
pages "all-visible", so it doesn't need to check the table to confirm the rows are current.

**Q4a against Q4b: the same question, a 231× difference.** Wrapping a column in a function or cast
(`created_at::date`) means the planner can't use the column's sorted order, so it must compute the cast
for all 1 million rows and then filter. The half-open range (`>= day AND < next day`) leaves the column
untouched, and I2 can jump straight to the right place. After indexing, Q4a is still a Seq Scan and Q4b
reads 31 pages. **The index alone fixed nothing for Q4a. The rewrite was what mattered.**

**Q5 uses an index for 26% of the table, and the planner is right to.** A common rule of thumb says
indexes don't help once a query touches more than about 5 to 10% of a table, but here the index scan
read **4,973 pages instead of 16,007**. The reason is the physical correlation statistic. `pg_stats`
reports `correlation = 1` for `created_at`, because rows were inserted in time order, so the six-month
range is one contiguous section of the table. The planner uses that statistic when pricing the scan
(experiment E1). In a table where rows are stored in random order, the same query would scatter
reads across the whole table, and a Seq Scan would win.

**Q5 is limited by its sort, not by its scan.** The grouping sort needs about 20 MB, and the default
`work_mem` of 4 MB forces an `external merge` that writes 9 MB of temporary files. With `SET work_mem =
'64MB'` the sort runs in memory and the time drops **from 190 ms to 129 ms** (experiment E2). I would
apply this setting only to a reporting role or session (`ALTER ROLE reporting SET work_mem = '64MB'`),
not server-wide. `work_mem` is allowed *per sort, per connection*, so with 200 connections a global
64 MB could use 12 GB.

**Q7 did not improve, and the planner was right.** I2 does find August's 45,000 transactions quickly.
But matching them to their ledger legs means either 45,000 separate index lookups or one hash join over
the ledger. Experiment E3 forced the index nested-loop plan: **199,000 pages and 400 ms, against 24,000
pages and 266 ms** for the planner's hash join. A query that aggregates across a whole month is a poor
fit for B-tree lookups. Better options would be:

- a monthly summary table or materialized view, refreshed overnight;
- running compliance reports on a read replica (Portfolio 5).

**Indexes are not free.** I measured three costs:

1. **Writes:** W1 became **44% slower** (155.6 → 223.4 ms), and the pages it touched rose from 80,312
   to 125,500, because every ledger insert now also updates a 92 MB B-tree at a random position. For a
   bank, Q2 runs on every transfer, so the trade is clearly worth it. An index that serves only a monthly
   report would not be.
2. **Storage:** the three indexes add **115 MB**, about 40% of the two tables' data.
3. **Rebuild time:** about 2 s for all three here, but this grows with the data. On a live system
   `CREATE INDEX CONCURRENTLY` avoids blocking writes while the index builds.

**The partial index (I3)** gives Q6 the same speed as a full index at **2.5% of the size**. However,
the planner can only use it when the query's `WHERE` clause implies `status = 'FAILED'`. Experiment E4
shows that a `status = 'SUCCESS'` query falls back to I2.

## 7. Conclusions

1. **Measure first.** Before measuring, Q7 looked like the obvious candidate for an index. It turned
   out to be the one query an index could not help.
2. **Index for how a query looks things up:** equality columns first, then range or sort columns.
   Covering columns (`INCLUDE`) turn the hottest query into an index-only scan.
3. **Write queries the index can use.** The Q4a to Q4b rewrite was worth more than any index on its own.
4. **Every index has to justify itself.** One that serves the transfer path is worth a 44% slower write.
   One that serves only a monthly report is not.
5. **Benchmark results need checking too.** The first Q5 number was double the true cost because of
   the laptop CPU, not the database. Page counts don't depend on hardware, so they are the most
   trustworthy comparison.

## 8. How to Run

From this folder, with PostgreSQL 16 and `pgpass.conf` set up (see [SETUP.md](../SETUP.md)):

```powershell
.\run_portfolio2.ps1            # about 8 minutes; -Cooldown 15 is the default
```

This drops and rebuilds `kobotrust_perf` from the Portfolio 1 scripts, loads the bulk data, and writes:

| Evidence file | Contents |
|---|---|
| [00_test_environment.txt](evidence/00_test_environment.txt) | PostgreSQL version, CPU, power state, run time |
| [01_bulk_load_output.txt](evidence/01_bulk_load_output.txt) | Load timings, row counts, transaction mix, integrity checks |
| [03_plans_before.txt](evidence/03_plans_before.txt) / [05_plans_after.txt](evidence/05_plans_after.txt) | Full `EXPLAIN (ANALYZE, BUFFERS)` for Q1–Q7 |
| [04_create_indexes_output.txt](evidence/04_create_indexes_output.txt) | Index build times, sizes, and the rejected expression index |
| [06_experiments_output.txt](evidence/06_experiments_output.txt) | Experiments E1–E4 |
| [07_comparison_report.txt](evidence/07_comparison_report.txt) | The before/after table in §5.2 |

Absolute times will differ on other hardware. The page counts and the plan shapes should not.

**Screenshots** (rendered from the evidence files above with headless Microsoft Edge):

| Image | Shows |
|---|---|
| [p2_before_after_comparison.png](evidence/p2_before_after_comparison.png) | The §5.2 results table and index sizes |
| [p2_q2_plan_before_after.png](evidence/p2_q2_plan_before_after.png) | Q2: Parallel Seq Scan removing 650,739 rows per worker → Index Only Scan, `Heap Fetches: 0`, 8 pages |
| [p2_q1_plan_before_after.png](evidence/p2_q1_plan_before_after.png) | Q1: hash join over the full ledger → bitmap index scan on `ix_ledger_account_time` |
| [p2_q4a_vs_q4b_sargability.png](evidence/p2_q4a_vs_q4b_sargability.png) | With the index in place: Q4a still scans the whole table, while Q4b uses the index |
| [p2_q6_partial_index.png](evidence/p2_q6_partial_index.png) | Q6: full scan → backward index scan on the 544 kB partial index |
| [p2_bulk_load_integrity.png](evidence/p2_bulk_load_integrity.png) | Data volume, transaction mix, trial balance 0.00 after the load |

The single-run plans in these images were captured with nothing yet cached in memory, for example Q1
after indexing at 1.1 ms. The §5.2 table reports the median of 7 runs after a warm-up (0.164 ms).
