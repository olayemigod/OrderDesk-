begin;

-- Independent provider verification is append-only evidence, not settlement.
-- Multiple deliberate checks retain changing provider status over time.
create table public.sellertray_provider_charge_verifications (
  id uuid primary key default gen_random_uuid(),
  command_id uuid not null unique,
  event_fingerprint text not null references public.sellertray_provider_charge_observations(event_fingerprint) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  verified_at timestamptz not null default clock_timestamp(),
  evidence jsonb not null check (jsonb_typeof(evidence)='object')
);
create index sellertray_provider_charge_verifications_latest_idx
on public.sellertray_provider_charge_verifications(event_fingerprint,verified_at desc,id desc);
alter table public.sellertray_provider_charge_verifications enable row level security;
revoke all on public.sellertray_provider_charge_verifications from public,anon,authenticated,service_role;
grant select on public.sellertray_provider_charge_verifications to service_role;
create trigger prevent_sellertray_provider_charge_verification_mutation
before update or delete on public.sellertray_provider_charge_verifications
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Trusted Edge service only. A null payload is a replay lookup before the
-- external request. Persist only the bounded normalized response, deriving
-- comparison from immutable callback facts. Never store raw provider bodies.
create function public.record_sellertray_provider_charge_verification_internal(
  p_actor_user_id uuid,p_scope_tenant_id uuid,p_event_fingerprint text,p_command_id uuid,p_provider_result jsonb
) returns jsonb language plpgsql security definer set search_path=''
as $verification$
declare
  v_obs public.sellertray_provider_charge_observations%rowtype;
  v_row public.sellertray_provider_charge_verifications%rowtype;
  v_status text;
  v_reference text;
  v_transaction text;
  v_amount numeric;
  v_currency text;
  v_paid_at timestamptz;
  v_missing text[]:=array[]::text[];
  v_differences text[]:=array[]::text[];
  v_outcome text;
  v_evidence jsonb;
begin
  if p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',p_scope_tenant_id,now()),false) then
    raise exception 'Payment reconciliation capability required' using errcode='42501';
  end if;
  if p_event_fingerprint is null or p_event_fingerprint !~ '^[a-f0-9]{64}$' or p_command_id is null then
    raise exception 'Payment observation and verification command required' using errcode='22023';
  end if;
  select o.* into v_obs from public.sellertray_provider_charge_observations o
  where o.event_fingerprint=p_event_fingerprint and o.tenant_id is not distinct from p_scope_tenant_id;
  if not found then raise exception 'Payment observation not found in this scope' using errcode='22023'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-provider-verification|'||p_command_id::text,0));
  select x.* into v_row from public.sellertray_provider_charge_verifications x where x.command_id=p_command_id;
  if found then
    if v_row.actor_user_id is distinct from p_actor_user_id or v_row.event_fingerprint is distinct from p_event_fingerprint then
      raise exception 'Verification command already belongs to different facts' using errcode='23505';
    end if;
    -- First independently verified response is immutable; a new check uses a
    -- new command. A concurrent retry returns the original recorded outcome.
    return v_row.evidence || jsonb_build_object('verificationId',v_row.id,'verifiedAt',v_row.verified_at,'idempotentReplay',true);
  end if;
  if p_provider_result is null then return null; end if;
  v_status:=p_provider_result->>'providerStatus';
  v_reference:=p_provider_result->>'reference';
  if jsonb_typeof(p_provider_result) is distinct from 'object'
    or v_obs.provider<>'paystack' or v_obs.provider_reference is null
    or v_reference is distinct from v_obs.provider_reference
    or v_status is null or v_status not in ('success','failed','abandoned','pending','ongoing','processing','queued','reversed','unknown') then
    raise exception 'Invalid provider verification evidence' using errcode='22023';
  end if;
  if v_status='success' then
    v_transaction:=p_provider_result->>'transactionId';
    v_currency:=p_provider_result->>'currency';
    if v_transaction is null or v_transaction !~ '^[1-9][0-9]{0,19}$'
      or jsonb_typeof(p_provider_result->'amountSubunit') is distinct from 'number'
      or v_currency is null or v_currency !~ '^[A-Z]{3}$'
      or nullif(p_provider_result->>'paidAt','') is null then
      raise exception 'Invalid successful provider verification evidence' using errcode='22023';
    end if;
    v_amount:=(p_provider_result->>'amountSubunit')::numeric;
    v_paid_at:=(p_provider_result->>'paidAt')::timestamptz;
    if v_transaction::numeric>18446744073709551615 or v_amount<=0 or v_amount>9007199254740991 or v_amount<>trunc(v_amount)
      or not isfinite(v_paid_at) or v_paid_at>clock_timestamp()+interval '5 minutes' then
      raise exception 'Invalid successful provider verification evidence' using errcode='22023';
    end if;
    if v_obs.provider_transaction_reference is null or v_obs.provider_transaction_reference=v_reference then v_missing:=array_append(v_missing,'transaction');
    elsif v_obs.provider_transaction_reference<>v_transaction then v_differences:=array_append(v_differences,'transaction'); end if;
    if v_obs.amount_subunit is null then v_missing:=array_append(v_missing,'amount');
    elsif v_obs.amount_subunit<>v_amount then v_differences:=array_append(v_differences,'amount'); end if;
    if v_obs.currency is null then v_missing:=array_append(v_missing,'currency');
    elsif v_obs.currency<>v_currency then v_differences:=array_append(v_differences,'currency'); end if;
    if v_obs.provider_paid_at is null then v_missing:=array_append(v_missing,'payment_time');
    elsif date_trunc('milliseconds',v_obs.provider_paid_at)<>v_paid_at then v_differences:=array_append(v_differences,'payment_time'); end if;
    v_outcome:=case when cardinality(v_differences)>0 then 'evidence_differs' when cardinality(v_missing)>0 then 'callback_incomplete' else 'exact_evidence_match' end;
  else
    v_outcome:='not_verified_success';
  end if;
  v_evidence:=jsonb_build_object('outcome',v_outcome,'providerStatus',v_status,'reference',v_reference,
    'transactionId',v_transaction,'amountSubunit',v_amount,'currency',v_currency,'paidAt',v_paid_at,
    'missing',v_missing,'differences',v_differences,'financialMutation',false);
  insert into public.sellertray_provider_charge_verifications(command_id,event_fingerprint,actor_user_id,evidence)
  values(p_command_id,p_event_fingerprint,p_actor_user_id,v_evidence) returning * into strict v_row;
  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(p_actor_user_id,p_scope_tenant_id,'sellertray_provider_charge_verified',
    jsonb_build_object('verificationId',v_row.id,'eventFingerprint',p_event_fingerprint,'commandId',p_command_id,'outcome',v_outcome,'financialMutation',false));
  return v_evidence || jsonb_build_object('verificationId',v_row.id,'verifiedAt',v_row.verified_at,'idempotentReplay',false);
end;
$verification$;
revoke all on function public.record_sellertray_provider_charge_verification_internal(uuid,uuid,text,uuid,jsonb)
from public,anon,authenticated;
grant execute on function public.record_sellertray_provider_charge_verification_internal(uuid,uuid,text,uuid,jsonb)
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
    select o.*,m.id as match_id,v.id as verification_id,v.verified_at,v.evidence as verification_evidence,case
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
