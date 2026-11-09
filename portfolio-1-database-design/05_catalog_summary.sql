-- =====================================================================
-- Portfolio 1: catalog summary of the implemented schema
-- Lists the tables (with row counts), the view, triggers and constraints
-- straight from the PostgreSQL system catalog, as proof of what exists.
-- Run: psql -h localhost -U postgres -d kobotrust -f 05_catalog_summary.sql
-- =====================================================================
\pset border 2

\echo 'Tables and row counts'
SELECT t.table_name,
       (xpath('/row/c/text()',
              query_to_xml(format('SELECT count(*) AS c FROM %I', t.table_name), false, true, '')
       ))[1]::text::int AS row_count
  FROM information_schema.tables t
 WHERE t.table_schema = 'public' AND t.table_type = 'BASE TABLE'
 ORDER BY t.table_name;

\echo 'Constraints by table and type (p = primary key, f = foreign key, u = unique, c = check)'
SELECT conrelid::regclass AS table_name,
       count(*) FILTER (WHERE contype = 'p') AS pk,
       count(*) FILTER (WHERE contype = 'f') AS fk,
       count(*) FILTER (WHERE contype = 'u') AS uniq,
       count(*) FILTER (WHERE contype = 'c') AS "check",
       count(*)                              AS total
  FROM pg_constraint
 WHERE connamespace = 'public'::regnamespace
   AND contype IN ('p','f','u','c')
 GROUP BY conrelid
 ORDER BY conrelid::regclass::text;

\echo 'Triggers'
SELECT event_object_table AS table_name,
       trigger_name,
       action_timing      AS timing,
       string_agg(event_manipulation, ' OR ' ORDER BY event_manipulation) AS events,
       CASE WHEN tg.tgdeferrable THEN 'DEFERRABLE INITIALLY DEFERRED' ELSE '' END AS deferral
  FROM information_schema.triggers it
  JOIN pg_trigger tg ON tg.tgname = it.trigger_name
 WHERE it.trigger_schema = 'public'
 GROUP BY event_object_table, trigger_name, action_timing, tg.tgdeferrable
 ORDER BY 1, 2;

\echo 'Views'
SELECT table_name AS view_name FROM information_schema.views WHERE table_schema = 'public';
