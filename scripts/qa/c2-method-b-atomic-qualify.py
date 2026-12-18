#!/usr/bin/env python3
"""CI-only atomic replay feasibility test; never connects to hosted Test.

The exact native statement ledger is pinned. Explicit outer transaction wrappers
are replaced by a single outer transaction; statement arrays written to the ledger
are unmodified. This experiment is not the hosted retirement/commit executor.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

LEDGER_PIN = '7b133745ee0854d489a9e2bd3f942b67318ac6f0224285bb5a340640f777278f'
FINAL_PIN = '1f4204c94725bd8cfb4749f05392e30c470753dd3fcbfe546852647693314055'
MANIFEST_PIN = '6fb52811f3cac2f0ea1e72aa913a1848ce755fa1e0138b514f4ffe0c78097c6e'
TX_VERSIONS = 396
EXPLICIT_CONSTRAINT_MODES = {
    '20261023160000': 'set constraints validate_sellertray_installment_template_header, validate_sellertray_installment_template_line immediate',
    '20261212210000': 'set constraints validate_sellertray_installment_template_header, validate_sellertray_installment_template_line immediate',
}
ROOT = Path(__file__).resolve().parents[2]
APP_EMPTY = """NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname IN ('public','sellertray_private') AND c.relkind IN ('r','p','v','m','S','f'))
 AND NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname IN ('public','sellertray_private'))"""
SCHEDULER_NAMES = "'sellertray-prepare-usage-settlements','sellertray-whatsapp-notification-retry','sellertray-merchant-push-retry','sellertray-lifecycle-notifications','sellertray-agreement-package-retry'"


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def head(sql):
    return re.sub(r'^(?:\s+|--[^\n]*(?:\n|$)|/\*[\s\S]*?\*/)*', '', sql).strip().rstrip(';').strip()


def read_manifest(artifact):
    data = (artifact / 'source.manifest').read_bytes()
    require(sha(data) == MANIFEST_PIN, 'Source manifest mismatch')
    return {Path(line.split('  ', 1)[1]).stem.split('_', 1)[0]:
            Path(line.split('  ', 1)[1]).stem.split('_', 1)[1]
            for line in data.decode().splitlines()}


def read_ledger(artifact):
    data = (artifact / 'statement-ledger.json').read_bytes()
    require(sha(data) == LEDGER_PIN, 'Native ledger bytes mismatch')
    rows = json.loads(data)
    require(len(rows) == 568 and sum(len(row['statements']) for row in rows) == 6918,
            'Native ledger size mismatch')
    require({r['version']: r['name'] for r in rows} == read_manifest(artifact), 'Version/name mismatch')
    require([r['version'] for r in rows] == sorted(r['version'] for r in rows), 'Version order mismatch')
    return rows


def execution_statements(rows):
    wrapped = 0
    result = []
    explicit_modes = {}
    transaction = re.compile(r'^(?:begin\b|start\s+transaction\b|commit\b|end\b|rollback\b|savepoint\b|release\s+savepoint\b)', re.I)
    for row in rows:
        statements = row['statements']
        require(all(isinstance(s, str) and s.strip() for s in statements), 'Empty statement')
        markers = [(i, head(s).upper()) for i,s in enumerate(statements) if transaction.match(head(s))]
        if markers:
            require(markers == [(0,'BEGIN'),(len(statements)-1,'COMMIT')], 'Unreviewed transaction control: '+row['version'])
            wrapped += 1
            statements = statements[1:-1]
        for s in statements:
            if re.match(r'(?i)^set\s+constraints\b', head(s)):
                require(row['version'] not in explicit_modes, 'Unexpected repeated constraint mode')
                explicit_modes[row['version']] = ' '.join(head(s).lower().split())
            require(not re.match(r'(?i)^(?:create\s+(?:unique\s+)?index\s+concurrently\b|vacuum\b|alter\s+system\b|create\s+database\b|drop\s+database\b|prepare\s+transaction\b)', head(s)), 'Unreviewed atomic restriction')
            require(not re.match(r'(?m)^\\', head(s)), 'Unexpected psql metacommand')
        result.append((row,statements))
    require(wrapped == TX_VERSIONS, 'Transaction-wrapper inventory mismatch')
    require(explicit_modes == EXPLICIT_CONSTRAINT_MODES, 'Unreviewed constraint-mode statement')
    return result


def ledger_insert(row):
    # All strings are from the hash-pinned native ledger, not from user input.
    data = json.dumps(row, ensure_ascii=False, separators=(',',':'))
    tag = '$c2_'+sha(data.encode())[:24]+'$'
    require(tag not in data, 'Unexpected dollar tag collision')
    return ('INSERT INTO supabase_migrations.schema_migrations(version,name,statements) '
            'SELECT version,name,statements FROM jsonb_to_record('+tag+data+tag+'::jsonb) '
            'AS m(version text,name text,statements text[]);\n')


def scheduler_guard():
    return f"""DO $c2$ BEGIN
      IF to_regclass('cron.job') IS NOT NULL THEN
        IF EXISTS(SELECT 1 FROM cron.job WHERE jobname IS NULL OR jobname NOT IN ({SCHEDULER_NAMES})) THEN
          RAISE EXCEPTION 'Unreviewed scheduler job'; END IF;
        PERFORM cron.alter_job(jobid,active=>false) FROM cron.job WHERE active;
        IF EXISTS(SELECT 1 FROM cron.job WHERE active) THEN RAISE EXCEPTION 'Active scheduler job'; END IF;
      END IF;
      IF to_regclass('net.http_request_queue') IS NOT NULL THEN
        IF EXISTS(SELECT 1 FROM net.http_request_queue) THEN RAISE EXCEPTION 'Unexpected HTTP queue'; END IF;
      END IF;
    END $c2$;\n"""


def migration_boundary(version):
    # Native commits validate deferred constraints and reset SET CONSTRAINTS
    # modes. Preserve those checks at the same boundaries without committing.
    # Never use SET CONSTRAINTS ALL: it could change the mode of subsequently
    # created constraints. Qualify each catalog name and reject mixed defaults.
    checks = ''
    if version in EXPLICIT_CONSTRAINT_MODES:
        checks = """
      IF (SELECT count(*) FROM pg_catalog.pg_constraint c
          WHERE c.connamespace='public'::regnamespace
            AND c.condeferrable AND c.condeferred
            AND ((c.conname='validate_sellertray_installment_template_header'
                  AND c.conrelid='public.sellertray_installment_schedule_templates'::regclass)
              OR (c.conname='validate_sellertray_installment_template_line'
                  AND c.conrelid='public.sellertray_installment_schedule_template_lines'::regclass))) <> 2
      THEN RAISE EXCEPTION 'Installment validation default changed'; END IF;
