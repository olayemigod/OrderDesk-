begin;

-- Apply the same known-provider-conflict safety check to every existing
-- canonical entitlement caller, not only the Admin recovery endpoint.
-- Lock order: parent commercial order (caller), then provider references.
create function public.assert_sellertray_allocated_provider_evidence_current_internal(
  p_tenant_id uuid,p_installment_obligation_id uuid
) returns void language plpgsql security invoker set search_path=''
as $guard$
declare
  v_payment record;
  v_latest public.sellertray_provider_charge_verifications%rowtype;
begin
  for v_payment in
    select p.provider,p.provider_reference,p.provider_transaction_ref,p.amount,p.currency,p.paid_at
    from public.sellertray_provider_charge_allocations a
    join public.sellertray_commercial_installment_payment_confirmations p
      on p.tenant_id=a.tenant_id and p.id=a.payment_confirmation_id
    where p.tenant_id=p_tenant_id and p.installment_obligation_id=p_installment_obligation_id
    order by p.provider,p.provider_reference
  loop
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
      'sellertray-provider-allocation|'||v_payment.provider||'|'||v_payment.provider_reference,0));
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
      raise exception 'Allocated provider payment evidence requires review' using errcode='23514';
    end if;
  end loop;
end;
$guard$;
revoke all on function public.assert_sellertray_allocated_provider_evidence_current_internal(uuid,uuid) from public,anon,authenticated;
grant execute on function public.assert_sellertray_allocated_provider_evidence_current_internal(uuid,uuid) to service_role;

-- Nested-only references may recover a previously allocated exact signed
-- callback, but cannot create a new confirmation. The original observation
-- and allocation are immutable and scoped to the identical checkout.
create function public.is_sellertray_allocated_installment_callback_internal(
  p_tenant_id uuid,p_checkout_session_id uuid,p_event_fingerprint text,p_provider_reference text
) returns boolean language sql stable security invoker set search_path=''
as $callback$
  select exists(
    select 1 from public.sellertray_provider_charge_allocations a
    join public.sellertray_provider_charge_observations o on o.event_fingerprint=a.event_fingerprint
    join public.sellertray_commercial_installment_payment_confirmations p
      on p.tenant_id=a.tenant_id and p.id=a.payment_confirmation_id
    where a.tenant_id=p_tenant_id and o.tenant_id=p_tenant_id
      and a.event_fingerprint=p_event_fingerprint
      and o.checkout_session_id=p_checkout_session_id and p.billing_checkout_session_id=p_checkout_session_id
      and o.provider='paystack' and p.provider='paystack'
      and o.provider_reference=p_provider_reference and p.provider_reference=p_provider_reference
      and p.provider_event_fingerprint=p_event_fingerprint
  );
$callback$;
revoke all on function public.is_sellertray_allocated_installment_callback_internal(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.is_sellertray_allocated_installment_callback_internal(uuid,uuid,text,text) to service_role;

create or replace function public.reconcile_sellertray_installment_entitlement(
  p_tenant_id uuid,
  p_installment_obligation_id uuid
)
returns jsonb
language plpgsql
set search_path=''
as $$
declare
  v_commercial_order_id uuid;
  v_requires_reconfirmation boolean := false;
begin
  select io.commercial_order_id into strict v_commercial_order_id
  from public.sellertray_commercial_installment_obligations io
  where io.tenant_id=p_tenant_id
    and io.id=p_installment_obligation_id;

  -- Serialize on the same commercial order lock as adjustments,
  -- payment confirmations and the agreement-replacement trigger.
  perform public.lock_sellertray_commercial_order(
    p_tenant_id,v_commercial_order_id
  );

  -- A known conflicting verification on an Admin-recovered payment cannot
  -- be bypassed through another entitlement entry point. Do not revoke
  -- historical entitlement or rewrite payment; require financial review.
  perform public.assert_sellertray_allocated_provider_evidence_current_internal(
    p_tenant_id,p_installment_obligation_id
  );

  if public.sellertray_master_agreement_accepted_at(p_tenant_id,now()) is null then
    return public.get_sellertray_installment_billing_state(
      p_tenant_id,p_installment_obligation_id
    );
  end if;

  -- Check *all* current Order Forms on this commercial order, including
  -- the subscription-order form (null installment_obligation_id).
  -- Checking only the installment-specific form would silently treat
  -- its absence as legacy acceptance and release full entitlement.
  select exists(
    select 1
    from public.sellertray_commercial_order_forms f
    where f.tenant_id=p_tenant_id
      and f.commercial_order_id=v_commercial_order_id
      and not exists(
        select 1
        from public.sellertray_commercial_order_forms replacement
        where replacement.tenant_id=f.tenant_id
          and replacement.supersedes_order_form_id=f.id
      )
      and not exists(
        select 1
        from public.sellertray_order_form_confirmations c
        where c.tenant_id=f.tenant_id
          and c.order_form_id=f.id
      )
  ) into v_requires_reconfirmation;

  if v_requires_reconfirmation then
    -- Read only: preserve already-earned provisional/full events,
    -- subscription dates, historical confirmed payments and setup facts.
    return public.get_sellertray_installment_billing_state(
      p_tenant_id,p_installment_obligation_id
    );
  end if;

  return public.reconcile_sellertray_installment_entitlement_package_core(
    p_tenant_id,p_installment_obligation_id
  );
end;
$$;

revoke all on function public.reconcile_sellertray_installment_entitlement(uuid,uuid)
  from public,anon,authenticated;
grant execute on function public.reconcile_sellertray_installment_entitlement(uuid,uuid)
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
    select o.*,m.id as match_id,v.id as verification_id,v.verified_at,v.evidence as verification_evidence,
      a.id as allocation_id,p.id as checkout_payment_id,r.outcome as reconciliation_outcome,r.entitlement_state,r.attempted_at,
      e.processed_at as callback_processed_at,case
      when a.id is not null and coalesce(g.evidence->>'outcome','')<>'exact_evidence_match' then 'provider_evidence_conflict'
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
      select x.evidence from public.sellertray_provider_charge_verifications x
      join public.sellertray_provider_charge_observations same_ref on same_ref.event_fingerprint=x.event_fingerprint
      where a.id is not null and same_ref.provider=o.provider and same_ref.provider_reference=o.provider_reference
      order by x.verified_at desc,x.id desc limit 1
    ) g on true
    where o.tenant_id is not distinct from p_tenant_id
      and (o.tenant_id is null or e.event_fingerprint is null
        or e.tenant_id is distinct from o.tenant_id
        or e.processing_error is not null or e.processed_at is null
        or (a.id is not null and coalesce(g.evidence->>'outcome','')<>'exact_evidence_match'))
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
