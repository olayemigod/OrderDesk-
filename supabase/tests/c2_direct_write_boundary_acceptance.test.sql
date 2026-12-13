begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(11);

-- The reviewed direct-write set is deliberately small. Fail on new grant
-- surfaces (including independent column grants), not just changed RLS text.
with relations as (
  select c.oid,n.nspname,c.relname
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname in ('public','sellertray_private') and c.relkind in ('r','p','v','m','f')
), actual as (
  select r.nspname,r.relname,v.role_name,
    has_table_privilege(v.role_name,r.oid,'INSERT') as insert_table,
    has_any_column_privilege(v.role_name,r.oid,'INSERT') as insert_any,
    has_table_privilege(v.role_name,r.oid,'UPDATE') as update_table,
    has_any_column_privilege(v.role_name,r.oid,'UPDATE') as update_any,
    has_table_privilege(v.role_name,r.oid,'DELETE') as delete_table,
    has_table_privilege(v.role_name,r.oid,'TRUNCATE') as truncate_table
  from relations r cross join (values ('anon'),('authenticated')) v(role_name)
), allowed(nspname,relname,role_name,insert_table,insert_any,update_table,update_any,delete_table,truncate_table) as (
  values
  ('public','merchant_conversation_reads','authenticated',true,true,true,true,true,false),
  ('public','merchant_notification_reads','authenticated',true,true,true,true,true,false),
  ('public','merchant_push_devices','authenticated',true,true,true,true,true,false),
  ('public','merchant_notifications','authenticated',false,false,false,true,false,false),
  ('public','sellertray_feedback','authenticated',false,true,false,false,false,false),
  ('public','tenant_notification_settings','authenticated',false,false,false,true,false,false)
), live as (
  select * from actual where insert_any or update_any or delete_table or truncate_table
), drift as (
  (select * from live except select * from allowed)
  union all
  (select * from allowed except select * from live)
)
select extensions.ok(not exists(select 1 from drift),'Direct client write grants match the reviewed six-lane candidate boundary');

select extensions.ok(
  not exists(
    select 1 from pg_attribute a
    where a.attrelid='public.tenant_notification_settings'::regclass
      and a.attnum>0 and not a.attisdropped
      and has_column_privilege('authenticated',a.attrelid,a.attname,'UPDATE')
      and a.attname not in ('notify_received','notify_accepted','notify_ready','notify_rejected','notify_cancelled','updated_at')
  ) and not exists(
    select 1 from unnest(array['notify_received','notify_accepted','notify_ready','notify_rejected','notify_cancelled','updated_at']) c(name)
    where not has_column_privilege('authenticated','public.tenant_notification_settings',c.name,'UPDATE')
  ), 'Notification settings retain only the existing Mobile setting fields'
);

create temp table c2_notify_fixture(tenant_id uuid not null,owner_id uuid not null,staff_id uuid not null) on commit drop;
insert into c2_notify_fixture values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());
insert into auth.users(id,email,aud,role,created_at,updated_at)
select owner_id,'c2-notify-owner-'||substr(owner_id::text,1,8)||'@example.test','authenticated','authenticated',now(),now() from c2_notify_fixture
union all
select staff_id,'c2-notify-staff-'||substr(staff_id::text,1,8)||'@example.test','authenticated','authenticated',now(),now() from c2_notify_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'Notification authority test','c2-notify-'||substr(tenant_id::text,1,8),'C2N','active' from c2_notify_fixture;
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from c2_notify_fixture);
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_id,'owner' from c2_notify_fixture
union all select tenant_id,staff_id,'staff' from c2_notify_fixture;
grant select on c2_notify_fixture to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',(select owner_id::text from c2_notify_fixture),true);
update public.tenant_notification_settings set notify_received=false
where tenant_id=(select tenant_id from c2_notify_fixture);
select extensions.is(
  (select notify_received from public.tenant_notification_settings where tenant_id=(select tenant_id from c2_notify_fixture)),
  false,'Active Owner can change notification preferences'
);
select extensions.throws_ok(
  'update public.tenant_notification_settings set tenant_id=gen_random_uuid() where tenant_id=(select tenant_id from c2_notify_fixture)',
  '42501','permission denied for table tenant_notification_settings','Owner cannot reassign notification settings to another Business'
);
select set_config('request.jwt.claim.sub',(select staff_id::text from c2_notify_fixture),true);
with changed as (
  update public.tenant_notification_settings set notify_received=true
  where tenant_id=(select tenant_id from c2_notify_fixture) returning tenant_id
)
select extensions.is((select count(*)::integer from changed),0,'Staff direct setting update affects no rows');
select extensions.is(
  (select notify_received from public.tenant_notification_settings where tenant_id=(select tenant_id from c2_notify_fixture)),
  false,'Denied Staff write preserves existing setting'
);
reset role;
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
set local role authenticated;
select set_config('request.jwt.claim.sub',(select owner_id::text from c2_notify_fixture),true);
select extensions.throws_ok(
 'update public.tenant_notification_settings set notify_received=true where tenant_id=(select tenant_id from c2_notify_fixture)',
 '42501','An entitled Branch is required for shared Business changes',
 'An active legacy subscription alone cannot unlock Mobile preference edits');
select extensions.is((select notify_received from public.tenant_notification_settings
 where tenant_id=(select tenant_id from c2_notify_fixture)),false,'Restricted update preserves notification delivery settings');
reset role;
select extensions.ok(not exists(select from unnest(array['anon','authenticated','service_role']) r(name)
 where has_function_privilege(name,'sellertray_private.guard_shared_notification_preferences()','execute')),
 'The preference guard cannot be called as a public command');
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select false$$;
update public.tenant_subscriptions set status='suspended' where tenant_id=(select tenant_id from c2_notify_fixture);
set local role authenticated;
select set_config('request.jwt.claim.sub',(select owner_id::text from c2_notify_fixture),true);
select extensions.throws_ok(
  'update public.tenant_notification_settings set notify_received=true where tenant_id=(select tenant_id from c2_notify_fixture)',
  '42501','SellerTray subscription is read-only. Renew or reactivate the business to make changes.',
  'Suspended Owner cannot bypass Business subscription notification guard'
);
reset role;
select extensions.is(
  (select notify_received from public.tenant_notification_settings where tenant_id=(select tenant_id from c2_notify_fixture)),
  false,'Denied suspended write preserves notification preference'
);
select * from extensions.finish();
rollback;
