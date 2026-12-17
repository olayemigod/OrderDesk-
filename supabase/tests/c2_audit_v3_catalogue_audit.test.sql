begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions, pg_catalog;
select extensions.plan(10);

CREATE TEMP TABLE policy_fixture AS
SELECT
    gen_random_uuid() AS tenant_id,
    gen_random_uuid() AS foreign_tenant_id,
    gen_random_uuid() AS owner_id,
    gen_random_uuid() AS manager_id,
    gen_random_uuid() AS staff_id,
    gen_random_uuid() AS outsider_id;

INSERT INTO auth.users(
    id,email,aud,role,created_at,updated_at
)
SELECT actor,
       actor::text||'@example.invalid',
       'authenticated','authenticated',now(),now()
FROM policy_fixture f
CROSS JOIN LATERAL unnest(
    ARRAY[f.owner_id,f.manager_id,f.staff_id,f.outsider_id]
) actor;

INSERT INTO public.tenants(
    id,name,slug,merchant_code,subscription_status
)
SELECT tenant_id,'Synthetic Policy Business',
       'v22e5-policy','VPA','trial'
FROM policy_fixture
UNION ALL
SELECT foreign_tenant_id,'Synthetic Foreign Business',
       'v22e5-foreign','VPB','trial'
FROM policy_fixture;

INSERT INTO public.tenant_members(
    tenant_id,user_id,role
)
SELECT tenant_id,owner_id,'owner' FROM policy_fixture
UNION ALL
SELECT tenant_id,manager_id,'manager' FROM policy_fixture
UNION ALL
SELECT tenant_id,staff_id,'staff' FROM policy_fixture
UNION ALL
SELECT foreign_tenant_id,outsider_id,'owner'
FROM policy_fixture;

INSERT INTO public.tenant_subscriptions(
    tenant_id,status,trial_started_at,trial_ends_at
)
SELECT tenant_id,'trial',now()-interval '1 day',
       now()+interval '30 days'
FROM policy_fixture
ON CONFLICT(tenant_id) DO UPDATE
SET status='trial',
    trial_started_at=excluded.trial_started_at,
    trial_ends_at=excluded.trial_ends_at,
    grace_ends_at=null;



CREATE TEMP TABLE commerce_fixture AS
SELECT f.*,
       gen_random_uuid() AS customer_id,
       gen_random_uuid() AS order_id,
       gen_random_uuid() AS item_id,
       gen_random_uuid() AS product_id,
       gen_random_uuid() AS second_branch_id,
       gen_random_uuid() AS inactive_branch_id,
       (SELECT id FROM public.branches b
        WHERE b.tenant_id=f.tenant_id
        AND b.is_default LIMIT 1) AS branch_id,
       (SELECT id FROM public.branches b
        WHERE b.tenant_id=f.foreign_tenant_id
        AND b.is_default LIMIT 1) AS foreign_branch_id
FROM policy_fixture f;

INSERT INTO public.branches(
    id,tenant_id,code,name,is_active
)
SELECT second_branch_id,tenant_id,
       'QA2','Synthetic Second Branch',true
FROM commerce_fixture
UNION ALL
SELECT inactive_branch_id,tenant_id,
       'QA3','Synthetic Inactive Branch',false
FROM commerce_fixture;

INSERT INTO public.customers(
    id,tenant_id,wa_id,display_name
)
SELECT customer_id,tenant_id,
       'qa-'||customer_id::text,
       'Synthetic Customer'
FROM commerce_fixture;

INSERT INTO public.catalog_items(
    id,tenant_id,name,price_ngn,stock_uom
)
SELECT product_id,tenant_id,
       'Synthetic Product',100,'Each'
FROM commerce_fixture;

INSERT INTO public.orders(
    id,tenant_id,customer_id,branch_id,
    branch_name_snapshot,public_order_id,status,source
)
SELECT order_id,tenant_id,customer_id,branch_id,
       'Synthetic Branch','VPA/900001',
       'needs_review','manual'
FROM commerce_fixture;

INSERT INTO public.order_items(
    id,tenant_id,order_id,catalog_item_id,
    item_name,quantity,unit_price,
    selected_uom,conversion_factor,stock_quantity
)
SELECT item_id,tenant_id,order_id,product_id,
       'Synthetic Product',2,100,'Each',1,2
