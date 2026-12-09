begin;

-- Current write authority is still the accepted Business compatibility gate
-- combined with the existing operational Branch assignment. This internal
-- primitive is called by actual command transactions and merchant status.
-- It does not imply any particular action capability.
create function public.sellertray_current_branch_operational_access_internal(
  p_tenant_id uuid,p_branch_id uuid,p_actor_user_id uuid
) returns boolean language sql stable security definer set search_path=''
as $authority$
  select coalesce(
    p_tenant_id is not null and p_branch_id is not null and p_actor_user_id is not null
    and public.orderdesk_subscription_can_write(p_tenant_id)
    and public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,p_actor_user_id),
    false
  );
$authority$;
revoke all on function public.sellertray_current_branch_operational_access_internal(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.sellertray_current_branch_operational_access_internal(uuid,uuid,uuid) to service_role;

-- Service-only dual-read candidate: never used to grant an operational command.
-- Resolve from canonical Branch terms at server time, independently of legacy
-- subscription status. Do not infer a feature or user capability from a term.
create function public.sellertray_branch_runtime_cutover_candidate_internal(
  p_tenant_id uuid,p_branch_id uuid,p_actor_user_id uuid
) returns jsonb language plpgsql stable security definer set search_path=''
as $candidate$
declare
  v_branch jsonb;
  v_scope boolean;
  v_target boolean;
begin
  if p_tenant_id is null or p_branch_id is null or p_actor_user_id is null then
    raise exception 'Business, Branch and operator are required' using errcode='22023';
  end if;
  if not coalesce(public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,p_actor_user_id),false)
    or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
    raise exception 'SellerTray Branch read access required' using errcode='42501';
  end if;
  v_scope:=coalesce(public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,p_actor_user_id),false);
  v_branch:=public.resolve_sellertray_branch_entitlement(p_tenant_id,p_branch_id,now());
  v_target:=v_scope and coalesce(v_branch->>'accessMode'='full',false);
  return jsonb_build_object(
    'tenantId',p_tenant_id,'branchId',p_branch_id,'actorUserId',p_actor_user_id,
    'resolvedAt',now(),'runtimeCutoverActive',false,
    'currentCanWrite',public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id),
    'candidateCanWrite',v_target,'branchEffectiveStatus',v_branch->'effectiveStatus',
    'candidateReasonCode',case when not v_scope then 'branch_scope_restricted'
      else v_branch->>'accessReasonCode' end,
    'features',v_branch->'features','capabilities',v_branch->'capabilities','limits',v_branch->'limits'
  );
end;
$candidate$;
revoke all on function public.sellertray_branch_runtime_cutover_candidate_internal(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.sellertray_branch_runtime_cutover_candidate_internal(uuid,uuid,uuid) to service_role;

-- Converge precisely enumerated existing command boundaries. Preserve earlier
-- Business denial checks and error precedence until the approved cutover;
-- they must be explicitly removed/replaced in the cutover migration, including
-- legacy guards deeper in nested commands/RLS. Keep all financial, stock,
-- role, action capability and idempotency logic in the existing command.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.create_sellertray_pos_order_atomic(uuid,uuid,uuid,uuid,text,text,text,jsonb)'::regprocedure);
  v_pattern text:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  v_replacement text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected operational guards missing: public.create_sellertray_pos_order_atomic(uuid,uuid,uuid,uuid,text,text,text,jsonb)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,v_replacement);
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.create_sellertray_pos_order_idempotent(uuid,uuid,uuid,uuid,text,text,text,jsonb,uuid)'::regprocedure);
  v_pattern text:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  v_replacement text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected operational guards missing: public.create_sellertray_pos_order_idempotent(uuid,uuid,uuid,uuid,text,text,text,jsonb,uuid)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,v_replacement);
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.apply_sellertray_inventory_operation(uuid,uuid,uuid,uuid,text,numeric,text,text,text,text,uuid)'::regprocedure);
  v_pattern text:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  v_replacement text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected operational guards missing: public.apply_sellertray_inventory_operation(uuid,uuid,uuid,uuid,text,numeric,text,text,text,text,uuid)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,v_replacement);
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)'::regprocedure);
  v_pattern text:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_order[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  v_replacement text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id)';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected operational guards missing: public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,v_replacement);
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.record_sellertray_shift_cash_movement(uuid,uuid,text,numeric,text,text,text,text,uuid)'::regprocedure);
  v_pattern text:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_shift[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  v_replacement text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_shift.branch_id,p_actor_user_id)';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected operational guards missing: public.record_sellertray_shift_cash_movement(uuid,uuid,text,numeric,text,text,text,text,uuid)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,v_replacement);
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.receive_sellertray_purchase_order(uuid,uuid,text,text,jsonb)'::regprocedure);
  v_pattern text:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_po[.]branch_id,[[:space:]]*v_user_id[[:space:]]*[)]';
  v_replacement text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_po.branch_id,v_user_id)';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected operational guards missing: public.receive_sellertray_purchase_order(uuid,uuid,text,text,jsonb)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,v_replacement);
end
$migration$;

create or replace function public.get_sellertray_current_branch_access(p_tenant_id uuid,p_branch_id uuid)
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
    and public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,v_actor)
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
