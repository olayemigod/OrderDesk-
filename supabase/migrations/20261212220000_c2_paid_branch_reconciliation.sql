begin;

-- Candidate only. Never called from a live callback. Scope derives from the
-- confirmed obligation. No caller-supplied clock, duration, payment or status.
create function sellertray_private.reconcile_paid_branch_internal(
 p_tenant_id uuid,p_obligation_id uuid
) returns jsonb language plpgsql security invoker set search_path='' set timezone='UTC'
as $fn$
declare
 summary jsonb;
 settlement jsonb;
 term public.sellertray_branch_subscriptions%rowtype;
 contract public.sellertray_installment_contract_snapshots%rowtype;
 checked_at timestamptz:=statement_timestamp();
 first_at timestamptz;
 full_end timestamptz;
 period_end timestamptz;
 readiness uuid;
 target text;
 cmd uuid;
 previous_guard text:=current_setting('sellertray.branch_subscription_mutation',true);
 result jsonb;
begin
 perform 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null for share;
 if not found or exists(select 1 from public.tenant_subscriptions t where t.tenant_id=p_tenant_id and t.status='suspended') then
   raise exception 'Business unavailable for reconciliation' using errcode='42501';
 end if;
 -- Takes the commercial parent lock and rechecks allocated provider evidence.
 summary:=public.inspect_sellertray_branch_settlement_internal(p_tenant_id,p_obligation_id);
 select s.* into strict term from public.sellertray_branch_subscriptions s
 where s.tenant_id=p_tenant_id and s.id=(summary->>'branchSubscriptionId')::uuid
 and s.installment_obligation_id=p_obligation_id and s.provenance_kind='commercial_order';
 perform 1 from public.branches b where b.tenant_id=p_tenant_id and b.id=term.branch_id and b.is_active for share;
 if not found then raise exception 'Branch unavailable for reconciliation' using errcode='42501'; end if;
 if exists(select 1 from public.sellertray_commercial_purchase_cancellations c
   where c.tenant_id=p_tenant_id and c.commercial_order_id=term.commercial_order_id) then
   raise exception 'Cancelled purchase cannot release access' using errcode='23514';
 end if;
 if term.lifecycle_status not in ('pending','provisional','active')
   or term.entitlement_period_end<=checked_at then
   return summary||jsonb_build_object('outcome','lifecycle_review');
 end if;
 if term.lifecycle_status='active' then
   return summary||jsonb_build_object('outcome','unchanged');
 end if;
 if public.sellertray_master_agreement_accepted_at(p_tenant_id,now()) is null
   or not exists(select 1 from public.sellertray_master_agreement_acceptances a
     join public.sellertray_order_form_confirmations c on c.tenant_id=a.tenant_id
     where a.tenant_id=p_tenant_id and a.id=term.master_agreement_acceptance_id
       and a.agreement_version_id=term.required_master_agreement_version_id
       and c.order_form_id=term.order_form_id and a.accepted_at<=checked_at and c.confirmed_at<=checked_at) then
   return summary||jsonb_build_object('outcome','agreement_required');
 end if;
 select cs.* into strict contract from public.sellertray_installment_contract_snapshots cs
 where cs.tenant_id=p_tenant_id and cs.commercial_order_id=term.commercial_order_id
   and cs.installment_obligation_id=p_obligation_id;
 settlement:=public.get_sellertray_commercial_obligation_settlement_state(p_tenant_id,p_obligation_id);
 if (settlement->>'overpaymentAmount')::numeric>0
   or exists(select 1 from public.sellertray_commercial_direct_payment_confirmations d
     where d.tenant_id=p_tenant_id and d.installment_obligation_id=p_obligation_id and d.paid_at>checked_at)
   or exists(select 1 from public.sellertray_commercial_installment_payment_confirmations g
     where g.tenant_id=p_tenant_id and g.installment_obligation_id=p_obligation_id and g.paid_at>checked_at) then
   return summary||jsonb_build_object('outcome','payment_review');
 end if;
 if (settlement->>'totalConfirmedPaymentAmount')::numeric<=0 then
   return summary||jsonb_build_object('outcome','payment_required');
 elsif settlement->>'settlementStatus'='settled' and (settlement->>'outstandingAmount')::numeric=0 then
   target:='active';
 elsif settlement->>'settlementStatus'='partially_settled'
   and contract.provisional_entitlement_months>0 and contract.qualifying_settlement_sequence>0
   and (select count(*) from jsonb_array_elements(settlement->'schedule') l
        where (l->>'sequenceNo')::integer between 1 and contract.qualifying_settlement_sequence
        and (l->>'settled')::boolean)=contract.qualifying_settlement_sequence then
   target:='provisional';
 else
   return summary||jsonb_build_object('outcome','payment_required');
 end if;
 if target=term.lifecycle_status then return summary||jsonb_build_object('outcome','unchanged'); end if;
 if term.setup_required then
   select r.id into readiness
   from public.sellertray_commercial_branch_setup_readiness r
   join public.sellertray_commercial_setup_appointments a on a.tenant_id=r.tenant_id
     and a.commercial_order_id=r.commercial_order_id and a.branch_id=r.branch_id
     and a.status='completed' and a.completed_at=r.ready_at
   join public.sellertray_commercial_setup_appointment_events e on e.tenant_id=r.tenant_id
     and e.appointment_id=a.id and e.commercial_order_id=r.commercial_order_id
     and e.branch_id=r.branch_id and e.command_id=r.command_id and e.event_type='completed'
   where r.tenant_id=p_tenant_id and r.branch_id=term.branch_id
     and r.commercial_order_id=term.commercial_order_id and r.ready_at<=checked_at
     and r.evidence=(e.details->'evidence')||jsonb_build_object('source','oa3_setup_appointment','appointmentId',a.id);
   if readiness is null then return summary||jsonb_build_object('outcome','setup_required'); end if;
 elsif public.sellertray_branch_requires_commercial_setup(p_tenant_id,term.branch_id,term.commercial_order_id) then
   return summary||jsonb_build_object('outcome','setup_required');
 end if;

 first_at:=coalesce(term.activated_at,checked_at);
 full_end:=coalesce(term.expected_full_term_end,first_at+case term.billing_cycle
   when 'monthly' then interval '1 month' when 'yearly' then interval '1 year' end);
 period_end:=case when target='active' then full_end
   else first_at+make_interval(months=>contract.provisional_entitlement_months::integer) end;
 if period_end is null or full_end is null or period_end>full_end or period_end<=checked_at then
   return summary||jsonb_build_object('outcome','term_review');
 end if;
 cmd:=md5('sellertray-paid-branch|'||term.id::text||'|'||target)::uuid;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-branch-subscription-command|'||cmd::text,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-branch-subscription|'||p_tenant_id::text||'|'||term.branch_id::text,0));
 -- Reserve the whole anniversary even for a shorter provisional release.
 if exists(select 1 from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.branch_id=term.branch_id and s.id<>term.id
    and s.lifecycle_status in ('active','provisional','suspended')
    and tstzrange(s.entitlement_period_start,coalesce(s.expected_full_term_end,s.entitlement_period_end),'[)')
       && tstzrange(first_at,full_end,'[)')) then
   return summary||jsonb_build_object('outcome','term_overlap');
 end if;
 perform set_config('sellertray.branch_subscription_mutation','governed',true);
 update public.sellertray_branch_subscriptions s
 set settlement_qualified_at=coalesce(s.settlement_qualified_at,checked_at),
     fully_settled_at=case when target='active' then checked_at else s.fully_settled_at end,
     setup_readiness_id=readiness
 where s.id=term.id and s.tenant_id=p_tenant_id and s.lifecycle_status=term.lifecycle_status;
 if not found then raise exception 'Branch term changed during reconciliation' using errcode='40001'; end if;
 result:=public.transition_sellertray_branch_subscription(p_tenant_id,term.id,target,
    checked_at,period_end,full_end,cmd,'Confirmed Branch settlement and service prerequisites','system',null);
 perform set_config('sellertray.branch_subscription_mutation',coalesce(previous_guard,''),true);
 return summary||jsonb_build_object('outcome','transitioned','subscriptionStatus',result->>'status',
   'entitlementPeriodEnd',period_end,'expectedFullTermEnd',full_end);
end;
$fn$;
revoke all on function sellertray_private.reconcile_paid_branch_internal(uuid,uuid)
 from public,anon,authenticated,service_role;
commit;
