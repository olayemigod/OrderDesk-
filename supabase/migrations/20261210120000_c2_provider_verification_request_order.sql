begin;
-- Durable request-start order, scoped to the original provider reference.
-- A slow result can never become newer evidence simply by arriving later.
create table public.sellertray_provider_verification_requests (
  id uuid primary key default gen_random_uuid(),
  request_sequence bigint generated always as identity unique,
  command_id uuid not null unique,
  event_fingerprint text not null references public.sellertray_provider_charge_observations(event_fingerprint) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  provider text not null,
  provider_reference text not null,
  started_at timestamptz not null default clock_timestamp()
);
create index sellertray_provider_verification_requests_reference_idx
 on public.sellertray_provider_verification_requests(provider,provider_reference,request_sequence desc);
alter table public.sellertray_provider_verification_requests enable row level security;
revoke all on public.sellertray_provider_verification_requests from public,anon,authenticated,service_role;
grant select on public.sellertray_provider_verification_requests to service_role;
create trigger prevent_sellertray_provider_verification_request_mutation
 before update or delete on public.sellertray_provider_verification_requests
 for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Retain the normalization/audit authority, but remove its standalone service
-- entry point. Only the request-bound completion below may write evidence.
revoke all on function public.record_sellertray_provider_charge_verification_internal(uuid,uuid,text,uuid,jsonb)
 from public,anon,authenticated,service_role;

create function public.is_sellertray_provider_verification_current_internal(
 p_provider text,p_reference text,p_verification_id uuid,p_require_fresh boolean
) returns boolean language sql stable security invoker set search_path=''
as $current$
 select coalesce((
  select v.id=p_verification_id
   and (not p_require_fresh or r.started_at>clock_timestamp()-interval '5 minutes')
  from public.sellertray_provider_verification_requests r
  left join public.sellertray_provider_charge_verifications v
    on v.command_id=r.command_id and v.event_fingerprint=r.event_fingerprint and v.actor_user_id=r.actor_user_id
  where r.provider=p_provider and r.provider_reference=p_reference
  order by r.request_sequence desc limit 1
 ),false);
$current$;
revoke all on function public.is_sellertray_provider_verification_current_internal(text,text,uuid,boolean) from public,anon,authenticated;
grant execute on function public.is_sellertray_provider_verification_current_internal(text,text,uuid,boolean) to service_role;

create function public.begin_sellertray_provider_verification_internal(
 p_actor_user_id uuid,p_scope_tenant_id uuid,p_event_fingerprint text,p_command_id uuid
) returns jsonb language plpgsql security definer set search_path=''
as $begin_request$
declare
 v_obs public.sellertray_provider_charge_observations%rowtype;
 v_request public.sellertray_provider_verification_requests%rowtype;
 v_replay jsonb;
begin
 if p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
  p_actor_user_id,'admin.payments.reconcile',p_scope_tenant_id,now()),false) then
  raise exception 'Payment reconciliation capability required' using errcode='42501';
 end if;
 if p_command_id is null or p_event_fingerprint is null or p_event_fingerprint !~ '^[a-f0-9]{64}$' then
  raise exception 'Payment observation and verification command required' using errcode='22023';
 end if;
 select o.* into v_obs from public.sellertray_provider_charge_observations o
 where o.event_fingerprint=p_event_fingerprint and o.tenant_id is not distinct from p_scope_tenant_id;
 if not found then raise exception 'Payment observation not found in this scope' using errcode='22023'; end if;
 if v_obs.provider<>'paystack' or v_obs.provider_reference is null then
  raise exception 'A valid stored provider reference is required' using errcode='22023';
 end if;
 -- Same reference lock used by allocation and reconciliation. Reference first,
 -- then command: no provider network call is made while a DB lock is held.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
  'sellertray-provider-allocation|'||v_obs.provider||'|'||v_obs.provider_reference,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-provider-verification|'||p_command_id::text,0));
 v_replay:=public.record_sellertray_provider_charge_verification_internal(p_actor_user_id,p_scope_tenant_id,p_event_fingerprint,p_command_id,null);
 if v_replay is not null then
  return jsonb_build_object('state','completed','verification',v_replay||jsonb_build_object(
   'isCurrent',public.is_sellertray_provider_verification_current_internal(v_obs.provider,v_obs.provider_reference,(v_replay->>'verificationId')::uuid,true)));
 end if;
 select r.* into v_request from public.sellertray_provider_verification_requests r where r.command_id=p_command_id;
 if found then
  if v_request.actor_user_id<>p_actor_user_id or v_request.event_fingerprint<>p_event_fingerprint then
   raise exception 'Verification command already belongs to different facts' using errcode='23505';
  end if;
  if v_request.started_at<=clock_timestamp()-interval '30 seconds' or exists(
   select 1 from public.sellertray_provider_verification_requests r
   where r.provider=v_request.provider and r.provider_reference=v_request.provider_reference
    and r.request_sequence>v_request.request_sequence) then
   raise exception 'Verification request expired or superseded; start a new check' using errcode='23514';
  end if;
  raise exception 'Verification already in progress; retry the same command' using errcode='23514';
 end if;
 insert into public.sellertray_provider_verification_requests(command_id,event_fingerprint,actor_user_id,provider,provider_reference)
 values(p_command_id,p_event_fingerprint,p_actor_user_id,v_obs.provider,v_obs.provider_reference) returning * into v_request;
 return jsonb_build_object('state','reserved','requestId',v_request.id,'observation',jsonb_build_object(
  'provider',v_obs.provider,'provider_reference',v_obs.provider_reference,'provider_transaction_reference',v_obs.provider_transaction_reference,
  'amount_subunit',v_obs.amount_subunit,'currency',v_obs.currency,'provider_paid_at',v_obs.provider_paid_at,
  'tenant_id',v_obs.tenant_id,'event_fingerprint',v_obs.event_fingerprint));
