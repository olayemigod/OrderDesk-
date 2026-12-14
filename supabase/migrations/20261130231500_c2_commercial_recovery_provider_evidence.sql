begin;

-- C2-6 recovery assessment: read existing evidence, never authorize cancellation,
-- create payment/entitlement facts or re-open the legacy first-purchase guard.
-- Internal only: future Edge callers must first verify actor and scoped authority.
create or replace function public.assess_sellertray_commercial_purchase_recovery_internal(
  p_tenant_id uuid,
  p_commercial_order_id uuid
)
returns jsonb
language plpgsql
stable
security invoker
set search_path=''
as $$
declare
  v_settlement jsonb;
  v_paid numeric;
  v_outstanding numeric;
  v_adjustment numeric;
  v_checkout_count integer;
  v_unlinked_checkout_count integer;
  v_unmatched_charge_count integer;
  v_entitlement_evidence boolean;
  v_contract_evidence boolean;
  v_setup_evidence boolean;
  v_review_code text;
begin
  if p_tenant_id is null or p_commercial_order_id is null then
    raise exception 'Business and commercial purchase are required' using errcode='22023';
  end if;
  if not exists (select 1 from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id) then
    raise exception 'Commercial purchase not found for this Business' using errcode='22023';
  end if;

  v_settlement:=public.get_sellertray_commercial_settlement_state(p_tenant_id,p_commercial_order_id);
  v_paid:=(v_settlement->>'totalConfirmedPaymentAmount')::numeric;
  v_outstanding:=(v_settlement->>'outstandingAmount')::numeric;
  v_adjustment:=(v_settlement->>'approvedAdjustmentAmount')::numeric;

  -- Terminal local status alone does not establish that money never reached
  -- the provider. Unlinked legacy checkout history is also ambiguous.
  select count(*) filter (where s.commercial_order_id=p_commercial_order_id)::integer,
         count(*) filter (where s.commercial_order_id is null)::integer
    into v_checkout_count,v_unlinked_checkout_count
  from public.billing_checkout_sessions s
  where s.tenant_id=p_tenant_id
    and (s.commercial_order_id=p_commercial_order_id or s.commercial_order_id is null);

  -- Provider receipts can survive without a checkout link. Distinguish a
  -- tenant-attributed charge from unrelated metered-usage settlement.
  -- An unattributed provider event cannot safely be assigned to this Business.
  select count(*)::integer into v_unmatched_charge_count
  from public.billing_provider_events e
  where e.tenant_id=p_tenant_id and e.event_type='charge.success'
    and not exists (
      select 1 from public.billing_checkout_sessions s
      where s.tenant_id=e.tenant_id and s.provider=e.provider
        and s.reference=e.provider_reference
    )
    and not exists (
      select 1 from public.usage_settlements u
      where u.tenant_id=e.tenant_id and u.provider=e.provider
        and u.provider_reference=e.provider_reference
    );

  select exists (
    select 1 from public.sellertray_commercial_entitlement_events e
    where e.tenant_id=p_tenant_id and e.commercial_order_id=p_commercial_order_id
  ) or exists (
    select 1 from public.sellertray_branch_subscriptions b
    where b.tenant_id=p_tenant_id and b.commercial_order_id=p_commercial_order_id
      and (b.activated_at is not null or b.entitlement_period_start is not null
           or b.settlement_qualified_at is not null
           or b.lifecycle_status not in ('pending','cancelled'))
  ) into v_entitlement_evidence;

  -- A superseded signed instrument is still historical legal evidence.
  -- Business-wide Master Agreement acceptance is not an Order Form confirmation.
  select exists (
    select 1 from public.sellertray_commercial_order_forms f
    join public.sellertray_order_form_confirmations c
      on c.tenant_id=f.tenant_id and c.order_form_id=f.id
    where f.tenant_id=p_tenant_id and f.commercial_order_id=p_commercial_order_id
  ) or exists (
    select 1 from public.sellertray_commercial_agreements a
    join public.sellertray_commercial_agreement_acceptances c
      on c.tenant_id=a.tenant_id and c.agreement_id=a.id
    where a.tenant_id=p_tenant_id and a.commercial_order_id=p_commercial_order_id
  ) into v_contract_evidence;

  select exists (
    select 1 from public.sellertray_commercial_setup_appointments a
    where a.tenant_id=p_tenant_id and a.commercial_order_id=p_commercial_order_id
  ) or exists (
    select 1 from public.sellertray_commercial_branch_setup_readiness r
    where r.tenant_id=p_tenant_id and r.commercial_order_id=p_commercial_order_id
  ) into v_setup_evidence;

  v_review_code:=case
    when v_paid is null or v_outstanding is null or v_adjustment is null then 'settlement_evidence_incomplete'
    when v_entitlement_evidence then 'review_entitlement_history'
    when v_outstanding=0 then 'review_settled_purchase'
    when v_paid>0 then 'review_partial_payment'
    when v_checkout_count>0 or v_unlinked_checkout_count>0 or v_unmatched_charge_count>0 then 'verify_provider_payment_history'
    when v_contract_evidence or v_setup_evidence or v_adjustment>0 then 'review_contract_or_setup_history'
    else 'review_unpaid_purchase'
  end;

  return jsonb_build_object(
    'assessmentVersion',2,
    'tenantId',p_tenant_id,
    'commercialOrderId',p_commercial_order_id,
    'reviewCode',v_review_code,
    'settlement',v_settlement,
    'linkedCheckoutCount',v_checkout_count,
    'unlinkedCheckoutCount',v_unlinked_checkout_count,
    'unmatchedChargeSuccessCount',v_unmatched_charge_count,
    'providerVerificationRequired',(v_checkout_count>0 or v_unlinked_checkout_count>0 or v_unmatched_charge_count>0),
    'hasEntitlementEvidence',v_entitlement_evidence,
    'hasConfirmedContractEvidence',v_contract_evidence,
    'hasSetupEvidence',v_setup_evidence,
    'requiresAuthorizedReview',true,
    'cancellationAuthorized',false,
    'replacementAuthorized',false,
    'runtimeCutoverActive',false
  );
end;
$$;

revoke all on function public.assess_sellertray_commercial_purchase_recovery_internal(uuid,uuid)
  from public,anon,authenticated;
grant execute on function public.assess_sellertray_commercial_purchase_recovery_internal(uuid,uuid)
  to service_role;

commit;
