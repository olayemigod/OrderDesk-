begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(5);

select extensions.ok(
  strpos(pg_get_functiondef('public.open_sellertray_cash_shift(uuid,uuid,uuid,numeric,uuid)'::regprocedure),'sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)')>0
  and strpos(pg_get_functiondef('public.open_sellertray_cash_shift(uuid,uuid,uuid,numeric,uuid)'::regprocedure),'can_open_shift')>0
  and strpos(pg_get_functiondef('public.open_sellertray_cash_shift(uuid,uuid,uuid,numeric,uuid)'::regprocedure),'orderdesk_subscription_can_write')>0,
  'Open shift uses canonical current access without removing capability or compatibility gate'
);
with source as (select pg_get_functiondef('public.sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)'::regprocedure) as body)
select extensions.ok(
  strpos(body,'sellertray_current_branch_operational_access_internal(')>0
  and strpos(body,'sellertray_current_branch_operational_access_internal(')<strpos(body,'return v_existing.id')
  and strpos(body,'return v_existing.id')<strpos(body,'if v_order.payment_status='),
  'Nested allocation checks original Branch before replay and permits authorized replay of paid sale'
) from source;
select extensions.ok(
  not has_function_privilege('authenticated','public.sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)','EXECUTE')
  and not has_function_privilege('anon','public.sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)','EXECUTE')
  and has_function_privilege('service_role','public.sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)','EXECUTE'),
  'Nested allocation stays service-only'
);
with source as (select pg_get_functiondef('public.sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)'::regprocedure) as body)
select extensions.ok(
  strpos(body,'for update;')>0
  and strpos(body,'for update;')<strpos(body,'return v_existing.id')
  and strpos(body,'payment command conflicts with an existing allocation')>0
  and strpos(body,'sellertray_branch_payment_methods')>0,
  'Allocation retains order lock, command conflict and method assignment checks'
) from source;
select extensions.ok(
  strpos(pg_get_functiondef('public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)'::regprocedure),'sellertray_current_branch_operational_access_internal')>0
  and strpos(pg_get_functiondef('public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)'::regprocedure),'sellertray_record_pos_payment_allocation')>0,
  'Outer checkout and nested allocation use the shared authority'
);
select * from extensions.finish();
rollback;
