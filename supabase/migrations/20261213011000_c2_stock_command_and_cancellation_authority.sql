begin;

-- Preserve legacy authority and exact retries. The commercial prerequisite
-- is additive and enabled only by the existing private cutover rehearsal.
create function sellertray_private.check_stock_branch(p_tenant uuid,p_branch uuid,p_actor uuid)
returns void language plpgsql security invoker set search_path='' as $fn$
begin
 if not sellertray_private.management_candidate_enforced() then return; end if;
 if (public.sellertray_branch_runtime_cutover_candidate_internal(
    p_tenant,p_branch,p_actor)->>'candidateCanWrite')::boolean is not true then
   raise exception 'Active Branch access required for stock changes' using errcode='42501';
 end if;
end
$fn$;
revoke all on function sellertray_private.check_stock_branch(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Creation and dispatch involve both ends. Once dispatched, only receipt
-- posts stock and it posts at the destination. Preserve receiving staff scope.
do $patch$
declare
 spec record;
 body text;
 guard text;
 branch_expr text;
begin
 for spec in select * from (values
  ('create_sellertray_stock_transfer(uuid,uuid,uuid,text,text,jsonb,uuid)','insert into public.stock_transfers(','p_source_branch_id,p_destination_branch_id'),
  ('dispatch_sellertray_stock_transfer(uuid,uuid,uuid)','if v_transfer.status<>''draft'' then','v_transfer.source_branch_id,v_transfer.destination_branch_id'),
  ('receive_sellertray_stock_transfer(uuid,uuid,uuid)','if v_transfer.status<>''dispatched'' then','v_transfer.destination_branch_id'),
  ('start_sellertray_stock_count(uuid,uuid,text,text,uuid)','insert into public.stock_counts(','p_branch_id'),
  ('capture_sellertray_stock_count_item(uuid,uuid,uuid,uuid,numeric,uuid)','update public.stock_count_items','v_count.branch_id'),
  ('submit_sellertray_stock_count(uuid,uuid,uuid)','update public.stock_counts','v_count.branch_id'),
  ('apply_sellertray_stock_count(uuid,uuid,uuid)','if v_count.status<>''review'' then','v_count.branch_id')
 ) as commands(signature,anchor,branches)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor)
     or strpos(body,'sellertray_current_branch_operational_access_internal')=0 then
     raise exception 'Unexpected stock command %',spec.signature;
   end if;
   guard:='';
   foreach branch_expr in array string_to_array(spec.branches,',') loop
     guard:=guard||format('perform sellertray_private.check_stock_branch(p_tenant_id,%s,p_actor_user_id);',branch_expr)||chr(10)||'  ';
   end loop;
   execute replace(body,spec.anchor,guard||spec.anchor);
 end loop;
end
$patch$;

-- Only locked, unposted records may use this path. No user-supplied time.
create function sellertray_private.check_stock_cancellation(
 p_tenant uuid,p_branch uuid,p_actor uuid,p_recorded timestamptz,p_kind text,p_id uuid
) returns void language plpgsql security invoker set search_path='' as $fn$
declare
 cutoff timestamptz;
 branch_access jsonb;
begin
 if p_recorded is null or public.sellertray_user_can_operate_branch(p_tenant,p_branch,p_actor) is not true
   or not exists(select from public.tenants t where t.id=p_tenant and t.retired_at is null) then
   raise exception 'Current Branch access required' using errcode='42501';
 end if;
 if public.orderdesk_subscription_can_write(p_tenant) is not true then
   select case s.status
     when 'trial' then s.trial_ends_at
     when 'grace' then s.grace_ends_at
     when 'active' then case when public.sellertray_c1b_runtime_period_state(p_tenant)
       in ('provisional_expired','full_term_expired') then s.current_period_end end
   end into cutoff from public.tenant_subscriptions s where s.tenant_id=p_tenant for share;
   if cutoff is null or cutoff>now() or p_recorded>cutoff then
     raise exception 'SellerTray subscription is read-only' using errcode='42501';
   end if;
 end if;
 if sellertray_private.management_candidate_enforced() then
   branch_access:=public.resolve_sellertray_branch_entitlement(p_tenant,p_branch,now());
   if branch_access->>'accessMode' is distinct from 'full' and
      (branch_access->>'effectiveStatus' is distinct from 'expired'
       or ((branch_access->>'entitlementPeriodEnd')::timestamptz between p_recorded and now()) is not true) then
     raise exception 'Stock cancellation is restricted for this Branch' using errcode='42501';
   end if;
 end if;
 if exists(select from public.inventory_movements im where im.tenant_id=p_tenant
   and im.reference_type=p_kind and im.reference_id=p_id::text) then
   raise exception 'Posted stock cannot be cancelled' using errcode='23514';
 end if;
end
$fn$;
revoke all on function sellertray_private.check_stock_cancellation(uuid,uuid,uuid,timestamptz,text,uuid)
 from public,anon,authenticated,service_role;

do $patch$
declare
 body text:=pg_get_functiondef('public.cancel_sellertray_stock_transfer(uuid,uuid,text,uuid)'::regprocedure);
 gate text:=$old$  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$old$;
 access_gate text:='public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_transfer.source_branch_id,p_actor_user_id)';
 anchor text:='if v_transfer.status=''cancelled'' then';
begin
 if strpos(body,gate)=0 or strpos(body,access_gate)=0 or strpos(body,anchor)=0
    or strpos(body,'can_transfer_stock')=0 then raise exception 'Unexpected transfer cancellation'; end if;
 body:=replace(body,gate,'');
 body:=replace(body,access_gate,'(case when public.orderdesk_subscription_can_write(p_tenant_id) is true then '
   ||access_gate||' else public.sellertray_user_can_operate_branch(p_tenant_id,v_transfer.source_branch_id,p_actor_user_id) end)');
 execute replace(body,anchor,$new$perform sellertray_private.check_stock_cancellation(
    p_tenant_id,v_transfer.source_branch_id,p_actor_user_id,v_transfer.created_at,'stock_transfer',p_stock_transfer_id);
  if v_transfer.status='cancelled' and (v_transfer.cancelled_by_user_id is distinct from p_actor_user_id
      or v_transfer.cancel_reason is distinct from v_reason) then
    raise exception 'Transfer cancellation conflicts with recorded evidence' using errcode='23514';
  end if;
  $new$||anchor);
 body:=pg_get_functiondef('public.cancel_sellertray_stock_count(uuid,uuid,text,uuid)'::regprocedure);
 anchor:='if v_count.status=''cancelled'' then';
 if strpos(body,anchor)=0 or strpos(body,'v_required_capability')=0 or strpos(body,'v_count.submitted_at')=0 then
   raise exception 'Unexpected count cancellation';
 end if;
 execute replace(body,anchor,$new$perform sellertray_private.check_stock_cancellation(
    p_tenant_id,v_count.branch_id,p_actor_user_id,greatest(v_count.created_at,v_count.started_at,v_count.submitted_at),
    'stock_count',p_stock_count_id);
  if v_count.status='cancelled' and (v_count.cancelled_by_user_id is distinct from p_actor_user_id
      or v_count.cancel_reason is distinct from v_reason) then
    raise exception 'Count cancellation conflicts with recorded evidence' using errcode='23514';
  end if;
  $new$||anchor);
end
$patch$;
commit;
