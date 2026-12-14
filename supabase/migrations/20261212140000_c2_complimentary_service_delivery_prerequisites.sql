begin;

-- Policy C: independent server-side service-delivery evidence assessment.
-- No caller-supplied setup waiver, acceptance flag, payment or activation.
-- The initial supported path is an already prepared Branch. New Branch
-- setup-only commercial purchase orchestration remains a separate requirement.
create function sellertray_private.assess_sellertray_complimentary_prerequisites_internal(
 p_tenant_id uuid,p_branch_id uuid
) returns jsonb language plpgsql stable security invoker set search_path=''
as $function$
declare
 v_master_version uuid;
 v_master_acceptance uuid;
 v_readiness uuid;
 v_order record;
 v_unresolved integer:=0;
 v_unlinked boolean;
 v_disposition jsonb;
begin
 if p_tenant_id is null or p_branch_id is null or not exists(
   select 1 from public.branches b join public.tenants t on t.id=b.tenant_id
   where b.tenant_id=p_tenant_id and b.id=p_branch_id and b.is_active and t.retired_at is null
 ) then raise exception 'Active SellerTray Business and Branch are required' using errcode='42501'; end if;

 v_master_version:=public.resolve_sellertray_master_agreement_version_id(now());
 select a.id into v_master_acceptance
 from public.sellertray_master_agreement_acceptances a
 where a.tenant_id=p_tenant_id and a.agreement_version_id=v_master_version and a.accepted_at<=now();

 -- A legacy Business-level subscription line can be scoped by its setup
 -- Branch lines. If no Branch is identified anywhere, do not guess scope.
 -- A settled sibling-only purchase is not evidence for this Branch.
 for v_order in
   select o.id from public.sellertray_commercial_orders o
   where o.tenant_id=p_tenant_id and (
     exists(select 1 from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=o.tenant_id and l.commercial_order_id=o.id and l.branch_id=p_branch_id)
     or not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=o.tenant_id and l.commercial_order_id=o.id and l.branch_id is not null)
   )
 loop
   v_disposition:=public.get_sellertray_commercial_purchase_disposition_internal(p_tenant_id,v_order.id);
   if v_disposition->>'purchaseDisposition' is distinct from 'cancelled'
      and v_disposition->>'purchaseDisposition' is distinct from 'replaced'
      and (v_disposition->>'purchaseDisposition' is distinct from 'open'
        or coalesce((v_disposition->>'collectibleOutstandingAmount')::numeric,-1)<>0) then
     v_unresolved:=v_unresolved+1;
   end if;
   if v_disposition->>'purchaseDisposition'='open'
      and (v_disposition->>'collectibleOutstandingAmount')::numeric=0
      and v_readiness is null then
     select r.id into v_readiness
     from public.sellertray_commercial_branch_setup_readiness r
     join public.sellertray_commercial_setup_appointments a
       on a.tenant_id=r.tenant_id and a.commercial_order_id=r.commercial_order_id
       and a.branch_id=r.branch_id and a.status='completed' and a.completed_at=r.ready_at
     join public.sellertray_commercial_setup_appointment_events e
       on e.tenant_id=r.tenant_id and e.appointment_id=a.id
       and e.commercial_order_id=r.commercial_order_id and e.branch_id=r.branch_id
       and e.command_id=r.command_id and e.event_type='completed'
     where r.tenant_id=p_tenant_id and r.branch_id=p_branch_id
       and r.commercial_order_id=v_order.id and r.ready_at<=now()
       and r.evidence=(e.details->'evidence')||jsonb_build_object('source','oa3_setup_appointment','appointmentId',a.id)
       and exists(select 1 from public.sellertray_commercial_order_price_snapshots l
         where l.tenant_id=r.tenant_id and l.commercial_order_id=r.commercial_order_id
           and l.branch_id=r.branch_id and l.line_type='branch_setup')
     order by r.ready_at desc,r.id limit 1;
   end if;
 end loop;
 select exists(select 1 from public.billing_checkout_sessions c
   where c.tenant_id=p_tenant_id and c.commercial_order_id is null) into v_unlinked;
 return jsonb_build_object(
   'tenantId',p_tenant_id,'branchId',p_branch_id,
   'requiredMasterAgreementVersionId',v_master_version,'masterAgreementAcceptanceId',v_master_acceptance,
   'masterAgreementAccepted',v_master_version is not null and v_master_acceptance is not null,
   'setupReadinessId',v_readiness,'settledSetupEvidenceFound',v_readiness is not null,
   'unresolvedPurchaseCount',v_unresolved,'unlinkedCheckoutReviewRequired',v_unlinked,
   'prerequisitesSatisfied',v_master_version is not null and v_master_acceptance is not null
     and v_readiness is not null and v_unresolved=0 and not v_unlinked,
   'grantAuthorized',false,'runtimeCutoverActive',false
 );
end;
$function$;
revoke all on function sellertray_private.assess_sellertray_complimentary_prerequisites_internal(uuid,uuid)
 from public,anon,authenticated,service_role;
commit;
