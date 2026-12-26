"""Two-session Agreement Package worker proof, disposable Database CI only.

The fixture commits synthetic data in a local container, then proves lock
skipping and rollback/retry. Reuse the existing CI-only psql session helper.
"""
import json
import os
from pathlib import Path
import subprocess
from complimentary_expiry_concurrency import PSQL, session


def run_sql(sql):
    return subprocess.run(PSQL, input=sql, text=True, stdout=subprocess.PIPE,
                          check=True, timeout=60).stdout


def fixture():
    if os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("GITHUB_JOB") != "pgtap":
        raise RuntimeError("Requires the disposable Database CI job")
    source = Path(__file__).with_name("c2_branch_order_form_legal_proof.test.sql").read_text()
    before, after = source.split("-- CI agreement dispatcher fixture boundary")
    if not before.startswith("begin;") or "rollback;" not in after:
        raise RuntimeError("Unexpected fixture transaction")
    sql = """
    do $$ begin
      if exists(select from public.tenants) or exists(select from auth.users) then
        raise exception 'Requires an empty disposable database';
      end if;
    end $$;
    """ + before + """
    select * from extensions.finish();
    do $$ begin
      if (select count(*) from public.sellertray_agreement_package_processing
          where status='pending' and attempt_count=0) <> 1
      then raise exception 'Expected exactly one pending synthetic purchase'; end if;
    end $$;
    commit;
    """
    output = run_sql(sql)
    if any(line.startswith("not ok") for line in output.splitlines()):
        raise AssertionError("Setup assertions failed")


def dispatch(query, processed):
    rows = query("select sellertray_private.dispatch_next_agreement_package_internal();")
    if len(rows) != 1:
        raise AssertionError(rows)
    result = json.loads(rows[0])
    if result.get("processed") != processed:
        raise AssertionError(result)
    if processed and result.get("processingStatus") != "resolved":
        raise AssertionError(result)
    return result


def run():
    fixture()
    with session() as first, session() as second:
        if first("select pg_backend_pid();") == second("select pg_backend_pid();"):
            raise AssertionError("Expected distinct backends")
        first("begin;")
        if len(first("""
          select o.id from public.sellertray_commercial_orders o
          join public.sellertray_agreement_package_processing p
            on p.tenant_id=o.tenant_id and p.commercial_order_id=o.id
          where p.status='pending' for update of o;
        """)) != 1:
            raise AssertionError("Missing canonical order")
        dispatch(second, 0)
        first("rollback;")

        first("begin;")
        initial = dispatch(first, 1)
        dispatch(second, 0)
        first("rollback;")

        second("begin;")
        repeated = dispatch(second, 1)
        if initial.get("processingId") != repeated.get("processingId"):
            raise AssertionError("Retry changed processing identity")
        dispatch(first, 0)
        second("commit;")
        dispatch(first, 0)
        dispatch(second, 0)

        if first("""
          select count(*)=1 and bool_and(status='resolved' and attempt_count=1)
            from public.sellertray_agreement_package_processing;
          select count(*)=1 from public.sellertray_commercial_order_forms;
          select count(*)=2 from public.sellertray_agreement_packages;
          select count(*)=0 from public.sellertray_order_form_confirmations;
          select count(*)=0 from public.sellertray_branch_subscriptions;
        """) != ["t"] * 5:
            raise AssertionError("Duplicate or fabricated commercial/legal evidence")
        print("Agreement dispatcher: locked order skipped, rollback recovered, one committed attempt")


if __name__ == "__main__":
    run()
