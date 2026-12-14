begin;
-- Batch 5: use the same operational authority at the existing command
-- boundary. Preserve current Business gate and existing error ordering.
-- Historical readers and recovery-only stock-count cancellation are not
-- rewritten. Transfer direction and existing two-Branch assignment rules
-- are preserved; future C2 term policy requires separate acceptance.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.create_sellertray_stock_transfer(uuid,uuid,uuid,text,text,jsonb,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: create_sellertray_stock_transfer(uuid,uuid,uuid,text,text,jsonb,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_source_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: create_sellertray_stock_transfer(uuid,uuid,uuid,text,text,jsonb,uuid): p_tenant_id,p_source_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_source_branch_id,p_actor_user_id)');
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_destination_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: create_sellertray_stock_transfer(uuid,uuid,uuid,text,text,jsonb,uuid): p_tenant_id,p_destination_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_destination_branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.dispatch_sellertray_stock_transfer(uuid,uuid,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: dispatch_sellertray_stock_transfer(uuid,uuid,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_transfer[.]source_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: dispatch_sellertray_stock_transfer(uuid,uuid,uuid): p_tenant_id,v_transfer.source_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_transfer.source_branch_id,p_actor_user_id)');
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_transfer[.]destination_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: dispatch_sellertray_stock_transfer(uuid,uuid,uuid): p_tenant_id,v_transfer.destination_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_transfer.destination_branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.receive_sellertray_stock_transfer(uuid,uuid,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: receive_sellertray_stock_transfer(uuid,uuid,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_transfer[.]destination_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: receive_sellertray_stock_transfer(uuid,uuid,uuid): p_tenant_id,v_transfer.destination_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_transfer.destination_branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.cancel_sellertray_stock_transfer(uuid,uuid,text,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: cancel_sellertray_stock_transfer(uuid,uuid,text,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_transfer[.]source_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: cancel_sellertray_stock_transfer(uuid,uuid,text,uuid): p_tenant_id,v_transfer.source_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_transfer.source_branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.start_sellertray_stock_count(uuid,uuid,text,text,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: start_sellertray_stock_count(uuid,uuid,text,text,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: start_sellertray_stock_count(uuid,uuid,text,text,uuid): p_tenant_id,p_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.capture_sellertray_stock_count_item(uuid,uuid,uuid,uuid,numeric,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: capture_sellertray_stock_count_item(uuid,uuid,uuid,uuid,numeric,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_count[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: capture_sellertray_stock_count_item(uuid,uuid,uuid,uuid,numeric,uuid): p_tenant_id,v_count.branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_count.branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.submit_sellertray_stock_count(uuid,uuid,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: submit_sellertray_stock_count(uuid,uuid,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_count[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: submit_sellertray_stock_count(uuid,uuid,uuid): p_tenant_id,v_count.branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_count.branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.apply_sellertray_stock_count(uuid,uuid,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: apply_sellertray_stock_count(uuid,uuid,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_count[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: apply_sellertray_stock_count(uuid,uuid,uuid): p_tenant_id,v_count.branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_count.branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.return_sellertray_pos_sale(uuid,uuid,uuid,text,jsonb,text,text)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: return_sellertray_pos_sale(uuid,uuid,uuid,text,jsonb,text,text)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_order[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: return_sellertray_pos_sale(uuid,uuid,uuid,text,jsonb,text,text): p_tenant_id,v_order.branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.record_sellertray_business_expense(uuid,uuid,text,uuid,uuid,text,numeric,text,text,text,uuid)'::regprocedure);
  v_pattern text;
begin
  if v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected commercial guard missing: record_sellertray_business_expense(uuid,uuid,text,uuid,uuid,text,numeric,text,text,text,uuid)' using errcode='23514';
  end if;
  v_pattern:='public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*p_branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
  if not (v_source ~ v_pattern) then
    raise exception 'Expected Branch guard missing: record_sellertray_business_expense(uuid,uuid,text,uuid,uuid,text,numeric,text,text,text,uuid): p_tenant_id,p_branch_id,p_actor_user_id' using errcode='23514';
  end if;
  v_source:=regexp_replace(v_source,v_pattern,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)');
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.collect_sellertray_customer_receivable(uuid,uuid,uuid,numeric,uuid)'::regprocedure);
  v_pattern text:='if[[:space:]]+not public[.]sellertray_user_can_manage_order_payment[(][[:space:]]*p_tenant_id,[[:space:]]*v_order[.]id,[[:space:]]*v_user_id[[:space:]]*[)]';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected human payment guards missing: collect_sellertray_customer_receivable(uuid,uuid,uuid,numeric,uuid)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,'if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,v_user_id) or not public.sellertray_user_can_manage_order_payment(p_tenant_id,v_order.id,v_user_id)');
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.confirm_sellertray_offline_payment(uuid,uuid,text)'::regprocedure);
  v_pattern text:='if[[:space:]]+not public[.]sellertray_user_can_manage_order_payment[(][[:space:]]*v_payment[.]tenant_id,[[:space:]]*v_order[.]id,[[:space:]]*p_actor_user_id[[:space:]]*[)]';
begin
  if not (v_source ~ v_pattern) or v_source not like '%orderdesk_subscription_can_write(%' then
    raise exception 'Expected human payment guards missing: confirm_sellertray_offline_payment(uuid,uuid,text)' using errcode='23514';
  end if;
  execute regexp_replace(v_source,v_pattern,'if not public.sellertray_current_branch_operational_access_internal(v_payment.tenant_id,v_order.branch_id,p_actor_user_id) or not public.sellertray_user_can_manage_order_payment(v_payment.tenant_id,v_order.id,p_actor_user_id)');
end
$migration$;

commit;
