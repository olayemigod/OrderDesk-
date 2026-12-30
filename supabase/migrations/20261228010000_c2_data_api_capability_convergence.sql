-- C2 forward security convergence: retain legitimate retirement-state recovery
-- for members actually removed by the immutable retirement command. Do not allow
-- an arbitrary authenticated Business UUID to become a retirement-status oracle.
-- Preserve the existing service-only/maintenance lookup and public RPC signature.
create or replace function public.sellertray_tenant_is_retired(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path=''
as $function$
  select exists (
    select 1
    from public.tenants t
    where t.id=p_tenant_id
      and t.retired_at is not null
      and (
        -- SECURITY DEFINER changes current_user; use the actual SQL role
        -- selected by the trusted service transport, never a supplied actor ID.
        current_setting('role',true)='service_role'
        or (
          session_user in ('postgres','service_role')
          and current_setting('role',true) in ('none','postgres','service_role')
          and auth.uid() is null
        )
        or (
          auth.uid() is not null
          and exists (
            select 1
            from public.sellertray_membership_events e
            where e.tenant_id=t.id
              and e.subject_user_id=auth.uid()
              and e.event_type='member_removed'
              and e.actor_kind='platform_admin'
              and e.detail->>'source'='business_retirement'
              and e.detail->>'retirementCommandId'=t.retirement_command_id::text
          )
        )
      )
  );
$function$;

revoke execute on function public.sellertray_tenant_is_retired(uuid) from public, anon;
grant execute on function public.sellertray_tenant_is_retired(uuid) to authenticated, service_role;
comment on function public.sellertray_tenant_is_retired(uuid) is
  'Retirement status for trusted service/maintenance or the exact authenticated member removed by the governed retirement command. Other callers receive false, including unknown Business UUIDs. No access or entitlement is granted.';

-- Preserve every existing registered capability and compatibility default.
-- Only register codes already enforced by existing canonical server commands.
-- No grant versions, membership assignments, legal records, or runtime changes.
do $cap$
declare
  v_predicate text;
begin
  select pg_get_expr(c.conbin,c.conrelid) into strict v_predicate
  from pg_constraint c
  where c.conrelid='public.platform_admin_capability_grant_versions'::regclass
    and c.conname='platform_admin_capability_code_check'
    and c.contype='c';

  if position('admin.order_forms.publish' in v_predicate)=0
     or position('admin.order_forms.issue' in v_predicate)=0
     or position('admin.merchant_ownership.transfer' in v_predicate)=0 then
    alter table public.platform_admin_capability_grant_versions
      drop constraint platform_admin_capability_code_check;
    execute format(
      'alter table public.platform_admin_capability_grant_versions add constraint platform_admin_capability_code_check check ((%s) or capability_code in (%L,%L,%L))',
      v_predicate,'admin.order_forms.publish','admin.order_forms.issue','admin.merchant_ownership.transfer');
  end if;
end;
$cap$;

comment on constraint platform_admin_capability_code_check
  on public.platform_admin_capability_grant_versions is
  'Registered ProcessEdge Admin capability codes, including explicit scoped Order Form publication/issuance and Business ownership transfer; registration alone is not a grant.';
