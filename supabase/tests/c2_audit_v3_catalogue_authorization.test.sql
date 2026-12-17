begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions, pg_catalog;
select extensions.plan(14);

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

CREATE TEMP TABLE acceptance_results(
    label text,
    passed boolean
);

DO $$
DECLARE
    f record;
    actor record;
    actual_state text;
    old_item jsonb;
    new_item jsonb;
    old_count bigint;
    new_count bigint;
    alias_wording text := 'V22I7 Synthetic Customer Wording';
BEGIN
    SELECT * INTO f FROM commerce_fixture;

    FOR actor IN
        SELECT *
        FROM (
            VALUES
              ('Owner',f.owner_id,true,150::numeric),
              ('Manager',f.manager_id,true,175::numeric),
              ('Staff',f.staff_id,false,250::numeric),
              ('Foreign Business',f.outsider_id,false,250::numeric),
              ('Missing identity',NULL::uuid,false,250::numeric)
        ) AS a(label,user_id,allowed,price)
    LOOP

        SELECT to_jsonb(i) INTO old_item
        FROM public.order_items i
        WHERE i.id=f.item_id;

        SELECT count(*) INTO old_count
        FROM public.commercial_action_ledger
        WHERE tenant_id=f.tenant_id;

        PERFORM set_config(
            'request.jwt.claim.sub',
            coalesce(actor.user_id::text,''),
            true
        );

        PERFORM set_config(
            'request.jwt.claims',
            jsonb_strip_nulls(jsonb_build_object(
                'sub',actor.user_id,
                'role','authenticated',
                'aal','aal1'
            ))::text,
            true
        );

        actual_state := '00000';

        BEGIN
            SET LOCAL ROLE authenticated;

            PERFORM public.sellertray_keep_order_item_one_off(
                f.tenant_id,
                f.item_id,
                actor.price,
                'Synthetic One-off'
            );

            RESET ROLE;

        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS
                actual_state = RETURNED_SQLSTATE;
            RESET ROLE;
        END;

        INSERT INTO acceptance_results
        VALUES (
            actor.label || ' authorization',
            actual_state =
              CASE WHEN actor.allowed
                   THEN '00000'
                   ELSE '42501'
              END
        );

        SELECT to_jsonb(i) INTO new_item
        FROM public.order_items i
        WHERE i.id=f.item_id;

        SELECT count(*) INTO new_count
        FROM public.commercial_action_ledger
        WHERE tenant_id=f.tenant_id;

        IF actor.allowed THEN
            INSERT INTO acceptance_results
            VALUES (
                actor.label || ' price and audit',
                (new_item->>'unit_price')::numeric=actor.price
                AND new_count=old_count+1
            );
        ELSE
            INSERT INTO acceptance_results
            VALUES (
                actor.label || ' denied mutation integrity',
                new_item=old_item
                AND new_count=old_count
            );
        END IF;

    END LOOP;

    -- Synthetic alias-learning preparation.

    PERFORM set_config(
        'request.jwt.claim.sub',f.owner_id::text,true
    );

    PERFORM set_config(
        'request.jwt.claims',
        jsonb_build_object(
            'sub',f.owner_id,
            'role','authenticated',
            'aal','aal1'
        )::text,true
    );

    UPDATE public.order_items
    SET original_item_name=alias_wording
    WHERE id=f.item_id;

    SET LOCAL ROLE authenticated;

    PERFORM public.sellertray_match_order_item_to_catalogue(
        f.tenant_id,f.item_id,f.product_id,true
    );

    RESET ROLE;

    INSERT INTO acceptance_results
    SELECT 'Alias persisted exactly once',count(*)=1
    FROM public.catalog_item_aliases
    WHERE tenant_id=f.tenant_id
      AND catalog_item_id=f.product_id
      AND alias=alias_wording;

    INSERT INTO acceptance_results
    SELECT 'Alias audit attribution',count(*)=1
    FROM public.commercial_action_ledger
    WHERE tenant_id=f.tenant_id
      AND action_type='catalogue_alias_learned'
      AND actor_user_id=f.owner_id
      AND metadata->>'learned_alias'=alias_wording;

    SELECT count(*) INTO old_count
    FROM public.commercial_action_ledger
    WHERE tenant_id=f.tenant_id;

    SET LOCAL ROLE authenticated;

    PERFORM public.sellertray_match_order_item_to_catalogue(
        f.tenant_id,f.item_id,f.product_id,true
    );

    RESET ROLE;

    SELECT count(*) INTO new_count
    FROM public.commercial_action_ledger
    WHERE tenant_id=f.tenant_id;

    INSERT INTO acceptance_results
    VALUES (
        'Identical matching retry adds no audit event',
        old_count=new_count
    );

    INSERT INTO acceptance_results
    SELECT 'Alias retry creates no duplicate',count(*)=1
    FROM public.catalog_item_aliases
    WHERE tenant_id=f.tenant_id
      AND catalog_item_id=f.product_id
      AND alias=alias_wording;

END $$;

select extensions.ok(passed is true, label) from acceptance_results order by label;
select * from extensions.finish();
rollback;
