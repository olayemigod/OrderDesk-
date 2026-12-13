begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(28);

select extensions.ok(
  strpos(pg_get_functiondef('public.save_sellertray_purchase_order(uuid,uuid,uuid,uuid,text,date,text,jsonb)'::regprocedure),'sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,v_user_id)')>0
  and strpos(pg_get_functiondef('public.save_sellertray_purchase_order(uuid,uuid,uuid,uuid,text,date,text,jsonb)'::regprocedure),'sellertray_purchase_management_role')>0,
  'Purchase draft creation and editing use canonical destination Branch authority and management role'
);
select extensions.ok(
  strpos(pg_get_functiondef('public.place_sellertray_purchase_order(uuid,uuid)'::regprocedure),'sellertray_current_branch_operational_access_internal(p_tenant_id,v_po.branch_id,v_user_id)')>0
  and strpos(pg_get_functiondef('public.place_sellertray_purchase_order(uuid,uuid)'::regprocedure),'sellertray_purchase_management_role')>0,
  'Purchase placement uses persisted Branch authority and management role'
);
create temp table c2_purchase_fixture(
  tenant_id uuid not null, actor_id uuid not null, staff_id uuid not null,
  product_id uuid not null, supplier_id uuid not null,
  branch_id uuid, uom_id uuid, po_id uuid, items jsonb
) on commit drop;
insert into c2_purchase_fixture(tenant_id,actor_id,staff_id,product_id,supplier_id)
values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid());
insert into auth.users(id,email,aud,role,created_at,updated_at)
select actor_id,'c2-purchase-owner-'||substr(actor_id::text,1,8)||'@example.test','authenticated','authenticated',now(),now() from c2_purchase_fixture
union all
select staff_id,'c2-purchase-staff-'||substr(staff_id::text,1,8)||'@example.test','authenticated','authenticated',now(),now() from c2_purchase_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'C2 Purchase Authority Test','c2-purchase-'||substr(tenant_id::text,1,8),'C2P','active' from c2_purchase_fixture;
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from c2_purchase_fixture);
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,actor_id,'owner' from c2_purchase_fixture
union all select tenant_id,staff_id,'staff' from c2_purchase_fixture;
insert into public.branches(tenant_id,code,name,is_default,is_active)
select tenant_id,'C2P','Purchase Branch',false,true from c2_purchase_fixture;
update c2_purchase_fixture f set branch_id=b.id from public.branches b where b.tenant_id=f.tenant_id and b.code='C2P';
insert into public.sellertray_suppliers(id,tenant_id,name)
select supplier_id,tenant_id,'Synthetic supplier' from c2_purchase_fixture;
insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
select product_id,tenant_id,'Synthetic purchase product','C2-PURCHASE',150,true,'Each',false from c2_purchase_fixture;
update c2_purchase_fixture f set uom_id=u.id from public.catalog_item_uoms u
where u.tenant_id=f.tenant_id and u.catalog_item_id=f.product_id and u.conversion_factor=1 and lower(u.uom_name)='each';
update c2_purchase_fixture set items=jsonb_build_array(jsonb_build_object('catalogItemId',product_id,'uomId',uom_id,'quantity',2,'unitCost',50));
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',actor_id::text,true) from c2_purchase_fixture;
update c2_purchase_fixture set po_id=(public.save_sellertray_purchase_order(tenant_id,null,branch_id,supplier_id,'C2-PURCHASE-001',null,null,items)->>'purchaseOrderId')::uuid;
select extensions.ok(exists(select 1 from public.sellertray_purchase_orders p join c2_purchase_fixture f on p.id=f.po_id where p.tenant_id=f.tenant_id and p.branch_id=f.branch_id and p.status='draft' and p.total_amount=100),'Owner creates an active-Branch purchase draft');
update public.branches set is_active=false where id=(select branch_id from c2_purchase_fixture);
select extensions.throws_ok(
  (select format('select public.save_sellertray_purchase_order(%L,null,%L,%L,%L,null,null,%L::jsonb)',tenant_id,branch_id,supplier_id,'C2-PURCHASE-DENIED',items) from c2_purchase_fixture),
  '23514','Selected Branch is unavailable','Inactive Branch denies new purchase draft'
);
select extensions.throws_ok(
  (select format('select public.place_sellertray_purchase_order(%L,%L)',tenant_id,po_id) from c2_purchase_fixture),
  '23514','Purchase Order Branch is unavailable','Inactive original Branch denies placement'
);
select extensions.is((select p.status from public.sellertray_purchase_orders p join c2_purchase_fixture f on p.id=f.po_id),'draft','Denied placement leaves draft unchanged');
update public.branches set is_active=true where id=(select branch_id from c2_purchase_fixture);
select set_config('request.jwt.claim.sub',staff_id::text,true) from c2_purchase_fixture;
select extensions.throws_ok(
  (select format('select public.place_sellertray_purchase_order(%L,%L)',tenant_id,po_id) from c2_purchase_fixture),
  '42501','Owner or Manager access is required to place purchase orders','Staff cannot place purchase even if Business is writable'
);
select set_config('request.jwt.claim.sub',actor_id::text,true) from c2_purchase_fixture;
select extensions.is((select public.place_sellertray_purchase_order(tenant_id,po_id)->>'status' from c2_purchase_fixture),'ordered','Owner places purchase after Branch becomes active');
select extensions.is((select public.place_sellertray_purchase_order(tenant_id,po_id)->>'idempotentReplay' from c2_purchase_fixture),'true','Repeated placement reuses existing order');
select extensions.is((select count(*)::int from public.inventory_movements m join c2_purchase_fixture f on m.tenant_id=f.tenant_id and m.catalog_item_id=f.product_id),0,'Purchase draft and placement do not post stock before receipt');
-- Recovery uses only the persisted obligation. No new procurement or stock.
-- First use the real missing-term resolver. Then isolate the exact cutoff
-- with the compatibility subscription still active. All DDL rolls back.
create function pg_temp.supplier_cutoff_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_purchase_fixture%rowtype;
 payment uuid;
 result jsonb:='{}';
