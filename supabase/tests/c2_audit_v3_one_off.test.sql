begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions, pg_catalog;
select extensions.plan(6);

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

CREATE TEMP TABLE audit_steps (
    step integer,
    price numeric,
    expected_new_transitions integer,
    actual_new_transitions integer,
    actual_new_ledger_rows integer,
    resulting_price numeric
);

GRANT SELECT ON commerce_fixture TO authenticated;

CREATE FUNCTION pg_temp.apply_price(p_price numeric)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
AS $$
DECLARE
    f record;
BEGIN
    SELECT * INTO f FROM commerce_fixture;

    PERFORM set_config(
        'request.jwt.claim.sub',
        f.owner_id::text,
        true
    );

    PERFORM set_config(
        'request.jwt.claims',
        jsonb_build_object(
            'sub',f.owner_id,
            'role','authenticated',
            'aal','aal1'
        )::text,
        true
    );

    PERFORM public.sellertray_keep_order_item_one_off(
        f.tenant_id,
        f.item_id,
        p_price,
        'Synthetic One-off'
    );
END;
$$;

DO $$
DECLARE
    f record;
    s record;
    v_before integer;
    v_after integer;
    v_rows_before integer;
    v_rows_after integer;
    v_price numeric;
BEGIN
    SELECT * INTO f FROM commerce_fixture;

    FOR s IN
        SELECT * FROM (
            VALUES
                (1,150::numeric,1),
                (2,150::numeric,0),
                (3,175::numeric,1),
                (4,175::numeric,0),
                (5,150::numeric,1),
                (6,175::numeric,1)
        ) AS x(step,price,expected)
    LOOP
        SELECT count(*) INTO v_before
        FROM public.commercial_action_ledger a
        WHERE a.tenant_id=f.tenant_id
          AND a.target_order_id=f.order_id
          AND a.metadata->>'order_item_id'=f.item_id::text
          AND a.before_state ? 'unit_price'
          AND a.after_state ? 'unit_price';

        SELECT count(*) INTO v_rows_before
        FROM public.commercial_action_ledger a
        WHERE a.tenant_id=f.tenant_id
          AND a.target_order_id=f.order_id
          AND a.metadata->>'order_item_id'=f.item_id::text;

        EXECUTE 'SET LOCAL ROLE authenticated';

        PERFORM pg_temp.apply_price(s.price);

        EXECUTE 'RESET ROLE';

        SELECT count(*) INTO v_after
        FROM public.commercial_action_ledger a
        WHERE a.tenant_id=f.tenant_id
          AND a.target_order_id=f.order_id
          AND a.metadata->>'order_item_id'=f.item_id::text
          AND a.before_state ? 'unit_price'
          AND a.after_state ? 'unit_price';

        SELECT count(*) INTO v_rows_after
        FROM public.commercial_action_ledger a
        WHERE a.tenant_id=f.tenant_id
          AND a.target_order_id=f.order_id
          AND a.metadata->>'order_item_id'=f.item_id::text;

        SELECT unit_price INTO v_price
        FROM public.order_items
        WHERE id=f.item_id
          AND tenant_id=f.tenant_id;

        INSERT INTO audit_steps
        VALUES (
            s.step,s.price,s.expected,
            v_after-v_before,
            v_rows_after-v_rows_before,
            v_price
        );
    END LOOP;
END;
$$;


DO $$
DECLARE
    f record;
    v_count integer;
BEGIN
    SELECT * INTO f FROM commerce_fixture;

    IF (SELECT count(*) FROM audit_steps) <> 6 THEN
        RAISE EXCEPTION 'Incomplete transition matrix';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM audit_steps
        WHERE expected_new_transitions
                  IS DISTINCT FROM actual_new_transitions
           OR expected_new_transitions
                  IS DISTINCT FROM actual_new_ledger_rows
           OR price IS DISTINCT FROM resulting_price
    ) THEN
        RAISE EXCEPTION
            'Audit transition or duplicate-entry regression failed';
    END IF;

    SELECT count(*) INTO v_count
    FROM public.commercial_action_ledger a
    WHERE a.tenant_id=f.tenant_id
      AND a.target_order_id=f.order_id
      AND a.metadata->>'order_item_id'=f.item_id::text
      AND a.before_state ? 'unit_price'
      AND a.after_state ? 'unit_price'
      AND a.actor_user_id=f.owner_id;

    IF v_count <> 4 THEN
        RAISE EXCEPTION
            'Expected four attributed commercial transitions, got %',
            v_count;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.commercial_action_ledger a
        WHERE a.tenant_id=f.tenant_id
          AND a.target_order_id=f.order_id
          AND a.metadata->>'order_item_id'=f.item_id::text
          AND a.before_state ? 'unit_price'
          AND a.after_state ? 'unit_price'
          AND a.financial_impact IS DISTINCT FROM (
              (
                (a.after_state->>'unit_price')::numeric
                -
                (a.before_state->>'unit_price')::numeric
              ) * 2
          )
    ) THEN
        RAISE EXCEPTION 'Financial impact integrity failed';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.order_items oi
        WHERE oi.id=f.item_id
          AND oi.tenant_id=f.tenant_id
          AND oi.unit_price=175
          AND oi.selected_uom='Each'
          AND oi.conversion_factor=1
          AND oi.quantity=2
          AND oi.stock_quantity=2
          AND oi.catalog_item_id IS NULL
          AND oi.match_source='one_off'
    ) THEN
        RAISE EXCEPTION 'Final item integrity failed';
    END IF;

    RAISE NOTICE 'TRANSITION_MATRIX=PASS';
    RAISE NOTICE 'DUPLICATE_ENTRY_CONTROL=PASS';
    RAISE NOTICE 'ACTOR_ATTRIBUTION=PASS';
    RAISE NOTICE 'FINANCIAL_IMPACT=PASS';
    RAISE NOTICE 'UOM_INTEGRITY=PASS';
END;
$$;


select extensions.ok(expected_new_transitions is not distinct from actual_new_transitions and expected_new_transitions is not distinct from actual_new_ledger_rows and price is not distinct from resulting_price, 'one-off transition step ' || step) from audit_steps order by step;
select * from extensions.finish();
rollback;
