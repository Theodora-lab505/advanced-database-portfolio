-- Shared header for the two-session demos (included with \ir).
-- Opens sessions A and B as the least-privilege role kobotrust_app.
-- :app_pw is passed in by run_portfolio3.ps1 and is never printed.
\set QUIET on
\pset tuples_only on
\pset format unaligned
SET client_min_messages = warning;   -- hide dblink's NOTICE copies of remote errors (shown in the timeline instead)
\if :{?app_pw}
\else
    \echo 'Run through run_portfolio3.ps1 (it passes -v app_pw=...)'
    \quit
\endif
SELECT demo.open('A', format('host=localhost dbname=%s user=kobotrust_app password=%s', current_database(), :'app_pw'));
SELECT demo.open('B', format('host=localhost dbname=%s user=kobotrust_app password=%s', current_database(), :'app_pw'));
\echo ''
