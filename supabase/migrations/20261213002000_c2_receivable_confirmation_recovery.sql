begin;

-- Only existing receivable allocations qualify. Never infer historical
-- eligibility from a customer-supplied timestamp, method or command prefix alone.
create function sellertray_private.expired_receivable_allowed(
 sale public.orders, payment public.order_payments, actor uuid
) returns boolean language plpgsql security invoker set search_path='' as $fn$
declare
 cutoff timestamptz;
begin
 if actor is null or sale.customer_id is null or sale.deleted_at is not null
   or sale.source is distinct from 'pos' or sale.status is distinct from 'completed'
   or sale.fulfilled_at is null or sale.pos_checkout_command_id is null
   or payment.order_id is distinct from sale.id or payment.tenant_id is distinct from sale.tenant_id
   or payment.idempotency_key is null or payment.idempotency_key not like 'receivable:%'
   or payment.created_at is null or payment.method_type is distinct from 'bank_transfer'
   or payment.status not in ('pending_verification','confirmed')
   or public.sellertray_user_can_manage_order_payment(sale.tenant_id,sale.id,actor) is not true then
   return false;
 end if;
 select case
   when s.status='trial' then s.trial_ends_at
   when s.status='grace' then s.grace_ends_at
   when s.status='active' and public.sellertray_c1b_runtime_period_state(s.tenant_id)
     in ('provisional_expired','full_term_expired') then s.current_period_end
 end into cutoff from public.tenant_subscriptions s join public.tenants t on t.id=s.tenant_id
 where s.tenant_id=sale.tenant_id and t.retired_at is null for share of s,t;
 return cutoff is not null and cutoff<=now() and sale.fulfilled_at<=cutoff and payment.created_at<=cutoff;
end;
$fn$;
revoke all on function sellertray_private.expired_receivable_allowed(public.orders,public.order_payments,uuid)
 from public,anon,authenticated,service_role;

do $patch$
declare
 body text:=pg_get_functiondef('public.confirm_sellertray_offline_payment(uuid,uuid,text)'::regprocedure);
 gate text:=$old$if not public.orderdesk_subscription_can_write(v_payment.tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$old$;
 anchor text:=$old$if v_order.source='pos' then$old$;
begin
 if length(body)-length(replace(body,gate,''))<>length(gate)
   or strpos(body,anchor)=0 or strpos(body,'sellertray_user_can_confirm_pos_manual_payment')=0 then
   raise exception 'Unexpected manual confirmation baseline';
 end if;
 body:=replace(body,gate,'');
 body:=overlay(body placing $guard$if public.orderdesk_subscription_can_write(v_payment.tenant_id) is not true then
    select * into strict v_order from public.orders o
    where o.tenant_id=v_payment.tenant_id and o.id=v_payment.order_id for update;
    if v_payment.status<>'pending_verification'
       or sellertray_private.expired_receivable_allowed(v_order,v_payment,p_actor_user_id) is not true
       or v_payment.amount>coalesce(v_order.total_amount,0)-coalesce(v_order.returned_amount,0)-coalesce(v_order.amount_paid,0)
       or public.sellertray_user_can_confirm_pos_manual_payment(v_payment.tenant_id,v_order.id,p_actor_user_id) is not true then
      raise exception 'SellerTray subscription is read-only' using errcode='42501';
    end if;
  end if;

  $guard$ from strpos(body,anchor) for 0);
 execute body;
end
$patch$;

-- An authorised retry may read the existing allocation after expiry.
-- A new command still fails before any payment is allocated.
do $patch$
declare
 body text:=pg_get_functiondef('public.collect_sellertray_customer_receivable(uuid,uuid,uuid,numeric,uuid)'::regprocedure);
 gate text:=$old$if not public.orderdesk_subscription_can_write(p_tenant_id) then raise exception 'SellerTray subscription is read-only' using errcode='42501'; end if;$old$;
 anchor text:='  if found then
    if v_payment.order_id<>p_order_id';
begin
 if length(body)-length(replace(body,gate,''))<>length(gate) or strpos(body,anchor)=0 then
   raise exception 'Unexpected receivable baseline';
 end if;
 -- Keep the operational gate for live collection. Expired requests still
 -- need current payment and Branch permissions before command lookup, then
 -- must match a persisted eligible transfer before the replay can return.
 if strpos(body,'if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,v_user_id) or not public.sellertray_user_can_manage_order_payment')=0 then
   raise exception 'Unexpected receivable actor boundary';
 end if;
 body:=replace(body,'if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,v_user_id) or not public.sellertray_user_can_manage_order_payment',
   'if (public.orderdesk_subscription_can_write(p_tenant_id) is true and not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,v_user_id)) or not public.sellertray_user_can_manage_order_payment');
 execute replace(replace(body,gate,''),anchor,$guard$  if public.orderdesk_subscription_can_write(p_tenant_id) is not true
     and (v_payment.id is null or sellertray_private.expired_receivable_allowed(v_order,v_payment,v_user_id) is not true) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if v_payment.id is not null then
    if v_payment.order_id<>p_order_id$guard$);
end
$patch$;
commit;
