begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Disposable CI-only identities, plan and Business; no hosted QA fixture seed.
create temp table price_cap_fixture(
  allowed uuid, denied uuid, scoped uuid, expired uuid, admin_denied uuid,
  admin_default uuid, outsider uuid, tenant_id uuid, plan_code text,
  effective_from timestamptz, pair jsonb, setup_id uuid
) on commit drop;
insert into price_cap_fixture
select gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
       gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
       'c2-price-ci-'||substr(gen_random_uuid()::text,1,8),
       '2098-03-01 00:00:00+00'::timestamptz,null::jsonb,null::uuid;
insert into auth.users(id,email,aud,role,created_at,updated_at)
select u.id,'c2-price-ci-'||u.id::text||'@example.invalid','authenticated','authenticated',now(),now()
from price_cap_fixture f cross join lateral unnest(array[f.allowed,f.denied,f.scoped,f.expired,f.admin_denied,f.admin_default,f.outsider]) u(id);
insert into public.platform_admins(user_id,role)
select u.id,u.role from price_cap_fixture f cross join lateral
 (values (f.allowed,'support'),(f.denied,'support'),(f.scoped,'support'),(f.expired,'support'),
         (f.admin_denied,'admin'),(f.admin_default,'admin')) u(id,role);
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'Price capability CI tenant','price-cap-'||substr(tenant_id::text,1,8),'PCT','active'
from price_cap_fixture;
insert into public.subscription_plans(code,name,billing_interval,currency,is_active)
select plan_code,'Price capability CI plan','month','NGN',true from price_cap_fixture;
insert into public.platform_admin_capability_grant_versions
(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,effective_from,effective_until,created_by_user_id,reason)
select g.actor,'admin.pricing.manage',g.scope_kind,g.tenant_id,g.enabled,g.starts,g.ends,f.admin_default,'CI-only explicit pricing authority'
from price_cap_fixture f cross join lateral
(values (f.allowed,'platform',null::uuid,true,now()-interval '1 hour',now()+interval '1 hour'),
        (f.scoped,'tenant',f.tenant_id,true,now()-interval '1 hour',now()+interval '1 hour'),
        (f.expired,'platform',null::uuid,true,now()-interval '2 days',now()-interval '1 day'),
        (f.admin_denied,'platform',null::uuid,false,now()-interval '1 hour',null::timestamptz))
g(actor,scope_kind,tenant_id,enabled,starts,ends);

select extensions.throws_ok(
 format('select public.publish_sellertray_subscription_price_pair_admin(%L,%L,1000,7.5,%L,%L,%L)',f.plan_code,'NGN',f.effective_from,'CI subscription price',u.id),
 '42501','Pricing management capability required for this action',u.label||' must not publish a global subscription price')
from price_cap_fixture f cross join lateral
(values (f.denied,'Support without explicit grant'),(f.scoped,'Tenant-scoped Support'),(f.expired,'Expired Support grant'),
        (f.admin_denied,'Explicitly denied Admin'),(f.outsider,'Nonmember'),(null::uuid,'Missing actor')) u(id,label);
select extensions.throws_ok(
 format('select public.publish_sellertray_branch_setup_price_admin(%L,5000,7.5,%L,%L,%L)','NGN',f.effective_from,'CI Branch setup price',u.id),
 '42501','Pricing management capability required for this action',u.label||' must not publish a global setup price')
from price_cap_fixture f cross join lateral
(values (f.denied,'Support without explicit grant'),(f.scoped,'Tenant-scoped Support'),(f.expired,'Expired Support grant'),
        (f.admin_denied,'Explicitly denied Admin'),(f.outsider,'Nonmember'),(null::uuid,'Missing actor')) u(id,label);

select extensions.throws_ok(
 format('select public.publish_sellertray_subscription_price_pair_admin_impl(%L,%L,1000,7.5,%L,%L,%L)',plan_code,'NGN',effective_from,'CI subscription price',outsider),
 '42501','Pricing management capability required for this action','Raw subscription implementation independently denies nonmember')
