begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(52);

create temp table sellertray_whatsapp_branch_fixture (
  tenant_id uuid not null,
  owner_user_id uuid not null,
  staff_user_id uuid not null,
  customer_id uuid not null,
  default_branch_id uuid,
  second_branch_id uuid,
  first_message_id uuid not null,
  second_message_id uuid not null,
  whatsapp_order_id uuid,
  wrong_branch_order_rejected boolean not null default false,
  staff_route_rejected boolean not null default false,
  staff_second_branch_unread_rejected boolean not null default false
) on commit drop;

insert into sellertray_whatsapp_branch_fixture(
  tenant_id,owner_user_id,staff_user_id,customer_id,first_message_id,second_message_id
)
values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid());

insert into auth.users(id,email,aud,role,created_at,updated_at)
select owner_user_id,'wa-branch-owner-'||substr(owner_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from sellertray_whatsapp_branch_fixture
union all
select staff_user_id,'wa-branch-staff-'||substr(staff_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from sellertray_whatsapp_branch_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'SellerTray WhatsApp Branch Test','sellertray-wa-branch-'||substr(tenant_id::text,1,8),'WBT','active'
from sellertray_whatsapp_branch_fixture;

update public.tenant_subscriptions
set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from sellertray_whatsapp_branch_fixture);

insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner' from sellertray_whatsapp_branch_fixture
union all
select tenant_id,staff_user_id,'staff' from sellertray_whatsapp_branch_fixture;

update sellertray_whatsapp_branch_fixture f
set default_branch_id=b.id
from public.branches b
where b.tenant_id=f.tenant_id and b.is_default=true;

insert into public.branches(tenant_id,code,name,is_default,is_active)
select tenant_id,'WHATSAPP','WhatsApp Branch',false,true
from sellertray_whatsapp_branch_fixture;

update sellertray_whatsapp_branch_fixture f
set second_branch_id=b.id
from public.branches b
where b.tenant_id=f.tenant_id and b.code='WHATSAPP';

insert into public.customers(id,tenant_id,wa_id,display_name,phone)
select customer_id,tenant_id,'2348000000001','WhatsApp Branch Customer','2348000000001'
from sellertray_whatsapp_branch_fixture;

insert into public.tenant_whatsapp_connections(
  tenant_id,phone_number_id,connection_status,onboarding_method,credential_mode,
  webhook_subscription_status,connected_at,last_verified_at
)
select tenant_id,'100000000000001','connected','manual','platform_system_user','subscribed',now(),now()
from sellertray_whatsapp_branch_fixture;

select extensions.is(
  (
    select c.branch_id
    from public.tenant_whatsapp_connections c
    where c.tenant_id=(select tenant_id from sellertray_whatsapp_branch_fixture)
  ),
  (select default_branch_id from sellertray_whatsapp_branch_fixture),
  'legacy WhatsApp connection creation defaults to the active Main Branch'
);

select set_config(
  'request.jwt.claim.sub',
  (select owner_user_id::text from sellertray_whatsapp_branch_fixture),
  true
);

select public.set_sellertray_whatsapp_branch(
  (select tenant_id from sellertray_whatsapp_branch_fixture),
  (select second_branch_id from sellertray_whatsapp_branch_fixture)
);

select extensions.is(
  (
    select c.branch_id
    from public.tenant_whatsapp_connections c
    where c.tenant_id=(select tenant_id from sellertray_whatsapp_branch_fixture)
  ),
  (select second_branch_id from sellertray_whatsapp_branch_fixture),
  'Owner can explicitly route future WhatsApp traffic to another active Branch'
);

insert into public.inbound_messages(
  id,tenant_id,customer_id,provider_message_id,message_type,text_body,raw_payload,received_at
)
select first_message_id,tenant_id,customer_id,'wamid.branch.first','text','first branch message','{}'::jsonb,now()-interval '2 minutes'
from sellertray_whatsapp_branch_fixture;

select extensions.is(
  (
    select im.branch_id
    from public.inbound_messages im
    where im.id=(select first_message_id from sellertray_whatsapp_branch_fixture)
  ),
  (select second_branch_id from sellertray_whatsapp_branch_fixture),
  'new inbound message inherits the connection receiving Branch'
);

update sellertray_whatsapp_branch_fixture
set whatsapp_order_id=public.create_sellertray_whatsapp_order_atomic(
  tenant_id,
  customer_id,
  first_message_id,
  null,
  1,
  'fallback',
  'branch-routing-test',
  '{}'::text[],
  'NGN',
  '[]'::jsonb
);

select extensions.is(
  (
    select o.branch_id
    from public.orders o
    where o.id=(select whatsapp_order_id from sellertray_whatsapp_branch_fixture)
  ),
  (select second_branch_id from sellertray_whatsapp_branch_fixture),
  'shared WhatsApp order inherits its immutable source-message Branch'
);

do $$
begin
  begin
    insert into public.orders(
      tenant_id,customer_id,source_message_id,status,source,currency,branch_id
    )
    select tenant_id,customer_id,first_message_id,'needs_review','whatsapp','NGN',default_branch_id
    from sellertray_whatsapp_branch_fixture;
  exception when sqlstate '23514' then
    update sellertray_whatsapp_branch_fixture set wrong_branch_order_rejected=true;
  end;
end
$$;

select extensions.ok(
  (select wrong_branch_order_rejected from sellertray_whatsapp_branch_fixture),
  'WhatsApp order cannot be assigned to a Branch different from its source message'
);

select public.set_sellertray_whatsapp_branch(
  (select tenant_id from sellertray_whatsapp_branch_fixture),
  (select default_branch_id from sellertray_whatsapp_branch_fixture)
);

insert into public.inbound_messages(
  id,tenant_id,customer_id,provider_message_id,message_type,text_body,raw_payload,received_at
)
select second_message_id,tenant_id,customer_id,'wamid.branch.second','text','second branch message','{}'::jsonb,now()-interval '1 minute'
from sellertray_whatsapp_branch_fixture;

select extensions.is(
  (
    select im.branch_id
    from public.inbound_messages im
    where im.id=(select second_message_id from sellertray_whatsapp_branch_fixture)
  ),
  (select default_branch_id from sellertray_whatsapp_branch_fixture),
  'later inbound message follows the updated receiving Branch'
);

select extensions.is(
  (
    select im.branch_id
    from public.inbound_messages im
    where im.id=(select first_message_id from sellertray_whatsapp_branch_fixture)
  ),
  (select second_branch_id from sellertray_whatsapp_branch_fixture),
  'changing the route does not rewrite historical message Branch'
);

select extensions.is(
  (
    select unread_count
    from public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture),
      (select second_branch_id from sellertray_whatsapp_branch_fixture)
    )
    where customer_id=(select customer_id from sellertray_whatsapp_branch_fixture)
  ),
  1::bigint,
  'second Branch has its own unread count for the customer'
);

