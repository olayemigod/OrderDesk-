"""Last check before the disposable SellerTray CI database is destroyed."""
import json
import os
from pathlib import Path
import subprocess
from contextlib import contextmanager


# Never take a database URL from the environment. Run psql inside the local
# database-only container, with no merchant services or external scheduler.
PSQL = [
    "docker", "--host", "unix:///var/run/docker.sock", "exec", "-i",
    "-e", "PGPASSWORD=postgres", "supabase_db_sellertray-ci",
    "psql", "-XqAtw", "-h", "127.0.0.1", "-p", "5432", "-U", "postgres",
    "-d", "postgres", "-v", "ON_ERROR_STOP=1",
]


def fixture():
    if os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("GITHUB_JOB") != "pgtap":
        raise RuntimeError("Requires the disposable Database CI job")
    # Only the CI copy commits setup so both workers can see the same terms.
    # The ordinary pgTAP suite continues to roll back its entire transaction.
    source = Path(__file__).with_name("oa4_setup_readiness_activation.test.sql").read_text()
    before, after = source.split("-- CI expiry concurrency fixture boundary")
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
      if (select count(*) from comp_history) <> 2 or
         (select count(*) from public.sellertray_branch_subscriptions
          where provenance_kind='complimentary' and lifecycle_status='active') <> 3
      then raise exception 'Expected two overdue terms and one current term'; end if;
    end $$;
    commit;
    """
    output = subprocess.run(PSQL, input=sql, text=True, stdout=subprocess.PIPE,
                            check=True, timeout=60).stdout
    if any(line.startswith("not ok") for line in output.splitlines()):
        raise RuntimeError("Setup assertions failed")


@contextmanager
def session():
    with subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        def query(sql):
            proc.stdin.write(sql + "\n\\echo END_OF_RESULT\n")
            proc.stdin.flush()
            rows = []
            for line in proc.stdout:
                if line.strip() == "END_OF_RESULT":
                    return rows
                rows.append(line.strip())
            raise RuntimeError("PostgreSQL session ended before completing the query")

        try:
            query("set lock_timeout='2s'; set statement_timeout='8s'; set idle_in_transaction_session_timeout='20s';")
            yield query
        finally:
            proc.stdin.close()


def dispatch(query, limit, expired, skipped):
    rows = query(f"select sellertray_private.dispatch_due_complimentary_expiry({limit});")
    expected = {"businessCount": int(expired + skipped > 0),
                "expiredCount": expired, "skippedCount": skipped}
    if len(rows) != 1 or json.loads(rows[0]) != expected:
        raise AssertionError((rows, expected))


def run():
    fixture()
    with session() as first, session() as second:
        if first("select pg_backend_pid();") == second("select pg_backend_pid();"):
            raise AssertionError("Expected distinct PostgreSQL backends")
        oldest = """from public.sellertray_branch_subscriptions
            where provenance_kind='complimentary' and lifecycle_status='active'
              and entitlement_period_end<=now()
            order by entitlement_period_end,id limit 1"""
        # Hold each lock separately. If either try-lock or SKIP LOCKED
        # regresses to a blocking operation the session timeout fails the job.
        locks = {
            "command": """select pg_advisory_xact_lock(hashtextextended(
              'sellertray-branch-subscription-command|'||
              md5('sellertray-complimentary-expire|'||tenant_id::text||'|'||id::text)::uuid::text,0)) """ + oldest,
            "branch": """select pg_advisory_xact_lock(hashtextextended(
              'sellertray-branch-subscription|'||tenant_id::text||'|'||branch_id::text,0)) """ + oldest,
            "row": "select id " + oldest + " for update",
        }
        for name, lock in locks.items():
            first("begin;")
            if len(first(lock + ";")) != 1:
                raise AssertionError("Missing lock target")
            dispatch(second, 1, 0, 1)
            first("rollback;")
            second("begin;")
            dispatch(second, 1, 1, 0)
            second("rollback;")
            print(name, "contention skipped and retry succeeded")

        # The first worker has written its event but has not committed.
        # The second still sees both due rows, sharing one Branch lock.
        first("begin;")
        dispatch(first, 1, 1, 0)
        dispatch(second, 2, 0, 2)
        first("rollback;")
        second("begin;")
        dispatch(second, 2, 2, 0)
        dispatch(first, 2, 0, 2)
        second("commit;")
        dispatch(first, 2, 0, 0)
        dispatch(second, 2, 0, 0)
        audit = first("""
          select count(*)=2 and count(distinct s.id)=2 and bool_and(
            s.lifecycle_status='expired' and e.tenant_id=s.tenant_id and e.branch_id=s.branch_id
            and e.effective_at=s.entitlement_period_end and e.actor_kind='system' and e.actor_user_id is null
            and e.command_id=md5('sellertray-complimentary-expire|'||s.tenant_id::text||'|'||s.id::text)::uuid)
          from public.sellertray_branch_subscription_events e
          join public.sellertray_branch_subscriptions s on s.id=e.branch_subscription_id
          where e.event_type='expired' and s.provenance_kind='complimentary';
          select count(*)=1 from public.sellertray_branch_subscriptions
          where provenance_kind='complimentary' and lifecycle_status='active' and entitlement_period_end>now();
        """)
        if audit != ["t", "t"]:
            raise AssertionError("Unexpected expiry evidence or active term")
        print("Two workers: rollback recovered, exactly two scoped events, current term preserved")


if __name__ == "__main__":
    run()
