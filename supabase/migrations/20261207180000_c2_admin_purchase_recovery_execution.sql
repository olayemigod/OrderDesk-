begin;
-- Admin execution uses the existing commercial disposition commands.
-- Conservative first transport: replacement preserves original plan/Branches;
-- current governed prices and a fresh Order Form are created by the authority.
create function public.get_sellertray_purchase_recovery_execution_internal(
  p_tenant_id uuid,p_order_id uuid,p_actor_user_id uuid
) returns jsonb language plpgsql stable security invoker set search_path=''
as $candidate$
declare
  v_request public.sellertray_commercial_recovery_requests%rowtype;
  v_review public.sellertray_commercial_recovery_reviews%rowtype;
  v_assessment jsonb;
  v_disposition jsonb;
  v_plan text;
  v_branches uuid[];
  v_names jsonb;
  v_eligible boolean:=false;
  v_blocker text:='current_review_required';
begin
  if not coalesce(public.platform_admin_has_capability(p_actor_user_id,'admin.installments.manage',p_tenant_id,now()),false)
    or p_tenant_id is null then
    raise exception 'Commercial installment management capability required' using errcode='42501';
  end if;
  if not exists(select 1 from public.sellertray_commercial_orders o where o.tenant_id=p_tenant_id and o.id=p_order_id) then
    raise exception 'Commercial purchase not found for this Business' using errcode='22023';
  end if;
  select q.* into v_request from public.sellertray_commercial_recovery_requests q
  where q.tenant_id=p_tenant_id and q.commercial_order_id=p_order_id order by q.requested_at desc,q.id desc limit 1;
  select q.* into v_review from public.sellertray_commercial_recovery_reviews q
  where q.tenant_id=p_tenant_id and q.commercial_order_id=p_order_id order by q.reviewed_at desc,q.id desc limit 1;
  v_disposition:=public.get_sellertray_commercial_purchase_disposition_internal(p_tenant_id,p_order_id);
  v_assessment:=public.assess_sellertray_commercial_purchase_recovery_internal(p_tenant_id,p_order_id);
  if v_disposition->>'purchaseDisposition'='replaced' or
    (v_disposition->>'purchaseDisposition'='cancelled' and v_request.requested_action='cancel') then
    v_blocker:='purchase_already_closed';
  elsif v_request.id is null or v_review.id is null or v_review.request_id is distinct from v_request.id
    or v_review.outcome<>'unpaid_candidate' then
    v_blocker:='current_review_required';
  elsif not exists(select 1 from public.tenant_members m where m.tenant_id=p_tenant_id
    and m.user_id=v_request.requested_by_user_id and m.role='owner') then
    v_blocker:='owner_request_no_longer_authorized';
  elsif v_assessment is distinct from v_review.assessment_snapshot
    or v_assessment->>'reviewCode' is distinct from 'review_unpaid_purchase'
    or v_assessment->>'providerVerificationRequired' is distinct from 'false'
    or v_assessment->>'hasConfirmedContractEvidence' is distinct from 'false'
    or v_assessment->>'hasSetupEvidence' is distinct from 'false'
    or v_assessment->>'hasEntitlementEvidence' is distinct from 'false'
    or exists(select 1 from public.sellertray_branch_subscriptions b where b.tenant_id=p_tenant_id and b.commercial_order_id=p_order_id) then
    v_blocker:='evidence_requires_review';
  elsif v_request.requested_action='cancel' then
    v_eligible:=true; v_blocker:=null;
  elsif v_request.requested_action='replace' then
    select s.plan_code into v_plan from public.sellertray_commercial_order_price_snapshots s
    where s.tenant_id=p_tenant_id and s.commercial_order_id=p_order_id and s.line_type='subscription' and s.billing_cycle='yearly';
    select array_agg(distinct s.branch_id order by s.branch_id) into v_branches
    from public.sellertray_commercial_order_price_snapshots s
    where s.tenant_id=p_tenant_id and s.commercial_order_id=p_order_id and s.line_type='branch_setup' and s.branch_id is not null;
    select coalesce(jsonb_agg(b.name order by b.id),'[]'::jsonb) into v_names from public.branches b
    where b.tenant_id=p_tenant_id and b.id=any(v_branches) and b.is_active;
    if v_plan is null or coalesce(cardinality(v_branches),0)=0
      or jsonb_array_length(v_names)<>cardinality(v_branches)
      or not exists(select 1 from public.subscription_plans p where p.code=v_plan and p.is_active)
      or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null)
      or not exists(select 1 from public.tenant_subscriptions s where s.tenant_id=p_tenant_id and s.status='trial')
      or public.sellertray_master_agreement_accepted_at(p_tenant_id,now()) is null then
      v_blocker:='replacement_selection_requires_review';
    else
      v_eligible:=true; v_blocker:=null;
    end if;
  end if;
  return jsonb_build_object('eligibleForExecutionReview',v_eligible,'blocker',v_blocker,
    'requestedAction',v_request.requested_action,'reviewId',v_review.id,
    'replacementSelection',case when v_request.requested_action='replace' then jsonb_build_object(
      'planCode',v_plan,'branchIds',to_jsonb(v_branches),'branchNames',v_names,'billingCycle','yearly') else null end);
