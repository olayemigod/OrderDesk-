begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(47);

create temp table sellertray_pos_cash_fixture (
  tenant_id uuid not null,
  actor_user_id uuid not null,
  product_id uuid not null,
  branch_id uuid,
  location_id uuid,
  register_id uuid,
  shift_id uuid,
  pack_uom_id uuid,
  order_id uuid,
  second_order_id uuid,
  completion jsonb,
  replay jsonb,
  shift_required_rejected boolean not null default false,
  insufficient_stock_rejected boolean not null default false
) on commit drop;

insert into sellertray_pos_cash_fixture(tenant_id,actor_user_id,product_id)
values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());

insert into auth.users(id,email,aud,role,created_at,updated_at)
select actor_user_id,
  'pos-owner-'||substr(actor_user_id::text,1,8)||'@example.com',
  'authenticated','authenticated',now(),now()
from sellertray_pos_cash_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'SellerTray POS Cash Test',
  'sellertray-pos-cash-'||substr(tenant_id::text,1,8),'PCT','active'
from sellertray_pos_cash_fixture;

update public.tenant_subscriptions
set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from sellertray_pos_cash_fixture);

insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,actor_user_id,'owner' from sellertray_pos_cash_fixture;

update sellertray_pos_cash_fixture f
set branch_id=b.id
from public.branches b
where b.tenant_id=f.tenant_id and b.is_default=true;

update sellertray_pos_cash_fixture f
set location_id=sl.id
from public.stock_locations sl
where sl.tenant_id=f.tenant_id and sl.branch_id=f.branch_id and sl.is_default=true;

update sellertray_pos_cash_fixture f
set register_id=r.id
from public.sellertray_registers r
where r.tenant_id=f.tenant_id and r.branch_id=f.branch_id and r.is_default=true;

insert into public.catalog_items(
  id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock
)
select product_id,tenant_id,'POS Cash Drink','POS-CASH-DRINK',100,true,'Bottle',false
from sellertray_pos_cash_fixture;

with inserted_uom as (
  insert into public.catalog_item_uoms(
    tenant_id,catalog_item_id,uom_name,conversion_factor,selling_price,
    allow_fractional,is_default_selling
  )
  select tenant_id,product_id,'Pack',12,1050,false,false
  from sellertray_pos_cash_fixture
  returning id
)
update sellertray_pos_cash_fixture set pack_uom_id=(select id from inserted_uom);

select public.record_sellertray_inventory_movement(
  tenant_id,branch_id,location_id,product_id,
  'opening',36,'Bottle',36,1,
  'opening_stock','POS-CASH-OPENING','opening:POS-CASH-OPENING',
  now(),actor_user_id,'Opening stock for POS cash checkout test','{}'::jsonb,null
)
from sellertray_pos_cash_fixture;

update sellertray_pos_cash_fixture
set order_id=public.create_sellertray_pos_order_atomic(
  tenant_id,branch_id,null,null,'Counter cash sale',
  jsonb_build_array(jsonb_build_object(
    'catalog_item_id',product_id,'uom_id',pack_uom_id,'quantity',2
  ))
);

set local request.jwt.claim.role='service_role';

do $$
begin
  begin
    perform public.complete_sellertray_pos_cash_sale(
      (select tenant_id from sellertray_pos_cash_fixture),
      (select order_id from sellertray_pos_cash_fixture),
      (select actor_user_id from sellertray_pos_cash_fixture)
    );
  exception when sqlstate '23514' then
    update sellertray_pos_cash_fixture set shift_required_rejected=true;
  end;
end
$$;

select extensions.ok(
  (select shift_required_rejected from sellertray_pos_cash_fixture),
  'counter cash checkout fails closed without an open cashier shift'
);

select extensions.is(
  (select o.status from public.orders o where o.id=(select order_id from sellertray_pos_cash_fixture)),
  'draft','shift-required cash checkout leaves the sale as a draft'
);

select extensions.is(
  (select count(*)::integer from public.order_payments p where p.order_id=(select order_id from sellertray_pos_cash_fixture)),
  0,'shift-required cash checkout leaves no payment effect'
);

update sellertray_pos_cash_fixture
set shift_id=(public.open_sellertray_cash_shift(
  tenant_id,branch_id,register_id,0,actor_user_id
)->>'shiftId')::uuid;

