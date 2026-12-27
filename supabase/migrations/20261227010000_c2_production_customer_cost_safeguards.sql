-- C2 release integration: equivalent forward convergence for the two
-- Production Release 3/4 safeguards carried by PR #258. Do not reintroduce
-- either older logical migration version or replace its newer C2 resolver.
begin;

do $patch$
declare
  v_oid regprocedure := 'public.resolve_sellertray_whatsapp_customer(uuid,text,text)'::regprocedure;
  v_body text := pg_catalog.pg_get_functiondef(v_oid);
  v_anchor constant text := 'c.wa_id like ''manual:%''';
  v_guard constant text := 'c.wa_id not like ''manual:unlinked:%''';
  v_scope constant text := 'public.sellertray_customer_write_eligible_internal(p_tenant_id)';
  v_normalized text;
  v_guard_count integer;
begin
  -- Require the current C2 write scope (all three profile-refresh paths)
  -- and the original pair of manual-customer lookup predicates.
  if (select prosecdef from pg_catalog.pg_proc where oid=v_oid)
    or length(v_body)-length(replace(v_body,v_anchor,''))<>2*length(v_anchor)
    or length(v_body)-length(replace(v_body,v_scope,''))<>3*length(v_scope)
    or strpos(v_body,'pg_advisory_xact_lock')=0
    or strpos(v_body,'on conflict (tenant_id,wa_id)')=0 then
    raise exception 'Unexpected C2 WhatsApp identity resolver baseline';
  end if;

  v_guard_count := (length(v_body)-length(replace(v_body,v_guard,'')))/length(v_guard);
  if v_guard_count=0 then
    -- The UUID placeholder is not a phone. Exclude from both match count
    -- and row selection; leave existing exact sender and real phone paths.
    execute replace(v_body,v_anchor,v_anchor||chr(10)||'      and '||v_guard);
  elsif v_guard_count<>2 then
    raise exception 'Partial/unrecognized WhatsApp unlinked-identity guard';
  end if;

  v_body:=pg_catalog.pg_get_functiondef(v_oid);
  v_normalized:=regexp_replace(v_body,'[[:space:]]+',' ','g');
  if length(v_normalized)-length(replace(v_normalized,v_anchor||' and '||v_guard,''))
       <>2*length(v_anchor||' and '||v_guard)
    or length(v_body)-length(replace(v_body,v_scope,''))<>3*length(v_scope)
    or not pg_catalog.has_function_privilege('service_role',v_oid,'EXECUTE')
    or pg_catalog.has_function_privilege('anon',v_oid,'EXECUTE')
    or pg_catalog.has_function_privilege('authenticated',v_oid,'EXECUTE') then
    raise exception 'WhatsApp unlinked-identity convergence or C2 scope failed';
  end if;
end
$patch$;

-- Release 4 follow-up: default ACLs may grant service_role ALL. Granting
-- SELECT/INSERT does not remove those privileges. No row or ledger changes;
-- the existing postgres-owned SECURITY DEFINER RPC retains atomic replay.
revoke all privileges on table public.sellertray_inventory_adjustment_cost_intents
  from public, anon, authenticated, service_role;
grant select, insert on table public.sellertray_inventory_adjustment_cost_intents
  to service_role;

do $acl$
declare
  v_table regclass := 'public.sellertray_inventory_adjustment_cost_intents'::regclass;
  v_role text;
  v_privilege text;
begin
  if not (select relrowsecurity from pg_catalog.pg_class where oid=v_table) then
    raise exception 'Adjustment cost intent RLS must remain enabled';
  end if;
  foreach v_role in array array['anon','authenticated','service_role'] loop
    foreach v_privilege in array array['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN'] loop
      if v_privilege='MAINTAIN' and current_setting('server_version_num')::integer<170000 then
        continue;
      end if;
      if pg_catalog.has_table_privilege(v_role,v_table,v_privilege)
         is distinct from (v_role='service_role' and v_privilege in ('SELECT','INSERT')) then
        raise exception 'Unexpected adjustment cost intent privilege: % %',v_role,v_privilege;
      end if;
    end loop;
  end loop;
end
$acl$;

commit;
