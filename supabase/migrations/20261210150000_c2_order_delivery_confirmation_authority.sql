begin;
-- One shared merchant order-operation predicate is used by transition, item
-- correction, fulfillment and current action-authority reads.
create or replace function public.sellertray_user_can_manage_order_operation(
 p_tenant_id uuid,p_order_id uuid,p_user_id uuid
) returns boolean language sql stable security definer set search_path=''
as $access$
 select exists(select 1 from public.orders o
  where o.tenant_id=p_tenant_id and o.id=p_order_id and o.deleted_at is null
    and public.sellertray_current_branch_operational_access_internal(p_tenant_id,o.branch_id,p_user_id)
    and public.sellertray_user_has_capability(p_tenant_id,p_user_id,'can_manage_orders'));
$access$;
revoke all on function public.sellertray_user_can_manage_order_operation(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.sellertray_user_can_manage_order_operation(uuid,uuid,uuid) to service_role;

-- Customer delivery confirmation is not an operator action. It is authorized
-- by the immutable inbound message/customer, and never by an invented user.
-- Use the original order Branch, not the receiving Branch on the new message.
-- Retain existing payment and subscription policy; preserve denied requests
-- as evidence without pretending that delivery or payment was completed.
create function public.confirm_sellertray_whatsapp_delivery_internal(
 p_tenant_id uuid,p_customer_id uuid,p_source_message_id uuid,p_order_reference text default null
) returns jsonb language plpgsql security definer set search_path=''
as $confirmation$
declare
 v_sender text;
 v_order public.orders%rowtype;
 v_prior public.commercial_action_ledger%rowtype;
 v_ids uuid[];
 v_outcome text;
 v_before jsonb:='{}'::jsonb;
 v_after jsonb:='{}'::jsonb;
 v_now timestamptz:=now();
 v_ref text:=nullif(upper(btrim(p_order_reference)),'');
 v_key text:=p_source_message_id::text||':delivery_confirmation';
begin
 select c.wa_id into v_sender
 from public.inbound_messages im join public.customers c
 on c.tenant_id=im.tenant_id and c.id=im.customer_id
 join public.tenants t on t.id=im.tenant_id and t.retired_at is null
 where im.tenant_id=p_tenant_id and im.customer_id=p_customer_id and im.id=p_source_message_id;
 if not found or v_sender is null or v_sender !~ '^[0-9]{7,20}$' then
  raise exception 'Invalid WhatsApp delivery confirmation subject' using errcode='42501';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-wa-delivery|'||p_tenant_id::text||'|'||p_source_message_id::text,0));
 -- Exact committed result or recorded denial replays without retargeting.
 select l.* into v_prior from public.commercial_action_ledger l
 where l.tenant_id=p_tenant_id and l.action_key=v_key;
 if found then
  if v_prior.customer_id is distinct from p_customer_id
   or v_prior.source_inbound_message_id is distinct from p_source_message_id
   or v_prior.action_type is distinct from 'delivery_confirmation'
   or (v_prior.metadata ? 'requestedOrderReference' and v_prior.metadata->>'requestedOrderReference' is distinct from v_ref) then
   raise exception 'Delivery confirmation replay conflicts with recorded request' using errcode='23505';
  end if;
  -- Historical ledger rows predate this contract. Never use a historical
  -- applied label alone as proof of a newly completed delivery.
  if v_prior.metadata->>'confirmationOutcome' in ('applied','ambiguous','not_found','access_restricted','payment_required','not_eligible') then
   return jsonb_build_object('outcome',v_prior.metadata->>'confirmationOutcome','orderId',v_prior.target_order_id,'replayed',true);
  end if;
  return jsonb_build_object('outcome','not_eligible','orderId',null,'replayed',true);
 end if;
 -- Recognize legacy completion evidence even if no ledger row was written.
 select array_agg(x.id) into v_ids from (
  select o.id from public.orders o join public.customers c on c.tenant_id=o.tenant_id and c.id=o.customer_id
  where o.tenant_id=p_tenant_id and o.customer_confirmation_message_id=p_source_message_id
    and (c.id=p_customer_id or c.wa_id in (v_sender,'manual:'||v_sender,'manual:+'||v_sender)
         or c.phone in (v_sender,'+'||v_sender))
  limit 2
 ) x;
 if coalesce(cardinality(v_ids),0)>0 then
  if cardinality(v_ids)=1 then
   select o.* into v_order from public.orders o where o.id=v_ids[1] and o.tenant_id=p_tenant_id;
   if (v_ref is null or v_order.public_order_id=v_ref) and v_order.status='completed'
     and v_order.fulfillment_status='delivered' and v_order.fulfillment_confirmed_by='customer_whatsapp' then
    return jsonb_build_object('outcome','applied','orderId',v_order.id,'replayed',true);
   end if;
  end if;
  return jsonb_build_object('outcome','not_eligible','orderId',null,'replayed',true);
 end if;
 select array_agg(x.id) into v_ids from (
  select o.id from public.orders o join public.customers c on c.tenant_id=o.tenant_id and c.id=o.customer_id
  where o.tenant_id=p_tenant_id and o.deleted_at is null and o.source<>'pos'
    and o.status='ready' and o.fulfillment_status='out_for_delivery'
    and o.fulfillment_method in ('merchant_delivery','third_party_delivery')
    and (v_ref is null or o.public_order_id=v_ref)
    and (c.id=p_customer_id or c.wa_id in (v_sender,'manual:'||v_sender,'manual:+'||v_sender)
         or c.phone in (v_sender,'+'||v_sender))
  order by o.id limit 2
 ) x;
 if coalesce(cardinality(v_ids),0)=0 then v_outcome:='not_found';
 elsif cardinality(v_ids)>1 then v_outcome:='ambiguous';
 else
  select o.* into v_order from public.orders o join public.customers c on c.tenant_id=o.tenant_id and c.id=o.customer_id
  where o.tenant_id=p_tenant_id and o.id=v_ids[1] and o.deleted_at is null
   and (c.id=p_customer_id or c.wa_id in (v_sender,'manual:'||v_sender,'manual:+'||v_sender)
        or c.phone in (v_sender,'+'||v_sender))
  for update of o;
  if not found or v_order.status<>'ready' or v_order.fulfillment_status<>'out_for_delivery'
    or v_order.fulfillment_method not in ('merchant_delivery','third_party_delivery')
    or v_order.source='pos' or (v_ref is not null and v_order.public_order_id is distinct from v_ref) then
   v_outcome:='not_eligible';
  elsif not public.sellertray_current_branch_commercial_access_internal(p_tenant_id,v_order.branch_id) then
   v_outcome:='access_restricted';
  elsif public.sellertray_payment_gate_decision(v_order.id,'complete')->>'allowed' is distinct from 'true' then
   v_outcome:='payment_required';
  else
   v_before:=jsonb_build_object('status',v_order.status,'fulfillment_status',v_order.fulfillment_status,'payment_status',v_order.payment_status);
   update public.orders set status='completed',status_reason=null,fulfillment_status='delivered',
    fulfilled_at=v_now,fulfillment_confirmed_by='customer_whatsapp',customer_confirmed_at=v_now,
    customer_confirmation_message_id=p_source_message_id,updated_at=v_now
   where tenant_id=p_tenant_id and id=v_order.id returning * into v_order;
   v_after:=jsonb_build_object('status',v_order.status,'fulfillment_status',v_order.fulfillment_status,'payment_status',v_order.payment_status);
   v_outcome:='applied';
  end if;
 end if;
 insert into public.commercial_action_ledger(
  tenant_id,action_key,channel,source_inbound_message_id,customer_id,target_order_id,
  action_type,risk_class,requested_by,policy_result,action_status,currency,before_state,after_state,metadata,applied_at
 ) values (
  p_tenant_id,v_key,'whatsapp',p_source_message_id,p_customer_id,v_order.id,
  'delivery_confirmation','medium','customer',
  case when v_outcome='applied' then 'allowed' when v_outcome in ('access_restricted','payment_required') then 'blocked' else 'clarification_required' end,
  case when v_outcome='applied' then 'applied' when v_outcome in ('access_restricted','payment_required') then 'requested' else 'clarification_required' end,
  v_order.currency,v_before,v_after,jsonb_build_object('confirmationOutcome',v_outcome,'requestedOrderReference',v_ref,'confirmation_channel','whatsapp'),
  case when v_outcome='applied' then v_now else null end
 );
 return jsonb_build_object('outcome',v_outcome,'orderId',v_order.id,'replayed',false);
end;
$confirmation$;
revoke all on function public.confirm_sellertray_whatsapp_delivery_internal(uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.confirm_sellertray_whatsapp_delivery_internal(uuid,uuid,uuid,text) to service_role;
commit;