create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
select extensions.throws_ok($q$select public.create_sellertray_manual_order_atomic(
 tenant_id,'Manual QA','08001234567','No term',jsonb_build_array(jsonb_build_object('catalog_item_id',product_id,'quantity',1)))
 from sellertray_pos_cash_fixture$q$,'42501','Active Branch access required for manual orders',
 'Default Branch selection cannot bypass the entitlement check');
select extensions.throws_ok($q$select public.record_sellertray_inventory_movement(
 tenant_id,branch_id,location_id,product_id,'opening',36,'Bottle',36,1,
 'opening_stock','BLOCKED','opening:BLOCKED',now(),actor_user_id,'Uncovered Branch','{}'::jsonb,null)
 from sellertray_pos_cash_fixture$q$,'42501','Active Branch access required for stock changes',
 'Service movement command cannot post directly to an uncovered Branch');
select extensions.is((select public.record_sellertray_inventory_movement(
 tenant_id,branch_id,location_id,product_id,'opening',36,'Bottle',36,1,
 'opening_stock','POS-CASH-OPENING','opening:POS-CASH-OPENING',now(),actor_user_id,
 'Opening stock for POS cash checkout test','{}'::jsonb,null) from sellertray_pos_cash_fixture),
 (select im.id from public.inventory_movements im join sellertray_pos_cash_fixture f on f.tenant_id=im.tenant_id
 where im.idempotency_key='opening:POS-CASH-OPENING'),'Exact movement replay still returns its original identity');
select extensions.throws_ok($q$select public.complete_sellertray_pos_cash_sale(tenant_id,order_id,actor_user_id)
 from sellertray_pos_cash_fixture$q$,'42501','Active Branch access required for this operation',
 'Service cash checkout cannot post a new sale for an uncovered Branch');
select extensions.ok((select o.status='draft'
 and not exists(select from public.order_payments p where p.order_id=o.id)
 and not exists(select from public.inventory_movements im where im.tenant_id=o.tenant_id and im.reference_id=o.id::text)
 from public.orders o join sellertray_pos_cash_fixture f on f.order_id=o.id),
 'Denied checkout leaves the draft without payment or stock effects');
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select false$$;
update sellertray_pos_cash_fixture
set completion=public.complete_sellertray_pos_cash_sale(
  tenant_id,order_id,actor_user_id
);

select extensions.is(
  (select completion->>'status' from sellertray_pos_cash_fixture),
  'completed','cash checkout completes the POS order'
);

select extensions.is(
  (select o.payment_status from public.orders o where o.id=(select order_id from sellertray_pos_cash_fixture)),
  'paid','cash checkout projects the order to paid'
);

select extensions.is(
  (select o.fulfillment_status from public.orders o where o.id=(select order_id from sellertray_pos_cash_fixture)),
  'collected','counter checkout records customer pickup as collected'
);

select extensions.is(
  (
    select p.method_type from public.order_payments p
    where p.order_id=(select order_id from sellertray_pos_cash_fixture) and p.status='confirmed'
  ),
  'cash','counter value is recorded through the shared payment core as cash'
);

select extensions.is(
  (
    select p.provider from public.order_payments p
    where p.order_id=(select order_id from sellertray_pos_cash_fixture) and p.status='confirmed'
  ),
  'pos_cash','cash payment records POS provenance'
);

select extensions.is(
  (
    select p.amount from public.order_payments p
    where p.order_id=(select order_id from sellertray_pos_cash_fixture) and p.status='confirmed'
  ),
  2100::numeric,'cash payment exactly matches the UOM-priced invoice'
);

select extensions.ok(
  exists(
    select 1 from public.order_financial_documents d
    where d.order_id=(select order_id from sellertray_pos_cash_fixture)
      and d.document_type='receipt' and d.status='issued'
  ),
  'confirmed POS cash value issues the shared financial receipt'
);

select extensions.is(
  (
    select s.quantity_on_hand
    from public.get_sellertray_branch_stock(
      (select tenant_id from sellertray_pos_cash_fixture),
      (select branch_id from sellertray_pos_cash_fixture)
    ) s
    where s.catalog_item_id=(select product_id from sellertray_pos_cash_fixture)
  ),
  12::numeric,'checkout deducts the normalized Stock UOM quantity exactly once'
);

