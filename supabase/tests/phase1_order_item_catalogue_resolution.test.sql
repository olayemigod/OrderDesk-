begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(22);

select extensions.ok(
  to_regclass('public.order_item_catalogue_candidates') is not null,
  'unmatched order item candidate table exists'
);

select extensions.ok(
  (select relrowsecurity from pg_class where oid='public.order_item_catalogue_candidates'::regclass),
  'unmatched order item candidates keep RLS enabled'
);

select extensions.ok(
  not has_table_privilege('authenticated','public.order_item_catalogue_candidates','SELECT'),
  'raw candidate rows are not directly exposed to merchant clients'
);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.sellertray_list_order_item_catalogue_candidates(uuid,uuid)',
    'EXECUTE'
  ),
  'tenant members can read candidates through governed RPC'
);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.sellertray_match_order_item_to_catalogue(uuid,uuid,uuid,boolean)',
    'EXECUTE'
  ),
  'tenant members can match an unmatched item to catalogue'
);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.sellertray_create_catalogue_from_order_item(uuid,uuid,text,numeric,text,text,boolean)',
    'EXECUTE'
  ),
  'catalogue-create resolution is available through governed RPC'
);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.sellertray_keep_order_item_one_off(uuid,uuid,numeric,text)',
    'EXECUTE'
  ),
  'one-off resolution is available through governed RPC'
);

select extensions.ok(
  position('merchant_match' in pg_get_constraintdef((
    select oid from pg_constraint
    where conrelid='public.order_items'::regclass
      and conname='order_items_match_source_check'
  ))) > 0,
  'order item match source supports merchant resolution'
);

select extensions.ok(
  position('one_off' in pg_get_constraintdef((
    select oid from pg_constraint
    where conrelid='public.order_items'::regclass
      and conname='order_items_match_source_check'
  ))) > 0,
  'order item match source supports intentional one-off items'
);

select extensions.ok(
  exists(
    select 1 from pg_trigger
    where tgrelid='public.order_items'::regclass
      and tgname='queue_sellertray_order_item_catalogue_candidate'
      and not tgisinternal
  ),
  'unmatched order items automatically create catalogue candidates'
);

select extensions.ok(
  exists(
    select 1 from pg_trigger
    where tgrelid='public.order_items'::regclass
      and tgname='refresh_sellertray_order_review_reasons'
      and not tgisinternal
  ),
  'order review reasons refresh after item resolution'
);

select extensions.ok(
  exists(
    select 1 from pg_indexes
    where schemaname='public'
      and tablename='order_item_catalogue_candidates'
      and indexname='order_item_catalogue_candidates_order_idx'
  ),
  'candidate order/status index exists'
);

select extensions.ok(
  exists(
    select 1 from pg_indexes
    where schemaname='public'
      and tablename='order_item_catalogue_candidates'
      and indexname='order_item_catalogue_candidates_customer_idx'
  ),
  'candidate customer index exists'
);

select extensions.ok(
  position('Resolve unmatched catalogue items' in pg_get_functiondef(
    'public.guard_order_status_transition()'::regprocedure
  )) > 0,
  'server acceptance guard blocks unresolved catalogue items'
);

select extensions.ok(
  position('order_item_matched_to_catalogue' in pg_get_functiondef(
    'public.audit_sellertray_order_item_commercial_change()'::regprocedure
  )) > 0,
  'existing-product resolution is written to commercial action ledger'
);

select extensions.ok(
  position('catalogue_item_created_from_order' in pg_get_functiondef(
    'public.sellertray_create_catalogue_from_order_item(uuid,uuid,text,numeric,text,text,boolean)'::regprocedure
  )) > 0,
  'create-product resolution is written to commercial action ledger'
);

select extensions.ok(
  position('order_item_kept_one_off' in pg_get_functiondef(
    'public.audit_sellertray_order_item_commercial_change()'::regprocedure
  )) > 0,
  'one-off resolution is written to commercial action ledger'
);

