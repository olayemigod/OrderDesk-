begin;

-- Allocation records are provenance for the ONE canonical installment
-- confirmation. They are not a second collections ledger.
create table public.sellertray_provider_charge_allocations (
  id uuid primary key default gen_random_uuid(),
  command_id uuid not null unique,
  event_fingerprint text not null unique references public.sellertray_provider_charge_observations(event_fingerprint) on delete restrict,
  verification_id uuid not null unique references public.sellertray_provider_charge_verifications(id) on delete restrict,
  tenant_id uuid not null,
  payment_confirmation_id uuid not null unique,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  reason text not null check (char_length(btrim(reason)) between 6 and 1000),
  allocated_at timestamptz not null default clock_timestamp(),
  foreign key (tenant_id,payment_confirmation_id)
    references public.sellertray_commercial_installment_payment_confirmations(tenant_id,id) on delete restrict
);
alter table public.sellertray_provider_charge_allocations enable row level security;
revoke all on public.sellertray_provider_charge_allocations from public,anon,authenticated,service_role;
grant select on public.sellertray_provider_charge_allocations to service_role;
create trigger prevent_sellertray_provider_charge_allocation_mutation
before update or delete on public.sellertray_provider_charge_allocations
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Serialize verification persistence and allocation by provider/reference,
-- including multiple signed callback fingerprints for the same transaction.
-- The timestamp represents persistence after acquisition of this lock.
create function public.lock_sellertray_provider_verification_reference()
returns trigger language plpgsql security definer set search_path=''
as $lock$
declare
  v_obs public.sellertray_provider_charge_observations%rowtype;
begin
  select o.* into strict v_obs from public.sellertray_provider_charge_observations o
  where o.event_fingerprint=new.event_fingerprint;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-provider-allocation|'||v_obs.provider||'|'||coalesce(v_obs.provider_reference,''),0));
  new.verified_at:=clock_timestamp();
  return new;
end;
$lock$;
revoke all on function public.lock_sellertray_provider_verification_reference() from public,anon,authenticated,service_role;
create trigger lock_sellertray_provider_verification_reference
before insert on public.sellertray_provider_charge_verifications
for each row execute function public.lock_sellertray_provider_verification_reference();

-- Internal first slice: allocate only a previously linked, still-payable
-- installment checkout with a recent exact independent provider check.
-- Unassigned, incomplete, superseded or conflicting money stays unresolved.
-- No browser-supplied payment amount, transaction identity or target order.
create function public.allocate_sellertray_verified_provider_charge_internal(
  p_actor_user_id uuid,p_tenant_id uuid,p_event_fingerprint text,
  p_verification_id uuid,p_command_id uuid,p_reason text
) returns jsonb language plpgsql security definer set search_path=''
as $allocate$
declare
  v_obs public.sellertray_provider_charge_observations%rowtype;
  v_verification public.sellertray_provider_charge_verifications%rowtype;
  v_checkout public.billing_checkout_sessions%rowtype;
  v_allocation public.sellertray_provider_charge_allocations%rowtype;
  v_payment_id uuid;
  v_reason text:=btrim(coalesce(p_reason,''));
  v_replay boolean:=false;
