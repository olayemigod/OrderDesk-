begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create temp table security_fixture as
select gen_random_uuid() actor, gen_random_uuid() former_member,
  gen_random_uuid() outsider, gen_random_uuid() support_user,
  gen_random_uuid() retired_tenant,gen_random_uuid() active_tenant,
  gen_random_uuid() unknown_tenant,gen_random_uuid() retirement_command;
grant select on security_fixture to authenticated,service_role;

insert into auth.users(id,email,aud,role)
select x.id,'c2-security-'||x.id||'@example.invalid','authenticated','authenticated'
from security_fixture f
cross join lateral (values(f.actor),(f.former_member),(f.outsider),(f.support_user)) x(id);
insert into public.platform_admins(user_id,role)
select actor,'admin' from security_fixture
union all select support_user,'support' from security_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select retired_tenant,'Retirement security fixture','c2-retirement-'||retired_tenant,'RSF','active' from security_fixture
union all select active_tenant,'Active security fixture','c2-active-'||active_tenant,'ASF','active' from security_fixture;
insert into public.tenant_members(tenant_id,user_id,role)
select retired_tenant,former_member,'owner' from security_fixture
union all select active_tenant,outsider,'owner' from security_fixture;

-- Run the real bounded retirement command in the disposable CI transaction.
select extensions.is(public.retire_sellertray_tenant_admin(actor,retired_tenant,
  'CI retirement status security regression',retirement_command)->>'alreadyRetired','false',
  'governed retirement command preserves the former-member evidence') from security_fixture;

select extensions.ok(not has_function_privilege('anon','public.sellertray_tenant_is_retired(uuid)','EXECUTE'),'anon cannot invoke retirement helper');
select extensions.ok(has_function_privilege('authenticated','public.sellertray_tenant_is_retired(uuid)','EXECUTE'),'authenticated signature retained');
select extensions.ok(has_function_privilege('service_role','public.sellertray_tenant_is_retired(uuid)','EXECUTE'),'trusted service signature retained');
select extensions.ok(public.sellertray_tenant_is_retired(retired_tenant),'database maintenance can identify retirement') from security_fixture;

-- Simulate the database role/subject; this is not an issued JWT or live browser test.
select set_config('request.jwt.claims',jsonb_build_object('sub',former_member,'role','authenticated','aal','aal1')::text,true) from security_fixture;
set local role authenticated;
select extensions.ok(public.sellertray_tenant_is_retired(retired_tenant),'exact removed member identifies retirement after membership deletion') from security_fixture;
select extensions.ok(not public.sellertray_tenant_is_retired(active_tenant),'former member cannot inspect unrelated active Business') from security_fixture;
select extensions.ok(not public.sellertray_tenant_is_retired(unknown_tenant),'unknown Business produces no existence signal') from security_fixture;
reset role;

select set_config('request.jwt.claims',jsonb_build_object('sub',outsider,'role','authenticated','aal','aal1')::text,true) from security_fixture;
set local role authenticated;
select extensions.ok(not public.sellertray_tenant_is_retired(retired_tenant),'unrelated authenticated owner cannot read retirement state') from security_fixture;
select extensions.ok(not public.sellertray_tenant_is_retired(active_tenant),'active member sees false for own active Business') from security_fixture;
select extensions.ok(public.sellertray_tenant_is_retired(retired_tenant)=public.sellertray_tenant_is_retired(unknown_tenant),'retired foreign Business and unknown UUID do not distinguish') from security_fixture;
reset role;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select extensions.ok(public.sellertray_tenant_is_retired(retired_tenant),'trusted service can read retirement state') from security_fixture;
select extensions.ok(not public.sellertray_tenant_is_retired(active_tenant),'trusted service sees active as false') from security_fixture;
reset role;
select set_config('request.jwt.claims','{}',true);

-- Existing Support membership never gains an implicit commercial capability.
select extensions.ok(not public.platform_admin_has_capability(support_user,'admin.order_forms.publish',null,now()),'Support publication denied initially') from security_fixture;
select extensions.ok(not public.platform_admin_has_capability(support_user,'admin.order_forms.issue',retired_tenant,now()),'Support issuance denied initially') from security_fixture;
select extensions.ok(not public.platform_admin_has_capability(support_user,'admin.merchant_ownership.transfer',active_tenant,now()),'Support ownership transfer denied initially') from security_fixture;
select extensions.ok(not public.platform_admin_has_capability(actor,'admin.complimentary.grant',null,now()),'complimentary grant stays explicit') from security_fixture;

select extensions.throws_ok(
 format('select public.publish_sellertray_order_form_template_admin(%L,%L,%L,%L,now(),%L,%L::uuid)','subscription_order','ci-denied','CI only','CI local text only','CI permission regression',support_user),
 '42501','Order Form template publication capability required','Support cannot publish without explicit authority') from security_fixture;

insert into public.platform_admin_capability_grant_versions(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,created_by_user_id,reason)
select support_user,'admin.order_forms.publish','platform',null::uuid,true,actor,'Disposable CI explicit publication capability' from security_fixture
union all select support_user,'admin.order_forms.issue','tenant',retired_tenant,false,actor,'Disposable CI issuance denial' from security_fixture
union all select support_user,'admin.merchant_ownership.transfer','tenant',active_tenant,false,actor,'Disposable CI ownership denial' from security_fixture;
select extensions.ok(public.platform_admin_has_capability(support_user,'admin.order_forms.publish',null,now()),'registered explicit publication grant resolves') from security_fixture;
select extensions.ok(not public.platform_admin_has_capability(support_user,'admin.order_forms.issue',retired_tenant,now()),'registered issuance denial resolves') from security_fixture;
select extensions.ok(not public.platform_admin_has_capability(support_user,'admin.merchant_ownership.transfer',active_tenant,now()),'registered ownership denial resolves') from security_fixture;
select extensions.ok(not public.platform_admin_has_capability(support_user,'admin.payments.reconcile',null,now()),'no unrelated reconciliation authority') from security_fixture;
select extensions.lives_ok(
 format('select public.publish_sellertray_order_form_template_admin(%L,%L,%L,%L,now(),%L,%L::uuid)','subscription_order','ci-c2-explicit-publish','CI only','Disposable CI template text only','CI local permission regression',support_user),
 'governed Order Form template publication accepts explicit capability in disposable CI') from security_fixture;
select extensions.ok(exists(
 select from public.platform_admin_audit a,security_fixture f
 where a.actor_user_id=f.support_user and a.action='sellertray_order_form_template_published'
),'governed publication records actor audit');

select * from extensions.finish();
rollback;
