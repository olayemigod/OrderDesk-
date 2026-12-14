\set ON_ERROR_STOP on
\pset pager off
begin read only;
set local statement_timeout = '60s';
set local search_path = pg_catalog;

-- Catalog-only discovery on the disposable, fully replayed CI database.
-- Name-based source matching is intentionally conservative: overloads and
-- comments can cause false positives; dynamic SQL can hide dependencies.
-- These are review candidates, not proof that a path is reachable or unsafe.
with recursive
routines as materialized (
  select p.oid, n.nspname, p.proname,
         format('%I.%I(%s)',n.nspname,p.proname,pg_get_function_identity_arguments(p.oid)) as identity,
         p.prosrc, p.prosecdef
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname in ('public','sellertray_private') and p.prokind in ('f','p')
),
seeds as (
  select oid, proname::text as seed from routines where proname in (
    'orderdesk_subscription_can_write',
    'sellertray_user_can_operate_branch',
    'sellertray_current_branch_operational_access_internal',
    'sellertray_current_branch_commercial_access_internal',
    'sellertray_branch_runtime_cutover_candidate_internal',
    'resolve_sellertray_branch_entitlement'
  )
),
edges as materialized (
  select distinct caller.oid as caller, callee.oid as callee
  from routines caller
  cross join lateral regexp_matches(lower(caller.prosrc),'([a-z_][a-z_0-9]*)[[:space:]]*[(]','g') as m(parts)
  join routines callee on callee.proname=(m.parts)[1]
  where caller.oid<>callee.oid
),
reachable(oid,seed) as (
  select oid,seed from seeds
  union
  select e.caller,r.seed from reachable r join edges e on e.callee=r.oid
),
routine_summary as (
  select oid,string_agg(distinct seed,', ' order by seed) as authorities
  from reachable group by oid
),
expression_objects as (
  select 'RLS '||cmd as kind,
         format('%I.%I / %I',schemaname,tablename,policyname) as identity,
         array_to_string(roles,',') as flags,
         coalesce(qual,'')||' '||coalesce(with_check,'') as definition
  from pg_policies where schemaname in ('public','sellertray_private')
  union all
  select 'VIEW',format('%I.%I',schemaname,viewname),'',definition
  from pg_views where schemaname in ('public','sellertray_private')
  union all
  select 'MATERIALIZED VIEW',format('%I.%I',schemaname,matviewname),'',definition
  from pg_matviews where schemaname in ('public','sellertray_private')
),
expression_summary as (
  select x.kind,x.identity,x.flags,string_agg(distinct a.seed,', ' order by a.seed) as authorities
  from expression_objects x
  cross join lateral regexp_matches(lower(x.definition),'([a-z_][a-z_0-9]*)[[:space:]]*[(]','g') as m(parts)
  join routines r on r.proname=(m.parts)[1]
  join reachable a on a.oid=r.oid
  group by x.kind,x.identity,x.flags
),
report as (
  select 'ROUTINE' as kind,r.identity,
    concat_ws(',',
      case when r.prosecdef then 'security_definer' else 'security_invoker' end,
      case when has_function_privilege('anon',r.oid,'EXECUTE') then 'anon_execute' end,
      case when has_function_privilege('authenticated',r.oid,'EXECUTE') then 'authenticated_execute' end,
      case when has_function_privilege('service_role',r.oid,'EXECUTE') then 'service_execute' end,
      case when exists(select 1 from edges e join seeds s on s.oid=e.callee
        where e.caller=r.oid and s.seed='orderdesk_subscription_can_write') then 'direct_legacy_reference' end
    ) as flags, a.authorities
  from routines r join routine_summary a on a.oid=r.oid
  union all
  select 'TRIGGER',format('%I.%I / %I',n.nspname,c.relname,t.tgname),
    'enabled='||t.tgenabled::text||'; routine='||r.identity,a.authorities
  from pg_trigger t join pg_class c on c.oid=t.tgrelid
  join pg_namespace n on n.oid=c.relnamespace
  join routines r on r.oid=t.tgfoid join routine_summary a on a.oid=r.oid
  where not t.tgisinternal and n.nspname in ('public','sellertray_private')
  union all
  select kind,identity,flags,authorities from expression_summary
)
select kind,identity,flags,authorities from report order by kind,identity;
rollback;
