-- =====================================================================
-- MIT 8103 Portfolio 3: verify the database after a pgbench stress run
-- =====================================================================
\set QUIET on
\pset border 2
\pset footer off

\echo 'Transactions created by the stress run'
SELECT txn_type, status, COALESCE(failure_reason, '-') AS failure_reason, count(*) AS txns
  FROM transactions
 WHERE created_at >= date_trunc('day', now())
 GROUP BY 1, 2, 3 ORDER BY 4 DESC;

\echo 'Accounts whose stored balance disagrees with the ledger (lost updates)'
SELECT account_number, stored_balance, ledger_balance, difference
  FROM v_balance_audit WHERE difference <> 0 ORDER BY account_number;

\echo 'Summary: every value must be 0 for a correct system'
SELECT (SELECT SUM(balance) FROM accounts)                                   AS trial_balance_stored,
       (SELECT SUM(ledger_balance) FROM v_balance_audit)                     AS trial_balance_ledger,
       (SELECT count(*) FROM v_balance_audit WHERE difference <> 0)          AS mismatched_accounts,
       (SELECT COALESCE(SUM(abs(difference)), 0) FROM v_balance_audit)       AS naira_unaccounted,
       (SELECT count(*) FROM v_balance_audit v JOIN accounts a USING (account_id)
         WHERE a.customer_id IS NOT NULL AND v.ledger_balance < 0)           AS overdrawn_per_ledger,
       (SELECT count(*) FROM customers c JOIN kyc_tiers k USING (kyc_tier)
         WHERE customer_sent_today(c.customer_id) > k.daily_transfer_limit)  AS customers_over_kyc_limit;

\echo 'Daily KYC limit usage per customer'
SELECT c.first_name || ' ' || c.last_name AS customer, c.kyc_tier,
       customer_sent_today(c.customer_id) AS sent_today, k.daily_transfer_limit
  FROM customers c JOIN kyc_tiers k USING (kyc_tier) ORDER BY c.customer_id;

\echo 'Deadlocks and serialization conflicts recorded by the server during the run'
SELECT pg_stat_clear_snapshot() \gset
SELECT deadlocks, conflicts, xact_commit, xact_rollback
  FROM pg_stat_database WHERE datname = current_database();
