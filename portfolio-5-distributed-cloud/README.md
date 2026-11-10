# Portfolio 5: Distributed and Cloud Database Exercise

**Case study:** KoboTrust Digital, the same data as Portfolios 1–4.

This portfolio demonstrates on one laptop what a bank needs from a distributed database:

- copies of the data on several servers (**replication**);
- automatic recovery when a server dies (**availability**);
- clear rules about which copy a reader may see (**consistency**);
- a plan for splitting data across servers (**sharding**);
- a design for running it in the cloud (**deployment**).

| Part | What | Evidence |
|---|---|---|
| A | MongoDB 3-member replica set: replication, write and read concerns, causal consistency, failover under load, loss of majority | `01`–`05` in [evidence/](evidence/) |
| B | PostgreSQL streaming replication for the ledger: hot standby, synchronous commit, promotion, split brain | `06_pg_replication.txt` |
| C | Sharding design for KoboTrust (shard keys, zones) | §4 |
| D | Cloud deployment design: architecture, RPO/RTO, data residency, security | §5 |

| File | Purpose |
|---|---|
| [run_portfolio5.ps1](run_portfolio5.ps1) | Runs parts A and B (about 7 minutes) |
| [run_mongo_replication.ps1](run_mongo_replication.ps1) | Grows `kobotrust-rs` to 3 members, runs A1–A5, shrinks it back to 1 |
| [01_rs_status.js](01_rs_status.js) · [02_consistency.js](02_consistency.js) · [03_failover_writer.js](03_failover_writer.js) · [04_majority_loss.js](04_majority_loss.js) | Status report · consistency tests · load during failover · majority loss |
| [run_pg_replication.ps1](run_pg_replication.ps1) · [05_pg_primary.sql](05_pg_primary.sql) · [06_pg_standby.sql](06_pg_standby.sql) · [07_ping.pgbench](07_ping.pgbench) | PostgreSQL standby: build, test, promote, remove |

---

## 1. The test cluster

```mermaid
flowchart LR
    subgraph M["MongoDB replica set kobotrust-rs (user processes, 127.0.0.1)"]
        P["27018<br/>PRIMARY<br/>priority 1-2"]
        S["27019<br/>SECONDARY<br/>priority 1"]
        D["27020<br/>hidden, priority 0<br/>delayed 30 s"]
        P -- oplog --> S
        P -- oplog --> D
    end
    subgraph G["PostgreSQL"]
        PP["5432 primary<br/>(Windows service)"]
        PS["5433 hot standby<br/>(pg_basebackup -R)"]
        PP -- WAL stream --> PS
    end
    APP["mongosh / psql clients"] --> P
    APP --> PP
```

The MongoDB set has three **voting** members, so 2 votes are needed to elect a primary and
`w: "majority"` means 2 members. Member 27020 is configured the way banks use a *delayed* copy: it
stays 30 seconds behind on purpose, so an accidental `deleteMany` can be recovered before it arrives.
It is **hidden**, so applications never read from it, and **priority 0**, so it can never become primary.

All processes listen on `127.0.0.1` only. The extra members and the PostgreSQL standby are started by
the scripts as ordinary user processes, and removed again at the end.

## 2. MongoDB replication, consistency and availability

### A1. Adding members: initial sync ([01_replica_set_grow.txt](evidence/01_replica_set_grow.txt))

Two new members with **empty** data directories were added with `rs.add()`. Each one copied the whole
`kobotrust` database (1 million transactions, about 0.6 GB) and was a live `SECONDARY` after
**40 s** in the final run (15–17 s in two earlier runs, when the laptop was less loaded). The status
report then shows the delayed member's **lag of about 30 s**, the election rule (2 of 3 votes) and the
oplog window. The oplog is the capped log of every write that secondaries replay. It covers about
14 hours here, so a member that is down for less than that can catch up without a full resync.

### A2. Consistency ([02_consistency_output.txt](evidence/02_consistency_output.txt))

