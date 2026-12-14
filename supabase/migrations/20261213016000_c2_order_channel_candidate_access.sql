begin;

-- Additional prerequisite for new work only. Keep current access and the
-- comparison RPC independent so historical and compatibility reads survive.
create function sellertray_private.order_branch_allowed(p_tenant uuid,p_branch uuid)
returns boolean language sql stable security invoker set search_path='' as $check$
 select sellertray_private.finance_branch_cutoff(p_tenant,p_branch)
   is not distinct from 'infinity'::timestamptz;
$check$;
revoke all on function sellertray_private.order_branch_allowed(uuid,uuid)
 from public,anon,authenticated,service_role;

-- The inbound message owns a new sale. The persisted order owns subsequent
-- operations even if an administrator has since changed the receiving route.
do $patch$
declare
 spec record;
 body text;
begin
 for spec in select * from (values
  ('get_sellertray_whatsapp_order_access_internal(uuid,uuid,uuid)',
   'v_allowed:=public.sellertray_current_branch_commercial_access_internal(p_tenant_id,v_branch_id);',
   $a$v_allowed:=public.sellertray_current_branch_commercial_access_internal(p_tenant_id,v_branch_id);
  if v_allowed and not sellertray_private.order_branch_allowed(p_tenant_id,v_branch_id) then
    return jsonb_build_object('tenantId',p_tenant_id,'customerId',p_customer_id,'sourceMessageId',p_source_message_id,
      'branchId',v_branch_id,'runtimeCutoverActive',false,'accessMode','read_only','reasonCode','branch_access_restricted');
  end if;$a$),
  ('confirm_sellertray_whatsapp_delivery_internal(uuid,uuid,uuid,text)',
   'elsif not public.sellertray_current_branch_commercial_access_internal(p_tenant_id,v_order.branch_id) then',
   $b$elsif not public.sellertray_current_branch_commercial_access_internal(p_tenant_id,v_order.branch_id)
     or not sellertray_private.order_branch_allowed(p_tenant_id,v_order.branch_id) then$b$),
  ('sellertray_user_can_manage_order_operation(uuid,uuid,uuid)',
   'and public.sellertray_current_branch_operational_access_internal(p_tenant_id,o.branch_id,p_user_id)',
   $c$and public.sellertray_current_branch_operational_access_internal(p_tenant_id,o.branch_id,p_user_id)
    and sellertray_private.order_branch_allowed(p_tenant_id,o.branch_id)$c$),
  ('get_sellertray_ai_insight_access(uuid,uuid)',
   'return jsonb_build_object(''tenantId'',p_tenant_id',
   $d$if sellertray_private.management_candidate_enforced() then
   v_current:=v_current and v_feature and v_capability and coalesce(v_branch->>'accessMode'='full',false);
 end if;
 return jsonb_build_object('tenantId',p_tenant_id$d$)
 ) as changes(signature,anchor,replacement)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor) then
     raise exception 'Unexpected order channel baseline %',spec.signature;
   end if;
   execute replace(body,spec.anchor,spec.replacement);
 end loop;
end
$patch$;

-- A lost response must remain recoverable. Bind only new offline contexts
-- and new operator attribution after replay and existing authorization.
do $patch$
declare
 spec record;
 body text;
 anchor text:=$a$if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$a$;
begin
 for spec in select * from (values
  ('set_sellertray_pos_operator_snapshot(uuid,uuid,uuid)','''idempotentReplay'',true'),
  ('bind_sellertray_offline_tax_context(uuid,uuid,uuid,uuid,bigint)','''replayed'',true')
 ) as changes(signature,replay)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,anchor,''))<>length(anchor)
      or strpos(body,spec.replay) not between 1 and strpos(body,anchor) then
     raise exception 'Unexpected POS replay boundary %',spec.signature;
   end if;
   execute replace(body,anchor,anchor||chr(10)||
     '  perform sellertray_private.check_sale_operation(p_tenant_id,v_order.branch_id,p_actor_user_id);');
 end loop;
end
$patch$;
commit;
