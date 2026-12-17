-- Method B rehearsal on a transaction-local copy. No live ledger writes.
BEGIN ISOLATION LEVEL REPEATABLE READ;
SET LOCAL statement_timeout='10s';
SET LOCAL lock_timeout='2s';
SET LOCAL search_path=pg_catalog;
CREATE TEMP TABLE c2_ledger_probe ON COMMIT DROP AS
  SELECT * FROM supabase_migrations.schema_migrations;
SAVEPOINT before_retirement;
DO $probe$
DECLARE
  n integer;
  digest text;
BEGIN
  SELECT count(*),encode(sha256(convert_to(jsonb_agg(to_jsonb(m) ORDER BY version)::text,'UTF8')),'hex')
    INTO n,digest FROM pg_temp.c2_ledger_probe m;
  IF n<>54 OR digest IS DISTINCT FROM '6c47ed928eaebf1ceb63a19611840c1ce65d5d542df0d13b7dcd2517ad14e031' THEN
    RAISE EXCEPTION 'Unexpected historical ledger';
  END IF;
  DELETE FROM pg_temp.c2_ledger_probe p USING supabase_migrations.schema_migrations h
    WHERE p.version=h.version AND to_jsonb(p)=to_jsonb(h);
  GET DIAGNOSTICS n=ROW_COUNT;
  IF n<>54 OR EXISTS(SELECT 1 FROM pg_temp.c2_ledger_probe) THEN
    RAISE EXCEPTION 'Retirement row mismatch';
  END IF;
END
$probe$;
ROLLBACK TO SAVEPOINT before_retirement;
SELECT count(*) AS restored_rows,
       bool_and(to_jsonb(p)=to_jsonb(h)) AS all_columns_match,
       (SELECT count(*) FROM supabase_migrations.schema_migrations) AS original_rows
  FROM pg_temp.c2_ledger_probe p JOIN supabase_migrations.schema_migrations h USING(version);
ROLLBACK;