select extensions.is(
  (
    select unread_count
    from public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture),
      (select default_branch_id from sellertray_whatsapp_branch_fixture)
    )
    where customer_id=(select customer_id from sellertray_whatsapp_branch_fixture)
  ),
  1::bigint,
  'Main Branch independently has the same customer unread once'
);

select public.sellertray_mark_conversation_read(
  (select tenant_id from sellertray_whatsapp_branch_fixture),
  (select second_branch_id from sellertray_whatsapp_branch_fixture),
  (select customer_id from sellertray_whatsapp_branch_fixture),
  now()
);

select extensions.is(
  (
    select unread_count
    from public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture),
      (select second_branch_id from sellertray_whatsapp_branch_fixture)
    )
    where customer_id=(select customer_id from sellertray_whatsapp_branch_fixture)
  ),
  0::bigint,
  'reading the customer in one Branch clears only that Branch unread state'
);

select extensions.is(
  (
    select unread_count
    from public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture),
      (select default_branch_id from sellertray_whatsapp_branch_fixture)
    )
    where customer_id=(select customer_id from sellertray_whatsapp_branch_fixture)
  ),
  1::bigint,
  'reading the customer in another Branch does not clear Main Branch unread state'
);

select extensions.is(
  (
    select unread_count
    from public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture)
    )
    where customer_id=(select customer_id from sellertray_whatsapp_branch_fixture)
  ),
  1::bigint,
  'legacy tenant-wide unread API remains compatible and aggregates accessible Branches'
);

