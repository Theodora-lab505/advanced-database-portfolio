# AI Use Declaration

**Student:** Ngozi-Ibeh Theodora (301927459) · **Course:** MIT 8103 Advanced Database Systems

This is the same declaration as §12 of the [root README](../README.md#12-ai-use-declaration).

## 1. Tool used

Claude (Anthropic), used through the Claude Code extension in Visual Studio Code.

## 2. What the AI tool was used for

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

## 3. How the output was reviewed, tested and verified

**Checks built into the work.** No result was accepted on the AI's word; every claim comes from a real run:

- **Automated tests:** the 29 P1 constraint tests must each be rejected for the stated reason.
- **Reconciliation after every experiment:** stored balances compared with the ledger (`v_balance_audit` in
  PostgreSQL, `06_verify.js` in MongoDB) — 0 mismatches and a ₦0.00 trial balance after the bulk load,
  stress tests, migration and failover.
- **Measured, not estimated:** every performance figure comes from `EXPLAIN (ANALYZE, BUFFERS)`,
  `explain("executionStats")` or pgbench output saved in the `evidence/` folders.
- **Data integrity:** the slow and fast exports produced identical md5 checksums.
- **Reproducibility:** each runner rebuilds its portfolio from scratch so results can be re-checked.
- **AI errors that running exposed and were corrected:** a README claim that did not match the evidence
  (corrected to the measured value), an operator-precedence bug in a SQL test (`IS NOT TRUE`), a wrong pgbench
  argument, and a PowerShell function that called itself.


