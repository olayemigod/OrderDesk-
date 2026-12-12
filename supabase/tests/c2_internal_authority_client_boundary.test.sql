begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(9);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='confirm_sellertray_whatsapp_delivery_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='confirm_sellertray_whatsapp_delivery_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'confirm_sellertray_whatsapp_delivery_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='get_sellertray_whatsapp_order_access_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='get_sellertray_whatsapp_order_access_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'get_sellertray_whatsapp_order_access_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='list_sellertray_admin_branch_access_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='list_sellertray_admin_branch_access_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'list_sellertray_admin_branch_access_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_branch_runtime_cutover_candidate_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_branch_runtime_cutover_candidate_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'sellertray_branch_runtime_cutover_candidate_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_current_branch_commercial_access_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_current_branch_commercial_access_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'sellertray_current_branch_commercial_access_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_current_branch_operational_access_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_current_branch_operational_access_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'sellertray_current_branch_operational_access_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_remote_checkout_initialization_allowed_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_remote_checkout_initialization_allowed_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'sellertray_remote_checkout_initialization_allowed_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_whatsapp_order_payment_available_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='sellertray_whatsapp_order_payment_available_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'sellertray_whatsapp_order_payment_available_internal: all public overloads remain inaccessible to client roles'
);

select extensions.ok(
  exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='apply_sellertray_pos_cash_return_internal')
  and not exists(select 1 from pg_proc p join pg_namespace s on s.oid=p.pronamespace
    where s.nspname='public' and p.proname='apply_sellertray_pos_cash_return_internal'
    and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))),
  'apply_sellertray_pos_cash_return_internal: all public overloads remain inaccessible to client roles'
);

select * from extensions.finish();
rollback;