do $$
declare
  v_tenant_id uuid := gen_random_uuid();
  v_customer_id uuid := gen_random_uuid();
  v_order_id uuid := gen_random_uuid();
begin
  insert into public.tenants(
    id,name,slug,merchant_code,subscription_status
  ) values (
    v_tenant_id,
    'Catalogue Candidate Test',
    'catalogue-candidate-' || substr(v_tenant_id::text,1,8),
    'CAT',
    'active'
  );

  update public.tenant_subscriptions
  set status='active',trial_ends_at=null,grace_ends_at=null
  where tenant_id=v_tenant_id;

  insert into public.customers(id,tenant_id,wa_id,display_name,phone)
  values(v_customer_id,v_tenant_id,'test-candidate-wa','Candidate Customer','+2348037654321');

  insert into public.orders(
    id,tenant_id,customer_id,status,source,parser_source,review_reasons
  ) values (
    v_order_id,v_tenant_id,v_customer_id,'needs_review','manual','manual','{}'::text[]
  );

  insert into public.order_items(
    tenant_id,order_id,catalog_item_id,item_name,original_item_name,
    quantity,unit_price,match_source,match_confidence
  ) values (
    v_tenant_id,v_order_id,null,'Unknown Sachet','unknown sachet',
    1,null,'unmatched',0
  );
end
$$;

select extensions.ok(
  exists(
    select 1
    from public.order_item_catalogue_candidates c
    join public.order_items oi on oi.id=c.order_item_id
    where oi.match_source='unmatched'
      and oi.catalog_item_id is null
      and c.status='pending'
      and c.customer_wording='unknown sachet'
  ),
  'unmatched order items enter the candidate workflow'
);

-- Test actual transitions, including a repeated transition after a reversal.
do $fixture$
declare
  item public.order_items%rowtype;
  product uuid := gen_random_uuid();
  actor uuid := gen_random_uuid();
begin
  select oi.* into strict item from public.order_items oi join public.tenants t on t.id=oi.tenant_id
    where t.slug like 'catalogue-candidate-%' and oi.item_name='Unknown Sachet';
  perform set_config('test.audit_order',item.order_id::text,true);
  perform set_config('test.audit_actor',actor::text,true);
  insert into auth.users(id,email) values(actor,actor::text||'@example.invalid');
  insert into public.tenant_members(tenant_id,user_id,role) values(item.tenant_id,actor,'owner');
  insert into public.catalog_items(id,tenant_id,name,price_ngn) values(product,item.tenant_id,'Sachet',25);
  perform set_config('sellertray.audit_actor_user_id',actor::text,true);
  perform set_config('request.jwt.claim.sub',actor::text,true);
  for i in 1..2 loop
    update public.order_items set catalog_item_id=product,item_name='Sachet',unit_price=25,
      match_source='merchant_match',match_confidence=1 where id=item.id;
    update public.order_items set unit_price=25,match_source='merchant_match' where id=item.id;
    update public.order_items set catalog_item_id=null,match_source='one_off',unit_price=20 where id=item.id;
  end loop;
end $fixture$;
create temp view audit_transitions as select * from public.commercial_action_ledger
 where target_order_id=current_setting('test.audit_order')::uuid and metadata->>'event_kind'='item_transition';
select extensions.is((select count(*) from audit_transitions),4::bigint,'No-op updates add no transition');
select extensions.is((select count(distinct action_key) from audit_transitions where action_type='order_item_matched_to_catalogue'),2::bigint,'Repeated matches retain separate events');
select extensions.is((select count(*) from audit_transitions where action_type='order_item_kept_one_off' and financial_impact=-5 and before_state->>'match_source'='merchant_match' and after_state->>'match_source'='one_off'),2::bigint,'One-off events retain financial impact and both snapshots');
select extensions.is((select count(*) from audit_transitions where actor_user_id=current_setting('test.audit_actor')::uuid and metadata->>'actor_role'='owner'),4::bigint,'Every transition retains the actor');
select * from extensions.finish();
rollback;