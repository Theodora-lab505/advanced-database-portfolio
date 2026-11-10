-- =====================================================================
-- MIT 8103 Portfolio 4: export KoboTrust from PostgreSQL as MongoDB documents
-- Source : kobotrust_perf (Portfolio 2: ~50k customers, ~1M transactions)
-- Output : export/*.json, one Extended-JSON document per line (for mongoimport)
--
-- Run from portfolio-4-nosql/:
--   psql -d kobotrust_perf -f 01_export_from_postgres.sql
--
-- Why COPY ... TO STDOUT and not a plain SELECT: the first version used a SELECT
-- with psql's FETCH_COUNT (so the 636 MB result was not held in memory).
-- FETCH_COUNT makes psql read through a CURSOR, and PostgreSQL plans cursors
-- for a fast first row (cursor_tuple_fraction = 0.1), not for total time. That
-- export took 227 minutes. COPY streams the result with a normal plan and
-- produced a byte-identical file in 107 seconds (README §3.1). COPY's text
-- format escapes backslashes; the data contains none (checked with grep).
--
-- The relational rows are reshaped into documents (README §2):
--   customers     <- customers + states + accounts + account_products + beneficiaries + banks
--   transactions  <- transactions + ledger_entries + accounts + banks + staff
--   gl_accounts   <- accounts WHERE customer_id IS NULL
--   kyc_tiers     <- kyc_tiers
-- Money is exported as {"$numberDecimal": "..."} (Decimal128, never binary floating point)
-- and timestamps as {"$date": "...Z"} (UTC).
-- =====================================================================
\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
\pset footer off
\timing off

CREATE FUNCTION pg_temp.d(ts TIMESTAMPTZ) RETURNS JSON LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN ts IS NULL THEN NULL ELSE
        json_build_object('$date', to_char(ts AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')) END
$$;
CREATE FUNCTION pg_temp.n(x NUMERIC) RETURNS JSON LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN x IS NULL THEN NULL ELSE json_build_object('$numberDecimal', x::text) END
$$;

\echo 'exporting kyc_tiers'
\o export/kyc_tiers.json
COPY (
SELECT json_strip_nulls(json_build_object(
           '_id', kyc_tier, 'description', description,
           'daily_transfer_limit', pg_temp.n(daily_transfer_limit),
           'max_balance', pg_temp.n(max_balance)))
  FROM kyc_tiers ORDER BY kyc_tier
) TO STDOUT;
\o

\echo 'exporting gl_accounts'
\o export/gl_accounts.json
COPY (
SELECT json_build_object(
           '_id', a.account_number, 'name', p.product_name,
           'balance', pg_temp.n(a.balance), 'opened_at', pg_temp.d(a.opened_at))
  FROM accounts a JOIN account_products p USING (product_code)
 WHERE a.customer_id IS NULL ORDER BY a.account_number
) TO STDOUT;
\o

\echo 'exporting customers (accounts and beneficiaries embedded)'
\o export/customers.json
COPY (
WITH acc AS (
    SELECT a.customer_id,
           json_agg(json_strip_nulls(json_build_object(
               'account_number', a.account_number,
               'product', json_build_object('code', p.product_code, 'name', p.product_name,
                                            'class', p.account_class,
                                            'annual_interest_rate', pg_temp.n(p.annual_interest_rate)),
               'currency', a.currency,
               'balance', pg_temp.n(a.balance),
               'status', a.status,
               'opened_at', pg_temp.d(a.opened_at),
               'closed_at', pg_temp.d(a.closed_at))) ORDER BY a.account_id) AS accounts
      FROM accounts a JOIN account_products p USING (product_code)
     WHERE a.customer_id IS NOT NULL
     GROUP BY a.customer_id
), ben AS (
    SELECT b.customer_id,
           json_agg(json_strip_nulls(json_build_object(
               'bank', json_build_object('code', b.bank_code, 'name', k.bank_name),
               'account_number', b.account_number,
               'account_name', b.account_name,
               'nickname', b.nickname,
               'added_at', pg_temp.d(b.added_at)))) AS beneficiaries
      FROM beneficiaries b JOIN banks k USING (bank_code)
     GROUP BY b.customer_id
)
SELECT json_strip_nulls(json_build_object(
           '_id', c.customer_id,
           'bvn', c.bvn,
           'name', json_build_object('first', c.first_name, 'last', c.last_name),
           'contact', json_build_object('email', c.email, 'phone', c.phone),
           'date_of_birth', pg_temp.d(c.date_of_birth::timestamp AT TIME ZONE 'UTC'),
           'kyc_tier', c.kyc_tier,
           'address', CASE WHEN c.state_code IS NOT NULL THEN json_build_object(
                          'line', c.address_line, 'city', c.city,
                          'state', json_build_object('code', s.state_code, 'name', s.state_name)) END,
           'status', c.status,
           'created_at', pg_temp.d(c.created_at),
           'accounts', COALESCE(acc.accounts, '[]'::json),
           'beneficiaries', ben.beneficiaries))
  FROM customers c
  LEFT JOIN states s USING (state_code)
  LEFT JOIN acc USING (customer_id)
  LEFT JOIN ben USING (customer_id)
 ORDER BY c.customer_id
) TO STDOUT;
\o

\echo 'exporting transactions (ledger legs embedded; about 2 minutes)'
\o export/transactions.json
COPY (
WITH legs AS (
    SELECT le.txn_id,
           json_agg(json_strip_nulls(json_build_object(
               'account_number', a.account_number,
               'customer_id', a.customer_id,
               'entry', le.entry_type,
               'amount', pg_temp.n(le.amount),
               'balance_after', pg_temp.n(le.balance_after))) ORDER BY le.entry_type DESC) AS legs,
           max(a.account_number) FILTER (WHERE le.entry_type = 'DR') AS from_account,
           max(a.account_number) FILTER (WHERE le.entry_type = 'CR') AS to_account
      FROM ledger_entries le JOIN accounts a USING (account_id)
     GROUP BY le.txn_id
)
SELECT json_strip_nulls(json_build_object(
           '_id', t.reference,                    -- natural key = idempotency key
           'pg_txn_id', t.txn_id,
           'type', t.txn_type,
           'status', t.status,
           'amount', pg_temp.n(t.amount),
           'channel', t.channel,
           'narration', t.narration,
           'from_account', l.from_account,
           'to_account', l.to_account,
           'external', CASE WHEN t.external_bank_code IS NOT NULL THEN json_build_object(
                           'bank', json_build_object('code', b.bank_code, 'name', b.bank_name),
                           'account_number', t.external_account_number) END,
           'reverses', r.reference,
           'initiated_by', CASE WHEN s.staff_id IS NOT NULL THEN json_build_object(
                               'staff_id', s.staff_id, 'name', s.full_name, 'role', s.role) END,
           'failure_reason', t.failure_reason,
           'created_at', pg_temp.d(t.created_at),
           'completed_at', pg_temp.d(t.completed_at),
           'legs', COALESCE(l.legs, '[]'::json)))
  FROM transactions t
  LEFT JOIN legs l         ON l.txn_id = t.txn_id
  LEFT JOIN banks b        ON b.bank_code = t.external_bank_code
  LEFT JOIN staff s        ON s.staff_id = t.initiated_by_staff
  LEFT JOIN transactions r ON r.txn_id = t.reverses_txn_id
 ORDER BY t.txn_id
) TO STDOUT;
\o

\pset tuples_only off
\pset format aligned
\echo 'Source row counts'
SELECT (SELECT count(*) FROM customers)                              AS customers,
       (SELECT count(*) FROM accounts WHERE customer_id IS NOT NULL) AS customer_accounts,
       (SELECT count(*) FROM accounts WHERE customer_id IS NULL)     AS gl_accounts,
       (SELECT count(*) FROM transactions)                           AS transactions,
       (SELECT count(*) FROM ledger_entries)                         AS ledger_entries;
