begin;

-- Payment evidence only. No subscription transition or Business activation.
create function public.inspect_sellertray_branch_settlement_internal(
 p_tenant_id uuid, p_obligation_id uuid
) returns jsonb language plpgsql security invoker set search_path=''
as $fn$
declare
 o public.sellertray_commercial_installment_obligations%rowtype;
 term public.sellertray_branch_subscriptions%rowtype;
 state jsonb;
begin
 select io.* into o from public.sellertray_commercial_installment_obligations io
 where io.tenant_id=p_tenant_id and io.id=p_obligation_id and io.obligation_scope='branch_subscription';
 if not found then
   raise exception 'Branch obligation not found' using errcode='42501';
 end if;
 perform public.lock_sellertray_commercial_order(o.tenant_id,o.commercial_order_id);
 perform public.assert_sellertray_allocated_provider_evidence_current_internal(o.tenant_id,o.id);
 select s.* into strict term from public.sellertray_branch_subscriptions s
 join public.sellertray_branch_commercial_order_subjects b
   on b.tenant_id=s.tenant_id and b.branch_id=s.branch_id
   and b.commercial_order_id=s.commercial_order_id and b.branch_subscription_line_id=s.commercial_order_line_id
   and b.installment_obligation_id=s.installment_obligation_id and b.id=s.creation_command_id
 where s.tenant_id=o.tenant_id and s.branch_id=o.branch_id and s.commercial_order_id=o.commercial_order_id
   and s.installment_obligation_id=o.id and s.commercial_order_line_id=o.commercial_order_line_id
   and s.provenance_kind='commercial_order';
 state:=public.get_sellertray_commercial_obligation_settlement_state(o.tenant_id,o.id);
 if (state @> jsonb_build_object('tenantId',o.tenant_id,'commercialOrderId',o.commercial_order_id,
     'branchId',o.branch_id,'installmentObligationId',o.id,'commercialOrderLineId',o.commercial_order_line_id,
     'obligationScope','branch_subscription','currency',o.currency,'planProfileVersionId',term.plan_profile_version_id,
     'billingCycle',term.billing_cycle)) is not true then
   raise exception 'Settlement does not match Branch commitment' using errcode='23514';
 end if;
 return jsonb_build_object('branchSubscriptionId',term.id,'branchId',o.branch_id,
    'settlementStatus',state->'settlementStatus','confirmedAmount',state->'totalConfirmedPaymentAmount',
    'outstandingAmount',state->'outstandingAmount','currency',o.currency,
    'subscriptionStatus',term.lifecycle_status,'runtimeCutoverActive',false);
end;
$fn$;
revoke all on function public.inspect_sellertray_branch_settlement_internal(uuid,uuid) from public,anon,authenticated;
grant execute on function public.inspect_sellertray_branch_settlement_internal(uuid,uuid) to service_role;

commit;
