begin;
-- Replays of existing immutable snapshots remain acknowledgement-only.
-- New snapshot writes require current operational authority explicitly,
-- rather than relying only on a Business subscription trigger.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.set_sellertray_pos_operator_snapshot(uuid,uuid,uuid)'::regprocedure);
  v_anchor text:=$anchor$  select nullif(
    btrim($anchor$;
begin
  if strpos(v_source,v_anchor)=0
     or length(v_source)-length(replace(v_source,v_anchor,''))<>length(v_anchor)
     or strpos(v_source,'''idempotentReplay'',true')=0
     or strpos(v_source,'''idempotentReplay'',true')>=strpos(v_source,v_anchor)
     or strpos(v_source,'sellertray_user_can_operate_branch(')=0 then
    raise exception 'Unexpected cashier attribution authority baseline' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,$gate$  if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;

$gate$||v_anchor);
end
$migration$;
do $migration$
declare
  v_source text:=pg_get_functiondef('public.bind_sellertray_offline_tax_context(uuid,uuid,uuid,uuid,bigint)'::regprocedure);
  v_anchor text:=$anchor$  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
$anchor$;
begin
  if strpos(v_source,v_anchor)=0
     or length(v_source)-length(replace(v_source,v_anchor,''))<>length(v_anchor)
     or strpos(v_source,'''replayed'',true')=0
     or strpos(v_source,'''replayed'',true')>=strpos(v_source,v_anchor)
     or strpos(v_source,'sellertray_user_can_operate_branch(')=0 then
    raise exception 'Unexpected offline tax authority baseline' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,v_anchor||$gate$  if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
$gate$);
end
$migration$;
commit;
