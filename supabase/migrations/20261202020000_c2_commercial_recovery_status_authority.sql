begin;

-- A single scoped recovery status query. Merchant sees the request and outcome;
-- ProcessEdge sees current evidence for its authorized review. Internal review
-- reasons and assessment details are not returned to merchants.
create function public.get_sellertray_commercial_recovery_status_internal(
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
    public.assess_sellertray_commercial_purchase_recovery_internal(p_tenant_id,p_commercial_order_id)) else '{}'::jsonb end;
end;
$status$;
revoke all on function public.get_sellertray_commercial_recovery_status_internal(uuid,uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.get_sellertray_commercial_recovery_status_internal(uuid,uuid,uuid,boolean) to service_role;

commit;
