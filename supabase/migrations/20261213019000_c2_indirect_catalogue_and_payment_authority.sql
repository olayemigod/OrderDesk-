begin;
-- These catalogue RPCs run with service invoker rights. Keep their ACLs
-- and avoid granting callers access to the private schema.
create function public.check_sellertray_catalogue_service_internal(
 p_tenant uuid,p_actor uuid,p_replay boolean
) returns void language plpgsql security definer set search_path='' as $fn$
begin
 if not sellertray_private.management_candidate_enforced() then return; end if;
 if p_replay is true then
   if not exists(select from public.tenant_members m join public.tenants t on t.id=m.tenant_id
     where m.tenant_id=p_tenant and m.user_id=p_actor and m.role in ('owner','manager') and t.retired_at is null)
     then raise exception 'Current catalogue management required' using errcode='42501'; end if;
   return;
 end if;
 perform sellertray_private.check_shared_management(p_tenant,p_actor,false);
 if public.orderdesk_subscription_can_write(p_tenant) is not true then
   raise exception 'SellerTray subscription is read-only' using errcode='42501';
 end if;
end
$fn$;
revoke all on function public.check_sellertray_catalogue_service_internal(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.check_sellertray_catalogue_service_internal(uuid,uuid,boolean) to service_role;

do $patch$
declare
 spec record;
 body text;
begin
 for spec in select * from (values
  ('upsert_sellertray_whatsapp_catalog_settings(uuid,uuid,text,text,text,boolean)','insert into public.tenant_whatsapp_catalog_settings(',null),
  ('set_sellertray_whatsapp_catalog_item_mapping(uuid,uuid,uuid,text,text,text)','update public.catalog_items set',null),
  ('clear_sellertray_whatsapp_catalog_item_mapping(uuid,uuid,uuid)','update public.catalog_items set',null),
  ('finalize_sellertray_catalogue_candidate_conversion(uuid,uuid,uuid,text,text,text,numeric,text,text,text)','insert into public.catalog_items (','return v_candidate.catalog_item_id;'),
  ('reject_sellertray_catalogue_candidate(uuid,uuid,uuid,text)','update public.catalogue_capture_candidates','return;')
 ) as commands(signature,anchor,replay)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor) then
     raise exception 'Unexpected catalogue command %',spec.signature;
   end if;
   if spec.replay is not null then
     if length(body)-length(replace(body,spec.replay,''))<>length(spec.replay)
       or strpos(body,spec.replay)>=strpos(body,spec.anchor) then raise exception 'Unexpected catalogue replay'; end if;
     body:=replace(body,spec.replay,'perform public.check_sellertray_catalogue_service_internal(p_tenant_id,p_actor_user_id,true);'
       ||chr(10)||'    '||spec.replay);
   end if;
   execute replace(body,spec.anchor,'perform public.check_sellertray_catalogue_service_internal(p_tenant_id,p_actor_user_id,false);'
     ||chr(10)||'  '||spec.anchor);
 end loop;
end
$patch$;

-- The older invoice command is also used by cash checkout. Do not disturb
-- recognition of an earlier payment or the separate provider evidence paths.
do $patch$
declare
 body text:=pg_get_functiondef('public.create_sellertray_order_payment(uuid,uuid,text,text,text,text,text,timestamptz)'::regprocedure);
 anchor text:='insert into public.order_payments';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
  or strpos(body,'return v_existing.id;') not between 1 and strpos(body,anchor) then
  raise exception 'Unexpected invoice payment entry boundary';
 end if;
 execute replace(body,anchor,$new$if sellertray_private.management_candidate_enforced() and not exists(
    select from public.orders o where o.tenant_id=p_tenant_id and o.id=p_order_id and o.deleted_at is null
     and public.sellertray_current_branch_commercial_access_internal(o.tenant_id,o.branch_id)
     and sellertray_private.order_branch_allowed(o.tenant_id,o.branch_id)
  ) then
    raise exception 'Active Branch access required for new payments' using errcode='42501';
  end if;
  $new$||anchor);
end
$patch$;
commit;
