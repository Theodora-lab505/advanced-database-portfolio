-- =====================================================================
-- MIT 8103 Portfolio 5: PostgreSQL streaming replication, standby side
-- (user-process instance on port 5433, built with pg_basebackup -R).
-- =====================================================================
\pset border 2
\pset footer off
\echo 'The STANDBY (port 5433)'
SELECT pg_is_in_recovery()                        AS in_recovery,
       pg_last_wal_receive_lsn()                  AS received_lsn,
       pg_last_wal_replay_lsn()                   AS replayed_lsn,
       now() - pg_last_xact_replay_timestamp()    AS since_last_replayed_commit,
       current_setting('port')                    AS port;
SELECT status, sender_host, sender_port, written_lsn, flushed_lsn
  FROM pg_stat_wal_receiver;
