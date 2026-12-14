begin;

-- The active flag and unit deletion bypass the product save command.
-- Assigning payment methods (including clearing the list) is shared setup.
do $patch$
declare
 spec record;
 body text;
 gate constant text:='if not public.orderdesk_subscription_can_write(p_tenant_id)';
begin
 for spec in select * from (values
  ('set_sellertray_product_active(uuid,uuid,boolean)','v_user_id'),
  ('delete_sellertray_product_uom(uuid,uuid,uuid)','v_user_id'),
  ('set_sellertray_payment_method_branches(uuid,uuid,uuid[],uuid)','p_actor_user_id')
 ) as commands(signature,actor)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,gate,''))<>length(gate)
     or strpos(body,spec.actor)=0 or strpos(body,'check_shared_management')<>0 then
     raise exception 'Unexpected shared management baseline %',spec.signature;
   end if;
   execute replace(body,gate,format('perform sellertray_private.check_shared_management(p_tenant_id,%s,false);',spec.actor)
      ||chr(10)||'  '||gate);
 end loop;
end
$patch$;

-- Reuse the service-only dual read. Never change current access itself:
-- it is a dependency of the comparison and of separate recovery commands.
create function sellertray_private.check_sale_operation(p_tenant uuid,p_branch uuid,p_actor uuid)
returns void language plpgsql security invoker set search_path='' as $fn$
begin
 if not sellertray_private.management_candidate_enforced() then return; end if;
 if (public.sellertray_branch_runtime_cutover_candidate_internal(p_tenant,p_branch,p_actor)
     ->>'candidateCanWrite')::boolean is not true then
   raise exception 'Active Branch access required for this operation' using errcode='42501';
 end if;
end
$fn$;
revoke all on function sellertray_private.check_sale_operation(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- Each anchor follows Branch selection and existing operator checks.
-- The existing request fingerprint remains authoritative for exact retries.
do $patch$
declare
 spec record;
 body text;
begin
 for spec in select * from (values
  ('create_sellertray_merchant_order_atomic(uuid,uuid,text,text,text,jsonb,uuid)',
   'select t.currency into v_currency','v_branch_id,p_actor_user_id'),
  ('create_sellertray_pos_order_atomic(uuid,uuid,uuid,uuid,text,text,text,jsonb)',
   'return public.create_sellertray_pos_order_atomic(','p_branch_id,p_actor_user_id'),
  ('create_sellertray_pos_order_idempotent(uuid,uuid,uuid,uuid,text,text,text,jsonb,uuid)',
   'return public.create_sellertray_pos_order_idempotent(','p_branch_id,p_actor_user_id'),
  ('update_sellertray_pos_draft_items(uuid,uuid,jsonb)',
   'if exists(select 1 from public.order_payments p','v_order.branch_id,v_user_id'),
  ('open_sellertray_cash_shift(uuid,uuid,uuid,numeric,uuid)',
   'insert into public.sellertray_cash_shifts(','p_branch_id,p_actor_user_id'),
  ('sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)',
   'insert into public.order_payments(','v_order.branch_id,p_actor_user_id')
 ) as commands(signature,anchor,args)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor)
      or strpos(body,'orderdesk_subscription_can_write')=0 then
     raise exception 'Unexpected sale command %',spec.signature;
   end if;
   if spec.signature like 'create_sellertray_pos_order_idempotent(%' then
     execute replace(body,spec.anchor,$retry$if sellertray_private.management_candidate_enforced() then
    perform 1 from public.sellertray_pos_draft_requests r join public.orders o
      on o.tenant_id=r.tenant_id and o.id=r.order_id
    where r.tenant_id=p_tenant_id and r.client_reference=p_client_reference
      and o.branch_id=p_branch_id for share of r;
    if not found then
      perform sellertray_private.check_sale_operation(p_tenant_id,p_branch_id,p_actor_user_id);
    end if;
  end if;
  $retry$||spec.anchor);
   else
     execute replace(body,spec.anchor,format('perform sellertray_private.check_sale_operation(p_tenant_id,%s);',spec.args)
       ||chr(10)||'  '||spec.anchor);
   end if;
 end loop;
end
$patch$;

-- An unpaid checkout can have no allocation at all. Protect the first
-- checkout command and preserve the existing command/hash retry path.
do $patch$
declare
 body text:=pg_get_functiondef('public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)'::regprocedure);
 anchor constant text:='v_existing_command:=v_order.pos_checkout_command_id;';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) or strpos(body,'v_order.branch_id')=0 then
   raise exception 'Unexpected POS checkout baseline';
 end if;
 execute replace(body,anchor,anchor||$check$
  if v_existing_command is null then
    perform sellertray_private.check_sale_operation(p_tenant_id,v_order.branch_id,p_actor_user_id);
  end if;$check$);
end
$patch$;

-- Voiding a draft is distinct from deletion. Keep the existing actor roles
-- and status transition, including the original reason on exact replay.
do $patch$
declare
 body text:=pg_get_functiondef('public.void_sellertray_pos_draft(uuid,uuid,uuid,text)'::regprocedure);
 anchor constant text:='if v_order.status=''cancelled'' then';
 write_anchor constant text:='update public.orders';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or length(body)-length(replace(body,write_anchor,''))<>length(write_anchor)
    or strpos(body,'for update;')=0 then raise exception 'Unexpected POS void baseline'; end if;
 body:=replace(body,anchor,$auth$if not exists(select from public.tenants where id=p_tenant_id and retired_at is null)
     or public.sellertray_current_branch_operational_access_internal(
       p_tenant_id,v_order.branch_id,p_actor_user_id) is not true then
    raise exception 'Current Branch access required to void this sale' using errcode='42501';
  end if;
  $auth$||anchor);
 execute replace(body,write_anchor,$guard$if v_order.deleted_at is not null or v_order.payment_status is distinct from 'unpaid'
     or coalesce(v_order.amount_paid,0)<>0
     or exists(select from public.order_payments where tenant_id=p_tenant_id and order_id=p_order_id)
     or exists(select from public.order_financial_documents where tenant_id=p_tenant_id and order_id=p_order_id)
     or exists(select from public.inventory_movements where tenant_id=p_tenant_id
       and reference_type='order' and reference_id=p_order_id::text) then
    raise exception 'Only an unposted unpaid draft can be voided' using errcode='23514';
  end if;
  $guard$||write_anchor);
end
$patch$;
commit;
