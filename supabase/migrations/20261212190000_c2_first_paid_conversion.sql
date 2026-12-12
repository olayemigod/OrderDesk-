begin;

-- Historical first fully paid replacement. Never sum collections or infer a
-- conversion from the absence of complimentary provenance. One obligation may
-- include setup: only payment beyond all non-subscription charges is proof.
create function sellertray_private.complimentary_conversion_at(
 prior_term public.sellertray_branch_subscriptions,
 paid_term public.sellertray_branch_subscriptions,
 line_gross numeric, line_currency text, settlement jsonb, checked_at timestamptz
) returns timestamptz language sql stable security invoker set search_path=''
as $fn$
 select case when
   prior_term.provenance_kind='complimentary' and prior_term.activated_at is not null
   and paid_term.provenance_kind='commercial_order'
   and paid_term.supersedes_branch_subscription_id=prior_term.id
   and paid_term.tenant_id=prior_term.tenant_id and paid_term.branch_id=prior_term.branch_id
   and paid_term.committed_at>=prior_term.activated_at
   and paid_term.activated_at>prior_term.activated_at
   and paid_term.activated_at<=checked_at
   and paid_term.settlement_qualified_at<=paid_term.fully_settled_at
   and paid_term.fully_settled_at between paid_term.committed_at and checked_at
   and settlement @> jsonb_build_object(
     'tenantId',paid_term.tenant_id,'branchId',paid_term.branch_id,
     'commercialOrderId',paid_term.commercial_order_id,
     'commercialOrderLineId',paid_term.commercial_order_line_id,
     'installmentObligationId',paid_term.installment_obligation_id,
     'planProfileVersionId',paid_term.plan_profile_version_id,'billingCycle',paid_term.billing_cycle,
     'currency',line_currency,'obligationScope','branch_subscription',
     'settlementStatus','settled','outstandingAmount',0)
   and paid_term.installment_obligation_id is not null
   and line_gross>0 and (settlement->>'grossAmount')::numeric>=line_gross
   and (settlement->>'totalConfirmedPaymentAmount')::numeric>
       (settlement->>'grossAmount')::numeric-line_gross
   and (settlement->>'totalConfirmedPaymentAmount')::numeric=(settlement->>'netAmountDue')::numeric
 then greatest(paid_term.activated_at,paid_term.fully_settled_at) end;
$fn$;
revoke all on function sellertray_private.complimentary_conversion_at(
 public.sellertray_branch_subscriptions,public.sellertray_branch_subscriptions,numeric,text,jsonb,timestamptz)
 from public,anon,authenticated,service_role;

create function sellertray_private.first_complimentary_conversion(
 p_tenant uuid,p_branch uuid
) returns jsonb language plpgsql stable security invoker set search_path=''
as $fn$
declare
 v_first timestamptz;
begin
 if not exists(select 1 from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant and s.branch_id=p_branch
      and s.provenance_kind='complimentary' and s.activated_at<=now()) then
   return null;
 end if;
 -- Native Branch settlement is separately staged. Never substitute the
 -- Business-level settlement function, including on mixed-Branch orders.
 if to_regprocedure('public.get_sellertray_commercial_obligation_settlement_state(uuid,uuid)') is null
    or to_regprocedure('public.validate_sellertray_native_branch_subscription_purchase()') is null then
   return jsonb_build_object('status','unavailable','convertedAt',null);
 end if;
 select min(sellertray_private.complimentary_conversion_at(
    c,p,l.gross_amount,l.currency,
    public.get_sellertray_commercial_obligation_settlement_state(p.tenant_id,p.installment_obligation_id),now()))
 into v_first
 from public.sellertray_branch_subscriptions c
 join public.sellertray_branch_subscriptions p on p.tenant_id=c.tenant_id and p.branch_id=c.branch_id
   and p.supersedes_branch_subscription_id=c.id
 join public.sellertray_commercial_order_price_snapshots l on l.tenant_id=p.tenant_id
   and l.commercial_order_id=p.commercial_order_id and l.id=p.commercial_order_line_id
   and l.branch_id=p.branch_id and l.line_type='branch_subscription'
 where c.tenant_id=p_tenant and c.branch_id=p_branch and c.provenance_kind='complimentary'
   and p.provenance_kind='commercial_order' and p.installment_obligation_id is not null
   and p.activated_at<=now() and p.fully_settled_at<=now()
   and exists(select 1 from public.sellertray_branch_subscription_events e
     where e.tenant_id=p.tenant_id and e.branch_id=p.branch_id and e.branch_subscription_id=p.id
       and e.event_type='activated' and e.effective_at<=now())
   and exists(select 1 from public.sellertray_branch_subscription_events e
     where e.tenant_id=c.tenant_id and e.branch_id=c.branch_id and e.branch_subscription_id=c.id
       and e.event_type='activated' and e.effective_at=c.activated_at);
 return jsonb_build_object('status',case when v_first is null then 'unverified' else 'verified' end,
    'convertedAt',v_first);
end;
$fn$;
revoke all on function sellertray_private.first_complimentary_conversion(uuid,uuid)
 from public,anon,authenticated,service_role;

do $patch$
declare
 body text:=pg_get_functiondef('public.list_sellertray_admin_branch_access_internal(uuid,uuid,uuid,integer)'::regprocedure);
 anchor text:=$a$    'subscriptionFound',entitlement->'subscriptionFound',$a$;
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'''admin.merchants.read''')=0 then
   raise exception 'Unexpected Branch access projection' using errcode='23514';
 end if;
 execute replace(body,anchor,anchor||$extra$
    'firstPaidConversion',case when public.platform_admin_has_capability(
      p_actor_user_id,'admin.payments.read',p_tenant_id,v_now)
      then sellertray_private.first_complimentary_conversion(p_tenant_id,id) end,
$extra$);
end
$patch$;
commit;