select public.sellertray_mark_conversation_read(
  (select tenant_id from sellertray_whatsapp_branch_fixture),
  (select customer_id from sellertray_whatsapp_branch_fixture),
  now()
);

select extensions.is(
  (
    select unread_count
    from public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture)
    )
    where customer_id=(select customer_id from sellertray_whatsapp_branch_fixture)
  ),
  0::bigint,
  'legacy mark-read API updates each accessible Branch cursor safely'
);

select set_config(
  'request.jwt.claim.sub',
  (select staff_user_id::text from sellertray_whatsapp_branch_fixture),
  true
);

select extensions.ok(
  public.sellertray_user_can_access_branch(
    (select tenant_id from sellertray_whatsapp_branch_fixture),
    (select default_branch_id from sellertray_whatsapp_branch_fixture),
    (select staff_user_id from sellertray_whatsapp_branch_fixture)
  ),
  'Staff with no explicit assignment retains default Branch access'
);

select extensions.ok(
  not public.sellertray_user_can_access_branch(
    (select tenant_id from sellertray_whatsapp_branch_fixture),
    (select second_branch_id from sellertray_whatsapp_branch_fixture),
    (select staff_user_id from sellertray_whatsapp_branch_fixture)
  ),
  'Staff cannot access another Branch by business membership alone'
);

do $$
begin
  begin
    perform public.sellertray_conversation_unread_counts(
      (select tenant_id from sellertray_whatsapp_branch_fixture),
      (select second_branch_id from sellertray_whatsapp_branch_fixture)
    );
  exception when sqlstate '42501' then
    update sellertray_whatsapp_branch_fixture set staff_second_branch_unread_rejected=true;
  end;
end
$$;

select extensions.ok(
  (select staff_second_branch_unread_rejected from sellertray_whatsapp_branch_fixture),
  'branch-specific unread API fails closed outside Staff Branch access'
);

do $$
begin
  begin
    perform public.set_sellertray_whatsapp_branch(
      (select tenant_id from sellertray_whatsapp_branch_fixture),
      (select second_branch_id from sellertray_whatsapp_branch_fixture)
    );
  exception when sqlstate '42501' then
    update sellertray_whatsapp_branch_fixture set staff_route_rejected=true;
  end;
end
$$;

select extensions.ok(
  (select staff_route_rejected from sellertray_whatsapp_branch_fixture),
  'Staff cannot change the business WhatsApp receiving Branch'
);

insert into public.branch_user_access(tenant_id,branch_id,user_id,can_operate)
select tenant_id,second_branch_id,staff_user_id,true
from sellertray_whatsapp_branch_fixture;

select extensions.ok(
  public.sellertray_user_can_access_branch(
    (select tenant_id from sellertray_whatsapp_branch_fixture),
    (select second_branch_id from sellertray_whatsapp_branch_fixture),
    (select staff_user_id from sellertray_whatsapp_branch_fixture)
  ),
  'explicit Staff Branch assignment grants access to routed WhatsApp work'
);

select extensions.ok(
  not public.sellertray_user_can_access_branch(
    (select tenant_id from sellertray_whatsapp_branch_fixture),
    (select default_branch_id from sellertray_whatsapp_branch_fixture),
    (select staff_user_id from sellertray_whatsapp_branch_fixture)
  ),
  'explicit Staff assignment removes implicit default-Branch fallback'
);

