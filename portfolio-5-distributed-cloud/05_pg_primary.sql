-- =====================================================================
-- MIT 8103 Portfolio 5: PostgreSQL streaming replication, primary side
-- (the Windows service, port 5432). Used by run_portfolio5.ps1.
-- =====================================================================
\pset border 2
\pset footer off
\echo 'pg_stat_replication on the PRIMARY (port 5432): one row per connected standby'
SELECT application_name, client_addr, state, sync_state,
       sent_lsn, replay_lsn,
       pg_wal_lsn_diff(sent_lsn, replay_lsn) AS replay_lag_bytes,
       write_lag, flush_lag, replay_lag
  FROM pg_stat_replication;
