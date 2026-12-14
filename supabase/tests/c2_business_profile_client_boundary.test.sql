begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(12);

select extensions.ok(
  not has_any_column_privilege('anon','public.tenants','UPDATE')
  and not has_any_column_privilege('authenticated','public.tenants','UPDATE')
  and not has_table_privilege('authenticated','public.tenants','UPDATE'),
  'Client roles cannot bypass governed Business profile mutations'
);
select extensions.ok(
  has_function_privilege('authenticated','public.save_sellertray_business_profile(uuid,text,text,text,text,text,text,text)','EXECUTE')
  and has_table_privilege('service_role','public.tenants','UPDATE'),
  'Governed profile command and trusted service updates remain available'
);
create temp table c2_profile_fixture(tenant_id uuid not null,owner_id uuid not null,staff_id uuid not null) on commit drop;
insert into c2_profile_fixture values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());
insert into auth.users(id,email,aud,role,created_at,updated_at)
select owner_id,'c2-profile-owner-'||substr(owner_id::text,1,8)||'@example.test','authenticated','authenticated',now(),now() from c2_profile_fixture
union all
select staff_id,'c2-profile-staff-'||substr(staff_id::text,1,8)||'@example.test','authenticated','authenticated',now(),now() from c2_profile_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'Profile test','c2-profile-'||substr(tenant_id::text,1,8),'C2F','active' from c2_profile_fixture;
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from c2_profile_fixture);
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_id,'owner' from c2_profile_fixture
union all select tenant_id,staff_id,'staff' from c2_profile_fixture;
-- The same actor is Staff in the first Business and Manager in the second.
alter table c2_profile_fixture add column second_id uuid not null default gen_random_uuid();
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select second_id,'Second profile','c2-second-'||substr(second_id::text,1,8),'C2G','active' from c2_profile_fixture;
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select second_id from c2_profile_fixture);
insert into public.tenant_members(tenant_id,user_id,role)
select second_id,staff_id,'manager' from c2_profile_fixture;
grant select on c2_profile_fixture to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',(select owner_id::text from c2_profile_fixture),true);
select extensions.throws_ok(
  (select format('update public.tenants set name=%L where id=%L','Direct bypass',tenant_id) from c2_profile_fixture),
  '42501','permission denied for table tenants','Owner cannot directly update profile outside command'
);
select extensions.is(
  (select public.save_sellertray_business_profile(tenant_id,'Governed profile',null,null,null,null,'NGN','Africa/Lagos')->>'name' from c2_profile_fixture),
  'Governed profile','Active Owner can save via governed profile command'
);
-- Build 49 sends all seven columns in a single request. Even a valid Owner
-- cannot use that client against the restricted schema.
select extensions.throws_ok(
  (select format($legacy$update public.tenants set name='Old client',business_email=null,
    business_phone=null,business_type=null,logo_url=null,currency='NGN',timezone='Africa/Lagos'
    where id=%L$legacy$,tenant_id) from c2_profile_fixture),
  '42501','permission denied for table tenants','Build 49 profile write is incompatible with restrictive grants'
);
select extensions.throws_ok(
  (select format('select public.save_sellertray_business_profile(%L,%L,null,null,null,null,%L,%L)',second_id,'Wrong Business','NGN','Africa/Lagos') from c2_profile_fixture),
  '42501',null,'Owner authority does not extend to a second Business'
);
select set_config('request.jwt.claim.sub',(select staff_id::text from c2_profile_fixture),true);
select extensions.throws_ok(
  (select format('select public.save_sellertray_business_profile(%L,%L,null,null,null,null,%L,%L)',tenant_id,'Staff bypass','NGN','Africa/Lagos') from c2_profile_fixture),
  '42501','Only business Owners and Managers can update business settings','Staff cannot update via governed command'
);
select extensions.is(
  (select public.save_sellertray_business_profile(
    p_tenant_id => second_id, p_name => 'Manager edit', p_business_email => 'fixture@example.test',
    p_business_phone => null, p_business_type => 'Retail', p_logo_url => null,
    p_currency => 'NGN', p_timezone => 'Africa/Lagos'
  )->>'name' from c2_profile_fixture),
  'Manager edit','Manager may save the second Business with Mobile named arguments'
);
reset role;
select extensions.is(
  (select t.name from public.tenants t join c2_profile_fixture f on f.second_id=t.id),
  'Manager edit','Named profile save persists in the intended Business'
);
update public.tenant_subscriptions set status='suspended' where tenant_id=(select tenant_id from c2_profile_fixture);
set local role authenticated;
select set_config('request.jwt.claim.sub',(select owner_id::text from c2_profile_fixture),true);
select extensions.throws_ok(
  (select format('select public.save_sellertray_business_profile(%L,%L,null,null,null,null,%L,%L)',tenant_id,'Suspended bypass','NGN','Africa/Lagos') from c2_profile_fixture),
  '42501','SellerTray subscription is read-only','Suspended Owner cannot write via governed command'
);
select extensions.throws_ok(
  (select format('update public.tenants set name=%L where id=%L','Suspended direct bypass',tenant_id) from c2_profile_fixture),
  '42501','permission denied for table tenants','Suspended Owner cannot write directly'
);
reset role;
select extensions.is(
  (select t.name from public.tenants t join c2_profile_fixture f on f.tenant_id=t.id),
  'Governed profile','Denied writes preserve Business profile'
);
select * from extensions.finish();
rollback;
