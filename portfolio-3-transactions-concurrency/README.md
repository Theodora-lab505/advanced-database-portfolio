# Portfolio 3: Transactions and Concurrency

**Case study:** KoboTrust Digital (database `kobotrust`, the [Portfolio 1](../portfolio-1-database-design/README.md) schema and sample data)
**DBMS:** PostgreSQL 16.15 · default isolation READ COMMITTED · `deadlock_timeout` = 1 s

A bank's database has many customers moving money at the same moment. This portfolio shows what goes
wrong when transactions overlap, using the KoboTrust tables and real two-session runs, and builds and
tests a transfer procedure that stays correct under that load.

| File | Purpose |
|---|---|
| [01_procedures.sql](01_procedures.sql) | `transfer_funds()` (the safe transfer), two deliberately unsafe "naive app" functions, application-role permissions, and the two-session demo helpers |
| [02_commit_rollback.sql](02_commit_rollback.sql) | COMMIT, ROLLBACK, an error aborting a transaction, SAVEPOINTs, business failures, idempotency |
| [03_isolation_levels.sql](03_isolation_levels.sql) | READ COMMITTED vs REPEATABLE READ; write skew vs SERIALIZABLE vs the locking fix |
| [04_lost_update.sql](04_lost_update.sql) | The lost-update problem and three ways to prevent it |
| [05_locking_deadlocks.sql](05_locking_deadlocks.sql) | Lock waits seen live, `lock_timeout`, a deadlock, and the lock-ordering fix |
| [06_stress_naive.pgbench](06_stress_naive.pgbench), [07_stress_safe.pgbench](07_stress_safe.pgbench), [08_stress_verify.sql](08_stress_verify.sql) | 8 concurrent clients for 20 s: unsafe pattern vs `transfer_funds()`, then reconciliation |
| [run_portfolio3.ps1](run_portfolio3.ps1) | Runs everything (about 1 minute) and writes [evidence/](evidence/) |

---

## 1. How the demonstrations work

A concurrency problem only appears when two transactions **interleave** in a particular order. Two
terminal windows and manual typing cannot reproduce that order reliably, so each demo script uses the
`dblink` extension to drive **two real database sessions, A and B**, from one script:

| Helper | What it does |
|---|---|
| `demo.run(s, sql)` / `demo.ask(s, sql)` | Run a statement in session `s` and show the outcome or the rows |
| `demo.send(s, sql)` | Start a statement **without waiting**. If it blocks on a lock, the output says `STILL RUNNING (blocked)` |
| `demo.waits()` | Read `pg_stat_activity` and `pg_blocking_pids()` to show who is waiting for whom |
| `demo.collect(s)` | Wait for a sent statement and show how it ended |

The script itself runs as a third session, which acts as an observer. The output is a timeline that
reads top to bottom, exactly as the events happened.

**Sessions A and B connect as `kobotrust_app`, a least-privilege application role.** It can read all
tables, insert into and update the transaction tables, and has **no `DELETE` anywhere and no `TRUNCATE`
on the ledger**, so the application cannot erase financial history even if it is compromised. The
runner sets a new random password for this role on every run. The password exists only in that process
and is never written to the repository.

## 2. The safe transfer: `transfer_funds()`

One call is one atomic transfer. It makes these guarantees, and each one is demonstrated below:

| # | Rule | Problem it prevents | Shown in |
|---|---|---|---|
| a | Lock both account rows with `SELECT … FOR UPDATE` **in account_id order** | Deadlocks between opposite transfers | K3 |
| b | Then lock the **sending customer's row** (`FOR NO KEY UPDATE`) | Write skew on the per-customer KYC daily limit | I3c |
| c | Run every check **after** the locks are held, on fresh data | Decisions based on out-of-date balances | L4 |
| d | Change balances **relatively**: `balance = balance - x` | Lost updates | L4, stress test |
| e | The `reference` is an **idempotency key** | Paying twice when a mobile app retries after a timeout | C5 |
| f | Business failures are **committed** as `FAILED` rows with a reason; programming errors are **raised** | Lost audit trail / silent bad input | C5, C4 |
| g | Refuses to run at REPEATABLE READ | A stale snapshot slipping past rule (b) | I4 |