-- Route has moved to Main; the first message must still resolve its original Branch.
select extensions.ok((select x->>'branchId'=f.second_branch_id::text and x->>'accessMode'='full'
  and x->>'runtimeCutoverActive'='false' from sellertray_whatsapp_branch_fixture f cross join lateral
  (select public.get_sellertray_whatsapp_order_access_internal(f.tenant_id,f.customer_id,f.first_message_id) x) q),
  'Preflight uses stored receiving Branch, not the current connection route');
select extensions.throws_ok((select format('select public.get_sellertray_whatsapp_order_access_internal(%L,%L,%L)',tenant_id,gen_random_uuid(),first_message_id)
 from sellertray_whatsapp_branch_fixture),'23503','Source message does not belong to this customer/business','Wrong customer cannot inspect message access');
select extensions.ok(not has_function_privilege('authenticated','public.get_sellertray_whatsapp_order_access_internal(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.get_sellertray_whatsapp_order_access_internal(uuid,uuid,uuid)','EXECUTE')
 and has_function_privilege('service_role','public.get_sellertray_whatsapp_order_access_internal(uuid,uuid,uuid)','EXECUTE'),
 'Message access lookup is service only');
select extensions.ok((select public.sellertray_current_branch_commercial_access_internal(tenant_id,second_branch_id)
 and not public.sellertray_current_branch_commercial_access_internal(tenant_id,gen_random_uuid())
 from sellertray_whatsapp_branch_fixture),'Commercial Branch access cannot manufacture an unavailable Branch');
-- Real delivery state transitions in the rollback fixture. The receiving
-- route is Main, while the first order still belongs to the second Branch.
select set_config('request.jwt.claim.sub',(select owner_user_id::text from sellertray_whatsapp_branch_fixture),true);
select set_config('request.jwt.claim.role','service_role',true);
insert into public.merchant_operational_policies(tenant_id,payment_gate)
select tenant_id,'none' from sellertray_whatsapp_branch_fixture
on conflict(tenant_id) do update set payment_gate='none';

create temp table qa_wa_delivery_orders(label text primary key,order_id uuid not null,branch_id uuid not null);
insert into qa_wa_delivery_orders
select 'one',gen_random_uuid(),second_branch_id from sellertray_whatsapp_branch_fixture
union all select 'two',gen_random_uuid(),default_branch_id from sellertray_whatsapp_branch_fixture;

insert into public.orders(id,tenant_id,branch_id,customer_id,status,source,customer_note,parser_source,review_reasons,currency,total_amount)
select q.order_id,f.tenant_id,q.branch_id,f.customer_id,'needs_review','manual','Synthetic delivery fixture','manual','{}'::text[],'NGN',2500
from qa_wa_delivery_orders q cross join sellertray_whatsapp_branch_fixture f;
insert into public.order_items(tenant_id,order_id,item_name,original_item_name,quantity,unit_price,match_source,match_confidence)
select f.tenant_id,q.order_id,'Delivery test item','Delivery test item',1,2500,'manual',1
from qa_wa_delivery_orders q cross join sellertray_whatsapp_branch_fixture f;

update public.orders set status='accepted' where id in (select order_id from qa_wa_delivery_orders);
update public.orders set status='processing' where id in (select order_id from qa_wa_delivery_orders);
update public.orders set status='ready' where id in (select order_id from qa_wa_delivery_orders);
select public.apply_sellertray_order_fulfillment(f.tenant_id,q.order_id,f.owner_user_id,'start_delivery','merchant_delivery',null,null,null)
from qa_wa_delivery_orders q cross join sellertray_whatsapp_branch_fixture f;