end;
$begin_request$;
revoke all on function public.begin_sellertray_provider_verification_internal(uuid,uuid,text,uuid) from public,anon,authenticated;
grant execute on function public.begin_sellertray_provider_verification_internal(uuid,uuid,text,uuid) to service_role;

create function public.complete_sellertray_provider_verification_internal(
 p_actor_user_id uuid,p_scope_tenant_id uuid,p_event_fingerprint text,p_command_id uuid,p_request_id uuid,p_provider_result jsonb
) returns jsonb language plpgsql security definer set search_path=''
as $complete_request$
declare
 v_request public.sellertray_provider_verification_requests%rowtype;
 v_result jsonb;
begin
 if not coalesce(public.platform_admin_has_capability(p_actor_user_id,'admin.payments.reconcile',p_scope_tenant_id,now()),false) then
  raise exception 'Payment reconciliation capability required' using errcode='42501';
 end if;
 select r.* into v_request from public.sellertray_provider_verification_requests r
 join public.sellertray_provider_charge_observations o on o.event_fingerprint=r.event_fingerprint
 where r.id=p_request_id and r.command_id=p_command_id and r.actor_user_id=p_actor_user_id
  and r.event_fingerprint=p_event_fingerprint and o.tenant_id is not distinct from p_scope_tenant_id;
 if not found then raise exception 'Verification request identity mismatch' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
  'sellertray-provider-allocation|'||v_request.provider||'|'||v_request.provider_reference,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-provider-verification|'||p_command_id::text,0));
 v_result:=public.record_sellertray_provider_charge_verification_internal(p_actor_user_id,p_scope_tenant_id,p_event_fingerprint,p_command_id,null);
 if v_result is not null then
  return v_result||jsonb_build_object('isCurrent',public.is_sellertray_provider_verification_current_internal(
   v_request.provider,v_request.provider_reference,(v_result->>'verificationId')::uuid,true));
 end if;
 if v_request.started_at<=clock_timestamp()-interval '30 seconds' or exists(
  select 1 from public.sellertray_provider_verification_requests r
  where r.provider=v_request.provider and r.provider_reference=v_request.provider_reference
   and r.request_sequence>v_request.request_sequence) then
  raise exception 'Verification request expired or superseded; start a new check' using errcode='23514';
 end if;
 if p_provider_result is null then raise exception 'Invalid provider verification evidence' using errcode='22023'; end if;
 v_result:=public.record_sellertray_provider_charge_verification_internal(p_actor_user_id,p_scope_tenant_id,p_event_fingerprint,p_command_id,p_provider_result);
 return v_result||jsonb_build_object('isCurrent',true);