Rule **g** comes from a subtle point found while designing rule **b**. At REPEATABLE READ, a
transaction's snapshot is fixed when it begins. If it then waits for the customer lock, the snapshot
still predates the transfer it waited for, so the limit check would not see it. READ COMMITTED takes a
new snapshot for each statement, which happens *after* the lock is granted. SERIALIZABLE would detect
the conflict instead. So the function allows those two levels and rejects the third.

## 3. Results

All output: [evidence/](evidence/). The timelines below are shortened. The full ones are in the
`*_output.txt` files and the screenshots.

### 3.1 COMMIT, ROLLBACK and atomicity ([02_commit_rollback_output.txt](evidence/02_commit_rollback_output.txt))

| Test | What happened | Evidence of the outcome |
|---|---|---|
| **C1 COMMIT** | Fatima → Adaeze ₦10,000 | `pg_xact_status` = **committed**; both balances changed; one DR and one CR ledger leg |
| **C2 ROLLBACK** | A ₦50,000 transfer runs; inside the transaction the new balances are visible; then `ROLLBACK` | `pg_xact_status` = **aborted**; balances back to the start; **0** rows with that reference |
| **C3 Error** | Step 1 (a transfer) succeeds, step 2 breaks `chk_no_overdraft` | Every later statement is refused (`current transaction is aborted`). **`COMMIT` returns `ROLLBACK`**, and step 1 is undone too (0 rows) |
| **C4 SAVEPOINT** | One payroll transaction with three salaries; the 2nd beneficiary account doesn't exist | `ROLLBACK TO SAVEPOINT` undoes only that payment. The other two **commit** |
| **C5 Business rules** | Tunde (Tier 1, limit ₦50,000): ₦30,000 succeeds, ₦25,000 is refused. Ibrahim has ₦0. Transfer to a frozen account. Retry of the same reference | `DAILY_LIMIT_EXCEEDED`, `INSUFFICIENT_FUNDS`, `ACCOUNT_NOT_ACTIVE` are each **stored** with 0 ledger legs. The retry returns `DUPLICATE` and Tunde is debited once. The freeze is in `audit_log` as `changed_by = kobotrust_app` |

The trial balance stays at ₦0.00 throughout, with 0 reconciliation mismatches.

### 3.2 Isolation levels ([03_isolation_levels_output.txt](evidence/03_isolation_levels_output.txt))

| Test | Level | Timeline | Result |
|---|---|---|---|
| **I1** | READ COMMITTED | A reads Emeka's balance → B commits +₦5,000 → A reads again | A sees **350,000 then 355,000**: a *non-repeatable read* |
| **I2** | REPEATABLE READ | Same, and A also counts Emeka's ledger rows | A sees **355,000 / 3 rows both times**: no non-repeatable read and no phantom. After `COMMIT`: 360,000 / 4 |

### 3.3 Write skew ([03_isolation_levels_output.txt](evidence/03_isolation_levels_output.txt))

The rule: a Tier 2 customer may send at most **₦200,000 per day across all their accounts**. The
customer opens two requests at once, one from each of their accounts.

| Test | Approach | Result |
|---|---|---|
| **I3a** | READ COMMITTED; the app checks `customer_sent_today()` and then posts | Both see ₦0, both post ₦150,000 and **both commit**. Adaeze sent **₦300,000 against a ₦200,000 limit**. No lock conflict happened, because each transaction wrote a *different* account row |
| **I3b** | SERIALIZABLE, same steps | A commits. B's `COMMIT` fails: **`could not serialize access due to read/write dependencies among transactions`** (SQLSTATE 40001). Emeka stays at ₦150,000 |
| **I3c** | `transfer_funds()` at READ COMMITTED | B blocks on **the customer row** (`Lock:transactionid, blocked_by=A`), then sees A's transfer and is refused: `DAILY_LIMIT_EXCEEDED (sent today 180000, limit 200000)` |
| **I4** | `transfer_funds()` at REPEATABLE READ | Refused by guard rule g |