from price_cap_fixture;
select extensions.throws_ok(
 format('select public.publish_sellertray_branch_setup_price_admin_impl(%L,5000,7.5,%L,%L,null::uuid)','NGN',effective_from,'CI Branch setup price'),
 '42501','Pricing management capability required for this action','Raw setup implementation independently denies missing actor')
from price_cap_fixture;
select extensions.throws_ok(
 format('select public.publish_sellertray_subscription_price_pair_admin_impl(%L,%L,1000,7.5,%L,%L,%L)',plan_code,'NGN',effective_from,'CI subscription price',admin_denied),
 '42501','Pricing management capability required for this action','Raw subscription implementation respects explicit Admin deny')
from price_cap_fixture;

update price_cap_fixture f set pair=public.publish_sellertray_subscription_price_pair_admin(f.plan_code,'NGN',1000,7.5,f.effective_from,'CI subscription price',f.allowed),
 setup_id=public.publish_sellertray_branch_setup_price_admin('NGN',5000,7.5,f.effective_from,'CI Branch setup price',f.allowed);
select extensions.ok(
 (pair->>'monthlyGrossAmount')::numeric=1000 and (pair->>'yearlyGrossAmount')::numeric=10000
 and setup_id is not null,'Explicit platform pricing grant works without promoting Support and preserves annual ten-month pricing')
from price_cap_fixture;
select extensions.is(
 (select role from public.platform_admins where user_id=f.allowed),'support','Support role remained unchanged') from price_cap_fixture f;
select extensions.is(
 public.publish_sellertray_subscription_price_pair_admin(f.plan_code,'NGN',1000,7.5,f.effective_from,'CI subscription price',f.allowed),
 f.pair,'Exact subscription publication retry returns same governed versions')
from price_cap_fixture f;
select extensions.is(
 public.publish_sellertray_branch_setup_price_admin('NGN',5000,7.5,f.effective_from,'CI Branch setup price',f.allowed),
 f.setup_id,'Exact setup publication retry returns same governed version')
from price_cap_fixture f;
select extensions.is(
 (select count(*) from public.sellertray_commercial_price_versions p where p.plan_code=f.plan_code and p.effective_from=f.effective_from),
 2::bigint,'Subscription retry created no duplicate rows') from price_cap_fixture f;
select extensions.is(
 (select count(*) from public.sellertray_commercial_price_versions p where p.id=f.setup_id and p.price_kind='branch_setup' and p.price_scope='standard'),
 1::bigint,'Setup price remains in the existing standard compatibility authority') from price_cap_fixture f;
select extensions.ok(
 exists(select 1 from public.platform_admin_audit a where a.actor_user_id=f.allowed and a.action='sellertray_publish_subscription_price_pair')
 and exists(select 1 from public.platform_admin_audit a where a.actor_user_id=f.allowed and a.action='sellertray_publish_branch_setup_price'),
 'Existing price publication audit is preserved with actual actor')
from price_cap_fixture f;
select extensions.ok(
 (public.publish_sellertray_subscription_price_pair_admin(f.plan_code,'NGN',1200,7.5,
  f.effective_from+interval '1 day','CI default Admin compatibility',f.admin_default)->>'yearlyGrossAmount')::numeric=12000,
 'Existing Admin compatibility is preserved absent an explicit deny') from price_cap_fixture f;
select extensions.ok(
 has_function_privilege('service_role',s.signature,'EXECUTE')
 and not has_function_privilege('anon',s.signature,'EXECUTE')
 and not has_function_privilege('authenticated',s.signature,'EXECUTE'),
 s.signature||' remains service-only')
from (values
 ('public.publish_sellertray_subscription_price_pair_admin(text,text,numeric,numeric,timestamptz,text,uuid)'),
 ('public.publish_sellertray_subscription_price_pair_admin_impl(text,text,numeric,numeric,timestamptz,text,uuid)'),
 ('public.publish_sellertray_branch_setup_price_admin(text,numeric,numeric,timestamptz,text,uuid)'),
 ('public.publish_sellertray_branch_setup_price_admin_impl(text,numeric,numeric,timestamptz,text,uuid)')) s(signature);

select * from extensions.finish();
rollback;
