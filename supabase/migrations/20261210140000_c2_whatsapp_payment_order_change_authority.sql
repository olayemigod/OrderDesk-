begin;
-- The existing order, not the current inbound route, owns payment service scope.
-- Existing claims, receipts, provider verification and settlement remain recovery
-- paths. New remote payment initiation must satisfy the same commercial gate.
create function public.sellertray_whatsapp_order_payment_available_internal(p_tenant_id uuid,p_order_id uuid)
returns boolean language sql stable security definer set search_path=''
as $access$
 select coalesce((
  select public.sellertray_current_branch_commercial_access_internal(o.tenant_id,o.branch_id)
  from public.orders o where o.tenant_id=p_tenant_id and o.id=p_order_id and o.deleted_at is null
 ),false);
$access$;
revoke all on function public.sellertray_whatsapp_order_payment_available_internal(uuid,uuid) from public,anon,authenticated;
grant execute on function public.sellertray_whatsapp_order_payment_available_internal(uuid,uuid) to service_role;

-- The service-only payment runtime independently revalidates a new remote
-- checkout before contacting a provider. Non-WhatsApp and verification paths
-- are deliberately unchanged; already issued links are historical evidence.
create function public.sellertray_remote_checkout_initialization_allowed_internal(p_payment_id uuid)
returns boolean language sql stable security definer set search_path=''
as $access$
 select coalesce((
  select case when p.idempotency_key like 'wa:%' then
    public.sellertray_whatsapp_order_payment_available_internal(p.tenant_id,p.order_id)
    and exists(select 1 from public.orders o
      cross join lateral public.sellertray_branch_customer_payment_methods(o.tenant_id,o.branch_id) m
      where o.tenant_id=p.tenant_id and o.id=p.order_id and m.id=p.payment_method_id)
   else true end
  from public.order_payments p where p.id=p_payment_id
 ),false);
$access$;
revoke all on function public.sellertray_remote_checkout_initialization_allowed_internal(uuid) from public,anon,authenticated;
grant execute on function public.sellertray_remote_checkout_initialization_allowed_internal(uuid) to service_role;

do $migration$
declare
 v_source text:=pg_get_functiondef('public.create_sellertray_order_payment_for_method(uuid,uuid,uuid,text,text,text,timestamptz)'::regprocedure);
 v_anchor text:='if v_order.payment_status=''paid'' then';
begin
 if (length(v_source)-length(replace(v_source,v_anchor,'')))/length(v_anchor)<>1
   or v_source not like '%return v_existing.id;%' or v_source not like '%v_idempotency_key%' then
  raise exception 'Expected remote payment creation boundary missing' using errcode='23514';
 end if;
 execute replace(v_source,v_anchor,$guard$if v_idempotency_key like 'wa:%' then
    if not public.sellertray_whatsapp_order_payment_available_internal(p_tenant_id,p_order_id) then
      raise exception 'WhatsApp order Branch payment access is restricted' using errcode='42501';
    end if;
    if not exists(select 1 from public.sellertray_branch_customer_payment_methods(p_tenant_id,v_order.branch_id) m
      where m.id=p_payment_method_id) then
      raise exception 'Payment method is not available to remote customers' using errcode='23514';
    end if;
  end if;
  if v_order.payment_status='paid' then$guard$);
end
$migration$;

-- Merchant takeover and order amendments continue through the existing
-- order-management command. Authorize historical handled-request replays
-- before returning status, without requiring a writable subscription for reads.
do $migration$
declare
 v_source text:=pg_get_functiondef('public.resolve_sellertray_customer_order_change(uuid,uuid,text)'::regprocedure);
 v_anchor text:='if v_request.status not in (''pending'',''reviewed'') then';
begin
 if (length(v_source)-length(replace(v_source,v_anchor,'')))/length(v_anchor)<>1
  or v_source not like '%public.sellertray_user_can_operate_branch(%' then
  raise exception 'Expected order-change command authority missing' using errcode='23514';
 end if;
 v_source:=replace(v_source,v_anchor,$guard$if not coalesce(public.sellertray_user_has_capability(v_request.tenant_id,p_actor_user_id,'can_manage_orders'),false) then
    raise exception 'You do not have permission to manage orders' using errcode='42501';
  end if;
  if v_request.order_id is not null and not exists(select 1 from public.orders o
      where o.tenant_id=v_request.tenant_id and o.id=v_request.order_id
       and public.sellertray_user_can_read_branch(o.tenant_id,o.branch_id,p_actor_user_id)) then
    raise exception 'You do not have access to this order branch' using errcode='42501';
  end if;
  if v_request.status not in ('pending','reviewed') then$guard$);
 execute replace(v_source,'public.sellertray_user_can_operate_branch(','public.sellertray_current_branch_operational_access_internal(');
end
$migration$;
commit;
