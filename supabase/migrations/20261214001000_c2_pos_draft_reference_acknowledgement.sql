begin;
-- Preserve the already committed reference and fingerprint before the
-- commercial write gate. This is not a draft-creation or editing exception.
do $patch$
declare
 body text:=pg_get_functiondef('public.create_sellertray_pos_order_idempotent(uuid,uuid,uuid,uuid,text,text,text,jsonb,uuid)'::regprocedure);
 gate text:=$old$if not public.orderdesk_subscription_can_write(p_tenant_id) then$old$;
begin
 if length(body)-length(replace(body,gate,''))<>length(gate)
   or strpos(body,'return public.create_sellertray_pos_order_idempotent(')<=strpos(body,gate)
   or strpos(body,'sellertray_private.management_candidate_enforced()')<=strpos(body,gate) then
   raise exception 'Unexpected POS draft reference recovery baseline';
 end if;
 execute replace(body,gate,$ack$if sellertray_private.management_candidate_enforced() and p_client_reference is not null then
    -- Same lock as the canonical draft registry: the reference must already
    -- exist, and the registry identity is never inserted or changed here.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(p_tenant_id::text),pg_catalog.hashtext(p_client_reference::text));
    if exists(select 1 from public.sellertray_pos_draft_requests r
      join public.orders o on o.tenant_id=r.tenant_id and o.id=r.order_id
      where r.tenant_id=p_tenant_id and r.client_reference=p_client_reference
        and o.status in ('accepted','completed')) then
      if not exists(select 1 from public.sellertray_pos_draft_requests r
        join public.orders o on o.tenant_id=r.tenant_id and o.id=r.order_id
        join public.tenants t on t.id=o.tenant_id
        join public.tenant_members m on m.tenant_id=t.id and m.user_id=p_actor_user_id
        where r.tenant_id=p_tenant_id and r.client_reference=p_client_reference
          and o.branch_id=p_branch_id and o.source='pos' and o.deleted_at is null
          and o.pos_operator_user_id=p_actor_user_id and t.retired_at is null
          and o.status in ('accepted','completed')
          and public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,p_actor_user_id) is true
          and not exists(select 1 from public.tenant_subscriptions s where s.tenant_id=t.id and s.status='suspended')) then
        raise exception 'Current original cashier access required for saved sale acknowledgement' using errcode='42501';
      end if;
      -- Delegate to the existing registry implementation only after proving
      -- the record exists. Its exact original payload fingerprint remains
      -- authoritative and it returns before price, stock or creation logic.
      return public.create_sellertray_pos_order_idempotent(
        p_tenant_id,p_branch_id,p_customer_id,p_customer_name,p_customer_phone,p_note,p_items,p_client_reference);
    end if;
  end if;

  $ack$||gate);
end
$patch$;
commit;
