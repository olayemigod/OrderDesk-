begin;
-- Existing human payment entry points already enforce Business compatibility.
-- Replace only their actor/Branch guard; do not change provider settlement,
-- historical correction policy, or the active entitlement source.
do $migration$
declare
  v_spec record;
  v_source text;
  v_new text;
begin
  for v_spec in
    select * from (values
      ('public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)',
       'public[.]sellertray_user_can_operate_branch[(][[:space:]]*p_tenant_id,[[:space:]]*v_order[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]',
       'public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_order.branch_id,p_actor_user_id)'),
      ('public.confirm_sellertray_offline_payment(uuid,uuid,text)',
       'public[.]sellertray_user_can_operate_branch[(][[:space:]]*v_payment[.]tenant_id,[[:space:]]*v_order[.]branch_id,[[:space:]]*p_actor_user_id[[:space:]]*[)]',
       'public.sellertray_current_branch_operational_access_internal(v_payment.tenant_id,v_order.branch_id,p_actor_user_id)')
    ) as t(signature,pattern,replacement)
  loop
    v_source:=pg_get_functiondef(v_spec.signature::regprocedure);
    if (select count(*) from regexp_matches(v_source,v_spec.pattern,'g'))<>1
       or strpos(v_source,'orderdesk_subscription_can_write(')=0 then
      raise exception 'Unexpected human payment authority baseline: %',v_spec.signature using errcode='23514';
    end if;
    v_new:=regexp_replace(v_source,v_spec.pattern,v_spec.replacement);
    execute v_new;
  end loop;
end
$migration$;
commit;