begin
 select * into strict f from c2_purchase_fixture;
 begin
   execute 'create or replace function sellertray_private.management_candidate_enforced()
     returns boolean language sql immutable security invoker set search_path='''' as ''select true''';
   begin
     perform public.record_sellertray_supplier_payment(f.tenant_id,f.po_id,'NO-TERM','bank_transfer',10,now(),null);
   exception when insufficient_privilege then result:=result||'{"blocked":true}'::jsonb;
   end;
   execute $ddl$create or replace function sellertray_private.finance_branch_cutoff(p_tenant uuid,p_branch uuid)
     returns timestamptz language sql stable security invoker set search_path='' as 'select now()'$ddl$;
   payment:=(public.record_sellertray_supplier_payment(f.tenant_id,f.po_id,'CUTOFF','bank_transfer',10,now(),null)->>'paymentId')::uuid;
   result:=result||jsonb_build_object('settled',payment is not null,'reversed',
     public.reverse_sellertray_supplier_payment(f.tenant_id,payment,'Bank evidence corrected')->>'reversalId' is not null);
   raise exception 'Restore payables' using errcode='ZX898';
 exception when sqlstate 'ZX898' then return result;
 end;
end;
$proof$;
create temp table supplier_proof as select pg_temp.supplier_cutoff_proof() proof;
select extensions.ok(proof @> '{"blocked":true}', 'No term is not proof of an expired obligation') from supplier_proof;
select extensions.ok(proof @> '{"settled":true,"reversed":true}', 'Existing obligation accepts evidence and reversal at the Branch cutoff') from supplier_proof;

create temp table pending_purchase as select tenant_id,
 (public.save_sellertray_purchase_order(tenant_id,null,branch_id,supplier_id,'RECOVERY-DRAFT',null,null,items)->>'purchaseOrderId')::uuid draft
 from c2_purchase_fixture;
update public.tenant_subscriptions set status='grace',grace_ends_at=now()-interval '1 day'
 where tenant_id=(select tenant_id from c2_purchase_fixture);
select extensions.throws_ok($q$select public.record_sellertray_supplier_payment(tenant_id,po_id,'late','bank_transfer',10,now()-interval '2 days',null)
 from c2_purchase_fixture$q$,'42501',null,'Backdating a payment cannot qualify an order created after expiry');
update public.tenant_subscriptions set status='suspended' where tenant_id=(select tenant_id from c2_purchase_fixture);
select extensions.throws_ok($q$select public.record_sellertray_supplier_payment(tenant_id,po_id,'blocked','bank_transfer',10,null,null)
 from c2_purchase_fixture$q$,'42501',null,'Suspension cannot use the expiry exception');