| Test | Result | Meaning |
|---|---|---|
| **C1** Write with `w:"majority"`, read each member at once | Secondary 27019: **found**. Delayed 27020: **not found**, then appeared after **~30 s** | Replication is asynchronous: a secondary can return **stale** data |
| **C2** Write concerns | `w:1` 13 ms, `w:"majority"` 11 ms, `w:2` 9 ms (all within noise of each other on one machine), **`w:3` timed out after 5.06 s** (`WriteConcernTimeout`, code 64) | `w:3` must wait for the delayed member. **The document was still on the primary afterwards**: a write-concern error means *"not confirmed"*, **not** *"rolled back"*, so the application must not simply retry with a new reference (Portfolio 3's idempotency key protects against exactly this) |
| **C3** Causal consistency ("read your own writes") | Secondary 27019: new value in **6 ms**. Delayed 27020 *without* a session: **stale**. Delayed 27020 *with* the writer's cluster time: **waited, then `MaxTimeMSExpired` after 5.0 s** | In a causally consistent session a read may **block**, but it may never go **back in time** |
| **C4** Read preference | `primary` → 27018; `secondary`/`nearest` → 27019; the hidden 27020 is **never** chosen | Reporting reads can be moved off the primary without exposing the delayed copy |

### A3. Failover under load ([03_failover_writer.txt](evidence/03_failover_writer.txt), [03_failover_events.txt](evidence/03_failover_events.txt))

A client posted transfers continuously (the Portfolio 4 `transferFunds()` transaction) for 60 s. After
12 s the runner **killed the primary's process** (`Stop-Process -Force`): a crash, with no clean shutdown.

| Measurement | Result |
|---|---|
| Throughput before the crash | about 10 transfers per second (20 every 2 s), all on 27018 |
| Time until 27019 was elected | **11.5 s** after the kill: the 10 s `electionTimeoutMillis` plus about 1.5 s for the election (11.1 s in the previous run) |
| Longest gap between two commits | **16.2 s** (t = 16.1 s to 32.3 s); 11.9 s in the previous run. The client also needs a moment to discover the new primary |
| Requests that failed during the gap | 7, each `MongoServerSelectionError`. These were the reads done *outside* the transaction (the idempotency pre-check), which failed fast because no primary existed. In production the client should retry them with backoff |
| After the election | Same throughput, now on **27019**, with **no client reconfiguration**. The driver discovered the new primary from the replica set URI |
| Old primary restarted | WiredTiger recovered from its journal and 27018 rejoined as `SECONDARY` 0.8 s after starting, then took the primary role back **10.4 s** after its priority was raised to 2 (**priority takeover**) |
| Ledger afterwards ([03_failover_verify.txt](evidence/03_failover_verify.txt)) | **0 mismatched accounts, trial balance ₦0.00**: no committed transfer was lost or half-applied |

Every transfer was written with `w: "majority"`, so no acknowledged write existed only on the crashed
member, and nothing had to be **rolled back** when it rejoined. With `w: 1`, writes acknowledged by the
old primary in its last moments could have been lost.

### A3b. A trap: delayed members that vote ([03b_delayed_member_caveat.txt](evidence/03b_delayed_member_caveat.txt))

This was found by accident in the first run. With the 30 s delayed member in place, the failover test
showed **no commits at all for the rest of the run**, and the new primary reported majority writes
available **30 s after** it was elected. The reason: with one normal member down, a "majority" (2 of 3)
can only be made of the primary **plus the delayed member**, which confirms everything 30 s late.

The dedicated test reproduces it: with 27019 stopped, a `w:1` insert took **0.0 s** and a
`w:"majority"` insert took **29.9 s**. The failover test therefore runs with the delay set to 0. In a
real deployment the delayed member should have `votes: 0` and the set should have 5 voting members
(or 3 plus a non-voting delayed copy), so that it never counts towards the majority.

### A4. Losing the majority ([04_majority_loss.txt](evidence/04_majority_loss.txt))

With 27019 and 27020 shut down, the surviving primary **stepped down by itself after 6.5 s** of
polling (9.6 s in the previous run). It steps down once it has not heard from a majority within the
election timeout:

- **Writes:** a direct write returned `NotWritablePrimary`, and an application write through the replica
  set URI failed after its 5 s server-selection timeout.
- **Reads:** with `readPreference: secondaryPreferred` they still worked (34 ms), possibly stale.

**This is the CAP theorem in practice.** During a partition the replica set gives up *write
availability* to keep *consistency*. A minority can never accept writes, so two halves of a split
network can never both act as primary.

After the two members restarted, 27018 was primary again **within a second**.

### A5. Back to one member ([05_shrink_back.txt](evidence/05_shrink_back.txt))

The members are removed **one at a time**. The first version tried to remove two in one `reconfig` and
was refused: *"Non force replica set reconfig can only add or remove at most 1 voting member"*. That
rule stops a single command from changing the majority in a way the old and new configurations could
disagree about. The set is back to the single member Portfolio 4 expects.

## 3. PostgreSQL streaming replication for the ledger ([06_pg_replication.txt](evidence/06_pg_replication.txt))

The ledger stays in PostgreSQL (Portfolio 4's recommendation), so it needs its own high availability.

| Step | Result |
|---|---|
| **P1** `pg_basebackup -R -X stream` | A physical copy of the whole cluster (728 MB) in **13.5 s** (23–32 s in earlier runs). `-R` wrote `standby.signal` and the `primary_conninfo` with `application_name=kobotrust_standby` |
| **P2** Start on port 5433 | `pg_is_in_recovery() = true`; `pg_stat_wal_receiver` reports `streaming`; the primary's `pg_stat_replication` shows **0 bytes and about 1–2 ms of replay lag** |
| **P3** Transfer on the primary | Visible on the standby with **identical balances** |
| **P4** Write on the standby | `ERROR: cannot execute UPDATE in a read-only transaction`. Even `transfer_funds()` fails at its first write (`nextval()`). Reads work, so the standby can serve reporting (Portfolio 2's Q5/Q7) |
| **P5** Synchronous replication | See the table below |
| **P6** `pg_ctl promote` | Took 0.4 s. The standby leaves recovery, moves to **timeline 2**, and accepts a transfer |
| **P6** Split brain | **Both** servers now accept writes, and Fatima's balance differs between 5432 and 5433. This is why the old primary must be **fenced** before promotion |
| **P7** Clean-up | The standby is stopped and deleted; `synchronous_standby_names` is reset (the script resets it in a `finally` block even if a step fails) |

**Commit latency, 3,000 single-row transactions per mode:**

| Mode | Latency per commit | Data lost if the primary dies |
|---|---:|---|
| Asynchronous (default) | **0.29 ms** | The last few ms of commits |
| Synchronous, `synchronous_commit = on` (standby has flushed) | **0.51 ms** (about 1.8×) | **None** (RPO = 0) |
| Synchronous, `remote_apply` (standby has applied; read-your-writes on the standby) | **0.52 ms** | None |
| Sync server, one transaction with `synchronous_commit = local` | **0.24 ms** | That transaction's last ms |

With only 500 transactions per mode, two earlier runs gave very different ratios (0.26 vs 1.0 ms
once; another time `remote_apply` came out faster than `on`). Differences of a fraction of a
millisecond are within the laptop's noise at that sample size, so I raised it to 3,000. Both servers
are on one machine, so the network cost of a real cross-zone link (typically 1–2 ms per round trip)
is missing. In the cloud, synchronous commit would add at least that to **every** commit.

The `local` row matters for a bank. Synchronous replication can be paid for **per transaction**: money
movements use the safe default, while low-value writes such as session logs opt out.

**A risk observed while building this:** if `synchronous_standby_names` is set and the standby is
down, **every commit on the primary waits forever**. The script only enables it after confirming the
standby is streaming, puts a 10 s `statement_timeout` on the test, and always resets it. In production
you would list two possible synchronous standbys (`ANY 1 (s1, s2)`).

## 4. Sharding design

Replication copies **all** the data to every member. Sharding **splits** it, so that a data set
or write rate too large for one server is spread across several replica sets, with a `mongos` router
in front.

**The shard key decides everything.** For KoboTrust's two large collections:

| Collection | Candidate shard key | Writes | Lookup by key | Account statement (Q1/M2) | Verdict |
|---|---|---|---|---|---|
| `transactions` | `{ created_at: 1 }` (range) | **All new writes hit the last chunk, so one hot shard** | – | scatter-gather | ✗ monotonically increasing key |
| `transactions` | `{ _id: "hashed" }` (the reference) | Even | Targeted (1 shard) | **Scatter-gather to every shard** | ✓ writes, ✗ statements |
| `transactions` | `{ from_account: "hashed" }` | Even | Scatter | Outgoing legs targeted, incoming legs scatter | Half-solves statements |
| **`statement_entries`** (new: one document per leg) | **`{ account_number: 1, created_at: -1 }`** | Even across 75k accounts | – | **Targeted: one account lives on one shard** | ✓ chosen read model |
| `customers` | `{ _id: "hashed" }` | Even | Targeted by `_id` | – | ✓ (looking up by account number needs a scatter, or an index in an account → customer lookup collection) |

The design that works is the same one reached in the Cassandra model in Portfolio 4 §6.3. The
transactions collection is sharded for even writes. A separate **`statement_entries`** read model,
sharded by `account_number`, makes the busiest query hit **exactly one shard**.

**Zone sharding for data residency:** MongoDB can pin shard-key ranges to shards in particular places
(`sh.addShardToZone` / `sh.updateZoneKeyRange`). For example, customers flagged as Nigerian residents
can be kept on shards in a Nigerian data centre, while a foreign subsidiary's data stays in its own
country. That is a regulatory feature as much as a performance one (§5.3).

**Hands-on status:** the router `mongos` was not part of the MongoDB installation (the MSI was
installed with the server component only), so the local sharding demonstration has not been run.
See the note at the end of this README.

## 5. Cloud deployment design

### 5.1 Architecture

```mermaid
flowchart TB
    U["Mobile / Web / USSD"] --> GW["API gateway + WAF"]
    GW --> APP["Stateless app services<br/>autoscaled across 2 availability zones"]
    APP --> PGB["PgBouncer (connection pool)"]
    subgraph R1["Primary region (in-country)"]
        subgraph AZA["Zone A"]
            PG1["PostgreSQL PRIMARY<br/>ledger, system of record"]
            MA1["MongoDB member"]
        end
        subgraph AZB["Zone B"]
            PG2["PostgreSQL SYNC standby<br/>(RPO 0)"]
            MA2["MongoDB member"]
        end
        subgraph AZC["Zone C"]
            MA3["MongoDB member"]
            RD["Redis (KYC counters)"]
        end
        PG1 -- "sync WAL" --> PG2
        CDC["CDC: Debezium + Kafka"]
    end
    subgraph R2["DR region"]
        PG3["PostgreSQL ASYNC replica<br/>+ WAL archive"]
        MA4["MongoDB DR member (votes 0)"]
    end
    PGB --> PG1
    APP --> MA1
    APP --> RD
    PG1 -- "async WAL" --> PG3
    PG1 --> CDC --> MA1
    MA1 --- MA2 --- MA3
    MA1 -. oplog .-> MA4
    PG1 -. "base backups + WAL" .-> OBJ[("Object storage<br/>point-in-time recovery")]
```

- **PostgreSQL** holds the ledger. It has a primary and a **synchronous standby in another zone**
  (losing a zone loses no data), an **asynchronous replica in a disaster-recovery region**, and
  continuous WAL archiving for **point-in-time recovery**. Archiving is what protects against a bad
  `UPDATE` that replication would copy faithfully everywhere.
- **MongoDB** (customer profile, app read models) has three voting members across three zones and a
  DR member with `votes: 0` (see A3b). It is fed from the ledger by **change data capture**
  (Debezium/Kafka), so it never becomes a second source of truth for balances.
- **Redis** holds the KYC daily counters (Portfolio 4 §6.1) with automatic expiry.

### 5.2 Recovery objectives

| Failure | RPO (data lost) | RTO (time to recover) | Mechanism (demonstrated in) |
|---|---|---|---|
| A database server crashes | 0 | about 10–30 s | MongoDB election (A3: 11.5 s, 16 s until writes resumed); PostgreSQL managed failover / Patroni to the sync standby (P5, P6) |
| A whole zone fails | 0 | under 1 minute | Sync standby in another zone; MongoDB majority survives in 2 of 3 zones (A4 shows why 3 zones) |
| A whole region fails | seconds (async lag) | 15–60 minutes, manual decision | Promote the DR replica (P6), after **fencing** the old primary |
| Bad deployment or human error (`DELETE` without `WHERE`) | minutes before the mistake | 1–4 hours | Point-in-time recovery from base backup + WAL archive; MongoDB delayed member (A1, C1) |
| Ransomware / account compromise | last immutable backup | hours | Backups in a separate account with object lock (immutable) |

### 5.3 Data residency and regulation

KoboTrust is a Nigerian financial institution. Nigerian data-protection law (the **Nigeria Data
Protection Act 2023**) and Central Bank of Nigeria guidance affect **where** customer and transaction
data may be stored and processed, and under what safeguards it may leave the country. **I have not
verified the current detailed requirements for this portfolio; a real deployment would confirm them
with KoboTrust's compliance team and the regulators' latest circulars.** The design allows for them by:

- running the **primary region in-country**, for example in a Nigerian data centre or colocation
  facility, or a cloud provider's local zone if one is available;
- keeping the DR copy either in a second Nigerian site or in an approved region, with encryption and
  contractual safeguards; the nearest hyperscaler regions are in South Africa;
- using **zone sharding** (§4) if some data must stay in a particular jurisdiction.

### 5.4 Security

- **Network:** private subnets only. The databases have no public endpoint, only private endpoints or
  peering to the application network.
- **Encryption:** TLS for every client and replication connection; encryption at rest with keys in a
  KMS/HSM. MongoDB client-side field-level encryption for BVN and phone numbers.
- **Access:** application roles with least privilege, like Portfolio 3's `kobotrust_app` (no `DELETE`,
  no `TRUNCATE` on the ledger). Credentials in a secrets manager, rotated automatically, never stored
  in code. That matches how the local scripts generate a random password per run.
- **Audit:** the Portfolio 1 audit trigger, database audit logs and cloud audit trails, shipped to a
  separate log account.

### 5.5 Managed service or self-managed?

| | Managed (e.g. Amazon RDS / Azure Flexible Server for PostgreSQL, MongoDB Atlas) | Self-managed on VMs or Kubernetes (Patroni, MongoDB operator) |
|---|---|---|
| Failover, backups, patching | Built in, tested by the provider | Built and tested by the bank's own team |
| Control (extensions, versions, tuning) | Limited | Full |
| Data residency | Only where the provider has a region | Anywhere, including in-country data centres |
| Cost | Higher per server, lower staff cost | Lower per server, needs specialist staff on call |

For KoboTrust I would recommend **managed services wherever an in-country or approved region exists**,
because failover and backups are exactly the parts that go wrong when built by hand. Where residency
rules rule that out, I would use **self-managed Patroni and MongoDB on in-country infrastructure**,
running the same scenarios this portfolio scripted (crash, majority loss, promotion) as regular drills.

## 6. Lessons

1. **Replication is not backup.** Every member faithfully copies a mistaken `UPDATE`. Only the delayed
   member and point-in-time recovery protect against human error.
2. **Failover has a cost you can measure:** 12–16 s with no committed writes, with default settings
   (A3: election after about 11 s, plus the client finding the new primary). Lower
   `electionTimeoutMillis` gives faster failover but more false alarms on a flaky network.
3. **"Majority" depends on who is in the set.** A delayed member that votes turned a 4 ms majority
   write into 30 s (A3b).
4. **A write-concern timeout is not a rollback** (C2). Idempotency keys are what make retries safe.
5. **Consistency is a choice per operation:** `w`, `readConcern`, `readPreference`, causal sessions,
   `synchronous_commit`. The bank chooses the strongest setting for money and cheaper ones elsewhere.
6. **Promotion without fencing creates two truths** (P6). Automated failover tooling exists mainly to
   prevent that.

## 7. How to run

```powershell
..\portfolio-4-nosql\start_replica_set.ps1     # if the laptop was restarted
.\run_portfolio5.ps1                           # about 7 minutes; writes evidence\
```

| Screenshot | Shows |
|---|---|
| [p5_replica_set_initial_sync.png](evidence/p5_replica_set_initial_sync.png) | Members added, initial sync time, status with the 30 s delayed member, oplog window |
| [p5_consistency.png](evidence/p5_consistency.png) | Stale read on the delayed member, write concerns incl. the `w:3` timeout, causal reads, read preference |
| [p5_failover_under_load.png](evidence/p5_failover_under_load.png) | Commits per 2 s before/after killing the primary, runner events, ledger reconciliation |
| [p5_delayed_member_and_majority_loss.png](evidence/p5_delayed_member_and_majority_loss.png) | `w:"majority"` taking 29.9 s; primary stepping down without a majority; shrinking back |
| [p5_pg_streaming_replication.png](evidence/p5_pg_streaming_replication.png) | `pg_basebackup`, streaming status on both sides, replicated transfer, read-only standby |
| [p5_pg_sync_commit_promote_splitbrain.png](evidence/p5_pg_sync_commit_promote_splitbrain.png) | Async vs sync commit latency, promotion to timeline 2, split brain, clean-up |

The screenshots are real output from the runners, rendered as images with headless Microsoft Edge.
The step-down time in A4 was measured from when the shutdown commands *returned* (they were slow to
return), so treat it as approximate: the design value is the 10 s election timeout.

Things I hit while building the runners (Windows PowerShell 5.1), recorded in the scripts:

- `pg_ctl start` hangs if PowerShell captures its output, because the server inherits the pipe. It is
  started with `Start-Process` and waited on alone.
- A PowerShell function named `Pgbench` silently called **itself** instead of `pgbench.exe`, because
  command names are case-insensitive.
- `Get-ChildItem -Filter` does not support `[1-5]` character ranges.
