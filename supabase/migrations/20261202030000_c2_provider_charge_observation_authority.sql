begin;

-- Signed provider charge observations are evidence of a callback, not a
-- confirmation of a SellerTray obligation. Preserve the reported amount even
-- when a checkout is absent, superseded, or its expected amount differs.
create table public.sellertray_provider_charge_observations (
  event_fingerprint text primary key check (event_fingerprint ~ '^[a-f0-9]{64}$'),
  provider text not null default 'paystack' check (provider='paystack'),
  provider_reference text check (char_length(provider_reference) between 1 and 200),
  provider_transaction_reference text check (char_length(provider_transaction_reference) between 1 and 200),
  amount_subunit bigint check (amount_subunit>0 and amount_subunit<=9007199254740991),
  currency text check (currency ~ '^[A-Z]{3}$'),
  provider_paid_at timestamptz,
  checkout_session_id uuid references public.billing_checkout_sessions(id) on delete restrict,
  tenant_id uuid references public.tenants(id) on delete restrict,
  commercial_order_id uuid,
  recorded_at timestamptz not null default clock_timestamp(),
  foreign key (tenant_id,commercial_order_id) references public.sellertray_commercial_orders(tenant_id,id) on delete restrict,
  check ((checkout_session_id is null and tenant_id is null and commercial_order_id is null)
    or (checkout_session_id is not null and tenant_id is not null))
);
create index sellertray_provider_charge_observations_subject_idx on public.sellertray_provider_charge_observations(tenant_id,commercial_order_id,recorded_at desc);
create index sellertray_provider_charge_observations_reference_idx on public.sellertray_provider_charge_observations(provider,provider_reference);
alter table public.sellertray_provider_charge_observations enable row level security;
revoke all on public.sellertray_provider_charge_observations from public,anon,authenticated,service_role;
grant select on public.sellertray_provider_charge_observations to service_role;
create trigger prevent_sellertray_provider_charge_observation_mutation
before update or delete on public.sellertray_provider_charge_observations
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Only the HMAC/environment-verified webhook invokes this RPC. Derive any
-- commercial association from the exact provider checkout, not merchant
-- metadata, phone, email, or client-supplied tenant/order identity.
create function public.record_sellertray_provider_charge_observation_internal(
  p_event_fingerprint text,p_provider_reference text,p_provider_transaction_reference text,
  p_amount_subunit bigint,p_currency text,p_provider_paid_at timestamptz
)
returns jsonb language plpgsql security definer set search_path=''
as $observation$
declare
  v_checkout public.billing_checkout_sessions%rowtype;
  v_row public.sellertray_provider_charge_observations%rowtype;
  v_replay boolean:=false;
begin
  if p_event_fingerprint is null or p_event_fingerprint !~ '^[a-f0-9]{64}$' then
    raise exception 'Verified provider callback fingerprint required' using errcode='22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-provider-charge|'||p_event_fingerprint,0));
  select e.* into v_row from public.sellertray_provider_charge_observations e where e.event_fingerprint=p_event_fingerprint;
  if found then
    if v_row.provider_reference is distinct from p_provider_reference
      or v_row.provider_transaction_reference is distinct from p_provider_transaction_reference
      or v_row.amount_subunit is distinct from p_amount_subunit
      or v_row.currency is distinct from p_currency
      or v_row.provider_paid_at is distinct from p_provider_paid_at then
      raise exception 'Provider callback fingerprint already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    select s.* into v_checkout from public.billing_checkout_sessions s
    where s.provider='paystack' and s.reference=p_provider_reference and s.checkout_kind='installment';
    if v_checkout.commercial_order_id is not null then
      perform public.lock_sellertray_commercial_order(v_checkout.tenant_id,v_checkout.commercial_order_id);
    end if;
    insert into public.sellertray_provider_charge_observations(
      event_fingerprint,provider_reference,provider_transaction_reference,amount_subunit,currency,provider_paid_at,
      checkout_session_id,tenant_id,commercial_order_id
    ) values(p_event_fingerprint,p_provider_reference,p_provider_transaction_reference,p_amount_subunit,p_currency,p_provider_paid_at,
      v_checkout.id,v_checkout.tenant_id,v_checkout.commercial_order_id) returning * into strict v_row;
  end if;
  return jsonb_build_object('eventFingerprint',v_row.event_fingerprint,'checkoutSessionId',v_row.checkout_session_id,
    'commercialOrderId',v_row.commercial_order_id,'tenantId',v_row.tenant_id,
    'requiresReconciliation',true,'idempotentReplay',v_replay,'settlementConfirmed',false);
end;
$observation$;
revoke all on function public.record_sellertray_provider_charge_observation_internal(text,text,text,bigint,text,timestamptz)
from public,anon,authenticated;
grant execute on function public.record_sellertray_provider_charge_observation_internal(text,text,text,bigint,text,timestamptz)
to service_role;

-- Do not permit a historical unlinked checkout to be attached to a cancelled
-- purchase through an UPDATE. Preserve normal same-subject status updates.
create trigger aa_guard_cancelled_purchase_checkout_reassignment
before update of tenant_id,commercial_order_id on public.billing_checkout_sessions
for each row when (old.tenant_id is distinct from new.tenant_id or old.commercial_order_id is distinct from new.commercial_order_id)
execute function public.guard_sellertray_cancelled_purchase_evidence();

commit;
