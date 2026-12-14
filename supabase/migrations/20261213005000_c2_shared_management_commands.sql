begin;

-- Policy B, candidate only. No tenant preference, JWT, custom GUC or
-- service RPC can opt into cutover. Keep every legacy check in place.
create function sellertray_private.management_candidate_enforced()
returns boolean language sql immutable security invoker set search_path='' as $$select false$$;
revoke all on function sellertray_private.management_candidate_enforced() from public,anon,authenticated,service_role;

create function sellertray_private.check_shared_management(
 p_tenant_id uuid,p_actor uuid,p_onboarding boolean
) returns void language plpgsql security invoker set search_path='' as $fn$
declare
 summary jsonb;
begin
 if p_actor is null or not exists(
   select from public.tenant_members m join public.tenants t on t.id=m.tenant_id
   where m.tenant_id=p_tenant_id and m.user_id=p_actor and t.retired_at is null and m.role in ('owner','manager')
 ) then
   raise exception 'Current Business membership required' using errcode='42501';
 end if;
 if not sellertray_private.management_candidate_enforced() then return; end if;
 if exists(select from public.tenant_subscriptions s where s.tenant_id=p_tenant_id and s.status='suspended') then
   raise exception 'Business management is restricted' using errcode='42501';
 end if;
 -- Existing profile and Branch preparation only. An expired Business
 -- cannot re-enter first setup using an obsolete trial compatibility row.
 if p_onboarding and public.sellertray_business_is_preparing(p_tenant_id)
   and not exists(select from public.sellertray_branch_subscriptions s
       where s.tenant_id=p_tenant_id and s.activated_at is not null) then return; end if;
 summary:=public.get_sellertray_business_branch_subscription_summary(p_tenant_id,statement_timestamp());
 if (summary->>'candidateManagementCommercialEligible')::boolean is not true then
   raise exception 'An entitled Branch is required for shared Business changes' using errcode='42501';
 end if;
end;
$fn$;
revoke all on function sellertray_private.check_shared_management(uuid,uuid,boolean)
 from public,anon,authenticated,service_role;

-- Apply the commercial prerequisite in addition to each existing role,
-- capability, input validation and compatibility gate. Security removals
-- retain their own authority. No operational or historical RPC is redirected.
do $patch$
declare
 spec record;
 body text;
 anchor text:='if not public.orderdesk_subscription_can_write(p_tenant_id)';
 injection text;
begin
 for spec in select * from (values
 ('save_sellertray_product(uuid,uuid,text,text,text,text,boolean,numeric)',false,false),
 ('save_sellertray_product_uom(uuid,uuid,uuid,text,numeric,numeric,text,boolean,boolean,boolean)',false,false),
 ('save_sellertray_catalogue_item(uuid,uuid,text,text,text,text,numeric,jsonb)',false,false),
 ('save_sellertray_catalogue_master(uuid,text,uuid,text,boolean)',false,false),
 ('create_sellertray_product_category(uuid,text)',false,false),
 ('create_sellertray_business_uom(uuid,text)',false,false),
 ('create_sellertray_customer(uuid,text,text,text)',false,false),
 ('update_sellertray_customer_profile(uuid,uuid,text,text)',false,false),
 ('save_sellertray_supplier(uuid,uuid,text,text,text,text,text,text,boolean)',false,false),
 ('save_sellertray_business_profile(uuid,text,text,text,text,text,text,text)',false,true),
 ('save_sellertray_branch(uuid,uuid,text,text,boolean,boolean)',false,true),
 ('invite_orderdesk_team_member(uuid,uuid,text,text)',true,false),
 ('change_orderdesk_team_member(uuid,uuid,uuid,text,text)',true,false)
 ) as commands(signature,server_actor,preparation)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,anchor,''))<>length(anchor) then
     raise exception 'Unexpected management baseline %',spec.signature;
   end if;
   injection:=format('perform sellertray_private.check_shared_management(p_tenant_id,%s,%s);',
     case when spec.server_actor then 'p_actor_user_id' else 'auth.uid()' end,spec.preparation::text);
   if spec.signature like 'change_orderdesk_team_member(%' then
     injection:='if p_action is distinct from ''remove'' then '||injection||' end if;';
     body:=replace(body,'if actor_role not in','if actor_role is null or actor_role not in');
   end if;
   execute replace(body,anchor,injection||chr(10)||'  '||anchor);
 end loop;
end
$patch$;
-- Granting a permission is management. Explicit revocation, resetting
-- assignments and removing a user retain the separate security path.
do $patch$
declare
 spec record;
 body text;
 anchor text;
 injection text;
begin
 for spec in select * from (values
   ('set_sellertray_member_branch_access(uuid,uuid,uuid,boolean)','p_can_operate','auth.uid()'),
   ('set_sellertray_member_capability(uuid,uuid,text,boolean,uuid)','p_allowed','p_actor_user_id')
 ) as targets(signature,decision,actor)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   anchor:=substr(body,strpos(lower(body),'begin')+5);
   if strpos(lower(body),'begin')=0 or strpos(body,spec.decision)=0 or strpos(lower(body),'tenant_members')=0 then
     raise exception 'Unexpected staff authority %',spec.signature;
   end if;
   injection:=format($guard$
  if %s is true then
    perform sellertray_private.check_shared_management(p_tenant_id,%s,false);
  end if;
$guard$,spec.decision,spec.actor);
   body:=replace(body,'if v_actor_role not in','if v_actor_role is null or v_actor_role not in');
   execute left(body,strpos(lower(body),'begin')+4)||injection||anchor;
 end loop;
end
$patch$;

commit;
