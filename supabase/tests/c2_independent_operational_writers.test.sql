begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(3);

-- Independent of the names of access helpers. Identify literal operational
-- writes in the final migrated routines, with effective grants per overload.
create temp table operational_writers as
with routines as (
 select p.oid,p.oid::regprocedure::text signature,p.prosrc,
   has_function_privilege('anon',p.oid,'execute') anonymous_access,
   has_function_privilege('authenticated',p.oid,'execute') merchant_access,
   has_function_privilege('service_role',p.oid,'execute') service_access
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='public' and p.prokind='f' and p.prorettype<>'trigger'::regtype
), writes as (
 select r.oid,string_agg(distinct m[1],',' order by m[1]) targets
 from routines r cross join lateral regexp_matches(
   lower(replace(r.prosrc,'"','')),
   '\m(?:insert\s+into|update|delete\s+from|merge\s+into|truncate(?:\s+table)?)\s+(?:only\s+)?(?:public\s*\.\s*)?(orders|order_items|order_payments|payment_refunds|sale_returns|sale_return_items|inventory_movements|stock_transfers|stock_transfer_items|stock_counts|stock_count_items|catalog_items|catalog_item_uoms|customers|branches|sellertray_(?:purchase_\w+|supplier_\w+|suppliers|cash_shifts|shift_cash_\w+|business_expenses|inventory_cost_basis_evidence))\M','g') m
 group by r.oid
)
select r.*,w.targets from routines r join writes w using(oid)
 where anonymous_access or merchant_access or service_access;

select extensions.ok(exists(select from operational_writers where targets like '%orders%')
 and exists(select from operational_writers where targets like '%order_payments%')
 and exists(select from operational_writers where targets like '%catalog_items%'),
 'Inventory detects order, payment and catalogue writers after migration replay');
select extensions.is_empty('select signature from operational_writers where anonymous_access',
 'Anonymous clients cannot execute operational writers');
select extensions.is_empty($q$select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace
 where n.nspname='public' and c.relname in ('merchant_conversation_reads','merchant_notification_reads',
 'merchant_push_devices','merchant_notifications','sellertray_feedback','tenant_notification_settings')
 and not c.relrowsecurity$q$,'Each reviewed client write table retains row level security');

do $summary$
declare r record;
begin
 raise notice 'C2 writer count %', (select count(*) from operational_writers);
 for r in select * from operational_writers where prosrc !~ 'sellertray_private[.](check_|finance_|order_branch_allowed|management_candidate_enforced)'
 order by signature loop
   raise notice 'C2 review % % %',case when r.merchant_access then 'merchant' else 'service' end,r.signature,r.targets;
 end loop;
end
$summary$;
select * from extensions.finish();
rollback;