select extensions.is(
  (
    select count(*)::integer from public.inventory_movements im
    where im.tenant_id=(select tenant_id from sellertray_pos_cash_fixture)
      and im.reference_type='order'
      and im.reference_id=(select order_id::text from sellertray_pos_cash_fixture)
      and im.movement_type='sale'
  ),
  1,'checkout creates one sale movement for the one order line'
);

select extensions.is(
  (
    select count(*)::integer from public.sellertray_shift_cash_sales s
    where s.tenant_id=(select tenant_id from sellertray_pos_cash_fixture)
      and s.shift_id=(select shift_id from sellertray_pos_cash_fixture)
      and s.order_id=(select order_id from sellertray_pos_cash_fixture)
  ),
  1,'confirmed cash checkout is immutably attributed to the open cashier shift'
);

select extensions.is(
  (
    select t.expected_cash
    from public.sellertray_cash_shift_totals(
      (select tenant_id from sellertray_pos_cash_fixture),
      (select shift_id from sellertray_pos_cash_fixture)
    ) t
  ),
  2100::numeric,'cash checkout increases expected drawer cash by the confirmed payment'
);

create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
select extensions.ok((select (public.sellertray_finalize_pos_order_if_allowed(
 tenant_id,order_id,actor_user_id)->>'idempotentReplay')::boolean from sellertray_pos_cash_fixture),
 'Allocation finalizer acknowledges completed stock after restriction');
select extensions.ok((select (public.finalize_sellertray_pos_confirmed_payment(
 (completion->>'paymentId')::uuid,actor_user_id)->>'idempotentReplay')::boolean from sellertray_pos_cash_fixture),
 'Confirmed-payment finalizer can acknowledge a prior sale without posting again');
update sellertray_pos_cash_fixture
set replay=public.complete_sellertray_pos_cash_sale(
  tenant_id,order_id,actor_user_id
);

select extensions.is(
  (select replay->>'paymentId' from sellertray_pos_cash_fixture),
  (select completion->>'paymentId' from sellertray_pos_cash_fixture),
  'retry returns the original confirmed cash payment'
);

select extensions.is(
  (
    select count(*)::integer from public.order_payments p
    where p.order_id=(select order_id from sellertray_pos_cash_fixture) and p.method_type='cash'
  ),
  1,'retry does not duplicate cash payment effects'
);

select extensions.is(
  (
    select count(*)::integer from public.inventory_movements im
    where im.tenant_id=(select tenant_id from sellertray_pos_cash_fixture)
      and im.reference_type='order'
      and im.reference_id=(select order_id::text from sellertray_pos_cash_fixture)
      and im.movement_type='sale'
  ),
  1,'retry does not duplicate stock effects'
);

-- Candidate restriction is still enabled: a lost-response acknowledgement
-- must not change the historical drawer, document or normalized UOM balance.
select extensions.is(
  (select count(*)::integer from public.sellertray_shift_cash_sales c
    join sellertray_pos_cash_fixture f on c.tenant_id=f.tenant_id
      and c.shift_id=f.shift_id and c.order_id=f.order_id),
  1,'restricted replay cannot duplicate the original cashier shift attribution'
);
select extensions.is(
  (select t.expected_cash from sellertray_pos_cash_fixture f
    cross join lateral public.sellertray_cash_shift_totals(f.tenant_id,f.shift_id) t),
  2100::numeric,'restricted replay cannot increase expected drawer cash'
);
select extensions.is(
  (select count(*)::integer from public.order_financial_documents d
    join sellertray_pos_cash_fixture f on d.order_id=f.order_id
    where d.document_type='receipt' and d.status='issued'),
  1,'restricted replay preserves a single issued receipt'
);
select extensions.is(
  (select stock.quantity_on_hand from sellertray_pos_cash_fixture f
    cross join lateral public.get_sellertray_branch_stock(f.tenant_id,f.branch_id) stock
    where stock.catalog_item_id=f.product_id),
  12::numeric,'restricted replay preserves normalized UOM stock balance'
);