end;
$complete_request$;
revoke all on function public.complete_sellertray_provider_verification_internal(uuid,uuid,text,uuid,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.complete_sellertray_provider_verification_internal(uuid,uuid,text,uuid,uuid,jsonb) to service_role;

-- Enforce the latest STARTED request, including an incomplete or abandoned
-- request. Allocation requires freshness from request start; subsequent
-- reconciliation requires current matching evidence, not a perpetual lease.
do $migration$
declare v_source text:=pg_get_functiondef('public.allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)'::regprocedure);
 v_anchor text:='or v_verification.verified_at<clock_timestamp()-interval ''5 minutes''';
begin
 if (length(v_source)-length(replace(v_source,v_anchor,'')))/length(v_anchor)<>1 then
  raise exception 'Expected verification guard missing: allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)' using errcode='23514';
 end if;
 execute replace(v_source,v_anchor,'or not public.is_sellertray_provider_verification_current_internal(v_obs.provider,v_obs.provider_reference,v_verification.id,true)');
end
$migration$;
do $migration$
declare v_source text:=pg_get_functiondef('public.reconcile_sellertray_allocated_provider_charge_internal(uuid,uuid,uuid,uuid)'::regprocedure);
 v_anchor text:='if not found or v_latest.evidence->>''outcome'' is distinct from ''exact_evidence_match''';
begin
 if (length(v_source)-length(replace(v_source,v_anchor,'')))/length(v_anchor)<>1 then
  raise exception 'Expected verification guard missing: reconcile_sellertray_allocated_provider_charge_internal(uuid,uuid,uuid,uuid)' using errcode='23514';
 end if;
 execute replace(v_source,v_anchor,'if not found or not public.is_sellertray_provider_verification_current_internal(v_payment.provider,v_payment.provider_reference,v_latest.id,false) or v_latest.evidence->>''outcome'' is distinct from ''exact_evidence_match''');
end
$migration$;
do $migration$
declare v_source text:=pg_get_functiondef('public.assert_sellertray_allocated_provider_evidence_current_internal(uuid,uuid)'::regprocedure);
 v_anchor text:='if not found or v_latest.evidence->>''outcome'' is distinct from ''exact_evidence_match''';
begin
 if (length(v_source)-length(replace(v_source,v_anchor,'')))/length(v_anchor)<>1 then
  raise exception 'Expected verification guard missing: assert_sellertray_allocated_provider_evidence_current_internal(uuid,uuid)' using errcode='23514';
 end if;
 execute replace(v_source,v_anchor,'if not found or not public.is_sellertray_provider_verification_current_internal(v_payment.provider,v_payment.provider_reference,v_latest.id,false) or v_latest.evidence->>''outcome'' is distinct from ''exact_evidence_match''');
end
$migration$;
create or replace function public.list_sellertray_provider_charge_exceptions_internal(
  p_actor_user_id uuid,p_tenant_id uuid,p_before_recorded_at timestamptz,
  p_before_fingerprint text,p_limit integer
) returns jsonb language plpgsql stable security invoker set search_path=''
as $queue$
declare
  v_rows jsonb;
  v_more boolean;
  v_cursor jsonb;
begin
  if p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',p_tenant_id,now()),false) then
    raise exception 'Payment reconciliation capability required' using errcode='42501';
  end if;
  if p_limit is null or p_limit not between 1 and 50
    or (p_before_recorded_at is null)<>(p_before_fingerprint is null)
    or (p_before_fingerprint is not null and p_before_fingerprint !~ '^[a-f0-9]{64}$') then
    raise exception 'Invalid payment exception page' using errcode='22023';
  end if;

  with candidates as (
    select o.*,m.id as match_id,v.id as verification_id,v.verified_at,v.evidence as verification_evidence,
      public.is_sellertray_provider_verification_current_internal(o.provider,o.provider_reference,v.id,true) as verification_current,
      a.id as allocation_id,p.id as checkout_payment_id,r.outcome as reconciliation_outcome,r.entitlement_state,r.attempted_at,
      e.processed_at as callback_processed_at,case
      when a.id is not null and (coalesce(g.evidence->>'outcome','')<>'exact_evidence_match'
        or not public.is_sellertray_provider_verification_current_internal(o.provider,o.provider_reference,g.id,false)
        or g.evidence->>'transactionId' is distinct from p.provider_transaction_ref
        or (g.evidence->>'amountSubunit')::numeric is distinct from p.amount*100
        or g.evidence->>'currency' is distinct from p.currency
        or (g.evidence->>'paidAt')::timestamptz is distinct from p.paid_at) then 'provider_evidence_conflict'
      when o.tenant_id is null then 'unattributed'
      when e.event_fingerprint is null then 'receipt_missing'
      when e.tenant_id is distinct from o.tenant_id then 'receipt_scope_mismatch'
      when e.processing_error is not null then 'processing_exception'
      else 'processing_pending' end as exception_code
    from public.sellertray_provider_charge_observations o
    left join public.billing_provider_events e on e.event_fingerprint=o.event_fingerprint
      and e.provider=o.provider and e.event_type='charge.success'
    left join public.sellertray_provider_charge_existing_payment_matches m on m.event_fingerprint=o.event_fingerprint
      and public.platform_admin_has_capability(p_actor_user_id,'admin.payments.reconcile',m.tenant_id,now())
    left join public.sellertray_provider_charge_allocations a on a.event_fingerprint=o.event_fingerprint and a.tenant_id=o.tenant_id
    left join public.sellertray_commercial_installment_payment_confirmations p on p.billing_checkout_session_id=o.checkout_session_id and p.tenant_id=o.tenant_id
    left join lateral (
      select x.outcome,x.entitlement_state,x.attempted_at from public.sellertray_provider_charge_reconciliation_attempts x
      where x.allocation_id=a.id order by x.attempted_at desc,x.id desc limit 1
    ) r on true
    left join lateral (
      select x.id,x.verified_at,x.evidence from public.sellertray_provider_charge_verifications x
      where x.event_fingerprint=o.event_fingerprint
      order by x.verified_at desc,x.id desc limit 1
    ) v on true
    left join lateral (
      select x.id,x.evidence from public.sellertray_provider_charge_verifications x
      join public.sellertray_provider_charge_observations same_ref on same_ref.event_fingerprint=x.event_fingerprint
      where a.id is not null and same_ref.provider=o.provider and same_ref.provider_reference=o.provider_reference
      order by x.verified_at desc,x.id desc limit 1
    ) g on true
    where o.tenant_id is not distinct from p_tenant_id
      and (o.tenant_id is null or e.event_fingerprint is null
        or e.tenant_id is distinct from o.tenant_id
        or e.processing_error is not null or e.processed_at is null
        or (a.id is not null and (coalesce(g.evidence->>'outcome','')<>'exact_evidence_match'
        or not public.is_sellertray_provider_verification_current_internal(o.provider,o.provider_reference,g.id,false)
        or g.evidence->>'transactionId' is distinct from p.provider_transaction_ref
        or (g.evidence->>'amountSubunit')::numeric is distinct from p.amount*100
        or g.evidence->>'currency' is distinct from p.currency
        or (g.evidence->>'paidAt')::timestamptz is distinct from p.paid_at)))
      and (p_before_recorded_at is null or (o.recorded_at,o.event_fingerprint)<
        (p_before_recorded_at,p_before_fingerprint))
    order by o.recorded_at desc,o.event_fingerprint desc limit p_limit+1
  ), page as (
    select * from candidates order by recorded_at desc,event_fingerprint desc limit p_limit
  )
  select coalesce((select jsonb_agg(jsonb_build_object(
    'eventFingerprint',event_fingerprint,'provider',provider,
    'providerReference',provider_reference,'providerTransactionReference',provider_transaction_reference,
    'amountSubunit',amount_subunit,'currency',currency,'providerPaidAt',provider_paid_at,
    'recordedAt',recorded_at,'commercialOrderId',commercial_order_id,
    'checkoutSessionId',checkout_session_id,'exceptionCode',exception_code,
    'existingPaymentMatched',match_id is not null,
    'allocationId',allocation_id,'checkoutPaymentConfirmed',checkout_payment_id is not null,
    'callbackProcessedAt',callback_processed_at,
    'reconciliationOutcome',reconciliation_outcome,'entitlementState',entitlement_state,'reconciledAt',attempted_at,
    'latestVerification',case when verification_id is null then null else verification_evidence || jsonb_build_object('verificationId',verification_id,'verifiedAt',verified_at,'isCurrent',verification_current) end
  ) order by recorded_at desc,event_fingerprint desc) from page),'[]'::jsonb),
    (select count(*)>p_limit from candidates),
    (select jsonb_build_object('beforeRecordedAt',recorded_at,'beforeFingerprint',event_fingerprint)
      from page order by recorded_at,event_fingerprint limit 1)
  into v_rows,v_more,v_cursor;
  return jsonb_build_object('items',v_rows,'hasMore',v_more,
    'nextCursor',case when v_more then v_cursor else null end,
    'tenantId',p_tenant_id,'readOnly',true);
end;
$queue$;
revoke all on function public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)
from public,anon,authenticated;
grant execute on function public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)
to service_role;






commit;
