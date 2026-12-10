begin;

-- Business/Branch operational availability is independent of a human actor.
-- Human operations still require their existing assigned-operator predicate.
-- Provider workers must never impersonate a merchant Owner or Cashier.
create function public.sellertray_current_branch_commercial_access_internal(
  p_tenant_id uuid,p_branch_id uuid
) returns boolean language sql stable security definer set search_path=''
as $access$
  select coalesce(public.orderdesk_subscription_can_write(p_tenant_id),false)
    and exists(select 1 from public.branches b
      where b.tenant_id=p_tenant_id and b.id=p_branch_id and b.is_active);
$access$;
revoke all on function public.sellertray_current_branch_commercial_access_internal(uuid,uuid) from public,anon,authenticated;
grant execute on function public.sellertray_current_branch_commercial_access_internal(uuid,uuid) to service_role;

create or replace function public.sellertray_current_branch_operational_access_internal(
  p_tenant_id uuid,p_branch_id uuid,p_actor_user_id uuid
) returns boolean language sql stable security definer set search_path=''
as $authority$
  select coalesce(
    p_tenant_id is not null and p_branch_id is not null and p_actor_user_id is not null
    and public.sellertray_current_branch_commercial_access_internal(p_tenant_id,p_branch_id)
    and public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,p_actor_user_id),false);
$authority$;

-- The immutable inbound message determines the receiving Branch even after
-- configuration changes. Never accept an arbitrary Branch from the webhook.
create function public.get_sellertray_whatsapp_order_access_internal(
  p_tenant_id uuid,p_customer_id uuid,p_source_message_id uuid
) returns jsonb language plpgsql stable security definer set search_path=''
as $whatsapp$
declare
  v_branch_id uuid;
  v_active boolean;
  v_allowed boolean;
begin
  select im.branch_id,b.is_active into v_branch_id,v_active
  from public.inbound_messages im join public.branches b
    on b.tenant_id=im.tenant_id and b.id=im.branch_id
  where im.tenant_id=p_tenant_id and im.customer_id=p_customer_id and im.id=p_source_message_id;
  if not found then
    raise exception 'Source message does not belong to this customer/business' using errcode='23503';
  end if;
  v_allowed:=public.sellertray_current_branch_commercial_access_internal(p_tenant_id,v_branch_id);
  return jsonb_build_object('tenantId',p_tenant_id,'customerId',p_customer_id,'sourceMessageId',p_source_message_id,
    'branchId',v_branch_id,'runtimeCutoverActive',false,
    'accessMode',case when v_allowed then 'full' else 'read_only' end,
    'reasonCode',case when not v_active then 'branch_inactive'
      when not v_allowed then 'business_access_restricted' else null end);
end;
$whatsapp$;
revoke all on function public.get_sellertray_whatsapp_order_access_internal(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_sellertray_whatsapp_order_access_internal(uuid,uuid,uuid) to service_role;

-- Revalidate inside the existing canonical command at insertion, not just
-- before parsing or calling the RPC. Preserve the already-created order replay.
-- Verify the exact source-message identity before returning a prior order.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.create_sellertray_whatsapp_order_atomic(uuid,uuid,uuid,text,numeric,text,text,text[],text,jsonb)'::regprocedure);
  v_insert text:='insert into public.orders';
  v_begin text:='begin';
begin
  if (length(v_source)-length(replace(v_source,v_insert,'')))/length(v_insert)<>1
    or v_source not like '%source_message_id%' or v_source not like '%native_catalog%' then
    raise exception 'Expected canonical WhatsApp order insertion boundary missing' using errcode='23514';
  end if;
  -- Restrict any existing-order replay to the immutable message's actual
  -- customer. The original lookup and exception replay both use this scope.
  if v_source not like '%o.source_message_id=p_source_message_id and o.tenant_id=p_tenant_id%' then
    raise exception 'Expected WhatsApp replay lookup missing' using errcode='23514';
  end if;
  v_source:=replace(v_source,'o.source_message_id=p_source_message_id and o.tenant_id=p_tenant_id',
    'o.source_message_id=p_source_message_id and o.tenant_id=p_tenant_id and o.customer_id=p_customer_id');
  v_source:=replace(v_source,v_insert,
    'if public.get_sellertray_whatsapp_order_access_internal(p_tenant_id,p_customer_id,p_source_message_id)->>''accessMode'' is distinct from ''full'' then
      raise exception ''WhatsApp receiving Branch is restricted'' using errcode=''42501'';
    end if;

    insert into public.orders');
  execute v_source;
end
$migration$;
commit;
