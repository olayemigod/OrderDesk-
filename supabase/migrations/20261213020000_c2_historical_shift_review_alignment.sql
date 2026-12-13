begin;
create function sellertray_private.can_review_closed_shift(p_tenant uuid,p_branch uuid,p_actor uuid)
returns boolean language sql stable security invoker set search_path='' as $fn$
 select exists(select from public.tenants t join public.tenant_members m on m.tenant_id=t.id
   where t.id=p_tenant and t.retired_at is null and m.user_id=p_actor)
   and not exists(select from public.tenant_subscriptions s where s.tenant_id=p_tenant and s.status='suspended')
   and public.sellertray_user_can_read_branch(p_tenant,p_branch,p_actor) is true
   and public.sellertray_user_has_capability(p_tenant,p_actor,'can_review_shift') is true;
$fn$;
revoke all on function sellertray_private.can_review_closed_shift(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

do $patch$
declare
 body text:=pg_get_functiondef('public.review_sellertray_cash_shift(uuid,uuid,text,text,uuid)'::regprocedure);
 anchor text:=$old$if not public.sellertray_user_can_operate_branch(
    p_tenant_id,v_shift.branch_id,p_actor_user_id
  ) then$old$;
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'can_review_shift')=0 or strpos(body,'for update;')=0 then
   raise exception 'Unexpected review authority';
 end if;
 body:=replace(body,anchor,$new$if sellertray_private.management_candidate_enforced() then
    if not sellertray_private.can_review_closed_shift(p_tenant_id,v_shift.branch_id,p_actor_user_id) then
      raise exception 'Historical shift review is restricted' using errcode='42501';
    end if;
  elsif not public.sellertray_user_can_operate_branch(p_tenant_id,v_shift.branch_id,p_actor_user_id) then$new$);
 execute body;

 body:=pg_get_functiondef('public.get_sellertray_cash_shift_management_detail(uuid,uuid)'::regprocedure);
 anchor:='return jsonb_build_object(';
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'v_can_correct:=')=0 or strpos(body,'v_can_review:=')=0 then
   raise exception 'Unexpected shift detail projection';
 end if;
 execute replace(body,anchor,$new$if sellertray_private.management_candidate_enforced() then
    v_can_correct:=v_can_correct and sellertray_private.order_branch_allowed(p_tenant_id,v_shift.branch_id,v_user_id);
    v_can_review:=v_shift.status='closed'
      and sellertray_private.can_review_closed_shift(p_tenant_id,v_shift.branch_id,v_user_id);
  end if;
  $new$||anchor);
end
$patch$;
commit;
