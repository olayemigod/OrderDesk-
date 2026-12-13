begin;
-- All three service commands can post stock independently. Revalidate the
-- locked order after a verified replay and before the first new posting.
do $patch$
declare
 spec record;
 body text;
begin
 for spec in select * from (values
   ('complete_sellertray_pos_sale(uuid,uuid,uuid,uuid)','p_tenant_id','if v_order.status<>''draft'' then'),
   ('sellertray_finalize_pos_order_if_allowed(uuid,uuid,uuid)','p_tenant_id','if v_order.status<>''accepted'' then'),
   ('finalize_sellertray_pos_confirmed_payment(uuid,uuid)','v_payment.tenant_id','if v_order.status<>''accepted'' then')
 ) as commands(signature,tenant,anchor)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor)
      or strpos(body,'''idempotentReplay'',true') not between 1 and strpos(body,spec.anchor)
      or strpos(body,'for update;') not between 1 and strpos(body,spec.anchor)
      or strpos(body,'public.record_sellertray_inventory_movement(')<=strpos(body,spec.anchor)
      or strpos(body,'sellertray_private.check_sale_operation(')>0 then
     raise exception 'Unexpected sale completion path %',spec.signature;
   end if;
   execute replace(body,spec.anchor,format(
     'perform sellertray_private.check_sale_operation(%s,v_order.branch_id,p_actor_user_id);',spec.tenant)
     ||chr(10)||'  '||spec.anchor);
 end loop;
end
$patch$;
-- Legacy service commands are invoker-rights functions. Enforce at the
-- row boundary without granting the service role access to private helpers.
create function sellertray_private.guard_new_stock_posting()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if sellertray_private.management_candidate_enforced() then
   if new.actor_user_id is null or public.orderdesk_subscription_can_write(new.tenant_id) is not true then
     raise exception 'Active Branch stock operator required' using errcode='42501';
   end if;
   perform sellertray_private.check_stock_branch(new.tenant_id,new.branch_id,new.actor_user_id);
 end if;
 return new;
end
$guard$;
revoke all on function sellertray_private.guard_new_stock_posting() from public,anon,authenticated,service_role;
create trigger c2_guard_new_stock_posting before insert on public.inventory_movements
 for each row execute function sellertray_private.guard_new_stock_posting();

-- Enquiries produce manual orders. Resolve them against the actual inbound
-- customer and Branch before the normal default Branch selection.
do $patch$
declare
 body text:=pg_get_functiondef('public.apply_sellertray_order_branch()'::regprocedure);
 pos integer;
begin
 pos:=strpos(body,'if new.source = ''whatsapp''');
 if pos=0 or strpos(body,'return new;')=0 or not exists(
   select from pg_trigger where tgrelid='public.orders'::regclass
   and tgfoid='public.apply_sellertray_order_branch()'::regprocedure and tgenabled='O'
 ) then raise exception 'Unexpected order routing baseline'; end if;
 body:=overlay(body placing $new$if tg_op='INSERT' and new.source='manual' and new.source_message_id is not null
     and sellertray_private.management_candidate_enforced() then
    select im.branch_id into v_source_branch_id from public.inbound_messages im
     where im.tenant_id=new.tenant_id and im.id=new.source_message_id and im.customer_id=new.customer_id;
    if v_source_branch_id is null or (new.branch_id is not null and new.branch_id<>v_source_branch_id) then
      raise exception 'Enquiry must match the source customer and Branch' using errcode='23514';
    end if;
    new.branch_id:=v_source_branch_id;
  end if;
  $new$ from pos for 0);
 execute replace(body,'return new;',$new$if tg_op='INSERT' and new.source='manual' and sellertray_private.management_candidate_enforced()
     and (public.orderdesk_subscription_can_write(new.tenant_id) is not true
       or not sellertray_private.order_branch_allowed(new.tenant_id,new.branch_id)) then
    raise exception 'Active Branch access required for manual orders' using errcode='42501';
  end if;
  return new;$new$);
end
$patch$;
commit;
