begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(13);

-- Disposable fixtures only. Every mutation in this suite rolls back.
create temp table ack_fixture (
  tenant_id uuid default gen_random_uuid(), other_tenant_id uuid default gen_random_uuid(),
  owner_id uuid default gen_random_uuid(), outsider_id uuid default gen_random_uuid(),
  staff_id uuid default gen_random_uuid(), customer_id uuid default gen_random_uuid(),
  product_id uuid default gen_random_uuid(), bank_id uuid default gen_random_uuid(),
  terminal_id uuid default gen_random_uuid(), branch_id uuid, second_branch_id uuid,
  location_id uuid, register_id uuid, shift_id uuid, uom_id uuid
) on commit drop;
insert into ack_fixture default values;
insert into auth.users(id,email,aud,role,created_at,updated_at)
select owner_id,'collect-owner-'||owner_id||'@example.com','authenticated','authenticated',now(),now() from ack_fixture
union all select staff_id,'collect-staff-'||staff_id||'@example.com','authenticated','authenticated',now(),now() from ack_fixture
union all select outsider_id,'collect-other-'||outsider_id||'@example.com','authenticated','authenticated',now(),now() from ack_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'Acknowledgement Test','collect-'||tenant_id,'RCP','active' from ack_fixture
union all select other_tenant_id,'Foreign Acknowledgement Test','collect-'||other_tenant_id,'RCX','active' from ack_fixture;
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id in (select tenant_id from ack_fixture union all select other_tenant_id from ack_fixture);
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_id,'owner' from ack_fixture
union all select tenant_id,staff_id,'staff' from ack_fixture
union all select other_tenant_id,outsider_id,'owner' from ack_fixture;
update ack_fixture f set branch_id=b.id from public.branches b where b.tenant_id=f.tenant_id and b.is_default=true;
with b as (
  insert into public.branches(tenant_id,code,name,is_default,is_active)
  select tenant_id,'SECOND','Other Branch',false,true from ack_fixture returning id
) update ack_fixture set second_branch_id=(select id from b);
insert into public.branch_user_access(tenant_id,branch_id,user_id,can_operate)
select tenant_id,second_branch_id,staff_id,true from ack_fixture;
update ack_fixture f set location_id=s.id from public.stock_locations s where s.tenant_id=f.tenant_id and s.branch_id=f.branch_id and s.is_default=true;
update ack_fixture f set register_id=r.id from public.sellertray_registers r where r.tenant_id=f.tenant_id and r.branch_id=f.branch_id and r.is_default=true;
insert into public.merchant_operational_policies(tenant_id,allow_pos_partial_payments,allow_pos_pay_later,pos_manual_confirmation_mode)
select tenant_id,true,true,'payment_manager' from ack_fixture
on conflict(tenant_id) do update set allow_pos_partial_payments=true,allow_pos_pay_later=true,pos_manual_confirmation_mode='payment_manager';
insert into public.customers(id,tenant_id,wa_id,display_name,phone)
select customer_id,tenant_id,'manual:+2348010000099','Collection Customer','+2348010000099' from ack_fixture;
insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
select product_id,tenant_id,'Collection Product','COLLECT-TEST',100,true,'Bottle',false from ack_fixture;
update ack_fixture f set uom_id=u.id from public.catalog_item_uoms u
where u.tenant_id=f.tenant_id and u.catalog_item_id=f.product_id and u.uom_name='Bottle';
insert into public.merchant_payment_methods(id,tenant_id,method_type,display_name,is_enabled,is_default,sort_order,mode,configuration_status,bank_name,bank_account_name,bank_account_number)
select bank_id,tenant_id,'bank_transfer','Collection Bank',true,false,10,'live','ready','Test Bank','Test Account','1000000099' from ack_fixture
union all select terminal_id,tenant_id,'card_terminal','Collection Terminal',true,false,20,'live','ready',null,null,null from ack_fixture;
insert into public.sellertray_branch_payment_methods(tenant_id,branch_id,payment_method_id,is_enabled)
select tenant_id,branch_id,bank_id,true from ack_fixture
union all select tenant_id,branch_id,terminal_id,true from ack_fixture;
select set_config('request.jwt.claim.sub',(select owner_id::text from ack_fixture),true);
set local request.jwt.claim.role='service_role';
select public.record_sellertray_inventory_movement(tenant_id,branch_id,location_id,product_id,
  'opening',20,'Bottle',20,1,'opening_stock','COLLECT-TEST','opening:COLLECT-TEST',now(),owner_id,'Collection test','{}'::jsonb,null)
from ack_fixture;
update ack_fixture set shift_id=(public.open_sellertray_cash_shift(tenant_id,branch_id,register_id,0,owner_id)->>'shiftId')::uuid;


-- All original checkout commands use the normal compatibility authority.
create temp table ack_cases(kind text primary key,order_id uuid,command_id uuid default gen_random_uuid(),
  allocations jsonb,pay_later boolean default false,original jsonb,acknowledged jsonb, before_state jsonb) on commit drop;
insert into ack_cases(kind,order_id)
select k,public.create_sellertray_pos_order_atomic(f.tenant_id,f.branch_id,f.owner_id,f.customer_id,null,null,'Acknowledgement fixture',
  jsonb_build_array(jsonb_build_object('catalog_item_id',f.product_id,'uom_id',f.uom_id,'quantity',2)))