Write skew is the anomaly that **REPEATABLE READ does not prevent**. PostgreSQL offers two cures:
SERIALIZABLE, which is automatic but means the application must catch error 40001 and retry, or
**turning the conflict into a lock on a shared row**, the customer, which is what `transfer_funds()` does.

### 3.4 Lost update ([04_lost_update_output.txt](evidence/04_lost_update_output.txt))

The anti-pattern: the application reads the balance, decides in its own code, and writes back the value
it calculated (`app_withdraw_naive`).

| Test | Approach | Result |
|---|---|---|
| **L1** | READ COMMITTED. Tunde has ₦40,000; withdrawals of ₦30,000 and ₦25,000 both read 40,000 | **Both paid out: ₦55,000 from ₦40,000.** The stored balance says **₦15,000**, the ledger says **−₦15,000**, so ₦30,000 is unaccounted for. `chk_no_overdraft` **never fired**, because every value written was positive |
| **L2** | REPEATABLE READ | B's write fails: **`could not serialize access due to concurrent update`**. B retries, reads ₦50,000 and correctly rejects the ₦100,000 withdrawal |
| **L3** | `SELECT … FOR UPDATE` | B's *read* blocks until A commits, then returns **₦425,000** (not 2,425,000), and B rejects ₦1,000,000 |
| **L4** | `transfer_funds()` | Lock, re-check, relative update. B waits, then `INSUFFICIENT_FUNDS (balance 125000)` |

The final reconciliation finds exactly one mismatched account: **Tunde's, where the anti-pattern ran
unprotected**. This is also why the stored balance alone cannot be trusted, and why Portfolio 1 added the
`v_balance_audit` reconciliation view.

### 3.5 Locks and deadlocks ([05_locking_deadlocks_output.txt](evidence/05_locking_deadlocks_output.txt))

| Test | Result |
|---|---|
| **K1 Lock wait** | B blocks on the row A updated. `pg_stat_activity` shows `wait=Lock:transactionid blocked_by=A`. `pg_locks` shows B's **`ShareLock` on A's transaction ID with `granted = f`**. With `lock_timeout = 2s`, B fails fast: `canceling statement due to lock timeout` |
| **K2 Deadlock** | A locks Fatima, B locks Adaeze, then each requests the other's row. After `deadlock_timeout` (1 s) PostgreSQL detects the cycle and cancels A: **`deadlock detected`**. B completes. `pg_stat_database.deadlocks`: **0 → 1** |
| **K3 Lock ordering** | The same opposite transfers through `transfer_funds()`. B asks for the lower account_id first, which A holds, so B **waits while holding nothing**. It is still waiting after `deadlock_timeout` with no deadlock reported, and completes when A commits. Deadlock counter: **1 → 1** |

## 4. Stress test: 8 concurrent clients, 20 seconds each

The same random transfers between the six funded sample accounts, run with `pgbench` as
`kobotrust_app`, with `--max-tries=20` so that deadlocked transactions are retried. The database is
rebuilt before each run, and then reconciled
([06_stress_naive_*.txt](evidence/06_stress_naive_verify.txt),
[07_stress_safe_*.txt](evidence/07_stress_safe_verify.txt)):

| | Unsafe (read, compute in client, write back) | `transfer_funds()` |
|---|---:|---:|
| Transfers completed | 242 | **1,654** |
| Throughput | 11.2 per second | **81.5 per second** |
| Deadlocks (server count) | **23** | **0** |
| Accounts where stored ≠ ledger | **7 of 7** | **0** |
| Money unaccounted for | **₦1,799** | **₦0.00** |
| Trial balance of stored balances | **₦671** (money created from nothing) | **₦0.00** |
| Customers over their KYC limit | 0 | 0 |

