"""Method B qualification. No hosted connection, destructive SQL or history repair."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
PIN = '6fb52811f3cac2f0ea1e72aa913a1848ce755fa1e0138b514f4ffe0c78097c6e'


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def verify_sources(root):
    manifest = root / 'scripts/qa/c2-method-b-568.manifest'
    raw = manifest.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == PIN, 'Manifest digest mismatch')
    entries = raw.decode().splitlines()
    source = root / 'supabase/migrations'
    files = sorted(source.glob('*.sql'))
    require(len(files) == len(entries) == 568, 'Unexpected migration count')
    expected = {}
    for path, entry in zip(files, entries):
        require(path.resolve() == path and path.is_file(), 'Noncanonical source')
        data = path.read_bytes()
        oid = hashlib.sha1(b'blob ' + str(len(data)).encode() + b'\0' + data).hexdigest()
        require(entry == oid + '  ' + path.relative_to(root).as_posix(), 'Migration drift: ' + path.name)
        version, name = path.stem.split('_', 1)
        require(re.fullmatch('[0-9]{14}', version) and version not in expected and name, 'Invalid version')
        expected[version] = name
    return expected


def verify_rows(expected, rows):
    actual = {}
    for row in rows:
        version, name, digest = row.split('|')
        require(version not in actual and re.fullmatch('[0-9a-f]{64}', digest), 'Duplicate or empty ledger entry')
        actual[version] = name
    require(actual == expected, 'Missing, extra or renamed ledger entries')
    return hashlib.sha256('\n'.join(sorted(rows)).encode()).hexdigest()


def read_local():
    require(os.environ.get('GITHUB_ACTIONS') == 'true', 'Disposable CI only')
    # Fixed local database. Do not accept DATABASE_URL, a linked project or ambient PG settings.
    sql = """begin read only;
      select version, name, case when cardinality(statements)>0
      and array_position(statements,null) is null
      then encode(sha256(convert_to(to_jsonb(statements)::text,'UTF8')),'hex') end
      from supabase_migrations.schema_migrations order by version;
      rollback;"""
    result = subprocess.run(['psql', '-XqAtw', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1',
                             '-p', '54322', '-U', 'postgres', '-d', 'postgres'],
                            input=sql, capture_output=True, text=True, timeout=30,
                            env={'PATH': os.environ['PATH'], 'PGPASSWORD': 'postgres', 'PGCONNECT_TIMEOUT': '5'})
    require(result.returncode == 0, 'Local ledger read failed')
    return result.stdout.splitlines()


if __name__ == '__main__':
    expected = verify_sources(ROOT)
    print('VERIFIED_SOURCES', len(expected))
    if sys.argv[1:] == ['--readback']:
        actual = verify_rows(expected, read_local())
        print('LEDGER_SHA256', actual)
        require(actual == '1f4204c94725bd8cfb4749f05392e30c470753dd3fcbfe546852647693314055',
            'CLI statement ledger differs from the verified clean replay')
    else:
        require(not sys.argv[1:], 'Unsupported arguments')
