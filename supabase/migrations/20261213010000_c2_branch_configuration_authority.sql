begin;

-- Branch configuration must not inherit a different Branch's entitlement.
-- The existing management switch remains off until coordinated cutover.
create function sellertray_private.check_branch_configuration(
 p_tenant uuid,p_branch uuid,p_actor uuid,p_device boolean,p_service boolean
) returns void language plpgsql security invoker set search_path='' as $fn$
declare
 access_record jsonb;
begin
 if not sellertray_private.management_candidate_enforced() then return; end if;
 if p_actor is null or not exists(
   select from public.branches b join public.tenants t on t.id=b.tenant_id
   where b.id=p_branch and b.tenant_id=p_tenant and t.retired_at is null
 ) or exists(select from public.tenant_subscriptions s
    where s.tenant_id=p_tenant and s.status='suspended') then
   raise exception 'Branch configuration is restricted' using errcode='42501';
 end if;

 -- Only device setup can use the scoped installer and preparation paths.
 -- The canonical commands still enforce their capability, appointment,
 -- register ownership and device audit checks.
 if p_device and public.sellertray_setup_installer_device_allowed(
    p_tenant,p_branch,p_actor,p_service) is true then return; end if;
 if not exists(select from public.tenant_members m
    where m.tenant_id=p_tenant and m.user_id=p_actor) then
   raise exception 'Current Business membership required' using errcode='42501';
 end if;
 if p_device and public.sellertray_business_is_preparing(p_tenant)
   and not exists(select from public.sellertray_branch_subscriptions s
     where s.tenant_id=p_tenant and s.branch_id=p_branch and s.activated_at is not null)
   and (public.sellertray_can_prepare_purchased_branch_devices(p_tenant,p_branch,p_actor)
     or (not exists(select from public.sellertray_branch_subscriptions s
          where s.tenant_id=p_tenant and s.activated_at is not null)
       and public.sellertray_user_can_operate_branch(p_tenant,p_branch,p_actor)
       and public.sellertray_user_has_capability(p_tenant,p_actor,'can_manage_devices')))
 then return; end if;
 access_record:=public.resolve_sellertray_branch_entitlement(p_tenant,p_branch,statement_timestamp());
 if access_record->>'accessMode' is distinct from 'full'
    or (access_record->>'branchActive')::boolean is not true then
   raise exception 'This Branch requires active access to change settings' using errcode='42501';
 end if;
end
$fn$;
revoke all on function sellertray_private.check_branch_configuration(uuid,uuid,uuid,boolean,boolean)
 from public,anon,authenticated,service_role;

-- Receipt settings use the locked printer row. Never accept a second Branch
-- argument for this command. Receipt job creation and reprints are unchanged.
do $patch$
declare
 spec record;
 body text;
 gate constant text:='if not public.orderdesk_subscription_can_write(p_tenant_id)';
begin
 for spec in select * from (values
  ('save_sellertray_register(uuid,uuid,uuid,text,text,boolean,boolean)','p_branch_id,v_user_id,true,false'),
  ('save_sellertray_printer(uuid,uuid,uuid,uuid,text,text,integer,boolean,boolean,uuid)','p_branch_id,p_actor_user_id,true,true'),
  ('save_sellertray_printer_receipt_settings(uuid,uuid,jsonb,text)','v_printer.branch_id,v_user_id,true,false'),
  ('set_sellertray_low_stock_policy(uuid,uuid,uuid,numeric,numeric,uuid)','p_branch_id,p_actor_user_id,false,true')
 ) as commands(signature,args)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,gate,''))<>length(gate) or strpos(body,'check_branch_configuration')<>0 then
     raise exception 'Unexpected Branch configuration baseline %',spec.signature;
   end if;
   if spec.signature like 'set_sellertray_low_stock_policy(%' then
     body:=replace(body,'if v_role not in','if v_role is null or v_role not in');
   end if;
   execute replace(body,gate,format('perform sellertray_private.check_branch_configuration(p_tenant_id,%s);',spec.args)
     ||chr(10)||'  '||gate);
 end loop;
end
$patch$;
commit;
