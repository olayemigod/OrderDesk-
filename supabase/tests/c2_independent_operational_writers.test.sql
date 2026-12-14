begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(5);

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

-- Previously identified routes outside direct candidate checks. Pin exact
-- overloads and client reachability. This list is an inventory for review,
-- not a grant or evidence that each indirect route has passed acceptance.
create temp table indirect_routes as select * from (values
 ('public.apply_sellertray_opening_inventory(uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid)'::regprocedure,false),
 ('public.apply_sellertray_order_fulfillment(uuid,uuid,uuid,text,text,text,text,text)'::regprocedure,false),
 ('public.apply_sellertray_payment_exception(uuid,text,text,text)'::regprocedure,false),
 ('public.clear_sellertray_whatsapp_catalog_item_mapping(uuid,uuid,uuid)'::regprocedure,false),
 ('public.close_sellertray_cash_shift(uuid,uuid,numeric,text,uuid)'::regprocedure,false),
 ('public.create_sellertray_enquiry_order_atomic(uuid,uuid,numeric)'::regprocedure,false),
 ('public.create_sellertray_manual_order_atomic(uuid,text,text,text,jsonb)'::regprocedure,false),
 ('public.create_sellertray_order_payment(uuid,uuid,text,text,text,text,text,timestamp with time zone)'::regprocedure,false),
 ('public.create_sellertray_product_from_barcode(uuid,text,text,text,text,numeric,text,boolean)'::regprocedure,true),
 ('public.create_sellertray_whatsapp_order_atomic(uuid,uuid,uuid,text,numeric,text,text,text[],text,jsonb)'::regprocedure,false),
 ('public.delete_sellertray_pos_draft(uuid,uuid,uuid,text,text)'::regprocedure,false),
 ('public.ensure_sellertray_invoice_for_order(uuid)'::regprocedure,false),
 ('public.finalize_sellertray_catalogue_candidate_conversion(uuid,uuid,uuid,text,text,text,numeric,text,text,text)'::regprocedure,false),
 ('public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)'::regprocedure,false),
 ('public.mark_sellertray_payment_verified(uuid,text)'::regprocedure,false),
 ('public.mutate_sellertray_order_item(uuid,uuid,text,uuid,text,numeric,numeric)'::regprocedure,true),
 ('public.record_sellertray_inventory_movement(uuid,uuid,uuid,uuid,text,numeric,text,numeric,numeric,text,text,text,timestamp with time zone,uuid,text,jsonb,uuid)'::regprocedure,false),
 ('public.refresh_sellertray_order_review_reasons(uuid)'::regprocedure,false),
 ('public.resolve_sellertray_customer_order_change(uuid,uuid,text)'::regprocedure,false),
 ('public.resolve_sellertray_pos_customer(uuid,uuid,text,text)'::regprocedure,false),
 ('public.resolve_sellertray_whatsapp_customer(uuid,text,text)'::regprocedure,false),
 ('public.retire_sellertray_tenant_admin(uuid,uuid,text,uuid)'::regprocedure,false),
 ('public.review_sellertray_cash_shift(uuid,uuid,text,text,uuid)'::regprocedure,false),
 ('public.sellertray_add_catalogue_order_item(uuid,uuid,uuid,numeric)'::regprocedure,true),
 ('public.sellertray_create_catalogue_from_order_item(uuid,uuid,text,numeric,text,text,boolean)'::regprocedure,true),
 ('public.sellertray_keep_order_item_one_off(uuid,uuid,numeric,text)'::regprocedure,true),
 ('public.sellertray_match_order_item_to_catalogue(uuid,uuid,uuid,boolean)'::regprocedure,true),
 ('public.set_sellertray_payment_checkout(uuid,text,text)'::regprocedure,false),
 ('public.set_sellertray_payment_secondary_reference(uuid,text)'::regprocedure,false),
 ('public.set_sellertray_whatsapp_catalog_item_mapping(uuid,uuid,uuid,text,text,text)'::regprocedure,false),
 ('public.transition_sellertray_order_payment(uuid,text,text,uuid,text,text)'::regprocedure,false),
 ('public.transition_sellertray_order(uuid,uuid,text,text)'::regprocedure,true),
 ('public.void_sellertray_pos_draft(uuid,uuid,uuid,text)'::regprocedure,false)
) as routes(routine,merchant);
select extensions.is_empty($audit$
 select w.signature from operational_writers w
 left join indirect_routes i on i.routine=w.oid
 where w.prosrc !~ 'sellertray_private[.](check_|finance_|order_branch_allowed|management_candidate_enforced)'
   and (i.routine is null or (w.merchant_access and not i.merchant))
$audit$,'New indirect writers and expanded merchant execution require review');
select extensions.is_empty($audit$
 select signature from operational_writers where merchant_access
 and prosrc !~ 'sellertray_private[.](check_|finance_|order_branch_allowed|management_candidate_enforced)|sellertray_user_can_manage_order_operation|save_sellertray_product[(]'
$audit$,'Merchant writers retain direct or delegated management checks');
select * from extensions.finish();
rollback;
