begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(4);
with source as (select pg_get_functiondef('public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)'::regprocedure) body)
select extensions.ok(
  strpos(body,'sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id)')>0
  and strpos(body,'sellertray_current_branch_operational_access_internal(')<strpos(body,'idempotentReplay')
  and strpos(body,'orderdesk_subscription_can_write(')>0,
  'Legacy POS Bank initiation retains subscription and checks original Branch before replay'
) from source;
with source as (select pg_get_functiondef('public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)'::regprocedure) body)
select extensions.ok(
  strpos(body,'sellertray_branch_payment_methods')>0
  and strpos(body,'pending_verification')>0
  and strpos(body,'record_sellertray_inventory_movement')=0,
  'Bank initiation preserves assigned payment method, pending verification and no stock movement'
) from source;
with source as (select pg_get_functiondef('public.confirm_sellertray_offline_payment(uuid,uuid,text)'::regprocedure) body)
select extensions.ok(
  strpos(body,'sellertray_current_branch_operational_access_internal(v_payment.tenant_id,v_order.branch_id,p_actor_user_id)')>0
  and strpos(body,'sellertray_current_branch_operational_access_internal(')<strpos(body,'perform public.transition_sellertray_order_payment(')
  and strpos(body,'sellertray_user_can_confirm_pos_manual_payment')>0
  and strpos(body,'sellertray_user_can_manage_order_payment')>0
  and strpos(body,'orderdesk_subscription_can_write(')>0,
  'Cash confirmation uses current Branch authority and preserves noncash and merchant payment policy'
) from source;
select extensions.ok(
  not has_function_privilege('authenticated','public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)','EXECUTE')
  and not has_function_privilege('anon','public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.confirm_sellertray_offline_payment(uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('anon','public.confirm_sellertray_offline_payment(uuid,uuid,text)','EXECUTE')
  and has_function_privilege('service_role','public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)','EXECUTE')
  and has_function_privilege('service_role','public.confirm_sellertray_offline_payment(uuid,uuid,text)','EXECUTE'),
  'Human payment commands stay server-only'
);
select * from extensions.finish();
rollback;
