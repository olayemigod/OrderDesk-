begin;
-- Reconciliation is a separate transaction from the canonical confirmed money.
-- Keep an immutable record of each deliberate attempt, including a safe failure.
create table public.sellertray_provider_charge_reconciliation_attempts (
  id uuid primary key default gen_random_uuid(),
  command_id uuid not null unique,
  allocation_id uuid not null references public.sellertray_provider_charge_allocations(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  outcome text not null check(outcome in ('evaluated','retry_required')),
  entitlement_state text,
  failure_code text,
  attempted_at timestamptz not null default clock_timestamp(),
  check ((outcome='evaluated' and entitlement_state is not null and failure_code is null)
      or (outcome='retry_required' and entitlement_state is null and failure_code is not null))
);
create index sellertray_provider_reconciliation_latest_idx
on public.sellertray_provider_charge_reconciliation_attempts(allocation_id,attempted_at desc,id desc);
alter table public.sellertray_provider_charge_reconciliation_attempts enable row level security;
revoke all on public.sellertray_provider_charge_reconciliation_attempts from public,anon,authenticated,service_role;
grant select on public.sellertray_provider_charge_reconciliation_attempts to service_role;
create trigger prevent_sellertray_provider_reconciliation_attempt_mutation
before update or delete on public.sellertray_provider_charge_reconciliation_attempts
for each row execute function public.prevent_sellertray_commercial_history_mutation();

create function public.reconcile_sellertray_allocated_provider_charge_internal(
  p_actor_user_id uuid,p_tenant_id uuid,p_allocation_id uuid,p_command_id uuid
) returns jsonb language plpgsql security definer set search_path=''
as $reconcile$
declare
  v_allocation public.sellertray_provider_charge_allocations%rowtype;
  v_payment public.sellertray_commercial_installment_payment_confirmations%rowtype;
  v_latest public.sellertray_provider_charge_verifications%rowtype;
  v_attempt public.sellertray_provider_charge_reconciliation_attempts%rowtype;
  v_state jsonb;
  v_entitlement text;
  v_failure text;
  v_replay boolean:=false;
begin
  if p_tenant_id is null or p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',p_tenant_id,now()),false) then
    raise exception 'Business payment reconciliation capability required' using errcode='42501';
  end if;
  if p_allocation_id is null or p_command_id is null then
    raise exception 'Allocation and reconciliation command required' using errcode='22023';
  end if;
  select a.* into v_allocation from public.sellertray_provider_charge_allocations a
  where a.id=p_allocation_id and a.tenant_id=p_tenant_id;
  if not found then raise exception 'Payment allocation not found in this Business' using errcode='22023'; end if;
  select p.* into strict v_payment from public.sellertray_commercial_installment_payment_confirmations p
  where p.tenant_id=p_tenant_id and p.id=v_allocation.payment_confirmation_id;
  perform public.lock_sellertray_commercial_order(p_tenant_id,v_payment.commercial_order_id);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-provider-allocation|'||v_payment.provider||'|'||v_payment.provider_reference,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-provider-reconciliation-command|'||p_command_id::text,0));
  select r.* into v_attempt from public.sellertray_provider_charge_reconciliation_attempts r where r.command_id=p_command_id;
  if found then
    if v_attempt.allocation_id is distinct from p_allocation_id or v_attempt.actor_user_id is distinct from p_actor_user_id then
      raise exception 'Reconciliation command already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    select v.* into v_latest from public.sellertray_provider_charge_verifications v
    join public.sellertray_provider_charge_observations o on o.event_fingerprint=v.event_fingerprint
    where o.provider=v_payment.provider and o.provider_reference=v_payment.provider_reference
    order by v.verified_at desc,v.id desc limit 1;
    if not found or v_latest.evidence->>'outcome' is distinct from 'exact_evidence_match'
      or v_latest.evidence->>'providerStatus' is distinct from 'success'
      or v_latest.evidence->>'transactionId' is distinct from v_payment.provider_transaction_ref
      or (v_latest.evidence->>'amountSubunit')::numeric is distinct from v_payment.amount*100
      or v_latest.evidence->>'currency' is distinct from v_payment.currency
      or (v_latest.evidence->>'paidAt')::timestamptz is distinct from v_payment.paid_at then
      v_failure:='provider_evidence_requires_review';
    else
      begin
        v_state:=public.reconcile_sellertray_installment_entitlement(p_tenant_id,v_payment.installment_obligation_id);
        v_entitlement:=nullif(v_state->>'entitlementState','');
        if v_entitlement is null or char_length(v_entitlement)>80 then
          raise exception 'Invalid canonical entitlement state';
        end if;
      exception when others then
        -- Roll back only the reconciliation subtransaction. The separately
        -- committed canonical confirmation and allocation survive.
        v_entitlement:=null;
        v_failure:='canonical_reconciliation_failed';
      end;
    end if;
    insert into public.sellertray_provider_charge_reconciliation_attempts(
      command_id,allocation_id,actor_user_id,outcome,entitlement_state,failure_code
    ) values(p_command_id,p_allocation_id,p_actor_user_id,
      case when v_failure is null then 'evaluated' else 'retry_required' end,v_entitlement,v_failure)
    returning * into strict v_attempt;
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'sellertray_allocated_provider_charge_reconciled',
      jsonb_build_object('attemptId',v_attempt.id,'allocationId',p_allocation_id,'commandId',p_command_id,
      'outcome',v_attempt.outcome,'entitlementState',v_attempt.entitlement_state,'failureCode',v_attempt.failure_code));
  end if;
  -- Canonical evaluation may legitimately return pending_agreement or setup.
  -- Do not mark the webhook processed here: its separate reusable-payment-
  -- authorization capture must not be silently skipped by an Admin action.
  return jsonb_build_object('allocationId',p_allocation_id,'attemptId',v_attempt.id,'idempotentReplay',v_replay,
    'outcome',v_attempt.outcome,'entitlementState',v_attempt.entitlement_state,'failureCode',v_attempt.failure_code,
    'paymentConfirmed',true,'providerProcessingCompleted',false);
end;
$reconcile$;
revoke all on function public.reconcile_sellertray_allocated_provider_charge_internal(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.reconcile_sellertray_allocated_provider_charge_internal(uuid,uuid,uuid,uuid) to service_role;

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
      a.id as allocation_id,p.id as checkout_payment_id,r.outcome as reconciliation_outcome,r.entitlement_state,r.attempted_at,case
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
    where o.tenant_id is not distinct from p_tenant_id
      and (o.tenant_id is null or e.event_fingerprint is null
        or e.tenant_id is distinct from o.tenant_id
        or e.processing_error is not null or e.processed_at is null)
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
    'reconciliationOutcome',reconciliation_outcome,'entitlementState',entitlement_state,'reconciledAt',attempted_at,
    'latestVerification',case when verification_id is null then null else verification_evidence || jsonb_build_object('verificationId',verification_id,'verifiedAt',verified_at) end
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
