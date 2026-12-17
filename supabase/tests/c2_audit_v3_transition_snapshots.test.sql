begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions,pg_catalog;
select extensions.plan(5);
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
select extensions.is((select sum(financial_impact) from audit_transitions),20::numeric,
 'Net ledger impact equals the final one-off total after reversals and retries');
select * from extensions.finish();
rollback;