**The safe version is also much faster.** In the unsafe version, two transfers in opposite directions
lock the same pair of rows in opposite orders. Each deadlock then stalls for a full second before
PostgreSQL detects it, so throughput collapses. Locking in a consistent order removes the deadlocks
completely. The throughput figures vary from run to run on this laptop (an earlier run gave 177 vs 3,855
transfers, 194 per second), because the CPU throttles under sustained load, as found in
[Portfolio 2 §5.1](../portfolio-2-query-optimisation/README.md#51-method-and-a-problem-found-in-the-measurement-itself).
**The correctness results were the same in every run.**

## 5. ACID, mapped to the evidence

| Property | Where it was shown |
|---|---|
| **Atomicity** | C2 and C3: all of a transaction's changes are undone, including a successful step 1. The Portfolio 1 deferred trigger rejects a one-legged posting at `COMMIT` |
| **Consistency** | Constraints (`chk_no_overdraft`, FKs) and `transfer_funds()` rules. Trial balance ₦0.00 after every safe run. L1 shows what happens when the application bypasses them |
| **Isolation** | I1–I4, L1–L4, K1–K3 and the stress test |
| **Durability** | `pg_xact_status(xid) = committed` after C1. PostgreSQL writes the commit to the write-ahead log (WAL) on disk before `COMMIT` returns (`synchronous_commit = on`, the default). Portfolio 5 extends this to replication |

## 6. Lessons and limitations

1. **Read, compute, write back is the main danger.** Under READ COMMITTED, the default, it loses
   updates silently, and a CHECK constraint cannot catch it, because each value written is valid on its
   own.
2. **The default isolation level is not "safe".** READ COMMITTED allows lost updates (L1) and write
   skew (I3a). REPEATABLE READ prevents lost updates but **not write skew**. Only SERIALIZABLE, or
   explicit locks, prevents both.
3. **SERIALIZABLE moves the work to the application:** it must catch 40001 and retry the *whole*
   transaction. Explicit locks block instead of failing, which keeps application code simpler but
   reduces concurrency.
4. **The customer lock limits each customer to one transfer at a time.** That is fine for retail users,
   but a large business account sending thousands of payouts would become a bottleneck. An option there
   is a per-customer daily counter row updated with a relative update.
5. **Deadlocks are prevented by lock order, not detected.** Detection costs a 1-second stall per
   deadlock, which is visible in the stress test's throughput.
6. **`lock_timeout`** (K1) should be set for the application role, so that a stuck transaction makes
   requests fail quickly instead of piling up.
7. **Not covered:** the KYC tier's `max_balance` cap is modelled but not enforced, and transfers between
   a customer's own accounts count towards the daily limit. A real bank would exclude those.

## 7. How to Run

From this folder (PostgreSQL 16 and `pgpass.conf` as in [SETUP.md](../SETUP.md)):

```powershell
.\run_portfolio3.ps1                 # about 1 minute; -StressSeconds 20 -Clients 8 are the defaults
```

The runner rebuilds `kobotrust` from the Portfolio 1 scripts before **each** scenario, so every
scenario starts from the same known balances. It leaves the database in its clean state at the end.

| Screenshot | Shows |
|---|---|
| [p3_commit_rollback_error.png](evidence/p3_commit_rollback_error.png) | C2 rollback (`aborted`, 0 rows) and C3 (error → aborted transaction → `COMMIT` becomes `ROLLBACK`) |
| [p3_savepoints_business_failures.png](evidence/p3_savepoints_business_failures.png) | C4 payroll with savepoints; C5 FAILED records, idempotent retry, audit trail |
| [p3_isolation_rc_vs_rr.png](evidence/p3_isolation_rc_vs_rr.png) | I1 non-repeatable read vs I2 stable snapshot |
| [p3_write_skew.png](evidence/p3_write_skew.png) | I3a limit broken, I3b serialization failure, I3c locking fix |
| [p3_lost_update.png](evidence/p3_lost_update.png) | L1–L4 and the final reconciliation |
| [p3_locks_deadlock.png](evidence/p3_locks_deadlock.png) | K1 lock wait/`pg_locks`/timeout, K2 deadlock, K3 ordered locking |
| [p3_stress_test_naive_vs_safe.png](evidence/p3_stress_test_naive_vs_safe.png) | Both pgbench runs and their reconciliations |

The screenshots are real output from `run_portfolio3.ps1`, rendered as images with headless Microsoft Edge.
