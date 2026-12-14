begin;

-- A platform operator reviews the Branch subject, never impersonates a
-- merchant cashier. This is a bounded read-only projection, not a grant.
create function public.list_sellertray_admin_branch_access_internal(
  p_actor_user_id uuid,p_tenant_id uuid,p_after_branch_id uuid,p_limit integer
) returns jsonb language plpgsql stable security definer set search_path=''
as $admin_read$
declare
  v_now timestamptz:=now();
  v_items jsonb;
  v_more boolean;
  v_next uuid;
  v_current boolean;
begin
  if p_tenant_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.merchants.read',p_tenant_id,v_now),false) then
    raise exception 'Merchant read capability required' using errcode='42501';
  end if;
  if p_limit is null or p_limit<1 or p_limit>50 then
    raise exception 'Invalid Branch access page' using errcode='22023';
  end if;
  if not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
    raise exception 'Active Business not found' using errcode='P0002';
  end if;
  if p_after_branch_id is not null and not exists(select 1 from public.branches b
      where b.tenant_id=p_tenant_id and b.id=p_after_branch_id) then
    raise exception 'Invalid Branch access page' using errcode='22023';
  end if;
  v_current:=public.orderdesk_subscription_can_write(p_tenant_id);
  with candidates as materialized (
    select b.id,b.name,b.code,b.is_active from public.branches b
    where b.tenant_id=p_tenant_id and (p_after_branch_id is null or b.id>p_after_branch_id)
    order by b.id limit p_limit+1
  ), page as materialized (
    select * from candidates order by id limit p_limit
  ), resolved as (
    select p.*,public.resolve_sellertray_branch_entitlement(p_tenant_id,p.id,v_now) as entitlement from page p
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'branchId',id,'branchName',name,'branchCode',code,'branchActive',is_active,
    'currentAvailable',is_active and v_current,
    'currentReasonCode',case when not is_active then 'branch_inactive'
      when not v_current then 'business_access_restricted' else null end,
    'subscriptionFound',entitlement->'subscriptionFound',
    'effectiveStatus',entitlement->'effectiveStatus',
    'accessMode',entitlement->'accessMode',
    'reasonCode',entitlement->'accessReasonCode',
    'planName',entitlement->'planName','billingCycle',entitlement->'billingCycle',
    'periodEnd',entitlement->'entitlementPeriodEnd',
    'setupReady',entitlement->'setupReady','settlementQualified',entitlement->'settlementQualified'
  ) order by id),'[]'::jsonb),
  (select count(*)>p_limit from candidates),
  (select id from page order by id desc limit 1)
  into v_items,v_more,v_next from resolved;
  return jsonb_build_object('tenantId',p_tenant_id,'resolvedAt',v_now,
    'runtimeCutoverActive',false,'items',v_items,
    'nextAfterBranchId',case when v_more then v_next else null end);
end;
$admin_read$;
revoke all on function public.list_sellertray_admin_branch_access_internal(uuid,uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.list_sellertray_admin_branch_access_internal(uuid,uuid,uuid,integer) to service_role;
comment on function public.list_sellertray_admin_branch_access_internal(uuid,uuid,uuid,integer) is
'Capability and Business scoped, server-time read-only comparison of current Business/Branch availability before staff permissions and target governed Branch subscription. No mutation or actor impersonation.';
commit;
