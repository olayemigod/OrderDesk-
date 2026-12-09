begin;

-- The current operational status is a read projection, not a new write gate.
-- Keep the Branch-owned target and legacy runtime visibly separate until the
-- approved cutover. Never accept a client-supplied actor or resolution time.
create function public.get_sellertray_current_branch_access(p_tenant_id uuid,p_branch_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $projection$
declare
  v_actor uuid:=(select auth.uid());
  v_role text;
  v_branch jsonb;
  v_legacy jsonb;
  v_status text;
  v_reason text;
  v_allowed boolean;
  v_end timestamptz;
  v_recovery text;
  v_now timestamptz:=now();
begin
  if p_tenant_id is null or p_branch_id is null then
    raise exception 'Business and Branch required' using errcode='22023';
  end if;
  if v_actor is null or not coalesce(public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,v_actor),false)
    or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
    raise exception 'SellerTray Branch read access required' using errcode='42501';
  end if;
  select m.role into strict v_role from public.tenant_members m
  where m.tenant_id=p_tenant_id and m.user_id=v_actor;
  v_branch:=public.resolve_sellertray_branch_entitlement(p_tenant_id,p_branch_id,v_now);
  v_legacy:=v_branch#>'{legacyCompatibility,access}';
  v_allowed:=coalesce((v_branch->>'branchActive')::boolean,false)
    and coalesce(public.sellertray_user_can_access_branch(p_tenant_id,p_branch_id,v_actor),false)
    and coalesce(public.orderdesk_subscription_can_write(p_tenant_id),false)
    and coalesce(v_legacy->>'accessMode'='full',false);
  v_end:=nullif(v_legacy->>'offlineWriteAllowedUntil','')::timestamptz;
  if v_end is not null and v_end<=v_now then v_allowed:=false; end if;
  v_status:=case
    when not coalesce((v_branch->>'branchActive')::boolean,false) then 'inactive'
    when v_allowed then 'available'
    when v_legacy->>'effectiveStatus'='pending_setup' then 'preparation'
    when v_legacy->>'effectiveStatus' in ('past_due','trial_expired','grace_expired') then 'expired'
    when v_legacy->>'effectiveStatus'='suspended' then 'suspended'
    when v_legacy->>'effectiveStatus'='cancelled' then 'cancelled'
    else 'restricted' end;
  v_reason:=case v_status
    when 'available' then null
    when 'inactive' then 'branch_inactive'
    when 'preparation' then 'purchase_or_setup_required'
    when 'expired' then 'subscription_expired'
    when 'suspended' then 'subscription_suspended'
    when 'cancelled' then 'subscription_cancelled'
    else 'operational_access_restricted' end;
  -- This is a navigation suggestion, not permission to purchase, cancel,
  -- replace or activate. Existing commercial commands verify those separately.
  v_recovery:=case
    when v_allowed then null
    when v_role='staff' then 'contact_business_owner'
    when v_status='inactive' then 'review_branch'
    when v_role in ('owner','manager') then 'review_billing'
    else 'contact_business_owner' end;
  return jsonb_build_object(
    'version',1,'tenantId',p_tenant_id,'branchId',p_branch_id,'actorUserId',v_actor,
    'offlineValidUntil',case when v_allowed then least(v_now+interval '24 hours',coalesce(v_end,'infinity'::timestamptz)) else null end,
    'resolvedAt',v_now,'runtimeAuthority','business_compatibility',
    'runtimeCutoverActive',false,'effectiveStatus',v_status,
    'accessMode',case when v_allowed then 'full' else 'read_only' end,
    'reasonCode',v_reason,'validUntil',v_end,'recoveryAction',v_recovery,
    'branchSubscription',jsonb_build_object(
      'found',v_branch->'subscriptionFound','effectiveStatus',v_branch->'effectiveStatus',
      'accessMode',v_branch->'accessMode','reasonCode',v_branch->'accessReasonCode',
      'periodEnd',v_branch->'entitlementPeriodEnd','planName',v_branch->'planName')
  );
end;
$projection$;
revoke all on function public.get_sellertray_current_branch_access(uuid,uuid) from public,anon,service_role;
grant execute on function public.get_sellertray_current_branch_access(uuid,uuid) to authenticated;
comment on function public.get_sellertray_current_branch_access(uuid,uuid) is
'Selected-Branch read status with server time and authenticated identity; current compatibility access and future Branch subscription remain distinct. Not an operational write permission.';
commit;
