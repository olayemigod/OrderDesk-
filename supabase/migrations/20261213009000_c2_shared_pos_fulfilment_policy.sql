begin;
-- Keep the legacy subscription and Owner/Manager checks and policy-specific
-- validations. Existing orders, quotes and fulfilment events are untouched.
do $patch$
declare
 spec record;
 body text;
begin
 for spec in select * from (values
  ('sellertray_save_pos_policy(uuid,boolean,boolean,boolean,boolean,text)',
   'if not public.orderdesk_subscription_can_write(p_tenant_id)'),
  ('sellertray_save_operational_policy(uuid,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean,text)',
   'select public.orderdesk_subscription_can_write(p_tenant_id) into v_can_write')
 ) as commands(signature,anchor)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor)
      or strpos(body,'auth.uid()')=0 then
     raise exception 'Unexpected shared policy baseline %',spec.signature;
   end if;
   execute replace(body,spec.anchor,'perform sellertray_private.check_shared_management(p_tenant_id,auth.uid(),false);'
     ||chr(10)||'  '||spec.anchor);
 end loop;
end
$patch$;
commit;