FROM commerce_fixture;

INSERT INTO public.tenant_whatsapp_connections(
    tenant_id,branch_id,connection_status
)
SELECT tenant_id,branch_id,'not_connected'
FROM commerce_fixture
ON CONFLICT(tenant_id) DO UPDATE
SET branch_id=excluded.branch_id;

DO $$
BEGIN
    IF public.orderdesk_subscription_can_write(
        (SELECT tenant_id FROM commerce_fixture)
    ) IS NOT TRUE THEN
        RAISE EXCEPTION 'Invalid commercial fixture';
    END IF;
END;
$$;

-- Run after the existing V22F.5 synthetic fixture setup, inside a transaction.
CREATE TEMP TABLE audit_v3_ids AS SELECT f.*, gen_random_uuid() AS product_b FROM commerce_fixture f;
INSERT INTO public.catalog_items(id,tenant_id,name,price_ngn,stock_uom,allow_fractional_stock)
SELECT product_b,tenant_id,'Audit V3 Product B',175,'Each',false FROM audit_v3_ids;
GRANT SELECT ON audit_v3_ids TO authenticated;
CREATE TEMP TABLE audit_v3_results(label text, passed boolean);
DO $$
DECLARE f record; p uuid; n integer; before_n integer; added uuid; created uuid; i integer; expected integer; actual numeric;
BEGIN
 SELECT * INTO f FROM audit_v3_ids;
 SELECT count(*) INTO before_n FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'event_kind'='item_transition';
 PERFORM set_config('request.jwt.claim.sub',f.owner_id::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal1')::text,true);
 SET LOCAL ROLE authenticated;
 added := public.sellertray_add_catalogue_order_item(f.tenant_id,f.order_id,f.product_id,2);
 RESET ROLE;
 SELECT count(*) INTO n FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'order_item_id'=added::text;
 INSERT INTO audit_v3_results VALUES ('addition single event',n=1);
 FOR i IN 1..5 LOOP
   p:=case when i in (1,3,4) then f.product_b else f.product_id end;
   SELECT count(*) INTO before_n FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'order_item_id'=f.item_id::text AND metadata->>'event_kind'='item_transition';
   SET LOCAL ROLE authenticated;
   PERFORM public.sellertray_match_order_item_to_catalogue(f.tenant_id,f.item_id,p,true);
   RESET ROLE;
   SELECT count(*) INTO n FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'order_item_id'=f.item_id::text AND metadata->>'event_kind'='item_transition';
   expected:=case when i=4 then 0 else 1 end;
   INSERT INTO audit_v3_results VALUES ('match step '||i,n-before_n=expected);
 END LOOP;
 SELECT count(*) INTO before_n FROM public.inventory_movements WHERE tenant_id=f.tenant_id;
 SET LOCAL ROLE authenticated;
 created:=public.sellertray_create_catalogue_from_order_item(f.tenant_id,f.item_id,'Audit V3 Created Product',200,null,null,false);
 RESET ROLE;
 INSERT INTO audit_v3_results SELECT 'creation stock neutral',count(*)=before_n FROM public.inventory_movements WHERE tenant_id=f.tenant_id;
 INSERT INTO audit_v3_results SELECT 'creation evidence',count(*)=1 FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'event_kind'='product_creation' AND metadata->>'catalog_item_id'=created::text AND actor_user_id=f.owner_id;
 INSERT INTO audit_v3_results SELECT 'creation item transition',count(*)=1 FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'event_kind'='item_transition' AND after_state->>'catalog_item_id'=created::text;
 INSERT INTO audit_v3_results SELECT 'transition attribution and financial impact',coalesce(bool_and(actor_user_id=f.owner_id AND financial_impact=coalesce((after_state->>'quantity')::numeric*(after_state->>'unit_price')::numeric,0)-coalesce((before_state->>'quantity')::numeric*(before_state->>'unit_price')::numeric,0)),false) FROM public.commercial_action_ledger WHERE tenant_id=f.tenant_id AND metadata->>'event_kind'='item_transition';
END $$;

select extensions.ok(passed is true, label) from audit_v3_results order by label;
select * from extensions.finish();
rollback;