create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select false$$;
update sellertray_pos_cash_fixture
set second_order_id=public.create_sellertray_pos_order_atomic(
  tenant_id,branch_id,null,null,'Insufficient stock sale',
  jsonb_build_array(jsonb_build_object(
    'catalog_item_id',product_id,'uom_id',pack_uom_id,'quantity',2
  ))
);

do $$
begin
  begin
    perform public.complete_sellertray_pos_cash_sale(
      (select tenant_id from sellertray_pos_cash_fixture),
      (select second_order_id from sellertray_pos_cash_fixture),
      (select actor_user_id from sellertray_pos_cash_fixture)
    );
  exception when others then
    update sellertray_pos_cash_fixture set insufficient_stock_rejected=true;
  end;
end
$$;

select extensions.ok(
  (select insufficient_stock_rejected from sellertray_pos_cash_fixture),
  'checkout rejects a sale that would take branch stock below zero'
);

select extensions.is(
  (select o.status from public.orders o where o.id=(select second_order_id from sellertray_pos_cash_fixture)),
  'draft','failed checkout rolls the order back to draft'
);

select extensions.is(
  (select count(*)::integer from public.order_payments p where p.order_id=(select second_order_id from sellertray_pos_cash_fixture)),
  0,'failed checkout leaves no payment effect'
);

select extensions.is(
  (
    select count(*)::integer from public.inventory_movements im
    where im.tenant_id=(select tenant_id from sellertray_pos_cash_fixture)
      and im.reference_type='order'
      and im.reference_id=(select second_order_id::text from sellertray_pos_cash_fixture)
  ),
  0,'failed checkout leaves no stock effect'
);

select extensions.ok(
  not has_function_privilege('authenticated','public.complete_sellertray_pos_cash_sale(uuid,uuid,uuid)','EXECUTE')
  and has_function_privilege('service_role','public.complete_sellertray_pos_cash_sale(uuid,uuid,uuid)','EXECUTE'),
  'POS completion remains a server-only governed command'
);


-- Exercise the generic allocation command itself, rather than only its
-- finalizer. First commit a normal checkout, then restrict candidate access.
alter table sellertray_pos_cash_fixture add column allocation_order_id uuid,
 add column allocation_command_id uuid, add column allocation_result jsonb,
 add column allocation_replay jsonb,
 add column allocation_client_reference uuid, add column allocation_lines jsonb;
update sellertray_pos_cash_fixture set allocation_command_id=gen_random_uuid(),
 allocation_client_reference=gen_random_uuid(),
 allocation_lines=jsonb_build_array(jsonb_build_object(
 'catalog_item_id',product_id,'uom_id',pack_uom_id,'quantity',1,
 'expected_selling_price',1050,'expected_conversion_factor',12));
update sellertray_pos_cash_fixture set allocation_order_id=public.create_sellertray_pos_order_idempotent(
 tenant_id,branch_id,actor_user_id,null,null,null,'Allocation replay fixture',
 allocation_lines,allocation_client_reference);
select public.set_sellertray_pos_operator_snapshot(tenant_id,allocation_order_id,actor_user_id)
 from sellertray_pos_cash_fixture;
update sellertray_pos_cash_fixture set allocation_result=public.checkout_sellertray_pos_sale(
 tenant_id,allocation_order_id,'[{"paymentMethodId":null,"amount":1050,"confirmNow":true}]'::jsonb,
 false,actor_user_id,allocation_command_id);
select extensions.is((select allocation_result->>'status' from sellertray_pos_cash_fixture),
 'completed','Generic allocation checkout completes the original sale');

create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $candidate$select true$candidate$;
update sellertray_pos_cash_fixture set allocation_replay=public.checkout_sellertray_pos_sale(
 tenant_id,allocation_order_id,'[{"paymentMethodId":null,"amount":1050,"confirmNow":true}]'::jsonb,
 false,actor_user_id,allocation_command_id);
select extensions.ok((select (allocation_replay->>'idempotentReplay')::boolean
 from sellertray_pos_cash_fixture),'Restricted generic checkout returns an acknowledgement');
select extensions.is((select allocation_replay->'payments' from sellertray_pos_cash_fixture),
 (select allocation_result->'payments' from sellertray_pos_cash_fixture),
 'Acknowledgement retains the original allocation identity and status');
select extensions.is((select count(*)::integer from public.order_payments p
 join sellertray_pos_cash_fixture f on p.tenant_id=f.tenant_id and p.order_id=f.allocation_order_id),
 1,'Generic restricted acknowledgement creates no extra payment');
