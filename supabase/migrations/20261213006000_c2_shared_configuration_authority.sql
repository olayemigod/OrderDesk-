begin;

-- These are Business configuration writes. The payment and WhatsApp runtime
-- commands, provider evidence and document snapshots retain separate authority.
-- Reset deletes overrides, which can GRANT inherited default-Branch access.
do $patch$
declare
 spec record;
 body text;
 gate constant text:='if not public.orderdesk_subscription_can_write(p_tenant_id)';
 guard text;
begin
 for spec in select * from (values
  ('reset_sellertray_member_branch_access(uuid,uuid)','auth.uid()'),
  ('manage_sellertray_expense_category(uuid,text,uuid,text)','auth.uid()'),
  ('save_sellertray_tax_settings(uuid,boolean,numeric,boolean)','auth.uid()'),
  ('set_sellertray_whatsapp_branch(uuid,uuid)','auth.uid()'),
  ('upsert_sellertray_payment_method(uuid,uuid,uuid,text,text,boolean,boolean,integer,text,text,text,text,text,text)','p_actor_user_id'),
  ('save_sellertray_gateway_credentials(uuid,uuid,uuid,text,text,text,text,integer)','p_actor_user_id'),
  ('upsert_sellertray_whatsapp_connection(uuid,uuid,text,text,text,text,text,text,text,text,text,text,text,integer,timestamptz)','p_actor_user_id')
 ) as commands(signature,actor)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,gate,''))<>length(gate)
      or strpos(body,'check_shared_management')<>0 or strpos(body,spec.actor)=0 then
     raise exception 'Unexpected configuration authority %',spec.signature;
   end if;
   guard:=format('perform sellertray_private.check_shared_management(p_tenant_id,%s,false);',spec.actor);
   execute replace(body,gate,guard||chr(10)||'  '||gate);
 end loop;
end
$patch$;

-- Keep credential removal available to current Owners even without a
-- subscription. SELECT INTO with no membership produces a NULL role.
do $patch$
declare
 signature text;
 body text;
 gate constant text:='if v_role<>''owner'' then';
begin
 foreach signature in array array[
  'public.clear_sellertray_gateway_credentials(uuid,uuid,uuid)',
  'public.disconnect_sellertray_whatsapp_connection(uuid,uuid)'
 ] loop
   body:=pg_get_functiondef(signature::regprocedure);
   if length(body)-length(replace(body,gate,''))<>length(gate) then
     raise exception 'Unexpected disconnection authority %',signature;
   end if;
   execute replace(body,gate,'if v_role is distinct from ''owner'' then');
 end loop;
end
$patch$;

commit;
