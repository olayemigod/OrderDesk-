begin;
-- Candidate-only acknowledgement of an already committed allocation checkout.
-- No new settlement, invoice, payment evidence, stock or shift writes here.
-- Retain the existing compatibility path until controlled cutover.
do $patch$
declare
 body text:=pg_get_functiondef('public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)'::regprocedure);
 legacy_gate text:=$old$if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$old$;
 actor_gate text:=$old$if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id) then$old$;
begin
 if length(body)-length(replace(body,legacy_gate,''))<>length(legacy_gate)
    or length(body)-length(replace(body,actor_gate,''))<>length(actor_gate)
    or strpos(body,'for update;') not between 1 and strpos(body,actor_gate)
    or strpos(body,'v_existing_command:=v_order.pos_checkout_command_id;')<=strpos(body,actor_gate)
    or strpos(body,'v_hash:=md5(')=0 then
   raise exception 'Unexpected POS checkout acknowledgement baseline';
 end if;
 -- Preserve legacy error precedence whenever the candidate is not enabled.
 body:=replace(body,legacy_gate,$new$if not sellertray_private.management_candidate_enforced() then
    $new$||legacy_gate||chr(10)||'  end if;');
 body:=replace(body,actor_gate,$ack$if sellertray_private.management_candidate_enforced()
     and v_order.pos_checkout_command_id is not null then
    -- Read access is not a grant to settle money or post stock. Require the
    -- original authenticated operator and current Branch assignment.
    if v_order.deleted_at is not null or v_order.pos_operator_user_id is distinct from p_actor_user_id
       or public.sellertray_user_can_operate_branch(p_tenant_id,v_order.branch_id,p_actor_user_id) is not true
       or not exists(select 1 from public.tenants t
          join public.tenant_members m on m.tenant_id=t.id
          where t.id=p_tenant_id and t.retired_at is null and m.user_id=p_actor_user_id)
       or exists(select 1 from public.tenant_subscriptions s where s.tenant_id=p_tenant_id and s.status='suspended') then
      raise exception 'Current original cashier access required for checkout acknowledgement' using errcode='42501';
    end if;
    if v_order.pos_checkout_command_id is distinct from p_command_id
       or v_order.pos_checkout_request_hash is distinct from v_hash then
      raise exception 'This saved sale already has a different payment command' using errcode='23505';
    end if;
    if v_order.status not in ('accepted','completed')
       or v_order.pos_payment_terms not in ('immediate','partial','pay_later')
       or v_order.pos_payment_terms is null
       or not exists(select 1 from public.order_financial_documents d
          where d.tenant_id=p_tenant_id and d.order_id=p_order_id
            and d.document_type='invoice' and d.status='issued') then
      raise exception 'Existing checkout is incomplete; review the saved sale' using errcode='23514';
    end if;
    -- Verify one persisted allocation for each ordinal. Never fill a missing
    -- allocation, re-confirm a transfer, or use a mutable current method policy.
    if (select count(*) from public.order_payments p
          where p.tenant_id=p_tenant_id and p.order_id=p_order_id
            and p.idempotency_key like 'pos-allocation:'||p_command_id::text||':%')
          <>jsonb_array_length(p_allocations)
       or exists(select 1 from jsonb_array_elements(p_allocations) with ordinality a(value,idx)
         where not exists(select 1 from public.order_payments p
           where p.tenant_id=p_tenant_id and p.order_id=p_order_id
             and p.idempotency_key='pos-allocation:'||p_command_id::text||':'||a.idx::text
             and p.amount=(a.value->>'amount')::numeric
             and (case when nullif(a.value->>'paymentMethodId','') is null
                  then p.method_type='cash'
                  else p.payment_method_id=(a.value->>'paymentMethodId')::uuid end)
             and (nullif(a.value->>'providerReference','') is null
                  or (p.provider_reference=a.value->>'providerReference'
                      and p.customer_claimed_at=(a.value->>'offlineCapturedAt')::timestamptz)))) then
      raise exception 'Existing checkout allocations are inconsistent; review the saved sale' using errcode='23514';
    end if;
    select coalesce(jsonb_agg(jsonb_build_object(
      'paymentId',p.id,'paymentMethodId',p.payment_method_id,'methodType',p.method_type,
      'status',p.status,'amount',p.amount) order by p.created_at,p.id),'[]'::jsonb)
      into v_payments from public.order_payments p
      where p.tenant_id=p_tenant_id and p.order_id=p_order_id
        and p.idempotency_key like 'pos-allocation:'||p_command_id::text||':%';
    return jsonb_build_object(
      'orderId',p_order_id,'status',case when v_order.status='completed' then 'completed' else 'awaiting_payment_confirmation' end,
      'paymentStatus',v_order.payment_status,'fulfillmentStatus',v_order.fulfillment_status,
      'amountPaid',coalesce(v_order.amount_paid,0),
      'outstandingAmount',greatest(coalesce(v_order.total_amount,0)-coalesce(v_order.amount_paid,0),0),
      'paymentTerms',v_order.pos_payment_terms,'payments',v_payments,
      'inventoryMovementCount',(select count(*) from public.inventory_movements im
        where im.tenant_id=p_tenant_id and im.branch_id=v_order.branch_id
          and im.reference_type='order' and im.reference_id=p_order_id::text and im.movement_type='sale'),
      'idempotentReplay',true);
  end if;
  $ack$||legacy_gate||chr(10)||'  '||actor_gate);
 execute body;
end
$patch$;
commit;
