BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path=public,extensions,pg_catalog;
SELECT plan(6);
SET LOCAL request.jwt.claims='{"role":"authenticated","sub":"a5510000-0000-4000-8000-000000000001"}';
SELECT is(auth.uid(),'a5510000-0000-4000-8000-000000000001'::uuid,'Authenticated subject is populated');
SELECT throws_ok($$select public.get_sellertray_whatsapp_management_route('a5510000-0000-4000-8000-000000000002')$$,
 '42501','Only business Owners and Managers can review WhatsApp routing','Missing membership cannot read WhatsApp routes');
SELECT throws_ok($$select public.get_sellertray_business_expense_management_list('a5510000-0000-4000-8000-000000000002')$$,
 '42501','Business Expense management is available to Owners and Managers','Missing membership cannot read expenses');
SELECT throws_ok($$select public.get_sellertray_device_management_overview('a5510000-0000-4000-8000-000000000002',null)$$,
 '42501','Only business management can review devices','Missing membership cannot review devices');
SELECT throws_ok($$select * from public.sellertray_list_commercial_actions('a5510000-0000-4000-8000-000000000002',10)$$,
 'P0001','Owner or Manager access is required for commercial audit','Missing membership cannot read audit');
SELECT is((select count(*) from pg_trigger where tgrelid='public.order_items'::regclass
 and tgfoid='public.audit_sellertray_order_item_commercial_change()'::regprocedure
 and not tgisinternal and tgenabled in ('O','A')),1::bigint,'One active commercial item trigger');
SELECT * FROM finish();
ROLLBACK;