create temp table qa_wa_delivery_messages(label text primary key,message_id uuid not null);
insert into qa_wa_delivery_messages select label,gen_random_uuid() from unnest(array['branch_denied','ambiguous','unknown','payment','success','restricted']) label;
insert into public.inbound_messages(id,tenant_id,customer_id,provider_message_id,message_type,text_body,raw_payload,received_at)
select m.message_id,f.tenant_id,f.customer_id,'wamid.delivery.'||m.message_id::text,'text','Received','{}'::jsonb,now()
from qa_wa_delivery_messages m cross join sellertray_whatsapp_branch_fixture f;

select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,null)->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m where m.label='ambiguous'),
 'ambiguous','Unreferenced confirmation cannot pick one of two deliveries');
select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,'WBT/999999999')->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m where m.label='unknown'),
 'not_found','Unknown explicit reference cannot fall back to another delivery');
update public.merchant_operational_policies set payment_gate='before_fulfillment'
where tenant_id=(select tenant_id from sellertray_whatsapp_branch_fixture);
select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,o.public_order_id)->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m cross join qa_wa_delivery_orders q
 join public.orders o on o.id=q.order_id where q.label='one' and m.label='payment'),
 'payment_required','Actual customer completion cannot bypass required payment');
update public.merchant_operational_policies set payment_gate='none'
where tenant_id=(select tenant_id from sellertray_whatsapp_branch_fixture);
select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,o.public_order_id)->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m cross join qa_wa_delivery_orders q
 join public.orders o on o.id=q.order_id where q.label='one' and m.label='success'),
 'applied','Explicit reference completes exactly the authorized delivery');
select extensions.ok((select o.status='completed' and o.fulfillment_status='delivered'
 and o.fulfillment_confirmed_by='customer_whatsapp' and o.customer_confirmation_message_id=m.message_id
 and o.branch_id=q.branch_id and o.payment_status='unpaid'
 from qa_wa_delivery_orders q join public.orders o on o.id=q.order_id cross join qa_wa_delivery_messages m
 where q.label='one' and m.label='success'),
 'Original fulfilling Branch, confirmation provenance and actual unpaid state are preserved');
select extensions.ok((select (public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,o.public_order_id)->>'replayed')::boolean
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m cross join qa_wa_delivery_orders q
 join public.orders o on o.id=q.order_id where q.label='one' and m.label='success'),
 'Same completed confirmation message replays rather than changing another delivery');
select extensions.ok((select count(*)=1 from public.commercial_action_ledger l join qa_wa_delivery_messages m on m.message_id=l.source_inbound_message_id
 where m.label='success' and l.action_type='delivery_confirmation' and l.action_status='applied'),
 'Applied delivery and single audit evidence survive replay');
select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,null)->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m where m.label='ambiguous'),
 'ambiguous','Previously ambiguous message cannot retarget the one remaining delivery on retry');

create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
select extensions.ok((select public.get_sellertray_whatsapp_order_access_internal(tenant_id,customer_id,second_message_id)
 @> '{"accessMode":"read_only","reasonCode":"branch_access_restricted"}' from sellertray_whatsapp_branch_fixture),
 'An active Business cannot grant WhatsApp selling to an uncovered Branch');
select extensions.throws_ok((select format('select public.create_sellertray_whatsapp_order_atomic(%L,%L,%L,null,1,%L,%L,%L::text[],%L,%L::jsonb)',
 tenant_id,customer_id,second_message_id,'native_catalog','branch-routing-test','{}','NGN','[]') from sellertray_whatsapp_branch_fixture),
 '42501','WhatsApp receiving Branch is restricted','Native catalogue submission checks Branch independently');
select extensions.is((select public.create_sellertray_whatsapp_order_atomic(tenant_id,customer_id,first_message_id,null,1,'fallback','branch-routing-test','{}','NGN','[]')
 from sellertray_whatsapp_branch_fixture),(select whatsapp_order_id from sellertray_whatsapp_branch_fixture),'Previously accepted message retains its order identity');
select extensions.ok((select not public.sellertray_user_can_manage_order_operation(f.tenant_id,q.order_id,f.owner_user_id)
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_orders q where q.label='two'),
 'Order management requires independent coverage for the stored Branch');
