-- Release 4 follow-up: Supabase default ACLs grant service_role ALL on new
-- public tables. Granting SELECT/INSERT alone does not remove those defaults.
-- Keep the already-applied migration immutable; converge forward on this table
-- only. The postgres-owned SECURITY DEFINER RPC still performs the same
-- atomic insert and SELECT FOR UPDATE for command replay. No row changes.
begin;

revoke all privileges on table public.sellertray_inventory_adjustment_cost_intents
  from public, anon, authenticated, service_role;
grant select, insert on table public.sellertray_inventory_adjustment_cost_intents
  to service_role;

-- Fail closed if a hosted inherited privilege defeats the intended boundary.
do $$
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
end;
$$;

commit;