from ack_fixture f cross join (values('bank'),('card'),('split'),('partial'),('later'),('bank_confirmed')) v(k);
update ack_cases c set allocations=case c.kind
 when 'bank' then jsonb_build_array(jsonb_build_object('paymentMethodId',f.bank_id,'amount',200,'confirmNow',false,'providerReference','ACK-BANK','offlineCapturedAt',now()-interval '1 minute'))
 when 'bank_confirmed' then jsonb_build_array(jsonb_build_object('paymentMethodId',f.bank_id,'amount',200,'confirmNow',false,'providerReference','ACK-BANK-CONFIRMED','offlineCapturedAt',now()-interval '1 minute'))
 when 'card' then jsonb_build_array(jsonb_build_object('paymentMethodId',f.terminal_id,'amount',200,'confirmNow',true,'providerReference','ACK-CARD','offlineCapturedAt',now()-interval '1 minute'))
 when 'split' then jsonb_build_array(jsonb_build_object('paymentMethodId',null,'amount',80,'confirmNow',true),jsonb_build_object('paymentMethodId',f.terminal_id,'amount',120,'confirmNow',true))
 when 'partial' then jsonb_build_array(jsonb_build_object('paymentMethodId',null,'amount',70,'confirmNow',true))
 else '[]'::jsonb end,pay_later=c.kind='later' from ack_fixture f;
select public.set_sellertray_pos_operator_snapshot(f.tenant_id,c.order_id,f.owner_id) from ack_cases c cross join ack_fixture f;
update ack_cases c set original=public.checkout_sellertray_pos_sale(f.tenant_id,c.order_id,c.allocations,c.pay_later,f.owner_id,c.command_id) from ack_fixture f;
select extensions.is((select original->>'status' from ack_cases where kind='bank'),'awaiting_payment_confirmation','Bank evidence remains pending');
select extensions.is((select original->>'paymentStatus' from ack_cases where kind='card'),'paid','Authorised terminal confirmation settles');
select extensions.is((select jsonb_array_length(original->'payments') from ack_cases where kind='split'),2,'Split command creates two governed allocations');
select extensions.is((select (original->>'outstandingAmount')::numeric from ack_cases where kind='partial'),130::numeric,'Partial checkout retains outstanding balance');
select extensions.is((select jsonb_array_length(original->'payments') from ack_cases where kind='later'),0,'Pay later creates no payment');
select public.confirm_sellertray_offline_payment((c.original->'payments'->0->>'paymentId')::uuid,f.owner_id,'Synthetic verified transfer') from ack_cases c cross join ack_fixture f where c.kind='bank_confirmed';
-- Snapshot every order, payment, payment-event and stock fact before replay.
update ack_cases c set before_state=jsonb_build_object(
 'order',(select to_jsonb(o) from public.orders o where o.id=c.order_id),
 'payments',(select coalesce(jsonb_agg(to_jsonb(p) order by p.id),'[]'::jsonb) from public.order_payments p where p.order_id=c.order_id),
 'events',(select coalesce(jsonb_agg(to_jsonb(e) order by e.id),'[]'::jsonb) from public.order_payment_events e where e.order_id=c.order_id),
 'stock',(select coalesce(jsonb_agg(to_jsonb(m) order by m.id),'[]'::jsonb) from public.inventory_movements m where m.reference_type='order' and m.reference_id=c.order_id::text),
 'docs',(select coalesce(jsonb_agg(to_jsonb(d) order by d.id),'[]'::jsonb) from public.order_financial_documents d where d.order_id=c.order_id));
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $candidate$select true$candidate$;
update ack_cases c set acknowledged=public.checkout_sellertray_pos_sale(f.tenant_id,c.order_id,c.allocations,c.pay_later,f.owner_id,c.command_id) from ack_fixture f;
select extensions.ok((select bool_and((acknowledged->>'idempotentReplay')::boolean and acknowledged->>'orderId'=order_id::text) from ack_cases),'All six existing checkout commands acknowledge under candidate restriction');
select extensions.is((select acknowledged->'payments' from ack_cases where kind='bank'),(select original->'payments' from ack_cases where kind='bank'),'Pending Bank evidence is not upgraded by replay');
select extensions.is((select acknowledged->>'paymentStatus' from ack_cases where kind='bank_confirmed'),'paid','Previously verified Bank transfer returns authoritative paid status');
select extensions.is((select acknowledged->'payments' from ack_cases where kind='split'),(select original->'payments' from ack_cases where kind='split'),'Split replay preserves original allocations');
select extensions.is((select (acknowledged->>'outstandingAmount')::numeric from ack_cases where kind='partial'),130::numeric,'Partial replay preserves original outstanding balance');
select extensions.is((select acknowledged->'payments' from ack_cases where kind='later'),'[]'::jsonb,'Pay later acknowledgement never fabricates payment');
select extensions.ok((select bool_and(before_state=jsonb_build_object(
 'order',(select to_jsonb(o) from public.orders o where o.id=c.order_id),
 'payments',(select coalesce(jsonb_agg(to_jsonb(p) order by p.id),'[]'::jsonb) from public.order_payments p where p.order_id=c.order_id),
 'events',(select coalesce(jsonb_agg(to_jsonb(e) order by e.id),'[]'::jsonb) from public.order_payment_events e where e.order_id=c.order_id),
 'stock',(select coalesce(jsonb_agg(to_jsonb(m) order by m.id),'[]'::jsonb) from public.inventory_movements m where m.reference_type='order' and m.reference_id=c.order_id::text),
 'docs',(select coalesce(jsonb_agg(to_jsonb(d) order by d.id),'[]'::jsonb) from public.order_financial_documents d where d.order_id=c.order_id))) from ack_cases c),'All original financial, audit, stock and order facts remain unchanged by replay');
select extensions.is((select t.expected_cash from ack_fixture f cross join lateral public.sellertray_cash_shift_totals(f.tenant_id,f.shift_id) t),150::numeric,'Only original cash allocations affect drawer cash');
select * from extensions.finish();
rollback;