select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,o.public_order_id)->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m cross join qa_wa_delivery_orders q
 join public.orders o on o.id=q.order_id where q.label='two' and m.label='branch_denied'),
 'access_restricted','Uncovered Branch cannot finish delivery under an active Business');
select extensions.ok((select o.status='ready' and o.fulfillment_status='out_for_delivery'
 from qa_wa_delivery_orders q join public.orders o on o.id=q.order_id where q.label='two'),
 'Denied delivery leaves the original order outstanding');
select extensions.ok((select (public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,o.public_order_id)->>'replayed')::boolean
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m cross join qa_wa_delivery_orders q
 join public.orders o on o.id=q.order_id where q.label='one' and m.label='success'),
 'Existing delivery evidence can still be acknowledged after losing coverage');
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select false$$;
update public.tenant_subscriptions s set status='suspended' from sellertray_whatsapp_branch_fixture f where s.tenant_id=f.tenant_id;
select extensions.is((select public.confirm_sellertray_whatsapp_delivery_internal(f.tenant_id,f.customer_id,m.message_id,o.public_order_id)->>'outcome'
 from sellertray_whatsapp_branch_fixture f cross join qa_wa_delivery_messages m cross join qa_wa_delivery_orders q
 join public.orders o on o.id=q.order_id where q.label='two' and m.label='restricted'),
 'access_restricted','Restricted Branch retains confirmation request without completing the remaining delivery');
select extensions.ok((select x->>'accessMode'='read_only' and x->>'reasonCode'='business_access_restricted'
 from sellertray_whatsapp_branch_fixture f cross join lateral
 (select public.get_sellertray_whatsapp_order_access_internal(f.tenant_id,f.customer_id,f.second_message_id) x) q),
 'Restricted Business cannot create new WhatsApp orders');
select extensions.throws_ok((select format('select public.create_sellertray_whatsapp_order_atomic(%L,%L,%L,null,1,%L,%L,%L::text[],%L,%L::jsonb)',
 tenant_id,customer_id,second_message_id,'native_catalog','branch-routing-test','{}','NGN','[]') from sellertray_whatsapp_branch_fixture),
 '42501','WhatsApp receiving Branch is restricted','Atomic native order independently rejects new order after subscription restriction');
select extensions.is((select public.create_sellertray_whatsapp_order_atomic(tenant_id,customer_id,first_message_id,null,1,'fallback','branch-routing-test','{}','NGN','[]')
 from sellertray_whatsapp_branch_fixture),(select whatsapp_order_id from sellertray_whatsapp_branch_fixture),'Existing exact message replay preserves original order after restriction');

update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
 where tenant_id=(select tenant_id from sellertray_whatsapp_branch_fixture);
select public.set_sellertray_whatsapp_branch(tenant_id,second_branch_id) from sellertray_whatsapp_branch_fixture;
-- Capture an enquiry while the non-default Branch still owns incoming traffic.
create temp table enquiry_scope as select gen_random_uuid() message_id,gen_random_uuid() enquiry_id,gen_random_uuid() product_id;
insert into public.inbound_messages(id,tenant_id,customer_id,provider_message_id,message_type,text_body,raw_payload,received_at)
 select e.message_id,f.tenant_id,f.customer_id,'wamid.branch.enquiry','text','Product price','{}'::jsonb,now()
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e;
select public.set_sellertray_whatsapp_branch(tenant_id,default_branch_id) from sellertray_whatsapp_branch_fixture;
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
 select e.product_id,f.tenant_id,'Enquiry item','ENQ-01',100,true,'Each',false
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e;
insert into public.customer_enquiries(id,tenant_id,customer_id,source_inbound_message_id,enquiry_type,original_text,normalized_text,matched_catalog_item_id)
 select e.enquiry_id,f.tenant_id,f.customer_id,e.message_id,'price','Product price','product price',e.product_id
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e;
select extensions.throws_ok($q$select public.create_sellertray_enquiry_order_atomic(f.tenant_id,e.enquiry_id,1)
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e$q$,
 '42501','Active Branch access required for manual orders','Missing source Branch coverage prevents conversion');