end;
$candidate$;
revoke all on function public.get_sellertray_purchase_recovery_execution_internal(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_sellertray_purchase_recovery_execution_internal(uuid,uuid,uuid) to service_role;

create function public.execute_sellertray_admin_purchase_recovery_internal(
 p_tenant_id uuid,p_order_id uuid,p_review_id uuid,p_command_id uuid,p_action text,p_reason text,p_actor_user_id uuid
) returns jsonb language plpgsql security definer set search_path=''
as $execute$
declare
  v_candidate jsonb;
  v_plan text;
  v_branches uuid[];
  v_is_replay boolean;
begin
  if p_tenant_id is null or not coalesce(public.platform_admin_has_capability(p_actor_user_id,'admin.installments.manage',p_tenant_id,now()),false) then
    raise exception 'Commercial installment management capability required' using errcode='42501';
  end if;
  if p_order_id is null or p_review_id is null or p_command_id is null or p_action is null or p_action not in ('cancel','replace')
    or char_length(btrim(coalesce(p_reason,''))) not between 6 and 1000 then
    raise exception 'Purchase, review, command and execution reason required' using errcode='22023';
  end if;
  -- Match the replacement authority's tenant-before-order lock hierarchy.
  if p_action='replace' then
    perform 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null for update;
    if not found then raise exception 'Active Business is required for replacement' using errcode='23514'; end if;
  end if;
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_order_id);
  if p_action='cancel' then
    select exists(select 1 from public.sellertray_commercial_purchase_cancellations c where c.command_id=p_command_id) into v_is_replay;
  else
    select exists(select 1 from public.sellertray_commercial_purchase_replacements l where l.command_id=p_command_id) into v_is_replay;
  end if;
  if not v_is_replay then
    v_candidate:=public.get_sellertray_purchase_recovery_execution_internal(p_tenant_id,p_order_id,p_actor_user_id);
    if v_candidate->>'eligibleForExecutionReview' is distinct from 'true'
      or v_candidate->>'requestedAction' is distinct from p_action or v_candidate->>'reviewId' is distinct from p_review_id::text then
      raise exception 'Current recovery execution evidence changed; inspect purchase again' using errcode='23514';
    end if;
  end if;
  if p_action='cancel' then
    return public.cancel_sellertray_unpaid_commercial_purchase_internal(p_tenant_id,p_order_id,p_review_id,p_command_id,p_reason,p_actor_user_id);
  end if;
  -- Derive only from immutable original snapshots, including on retries.
  select s.plan_code into strict v_plan from public.sellertray_commercial_order_price_snapshots s
  where s.tenant_id=p_tenant_id and s.commercial_order_id=p_order_id and s.line_type='subscription' and s.billing_cycle='yearly';
  select array_agg(distinct s.branch_id order by s.branch_id) into v_branches from public.sellertray_commercial_order_price_snapshots s
  where s.tenant_id=p_tenant_id and s.commercial_order_id=p_order_id and s.line_type='branch_setup' and s.branch_id is not null;
  return public.replace_sellertray_unpaid_commercial_purchase_internal(
    p_tenant_id,p_order_id,p_review_id,p_command_id,v_plan,v_branches,p_reason,p_actor_user_id);
