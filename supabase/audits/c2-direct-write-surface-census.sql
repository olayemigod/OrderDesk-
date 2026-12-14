\set ON_ERROR_STOP on
\pset pager off
begin read only;
set local statement_timeout='60s';
set local search_path=pg_catalog;

-- Complement the routine name-reference census with actual relation/column
-- privileges, RLS write policies and table-bound triggers. No business rows,
-- raw function bodies, policy literal values or credentials are selected.
with relations as (
  select c.oid,n.nspname,c.relname,c.relkind,c.relrowsecurity,c.relforcerowsecurity,c.reloptions
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname in ('public','sellertray_private') and c.relkind in ('r','p','v','m','f')
),
client_grants as (
  select r.*,v.role_name,
    has_table_privilege(v.role_name,r.oid,'INSERT') as insert_table,
    has_any_column_privilege(v.role_name,r.oid,'INSERT') as insert_column,
    has_table_privilege(v.role_name,r.oid,'UPDATE') as update_table,
    has_any_column_privilege(v.role_name,r.oid,'UPDATE') as update_column,
    has_table_privilege(v.role_name,r.oid,'DELETE') as delete_table,
    has_table_privilege(v.role_name,r.oid,'TRUNCATE') as truncate_table
  from relations r cross join (values ('anon'),('authenticated')) v(role_name)
),
write_grants as (
  select * from client_grants
  where insert_table or insert_column or update_table or update_column or delete_table or truncate_table
),
scope as (
  select r.* from relations r where exists(select 1 from write_grants g where g.oid=r.oid)
    or (r.nspname='public' and r.relname in (
      'orders','order_items','order_payments','payment_refunds','sale_returns','catalog_items','catalog_item_aliases',
      'tenant_notification_settings','inventory_movements','sellertray_cash_shifts','sellertray_shift_cash_sales',
      'sellertray_shift_cash_refunds','sellertray_shift_cash_movements','sellertray_purchase_orders',
      'sellertray_purchase_order_items','sellertray_purchase_receipts','sellertray_purchase_receipt_items',
      'sellertray_supplier_payments','sellertray_supplier_payment_reversals','sellertray_inventory_cost_basis_evidence'
    ))
),
policy_rows as (
  select s.nspname,s.relname,p.polname,p.polcmd,p.polpermissive,
    array(select case when role_oid=0 then 'PUBLIC' else pg_get_userbyid(role_oid)::text end
      from unnest(p.polroles) as roles(role_oid) order by 1) as roles,
    p.polqual is not null as using_present,p.polwithcheck is not null as check_present,
    coalesce(pg_get_expr(p.polqual,p.polrelid),'')||' '||coalesce(pg_get_expr(p.polwithcheck,p.polrelid),'') as expr
  from scope s join pg_policy p on p.polrelid=s.oid where p.polcmd<>'r'
),
report as (
  select 'CLIENT_WRITE_GRANT'::text as kind,format('%I.%I',nspname,relname) as identity,role_name as subject,
    concat_ws(',','kind='||relkind::text,'rls='||relrowsecurity::text,'forced='||relforcerowsecurity::text,
      case when insert_table then 'insert_table' when insert_column then 'insert_column_only' end,
      case when update_table then 'update_table' when update_column then 'update_column_only' end,
      case when delete_table then 'delete' end,case when truncate_table then 'truncate' end,
      case when relkind='v' then 'view_options='||coalesce(array_to_string(reloptions,','),'default') end) as flags
  from write_grants
  union all
  select 'WRITE_POLICY',format('%I.%I / %I',nspname,relname,polname),array_to_string(roles,','),
    concat_ws(',','cmd='||polcmd::text,'permissive='||polpermissive::text,'using='||using_present::text,'with_check='||check_present::text,
      'predicate_names='||coalesce((select string_agg(distinct (m.parts)[1],',' order by (m.parts)[1])
        from regexp_matches(lower(expr),'([a-z_][a-z_0-9]*)[[:space:]]*[(]','g') as m(parts)),'none'))
  from policy_rows
  union all
  select 'TABLE_TRIGGER',format('%I.%I / %I',s.nspname,s.relname,t.tgname),
    format('%I.%I(%s)',n.nspname,p.proname,pg_get_function_identity_arguments(p.oid)),
    concat_ws(',','enabled='||t.tgenabled::text,'type_bits='||t.tgtype::text,'security_definer='||p.prosecdef::text)
  from scope s join pg_trigger t on t.tgrelid=s.oid
  join pg_proc p on p.oid=t.tgfoid join pg_namespace n on n.oid=p.pronamespace
  where not t.tgisinternal
)
select kind,identity,subject,flags from report order by kind,identity,subject;

rollback;