select extensions.ok((select status='open' and converted_order_id is null from public.customer_enquiries
 where id=(select enquiry_id from enquiry_scope)),'Denied conversion leaves the enquiry recoverable');

select extensions.throws_ok($q$select public.upsert_sellertray_whatsapp_catalog_settings(tenant_id,owner_user_id,'C2-TEST')
 from sellertray_whatsapp_branch_fixture$q$,'42501','An entitled Branch is required for shared Business changes','Catalogue setup requires coverage');
select extensions.throws_ok($q$select public.set_sellertray_whatsapp_catalog_item_mapping(f.tenant_id,f.owner_user_id,e.product_id,'C2-TEST','ITEM-1','meta_import')
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e$q$,'42501',null,'Imported catalogue mapping needs coverage');
select extensions.throws_ok($q$select public.clear_sellertray_whatsapp_catalog_item_mapping(f.tenant_id,f.owner_user_id,e.product_id)
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e$q$,'42501',null,'Clearing a mapping requires the same coverage');
create temp table qa_capture as select gen_random_uuid() media_id,gen_random_uuid() candidate_id;
insert into public.inbound_message_media(id,tenant_id,inbound_message_id,customer_id,media_type,provider_media_id)
 select c.media_id,f.tenant_id,e.message_id,f.customer_id,'image',c.media_id::text
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e cross join qa_capture c;
insert into public.catalogue_capture_candidates(id,tenant_id,inbound_message_id,source_media_id,customer_id,created_by)
 select c.candidate_id,f.tenant_id,e.message_id,c.media_id,f.customer_id,f.owner_user_id
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e cross join qa_capture c;
select extensions.throws_ok($q$select public.finalize_sellertray_catalogue_candidate_conversion(tenant_id,candidate_id,owner_user_id,
 'Candidate product','C-01',null,100,null,null,null) from sellertray_whatsapp_branch_fixture cross join qa_capture$q$,
 '42501',null,'Chat capture cannot create a product without an entitled Branch');
select extensions.throws_ok($q$select public.reject_sellertray_catalogue_candidate(tenant_id,candidate_id,owner_user_id,'Review')
 from sellertray_whatsapp_branch_fixture cross join qa_capture$q$,'42501',null,'Catalogue rejection is also a management write');
select extensions.is((select status from public.catalogue_capture_candidates where id=(select candidate_id from qa_capture)),
 'pending','Restricted review leaves the captured item pending');
select extensions.ok(not has_function_privilege('authenticated','public.check_sellertray_catalogue_service_internal(uuid,uuid,boolean)','execute')
 and not has_function_privilege('anon','public.check_sellertray_catalogue_service_internal(uuid,uuid,boolean)','execute'),
 'Catalogue service check is unavailable to public client roles');

-- Isolate routing from entitlement resolution. Only the original receiving
-- Branch is eligible, while the new default route remains restricted.
create or replace function sellertray_private.finance_branch_cutoff(p_tenant uuid,p_branch uuid)
 returns timestamptz language sql stable security invoker set search_path='' as $route$
 select 'infinity'::timestamptz from pg_temp.sellertray_whatsapp_branch_fixture
 where tenant_id=p_tenant and second_branch_id=p_branch;
$route$;
select public.create_sellertray_enquiry_order_atomic(f.tenant_id,e.enquiry_id,1)
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e;
select extensions.ok((select o.branch_id=f.second_branch_id and o.source_message_id=e.message_id
 from sellertray_whatsapp_branch_fixture f cross join enquiry_scope e
 join public.customer_enquiries q on q.id=e.enquiry_id join public.orders o on o.id=q.converted_order_id),
 'Eligible conversion follows the immutable message instead of the changed route');

select * from extensions.finish();
rollback;