end;
$execute$;
revoke all on function public.execute_sellertray_admin_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,uuid) from public,anon,authenticated;
grant execute on function public.execute_sellertray_admin_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,uuid) to service_role;

create or replace function public.get_sellertray_commercial_recovery_status_internal(
  p_tenant_id uuid,p_commercial_order_id uuid,p_actor_user_id uuid,p_admin boolean
)
returns jsonb language plpgsql stable security invoker set search_path=''
as $status$
declare
  v_request public.sellertray_commercial_recovery_requests%rowtype;
  v_review public.sellertray_commercial_recovery_reviews%rowtype;
  v_disposition jsonb;
  v_owner boolean:=false;
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_actor_user_id is null or p_admin is null then
    raise exception 'Business, purchase and actor are required' using errcode='22023';
  end if;
  if p_admin then
    if not public.platform_admin_has_capability(p_actor_user_id,'admin.installments.manage',p_tenant_id,now()) then
      raise exception 'Commercial installment management capability required' using errcode='42501';
    end if;
  else
    if not exists(select 1 from public.tenant_members m where m.tenant_id=p_tenant_id
      and m.user_id=p_actor_user_id and m.role in ('owner','manager')) then
      raise exception 'Merchant billing access requires an Owner or Manager' using errcode='42501';
    end if;
    v_owner:=exists(select 1 from public.tenant_members m where m.tenant_id=p_tenant_id and m.user_id=p_actor_user_id and m.role='owner');
  end if;
  if not exists(select 1 from public.sellertray_commercial_orders o where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id) then
    raise exception 'Commercial purchase not found for this Business' using errcode='22023';
  end if;
  select q.* into v_request from public.sellertray_commercial_recovery_requests q
  where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id
  order by q.requested_at desc,q.id desc limit 1;
  select q.* into v_review from public.sellertray_commercial_recovery_reviews q
  where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id and q.request_id=v_request.id
  order by q.reviewed_at desc,q.id desc limit 1;
  v_disposition:=public.get_sellertray_commercial_purchase_disposition_internal(p_tenant_id,p_commercial_order_id)-'historicalSettlement';
  return v_disposition||jsonb_build_object(
    'canRequestRecovery',v_owner and v_disposition->>'purchaseDisposition'<>'replaced',
    'request',case when v_request.id is null then null else jsonb_build_object(
      'requestId',v_request.id,'requestedAction',v_request.requested_action,'requestedAt',v_request.requested_at,'reason',v_request.reason) end,
    'review',case when v_review.id is null then null else jsonb_build_object(
      'reviewId',v_review.id,'outcome',v_review.outcome,'reviewedAt',v_review.reviewed_at) ||
      case when p_admin then jsonb_build_object('reason',v_review.reason,'assessmentAtReview',v_review.assessment_snapshot) else '{}'::jsonb end end,
    'requiresAuthorizedReview',true,'cancellationAuthorized',false,'replacementAuthorized',false
  ) || case when p_admin then jsonb_build_object('currentAssessment',
    public.assess_sellertray_commercial_purchase_recovery_internal(p_tenant_id,p_commercial_order_id),
    'execution',public.get_sellertray_purchase_recovery_execution_internal(p_tenant_id,p_commercial_order_id,p_actor_user_id)) else '{}'::jsonb end;
end;
$status$;
revoke all on function public.get_sellertray_commercial_recovery_status_internal(uuid,uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.get_sellertray_commercial_recovery_status_internal(uuid,uuid,uuid,boolean) to service_role;


commit;