select extensions.is((select count(*)::integer from public.inventory_movements im
 join sellertray_pos_cash_fixture f on im.tenant_id=f.tenant_id and im.reference_id=f.allocation_order_id::text
 where im.reference_type='order' and im.movement_type='sale'),
 1,'Generic restricted acknowledgement creates no extra stock posting');
select extensions.throws_ok($q$select public.checkout_sellertray_pos_sale(
 tenant_id,allocation_order_id,'[{"paymentMethodId":null,"amount":1049,"confirmNow":true}]'::jsonb,
 false,actor_user_id,allocation_command_id) from sellertray_pos_cash_fixture$q$,
 '23505','This saved sale already has a different payment command',
 'Changed allocation amount cannot be acknowledged as an exact retry');
select extensions.throws_ok($q$select public.checkout_sellertray_pos_sale(
 tenant_id,allocation_order_id,'[{"paymentMethodId":null,"amount":1050,"confirmNow":true}]'::jsonb,
 false,gen_random_uuid(),allocation_command_id) from sellertray_pos_cash_fixture$q$,
 '42501','Current original cashier access required for checkout acknowledgement',
 'Different actor cannot acknowledge the original cashier transaction');
select extensions.throws_ok($q$select public.checkout_sellertray_pos_sale(
 tenant_id,second_order_id,'[{"paymentMethodId":null,"amount":2100,"confirmNow":true}]'::jsonb,
 false,actor_user_id,gen_random_uuid()) from sellertray_pos_cash_fixture$q$,
 '42501','Active Branch access required for this operation',
 'A new allocation checkout still fails when candidate access is restricted');

-- Reuse the actual committed draft fingerprint while the candidate Branch
-- has no operational entitlement and its remaining stock is now zero.
select extensions.is((select public.create_sellertray_pos_order_idempotent(
 tenant_id,branch_id,actor_user_id,null,null,null,'Allocation replay fixture',
 allocation_lines,allocation_client_reference) from sellertray_pos_cash_fixture),
 (select allocation_order_id from sellertray_pos_cash_fixture),
 'Restricted draft reference retry returns the previously committed order');
select extensions.throws_ok($q$select public.create_sellertray_pos_order_idempotent(
 tenant_id,branch_id,actor_user_id,null,null,null,'Changed sale note',
 allocation_lines,allocation_client_reference) from sellertray_pos_cash_fixture$q$,
 '23505','Sale reference was reused with different details',
 'Changed draft fingerprint is rejected rather than rewritten');
select extensions.throws_ok($q$select public.create_sellertray_pos_order_idempotent(
 tenant_id,branch_id,gen_random_uuid(),null,null,null,'Allocation replay fixture',
 allocation_lines,allocation_client_reference) from sellertray_pos_cash_fixture$q$,
 '42501','Current original cashier access required for saved sale acknowledgement',
 'An unrelated actor cannot recover a committed draft reference');
select extensions.throws_ok($q$select public.create_sellertray_pos_order_idempotent(
 tenant_id,branch_id,actor_user_id,null,null,null,'Allocation replay fixture',
 allocation_lines,gen_random_uuid()) from sellertray_pos_cash_fixture$q$,
 '42501','Active Branch access required for this operation',
 'A new draft reference still requires operational entitlement');
select extensions.is((select count(*)::integer from public.sellertray_pos_draft_requests r
 join sellertray_pos_cash_fixture f on r.tenant_id=f.tenant_id
 where r.client_reference=f.allocation_client_reference and r.order_id=f.allocation_order_id),
 1,'Historical retry retains exactly one original registry entry');
update public.tenant_subscriptions set status='suspended'
 where tenant_id=(select tenant_id from sellertray_pos_cash_fixture);
select extensions.throws_ok($q$select public.create_sellertray_pos_order_idempotent(
 tenant_id,branch_id,actor_user_id,null,null,null,'Allocation replay fixture',
 allocation_lines,allocation_client_reference) from sellertray_pos_cash_fixture$q$,
 '42501','Current original cashier access required for saved sale acknowledgement',
 'Suspended Business cannot use historical draft acknowledgement');

select * from extensions.finish();
rollback;
