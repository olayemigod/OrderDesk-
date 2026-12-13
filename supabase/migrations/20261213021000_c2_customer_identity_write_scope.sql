begin;
-- The identity resolvers run with invoker rights. Keep private schema
-- privileges unchanged and expose no user-selectable clock or bypass flag.
create function public.sellertray_customer_write_eligible_internal(p_tenant uuid)
returns boolean language plpgsql stable security definer set search_path='' as $fn$
begin
 if not sellertray_private.management_candidate_enforced() then return true; end if;
 if public.orderdesk_subscription_can_write(p_tenant) is not true
   or not exists(select from public.tenants where id=p_tenant and retired_at is null)
   then return false; end if;
 return (public.get_sellertray_business_branch_subscription_summary(p_tenant,statement_timestamp())
   ->>'candidateManagementCommercialEligible')::boolean is true;
end
$fn$;
revoke all on function public.sellertray_customer_write_eligible_internal(uuid) from public,anon,authenticated;
grant execute on function public.sellertray_customer_write_eligible_internal(uuid) to service_role;

-- Do not require an active selling term for an existing identity lookup.
-- Cover new walk-ins, named customers without phones and unmatched numbers.
do $patch$
declare
 body text:=pg_get_functiondef('public.resolve_sellertray_pos_customer(uuid,uuid,text,text)'::regprocedure);
 anchor text:='insert into public.customers(tenant_id,wa_id,display_name,phone,updated_at)';
begin
 if length(body)-length(replace(body,anchor,''))<>3*length(anchor)
   or strpos(body,'if v_match_count=1 then')=0 then raise exception 'Unexpected POS identity paths'; end if;
 execute replace(body,anchor,$new$if not public.sellertray_customer_write_eligible_internal(p_tenant_id) then
      if v_customer_phone is null and v_customer_name is null then
        select id into v_customer_id from public.customers
         where tenant_id=p_tenant_id and wa_id='pos:walk-in';
        if found then return v_customer_id; end if;
      end if;
      raise exception 'An entitled Branch is required for a new customer' using errcode='42501';
    end if;
    $new$||anchor);
end
$patch$;

-- Keep inbound customer identity, phone reconciliation and message intake
-- available. A restricted Business cannot refresh an existing display name
-- via the provider, including the concurrent insert conflict path.
do $patch$
declare
 body text:=pg_get_functiondef('public.resolve_sellertray_whatsapp_customer(uuid,text,text)'::regprocedure);
 anchor text:='display_name=coalesce(v_display_name,display_name)';
 conflict_anchor text:='display_name=coalesce(excluded.display_name,c.display_name)';
begin
 if length(body)-length(replace(body,anchor,''))<>2*length(anchor)
   or length(body)-length(replace(body,conflict_anchor,''))<>length(conflict_anchor) then
   raise exception 'Unexpected WhatsApp identity paths';
 end if;
 body:=replace(body,anchor,$new$display_name=case when v_display_name is distinct from display_name
      and v_display_name is not null then case when public.sellertray_customer_write_eligible_internal(p_tenant_id)
      then v_display_name else display_name end else display_name end$new$);
 execute replace(body,conflict_anchor,$new$display_name=case when public.sellertray_customer_write_eligible_internal(p_tenant_id)
     then coalesce(excluded.display_name,c.display_name) else c.display_name end$new$);
end
$patch$;
commit;