begin
  if p_tenant_id is null or p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',p_tenant_id,now()),false) then
    raise exception 'Business payment reconciliation capability required' using errcode='42501';
  end if;
  if p_event_fingerprint is null or p_event_fingerprint !~ '^[a-f0-9]{64}$'
    or p_verification_id is null or p_command_id is null or char_length(v_reason) not between 6 and 1000 then
    raise exception 'Payment observation, verification, command and reason required' using errcode='22023';
  end if;
  select o.* into v_obs from public.sellertray_provider_charge_observations o
  where o.event_fingerprint=p_event_fingerprint and o.tenant_id=p_tenant_id;
  if not found or v_obs.checkout_session_id is null or v_obs.commercial_order_id is null
    or v_obs.provider_reference is null then
    raise exception 'Payment must have an exact linked Business installment checkout' using errcode='23514';
  end if;

  perform public.lock_sellertray_commercial_order(p_tenant_id,v_obs.commercial_order_id);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-provider-allocation|'||v_obs.provider||'|'||v_obs.provider_reference,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-provider-allocation-command|'||p_command_id::text,0));
  select a.* into v_allocation from public.sellertray_provider_charge_allocations a where a.command_id=p_command_id;
  if found then
    if v_allocation.tenant_id is distinct from p_tenant_id or v_allocation.event_fingerprint is distinct from p_event_fingerprint
      or v_allocation.verification_id is distinct from p_verification_id or v_allocation.actor_user_id is distinct from p_actor_user_id
      or v_allocation.reason is distinct from v_reason then
      raise exception 'Allocation command already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    -- The latest persisted provider result across the same reference must
    -- still be the explicitly reviewed exact success. Older successes cannot
    -- override a later reversal, discrepancy, or incomplete result.
    select v.* into v_verification from public.sellertray_provider_charge_verifications v
    join public.sellertray_provider_charge_observations o on o.event_fingerprint=v.event_fingerprint
    where o.provider=v_obs.provider and o.provider_reference=v_obs.provider_reference
    order by v.verified_at desc,v.id desc limit 1;
    if not found or v_verification.id is distinct from p_verification_id
      or v_verification.event_fingerprint is distinct from p_event_fingerprint
      or v_verification.evidence->>'outcome' is distinct from 'exact_evidence_match'
      or v_verification.evidence->>'providerStatus' is distinct from 'success'
      or v_verification.verified_at<clock_timestamp()-interval '5 minutes' then
      raise exception 'Fresh latest exact provider verification required' using errcode='23514';
    end if;

    -- Re-read and lock the exact checkout. If a provider callback holds it,
    -- fail safely instead of waiting while holding the parent order lock.
    select s.* into v_checkout from public.billing_checkout_sessions s
    where s.id=v_obs.checkout_session_id and s.tenant_id=p_tenant_id
      and s.commercial_order_id=v_obs.commercial_order_id and s.checkout_kind='installment'
      and s.provider=v_obs.provider and s.reference=v_obs.provider_reference
    for update nowait;
    if not found or v_checkout.currency is distinct from v_obs.currency
      or v_checkout.currency is distinct from 'NGN'
      or v_checkout.amount*100 is distinct from v_obs.amount_subunit::numeric then
      raise exception 'Payment does not match the reserved installment money and identity' using errcode='23514';
    end if;
    if exists(select 1 from public.sellertray_commercial_installment_payment_confirmations p
      where p.billing_checkout_session_id=v_checkout.id
        or (p.provider=v_obs.provider and (p.provider_reference=v_obs.provider_reference
          or p.provider_transaction_ref=v_obs.provider_transaction_reference))) then
      raise exception 'Existing confirmed payment requires matching, not allocation' using errcode='23505';
    end if;
    if exists(select 1 from public.billing_provider_events e
      where e.event_fingerprint=p_event_fingerprint and
      (e.provider is distinct from v_obs.provider or e.event_type is distinct from 'charge.success'
        or e.tenant_id is distinct from p_tenant_id or e.provider_reference is distinct from v_obs.provider_reference
        or e.processed_at is not null)) then
      raise exception 'Provider processing receipt requires further review' using errcode='23514';
    end if;
    if exists(select 1 from public.usage_settlements u
      where u.provider=v_obs.provider and u.provider_reference=v_obs.provider_reference) then
      raise exception 'Provider reference belongs to a usage settlement' using errcode='23514';
    end if;

    -- Keep the existing confirmation fingerprint, amount, reference, unique
    -- provider transaction key and all payable/cancelled-checkout guards.
    -- If this fails, allocation and audit are rolled back as one transaction.
    v_payment_id:=public.confirm_sellertray_installment_payment_from_checkout(
      v_checkout.id,v_obs.provider_reference,v_obs.provider_transaction_reference,
      v_checkout.amount,v_checkout.currency,(v_verification.evidence->>'paidAt')::timestamptz,p_event_fingerprint);
    insert into public.sellertray_provider_charge_allocations(
      command_id,event_fingerprint,verification_id,tenant_id,payment_confirmation_id,actor_user_id,reason
    ) values(p_command_id,p_event_fingerprint,p_verification_id,p_tenant_id,v_payment_id,p_actor_user_id,v_reason)
    returning * into strict v_allocation;
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'sellertray_verified_provider_charge_allocated',
      jsonb_build_object('allocationId',v_allocation.id,'verificationId',p_verification_id,
        'eventFingerprint',p_event_fingerprint,'paymentConfirmationId',v_payment_id,
        'commercialOrderId',v_obs.commercial_order_id,'commandId',p_command_id,'reason',v_reason));
  end if;
  -- Entitlement reconciliation and receipt completion are separate from this
  -- committed payment. Never mark a provider event processed in allocation.
  return jsonb_build_object('allocationId',v_allocation.id,'paymentConfirmationId',v_allocation.payment_confirmation_id,
    'eventFingerprint',p_event_fingerprint,'idempotentReplay',v_replay,'paymentConfirmed',true,
    'reconciliationRequired',true,'providerProcessingCompleted',false);
end;
$allocate$;
revoke all on function public.allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)
from public,anon,authenticated;
grant execute on function public.allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)
to service_role;

commit;
