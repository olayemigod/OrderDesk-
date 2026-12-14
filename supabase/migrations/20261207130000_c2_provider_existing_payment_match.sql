begin;

-- A match is review evidence for an already recorded immutable payment.
-- It is not payment confirmation, allocation, refund, or entitlement.
create table public.sellertray_provider_charge_existing_payment_matches (
  id uuid primary key default gen_random_uuid(),
  event_fingerprint text not null unique references public.sellertray_provider_charge_observations(event_fingerprint) on delete restrict,
  command_id uuid not null unique,
  tenant_id uuid not null,
  payment_confirmation_id uuid not null,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  reason text not null check (char_length(btrim(reason)) between 6 and 1000),
  matched_at timestamptz not null default clock_timestamp(),
  foreign key (tenant_id,payment_confirmation_id)
    references public.sellertray_commercial_installment_payment_confirmations(tenant_id,id) on delete restrict
);
alter table public.sellertray_provider_charge_existing_payment_matches enable row level security;
revoke all on public.sellertray_provider_charge_existing_payment_matches from public,anon,authenticated,service_role;
grant select on public.sellertray_provider_charge_existing_payment_matches to service_role;
create trigger prevent_sellertray_existing_payment_match_mutation
before update or delete on public.sellertray_provider_charge_existing_payment_matches
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Only existing canonical confirmation evidence can establish a match.
-- Both observation scope and resolved payment scope must be authorized.
-- Browser cannot select a tenant, payment, amount or transaction to allocate.
create function public.match_sellertray_provider_charge_existing_payment_internal(
  p_actor_user_id uuid,p_scope_tenant_id uuid,p_event_fingerprint text,p_command_id uuid,p_reason text
) returns jsonb language plpgsql security definer set search_path=''
as $match$
declare
  v_obs public.sellertray_provider_charge_observations%rowtype;
  v_payment public.sellertray_commercial_installment_payment_confirmations%rowtype;
  v_match public.sellertray_provider_charge_existing_payment_matches%rowtype;
  v_reason text:=btrim(coalesce(p_reason,''));
  v_replay boolean:=false;
begin
  if p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',p_scope_tenant_id,now()),false) then
    raise exception 'Payment reconciliation capability required' using errcode='42501';
  end if;
  if p_event_fingerprint is null or p_event_fingerprint !~ '^[a-f0-9]{64}$'
    or p_command_id is null or char_length(v_reason) not between 6 and 1000 then
    raise exception 'Payment observation, command and review reason required' using errcode='22023';
  end if;
  select o.* into v_obs from public.sellertray_provider_charge_observations o
  where o.event_fingerprint=p_event_fingerprint and o.tenant_id is not distinct from p_scope_tenant_id;
  if not found then raise exception 'Payment observation not found in this scope' using errcode='22023'; end if;

  -- Strict equality: missing fields, different transaction, amount, time or
  -- currency are not a match. Canonical confirmation is immutable and unique
  -- by provider/reference. Never match based on email, phone or metadata.
  select p.* into v_payment from public.sellertray_commercial_installment_payment_confirmations p
  where p.provider=v_obs.provider and p.provider_reference=v_obs.provider_reference
    and p.provider_transaction_ref=v_obs.provider_transaction_reference
    and p.amount*100=v_obs.amount_subunit and p.currency=v_obs.currency
    and p.paid_at=v_obs.provider_paid_at
    and (v_obs.tenant_id is null or p.tenant_id=v_obs.tenant_id)
    and (v_obs.commercial_order_id is null or p.commercial_order_id=v_obs.commercial_order_id)
    and (v_obs.checkout_session_id is null or p.billing_checkout_session_id=v_obs.checkout_session_id);
  if not found or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',v_payment.tenant_id,now()),false) then
    raise exception 'No authorized exact confirmed payment match; further reconciliation required' using errcode='23514';
  end if;

  perform public.lock_sellertray_commercial_order(v_payment.tenant_id,v_payment.commercial_order_id);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-provider-match-command|'||p_command_id::text,0));
  select m.* into v_match from public.sellertray_provider_charge_existing_payment_matches m
  where m.command_id=p_command_id;
  if found then
    if v_match.event_fingerprint is distinct from p_event_fingerprint
      or v_match.actor_user_id is distinct from p_actor_user_id
      or v_match.reason is distinct from v_reason
      or v_match.payment_confirmation_id is distinct from v_payment.id then
      raise exception 'Payment match command already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    if exists(select 1 from public.sellertray_provider_charge_existing_payment_matches m where m.event_fingerprint=p_event_fingerprint) then
      raise exception 'Payment observation already has a recorded match' using errcode='23505';
    end if;
    insert into public.sellertray_provider_charge_existing_payment_matches(
      event_fingerprint,command_id,tenant_id,payment_confirmation_id,actor_user_id,reason
    ) values(p_event_fingerprint,p_command_id,v_payment.tenant_id,v_payment.id,p_actor_user_id,v_reason)
    returning * into strict v_match;
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,v_payment.tenant_id,'sellertray_provider_charge_existing_payment_matched',
      jsonb_build_object('matchId',v_match.id,'eventFingerprint',p_event_fingerprint,
        'paymentConfirmationId',v_payment.id,'commercialOrderId',v_payment.commercial_order_id,
        'commandId',p_command_id,'reason',v_reason,'financialMutation',false));
  end if;

  -- Do NOT mark callback processed: entitlement reconciliation may still
  -- need a retry, even when the original payment has been confirmed.
  return jsonb_build_object('matchId',v_match.id,'eventFingerprint',v_match.event_fingerprint,
    'existingPaymentMatched',true,'idempotentReplay',v_replay,'financialMutation',false,
    'providerProcessingCompleted',false);
end;
$match$;
revoke all on function public.match_sellertray_provider_charge_existing_payment_internal(uuid,uuid,text,uuid,text)
from public,anon,authenticated;
grant execute on function public.match_sellertray_provider_charge_existing_payment_internal(uuid,uuid,text,uuid,text)
to service_role;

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
    select o.*,m.id as match_id,case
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
    'existingPaymentMatched',match_id is not null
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
