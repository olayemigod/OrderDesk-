begin;
-- New purchasing operations already require an active Branch and management
-- role. Converge those checks without changing historical cancellation,
-- existing ordered replay, supplier evidence or the active entitlement source.
do $migration$
declare
  v_spec record;
  v_source text;
begin
  for v_spec in select * from (values
    ('public.save_sellertray_purchase_order(uuid,uuid,uuid,uuid,text,date,text,jsonb)',
     'if not exists(select 1 from public.branches b where b.tenant_id=p_tenant_id and b.id=p_branch_id and b.is_active=true) then',
     'if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,v_user_id) then'),
    ('public.place_sellertray_purchase_order(uuid,uuid)',
     'if not exists(select 1 from public.branches b where b.tenant_id=p_tenant_id and b.id=v_po.branch_id and b.is_active=true) then',
     'if not public.sellertray_current_branch_operational_access_internal(p_tenant_id,v_po.branch_id,v_user_id) then')
  ) as t(signature,old_guard,new_guard)
  loop
    v_source:=pg_get_functiondef(v_spec.signature::regprocedure);
    if strpos(v_source,v_spec.old_guard)=0
       or length(v_source)-length(replace(v_source,v_spec.old_guard,''))<>length(v_spec.old_guard)
       or strpos(v_source,'orderdesk_subscription_can_write(')=0
       or strpos(v_source,'sellertray_purchase_management_role(')=0 then
      raise exception 'Unexpected purchasing authority baseline: %',v_spec.signature using errcode='23514';
    end if;
    execute replace(v_source,v_spec.old_guard,v_spec.new_guard);
  end loop;
end
$migration$;
commit;
