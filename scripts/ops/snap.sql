-- Structural snapshot of a database for the hosted-vs-new comparison. Run with `psql -qAt -f`.
-- Read-only transaction. Proven against hosted Supabase and the rehearsal Postgres (2026-11-29).
begin read only;
\echo == server
select version();
\echo == extensions
select extname||' '||extversion from pg_extension order by 1;
\echo == public tables: exact row counts
select tablename||' '||(xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', schemaname, tablename), false, true, '')))[1]::text from pg_tables where schemaname='public' order by 1;
\echo == sequences (last_value)
select sequencename||' '||coalesce(last_value::text,'null') from pg_sequences where schemaname='public' order by 1;
\echo == index count (public)
select count(*) from pg_indexes where schemaname='public';
\echo == constraints by type (public)
select contype::text||' '||count(*) from pg_constraint c join pg_namespace n on n.oid=c.connamespace where n.nspname='public' group by contype order by 1;
\echo == table count (public)
select count(*) from pg_tables where schemaname='public';
rollback;
