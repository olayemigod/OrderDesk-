"""Run the seven reconciled tests only against the disposable CI cluster."""
import os
import re
import subprocess
from pathlib import Path

PLANS = [
  [
    "supabase/tests/c2_audit_v3_branch_isolation.test.sql",
    18
  ],
  [
    "supabase/tests/c2_audit_v3_catalogue_audit.test.sql",
    10
  ],
  [
    "supabase/tests/c2_audit_v3_catalogue_authorization.test.sql",
    14
  ],
  [
    "supabase/tests/c2_audit_v3_membership.test.sql",
    6
  ],
  [
    "supabase/tests/c2_audit_v3_one_off.test.sql",
    6
  ],
  [
    "supabase/tests/phase1_order_item_catalogue_resolution.test.sql",
    18
  ],
  [
    "supabase/tests/sellertray_order_item_catalogue_authority_runtime_parity.test.sql",
    23
  ]
]


def valid(output, plan):
    lines = output.splitlines()
    return ([x for x in lines if re.fullmatch(r'1\.\.\d+', x)] == [f'1..{plan}']
            and [int(i) for i in re.findall(r'^ok (\d+)\b', output, re.M)] == list(range(1, plan+1))
            and not re.search(r'(?im)^(not ok|Bail out!|# Looks like|# Failed test|ok .*#\s*(skip|todo)\b)', output))


if __name__ == '__main__':
    if os.getenv('GITHUB_ACTIONS') != 'true':
        raise SystemExit('Disposable CI only')
    total = 0
    for path, plan in PLANS:
        sql = Path(path).read_text()
        if not sql.strip().lower().endswith('rollback;'):
            raise SystemExit('Missing rollback: '+path)
        run = subprocess.run(['psql', '-XqAtw', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1',
                              '-p', '54322', '-U', 'postgres', '-d', 'postgres'],
                             env={'PATH': os.environ['PATH'], 'PGPASSWORD':'postgres'},
                             input=sql, text=True, capture_output=True, timeout=120)
        passed = run.returncode == 0 and valid(run.stdout, plan)
        print(path, plan, 'PASS' if passed else 'FAIL')
        if passed:
            total += plan
    print('Targeted pgTAP assertions verified', total, 'of 95')
    if total != 95:
        raise SystemExit(1)
