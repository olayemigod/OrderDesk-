begin;

-- Preserve the current appointment evidence, installer and hardware checks.
-- C2 readiness already emits a deferred, exact-Branch settlement event.
-- Only legacy purchases should attempt synchronous Business activation.
do $patch$
declare
 body text:=pg_get_functiondef('public.platform_admin_transition_branch_setup(uuid,uuid,uuid,text,uuid,text,jsonb)'::regprocedure);
 anchor text:='and io.commercial_order_id=v_appointment.commercial_order_id order by io.created_at,io.id limit 1;';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected setup completion authority';
 end if;
 execute replace(body,anchor,$code$and io.commercial_order_id=v_appointment.commercial_order_id
      and io.obligation_scope is distinct from 'branch_subscription'
      and not exists(select 1 from public.sellertray_branch_commercial_order_subjects b
        where b.tenant_id=p_tenant_id and b.commercial_order_id=v_appointment.commercial_order_id)
    order by io.created_at,io.id limit 1;
    if v_obligation_id is null then
      select jsonb_build_object('outcome','queued','branchId',b.branch_id,
        'obligationId',b.installment_obligation_id)
      into v_reconciliation
      from public.sellertray_branch_commercial_order_subjects b
      where b.tenant_id=p_tenant_id and b.commercial_order_id=v_appointment.commercial_order_id
        and b.branch_id=v_appointment.branch_id and b.setup_required;
    end if;$code$);
end
$patch$;

-- Reuse the existing service-only recovery command, scoped capability and
-- audit trail. No client supplies a status, payment amount, term or clock.
do $patch$
declare
 body text:=pg_get_functiondef('public.platform_admin_retry_setup_activation(uuid,uuid,uuid,text)'::regprocedure);
 anchor text:=$old$begin
    v_result:=public.reconcile_sellertray_installment_entitlement(p_tenant_id,p_installment_obligation_id);
  exception when others then
    v_result:=jsonb_build_object('retryRequired',true);
  end;$old$;
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected recovery authority';
 end if;
 execute replace(body,anchor,$code$
    if not exists(select from public.sellertray_commercial_installment_obligations io
      where io.id=p_installment_obligation_id and io.tenant_id=p_tenant_id) then
      raise exception 'Obligation unavailable for this Business' using errcode='42501';
    end if;
    if exists(select from public.sellertray_commercial_installment_obligations io
      where io.id=p_installment_obligation_id and io.tenant_id=p_tenant_id
        and io.obligation_scope='branch_subscription') then
      begin
        v_result:=sellertray_private.reconcile_paid_branch_internal(p_tenant_id,p_installment_obligation_id);
        v_result:=v_result||jsonb_build_object('retryRequired',
          v_result->>'outcome' not in ('transitioned','unchanged'));
      exception when serialization_failure or deadlock_detected then raise;
      when others then
        v_result:=jsonb_build_object('outcome','review_required','retryRequired',true,'failureCode',sqlstate);
      end;
    else
      begin
        v_result:=public.reconcile_sellertray_installment_entitlement(p_tenant_id,p_installment_obligation_id);
      exception when others then
        v_result:=jsonb_build_object('retryRequired',true);
      end;
    end if;$code$);
end
$patch$;
commit;