"""
    return """DO $c2_boundary$
    DECLARE r record;
    BEGIN
""" + checks + """
      FOR r IN
        SELECT n.nspname, c.conname,
               bool_and(c.condeferrable AND c.condeferred) AS compatible
        FROM pg_catalog.pg_constraint c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.connamespace
        GROUP BY n.nspname, c.conname
        HAVING bool_or(c.condeferrable AND c.condeferred)
        ORDER BY n.nspname COLLATE "C",c.conname COLLATE "C"
      LOOP
        IF NOT r.compatible THEN
          RAISE EXCEPTION 'Ambiguous deferrable constraint name %.%',r.nspname,r.conname;
        END IF;
        EXECUTE format('SET CONSTRAINTS %I.%I IMMEDIATE',r.nspname,r.conname);
        EXECUTE format('SET CONSTRAINTS %I.%I DEFERRED',r.nspname,r.conname);
      END LOOP;
    END $c2_boundary$;
"""


def render(rows, fail_after=0):
    require(fail_after in (0,284), 'Unsupported fault injection point')
    yield 'BEGIN ISOLATION LEVEL REPEATABLE READ;\nSET LOCAL lock_timeout=\'2s\';\nSET LOCAL statement_timeout=\'120s\';\n'
    yield f"DO $c2$ BEGIN IF NOT ({APP_EMPTY}) OR EXISTS(SELECT 1 FROM supabase_migrations.schema_migrations) THEN RAISE EXCEPTION 'Not an empty local baseline'; END IF; END $c2$;\n"
    for n, (row, statements) in enumerate(execution_statements(rows), 1):
        yield f"\\echo C2_MIGRATION {n} {row['version']}\n"
        for s in statements:
            yield s+'\n;\n'
        yield migration_boundary(row['version'])
        if row['version'] in {'20260910234500','20260913002145','20260913023000','20261026073126'}:
            yield scheduler_guard()
        yield ledger_insert(row)
        if n == fail_after:
            yield "DO $c2$ BEGIN RAISE EXCEPTION 'C2_EXPECTED_INJECTED_FAILURE'; END $c2$;\n"
    yield scheduler_guard()
    yield "DO $c2$ BEGIN IF (SELECT count(*) FROM public.tenants)<>0 OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>568 THEN RAISE EXCEPTION 'Final atomic baseline mismatch'; END IF; END $c2$;\n"
    yield 'COMMIT;\n'


class LocalCI:
    def __init__(self):
        require(os.environ.get('GITHUB_ACTIONS')=='true', 'Disposable GitHub CI only')
        self.env={'PATH':os.environ['PATH'],'PGPASSWORD':'postgres','PGCONNECT_TIMEOUT':'8'}
        self.args=['psql','-XqAtw','-v','ON_ERROR_STOP=1','-h','127.0.0.1','-p','54322','-U','postgres','-d','postgres']
    def sql(self,sql):
        r=subprocess.run(self.args,input=sql,text=True,capture_output=True,env=self.env,timeout=60)
        require(r.returncode==0,'Local probe failed: '+r.stderr[-1500:])
        return r.stdout.strip()
    def run(self,p,expect_failure=False):
        with p.open('r') as source, p.with_suffix('.log').open('w') as log:
            r=subprocess.run(self.args,stdin=source,stdout=log,stderr=subprocess.STDOUT,env=self.env,timeout=1200)
        data=p.with_suffix('.log').read_text(errors='replace')
        if expect_failure:
            require(r.returncode!=0 and 'C2_EXPECTED_INJECTED_FAILURE' in data,'Unexpected failure: '+data[-2500:])
        else:
            require(r.returncode==0,'Atomic replay failed: '+data[-2500:])
    def empty(self):
        require(self.sql('SELECT ('+APP_EMPTY+') AND NOT EXISTS(SELECT 1 FROM supabase_migrations.schema_migrations);')=='t','Empty baseline mismatch')


def main():
    a=argparse.ArgumentParser(description=__doc__)
    a.add_argument('--artifact',type=Path,required=True)
    args=a.parse_args()
    rows=read_ledger(args.artifact)
    execution_statements(rows)
    spec=importlib.util.spec_from_file_location('native',ROOT/'scripts/qa/c2-method-b-ledger.py')
    m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    require(m.verify_sources(ROOT)==read_manifest(args.artifact),'Repository source mismatch')
    db=LocalCI()
    require(db.sql('SELECT current_database()=\'postgres\' AND current_user=\'postgres\' AND inet_server_addr() IS NOT NULL;')=='t','Local connection identity mismatch')
    # An empty native reset can omit the ledger; use its native 3-column layout.
    db.sql('CREATE SCHEMA IF NOT EXISTS supabase_migrations; CREATE TABLE IF NOT EXISTS supabase_migrations.schema_migrations(version text PRIMARY KEY, statements text[], name text);')
    db.empty()
    with tempfile.TemporaryDirectory(prefix='c2-atomic-') as temp:
        p=Path(temp)/'failure.sql'; p.write_text(''.join(render(rows,284)))
        db.run(p,True); db.empty()
        print('ATOMIC_INJECTED_FAILURE_ROLLBACK=PASS',flush=True)
        p=Path(temp)/'success.sql'; p.write_text(''.join(render(rows)))
        db.run(p)
    result=m.verify_rows(m.verify_sources(ROOT),m.read_local())
    require(result==FINAL_PIN,'Native statement ledger divergence')
    print('ATOMIC_LEDGER_SHA256='+result)
    print('ATOMIC_CLEAN_REPLAY=PASS')


if __name__=='__main__':
    main()