update public.tenant_subscriptions set status='grace',grace_ends_at=now() where tenant_id=(select tenant_id from c2_purchase_fixture);
select set_config('request.jwt.claim.sub',staff_id::text,true) from c2_purchase_fixture;
select extensions.throws_ok($q$select public.record_sellertray_supplier_payment(tenant_id,po_id,'staff','bank_transfer',10,null,null)
 from c2_purchase_fixture$q$,'42501',null,'Staff cannot use commercial expiry to gain management authority');
select set_config('request.jwt.claim.sub',actor_id::text,true) from c2_purchase_fixture;
select extensions.throws_ok($q$select public.place_sellertray_purchase_order(tenant_id,draft) from pending_purchase$q$,
 '42501',null,'Existing drafts cannot become new obligations after expiry');
select extensions.throws_ok($q$select public.receive_sellertray_purchase_order(f.tenant_id,f.po_id,'blocked-receipt',null,
 jsonb_build_array(jsonb_build_object('purchaseOrderItemId',i.id,'quantity',1)))
 from c2_purchase_fixture f join public.sellertray_purchase_order_items i on i.purchase_order_id=f.po_id$q$,
 '42501',null,'Recovery cannot post a stock receipt');
select extensions.throws_ok($q$select public.record_sellertray_supplier_payment(tenant_id,draft,'draft','bank_transfer',10,null,null)
 from pending_purchase$q$,'42501',null,'A draft is not a payable obligation');
select extensions.is((select public.cancel_sellertray_purchase_order(tenant_id,draft,'Discard unused draft')->>'status'
 from pending_purchase),'cancelled','Unposted draft can be cancelled after expiry');

create temp table payment_proof as select tenant_id,po_id,
 public.record_sellertray_supplier_payment(tenant_id,po_id,'REC-001','bank_transfer',60,now(),'Transfer evidence') result
 from c2_purchase_fixture;
select extensions.ok((select result @> '{"outstandingAmount":40,"paidAmount":60,"idempotentReplay":false}'
 from payment_proof),'Partial settlement reduces only the existing payable');
select extensions.ok((select public.record_sellertray_supplier_payment(tenant_id,po_id,'REC-001','bank_transfer',60,now(),'Transfer evidence')
 @> jsonb_build_object('idempotentReplay',true,'paymentId',result->>'paymentId') from payment_proof),'Exact retry reuses payment');
select extensions.throws_ok($q$select public.record_sellertray_supplier_payment(tenant_id,po_id,'REC-001','bank_transfer',30,now(),'Transfer evidence')
 from payment_proof$q$,'23505',null,'Changed evidence cannot reuse the same reference');
select extensions.throws_ok($q$select public.record_sellertray_supplier_payment(tenant_id,po_id,'REC-002','bank_transfer',41,null,null)
 from payment_proof$q$,'23514',null,'Overpayment remains forbidden');
select extensions.throws_ok($q$select public.cancel_sellertray_purchase_order(tenant_id,po_id,'Cancel paid order') from payment_proof$q$,
 '23514',null,'Effective payments prevent cancellation');
select extensions.ok((select public.reverse_sellertray_supplier_payment(tenant_id,(result->>'paymentId')::uuid,'Bank transfer returned')
 @> '{"outstandingAmount":100,"paidAmount":0,"idempotentReplay":false}' from payment_proof),'Reversal restores the exact balance');
select extensions.ok((select public.reverse_sellertray_supplier_payment(tenant_id,(result->>'paymentId')::uuid,'Bank transfer returned')
 @> '{"idempotentReplay":true}' from payment_proof),'Reversal replay creates no second adjustment');
select extensions.is((select public.cancel_sellertray_purchase_order(tenant_id,po_id,'Unposted order withdrawn')->>'status'
 from payment_proof),'cancelled','Reversed unposted order can be cancelled');
select extensions.ok((select (select count(*) from public.sellertray_supplier_payments where purchase_order_id=f.po_id)=1
 and (select count(*) from public.sellertray_supplier_payment_reversals where purchase_order_id=f.po_id
 and reversed_by=f.actor_id and reason='Bank transfer returned')=1
 and not exists(select from public.inventory_movements where tenant_id=f.tenant_id)
 from c2_purchase_fixture f),'One payment, one attributed reversal and no stock movement');

select * from extensions.finish();
rollback;
