begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(178);

select extensions.ok(has_function_privilege('authenticated','public.resolve_sellertray_branch_entitlement(uuid,uuid,timestamptz)','EXECUTE'),'Authenticated surfaces can consume the shared governed Branch entitlement read model');
select extensions.ok(has_function_privilege('authenticated','public.sellertray_branch_plan_allows_feature(uuid,uuid,text,timestamptz)','EXECUTE'),'Feature entitlement wrapper is available through the shared Branch resolver');
select extensions.ok(has_function_privilege('authenticated','public.sellertray_branch_plan_allows_capability(uuid,uuid,text,timestamptz)','EXECUTE'),'Capability entitlement wrapper is available through the shared Branch resolver');
select extensions.ok(has_function_privilege('authenticated','public.get_sellertray_business_branch_subscription_summary(uuid,timestamptz)','EXECUTE'),'Business Branch-subscription summary is exposed as a governed read model');

create temp table c2_branch_resolver_fixture(
  tenant_id uuid not null,
  actor_user_id uuid not null,
  plan_a_id uuid not null,
  plan_a_version_id uuid not null,
  plan_b_id uuid not null,
  plan_b_version_id uuid not null,
  addon_definition_id uuid not null,
  addon_version_id uuid not null,
  branch_a_id uuid,
  branch_b_id uuid,
  branch_d_id uuid,
  subscription_a_id uuid,
  subscription_b_id uuid,
  a_oct15 jsonb,
  a_inactive jsonb,
  a_suspended jsonb,
  b_sep25 jsonb,
  b_oct05 jsonb,
  b_oct15 jsonb,
  b_oct17 jsonb,
  d_oct15 jsonb,
  summary_oct15 jsonb
) on commit drop;

insert into c2_branch_resolver_fixture(
  tenant_id,actor_user_id,plan_a_id,plan_a_version_id,plan_b_id,plan_b_version_id,addon_definition_id,addon_version_id
)
values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid());

insert into auth.users(id,email,aud,role,created_at,updated_at)
select actor_user_id,'c2-branch-resolver-'||substr(actor_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from c2_branch_resolver_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'C2 Branch Resolver Test','c2-branch-resolver-'||substr(tenant_id::text,1,8),'C2R','active'
from c2_branch_resolver_fixture;

insert into public.tenant_subscriptions(
  tenant_id,plan_code,status,current_period_start,current_period_end,cancel_at_period_end
)
select tenant_id,'business','active','2026-01-01T00:00:00Z','2026-12-31T00:00:00Z',false
from c2_branch_resolver_fixture
on conflict (tenant_id) do update set
  plan_code=excluded.plan_code,status=excluded.status,trial_started_at=null,trial_ends_at=null,
  current_period_start=excluded.current_period_start,current_period_end=excluded.current_period_end,
  grace_ends_at=null,cancel_at_period_end=false;

update c2_branch_resolver_fixture f
set branch_a_id=(select b.id from public.branches b where b.tenant_id=f.tenant_id and b.is_default limit 1);

insert into public.branches(tenant_id,code,name,is_default,is_active)
select tenant_id,'B','Branch B',false,true from c2_branch_resolver_fixture
union all
select tenant_id,'D','Legacy-only Branch D',false,true from c2_branch_resolver_fixture;

update c2_branch_resolver_fixture f
set branch_b_id=(select b.id from public.branches b where b.tenant_id=f.tenant_id and b.code='B'),
    branch_d_id=(select b.id from public.branches b where b.tenant_id=f.tenant_id and b.code='D');

insert into public.sellertray_plan_profiles(id,code,default_display_name,status,sort_order,created_by_user_id)
select plan_a_id,'c2_resolver_a','C2 Resolver A','active',911,actor_user_id from c2_branch_resolver_fixture
union all
select plan_b_id,'c2_resolver_b','C2 Resolver B','active',912,actor_user_id from c2_branch_resolver_fixture;

insert into public.sellertray_plan_profile_versions(
  id,plan_profile_id,version,status,display_name,description,merchant_summary,allowed_billing_cycles,change_reason,created_by_user_id
)
select plan_a_version_id,plan_a_id,1,'draft','C2 Resolver A v1','Plan A for shared Branch resolver tests.','Resolver Plan A.',array['monthly','yearly']::text[],'Prepare resolver Plan A',actor_user_id
from c2_branch_resolver_fixture
union all
select plan_b_version_id,plan_b_id,1,'draft','C2 Resolver B v1','Plan B for shared Branch resolver tests.','Resolver Plan B.',array['monthly','yearly']::text[],'Prepare resolver Plan B',actor_user_id
from c2_branch_resolver_fixture;

insert into public.sellertray_plan_profile_feature_grants(plan_profile_version_id,feature_code,enabled)
select plan_a_version_id,'catalogue',true from c2_branch_resolver_fixture
union all select plan_a_version_id,'whatsapp_commerce',true from c2_branch_resolver_fixture
union all select plan_b_version_id,'reports',true from c2_branch_resolver_fixture;

insert into public.sellertray_plan_profile_capability_grants(plan_profile_version_id,capability_code,enabled)
select plan_a_version_id,'sales.return',true from c2_branch_resolver_fixture
union all select plan_b_version_id,'reports.view',true from c2_branch_resolver_fixture;

insert into public.sellertray_plan_profile_limit_values(plan_profile_version_id,limit_code,limit_value,is_unlimited,enforcement_mode)
select plan_a_version_id,'device_count',2,false,'hard' from c2_branch_resolver_fixture
union all select plan_a_version_id,'staff_seats',null,true,'hard' from c2_branch_resolver_fixture;

update public.sellertray_plan_profile_versions v
set status='published',effective_from='2026-01-01T00:00:00Z',published_by_user_id=f.actor_user_id,
    published_at=now(),change_reason='Publish resolver test Plan Profile'
from c2_branch_resolver_fixture f
where v.id in (f.plan_a_version_id,f.plan_b_version_id);

insert into public.sellertray_addon_definitions(id,code,default_display_name,status,sort_order,created_by_user_id)
select addon_definition_id,'c2_resolver_addon','C2 Resolver Add-on','active',913,actor_user_id
from c2_branch_resolver_fixture;

insert into public.sellertray_addon_versions(
  id,addon_definition_id,version,status,display_name,description,allowed_billing_cycles,change_reason,created_by_user_id
)
select addon_version_id,addon_definition_id,1,'draft','C2 Resolver Add-on v1','Add-on for shared Branch resolver tests.',
       array['monthly','yearly','one_time']::text[],'Prepare resolver add-on',actor_user_id
from c2_branch_resolver_fixture;

insert into public.sellertray_addon_feature_grants(addon_version_id,feature_code,enabled)
select addon_version_id,'ai_insights',true from c2_branch_resolver_fixture;
insert into public.sellertray_addon_capability_grants(addon_version_id,capability_code,enabled)
select addon_version_id,'reports.view',true from c2_branch_resolver_fixture;
insert into public.sellertray_addon_limit_values(addon_version_id,limit_code,limit_delta,is_unlimited)
select addon_version_id,'device_count',3,false from c2_branch_resolver_fixture;

update public.sellertray_addon_versions a
set status='published',effective_from='2026-01-01T00:00:00Z',published_by_user_id=f.actor_user_id,
    published_at=now(),change_reason='Publish resolver test add-on'
from c2_branch_resolver_fixture f
where a.id=f.addon_version_id;

insert into public.sellertray_commercial_entitlement_override_versions(
  tenant_id,plan_profile_version_id,override_kind,feature_code,enabled,effective_from,change_reason,created_by_user_id
)
select tenant_id,plan_a_version_id,'feature','whatsapp_commerce',false,'2026-10-01T00:00:00Z','Disable WhatsApp for resolver Business',actor_user_id
from c2_branch_resolver_fixture;

insert into public.sellertray_commercial_entitlement_override_versions(
  tenant_id,plan_profile_version_id,override_kind,capability_code,enabled,effective_from,change_reason,created_by_user_id
)
select tenant_id,plan_a_version_id,'capability','sales.return',false,'2026-10-01T00:00:00Z','Disable returns for resolver Business',actor_user_id
from c2_branch_resolver_fixture;

insert into public.sellertray_commercial_entitlement_override_versions(
  tenant_id,plan_profile_version_id,override_kind,limit_code,limit_value,is_unlimited,effective_from,change_reason,created_by_user_id
)
select tenant_id,plan_a_version_id,'limit','device_count',10,false,'2026-10-01T00:00:00Z','Override device count for resolver Business',actor_user_id
from c2_branch_resolver_fixture;

select set_config('request.jwt.claim.role','service_role',true);

-- Policy C input validation is owner-only and creates no subscription.
select extensions.ok(not has_function_privilege('anon','sellertray_private.validate_sellertray_complimentary_request_internal(uuid,uuid,uuid,text,text,text,timestamptz,integer)','EXECUTE')
  and not has_function_privilege('authenticated','sellertray_private.validate_sellertray_complimentary_request_internal(uuid,uuid,uuid,text,text,text,timestamptz,integer)','EXECUTE')
  and not has_function_privilege('service_role','sellertray_private.validate_sellertray_complimentary_request_internal(uuid,uuid,uuid,text,text,text,timestamptz,integer)','EXECUTE'),
  'Complimentary validation is not an exposed merchant or service API');
select extensions.ok((select x->>'durationDays'='30'
  and (x->>'endsAt')::timestamptz-(x->>'startsAt')::timestamptz=interval '720 hours'
  and x->>'purpose'='testing' and x->>'grantAuthorized'='false'
  and x->>'runtimeCutoverActive'='false' and x->>'automaticRenewal'='false'
  from c2_branch_resolver_fixture f cross join lateral
  (select sellertray_private.validate_sellertray_complimentary_request_internal(f.tenant_id,f.branch_a_id,f.plan_a_version_id,'monthly','testing','Synthetic test purpose') x) q),
  'Default complimentary request is bounded to thirty days and grants no access');
select extensions.ok((select x->>'durationDays'='90' and x->>'provenanceKind'='complimentary'
  and (x->>'endsAt')::timestamptz-(x->>'startsAt')::timestamptz=interval '2160 hours'
  from c2_branch_resolver_fixture f cross join lateral
  (select sellertray_private.validate_sellertray_complimentary_request_internal(f.tenant_id,f.branch_a_id,f.plan_a_version_id,'yearly','commercial_concession','Synthetic concession',now(),90) x) q),
  'Ninety day request is accepted independently of the selected Plan billing cycle');
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L,null,91)',tenant_id,branch_a_id,plan_a_version_id,'monthly','testing','Synthetic test purpose') from c2_branch_resolver_fixture),
 '22023','Complimentary access duration must be between 1 and 90 days','Reject over-ceiling duration');
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L,null,0)',tenant_id,branch_a_id,plan_a_version_id,'monthly','testing','Synthetic test purpose') from c2_branch_resolver_fixture),
 '22023','Complimentary access duration must be between 1 and 90 days','Reject zero duration');
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L)',tenant_id,branch_a_id,plan_a_version_id,'monthly','unspecified','Synthetic test purpose') from c2_branch_resolver_fixture),
 '22023','A valid complimentary purpose and reason are required','Reject unapproved purpose');
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L)',tenant_id,branch_a_id,plan_a_version_id,'monthly','promotion',' ') from c2_branch_resolver_fixture),
 '22023','A valid complimentary purpose and reason are required','Require an auditable reason');
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L,%L::timestamptz)',tenant_id,branch_a_id,plan_a_version_id,'monthly','demonstration','Synthetic demonstration','infinity') from c2_branch_resolver_fixture),
 '22023','Complimentary access must have a finite, non-retroactive start','Reject open-ended start');
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L)',gen_random_uuid(),branch_a_id,plan_a_version_id,'monthly','testing','Synthetic test purpose') from c2_branch_resolver_fixture),
 '42501','Active SellerTray Business and Branch are required','Reject cross-Business Branch subject');
select extensions.ok(not exists(select 1 from public.sellertray_branch_subscriptions s join c2_branch_resolver_fixture f on s.tenant_id=f.tenant_id),
  'Complimentary request validation creates no Branch subscription');

update c2_branch_resolver_fixture f
set subscription_a_id=public.register_sellertray_branch_subscription_term(
      f.tenant_id,f.branch_a_id,f.plan_a_version_id,'yearly','2026-03-15T00:00:00Z',
      null,null,null,false,null,null,null,'legacy_compatibility',jsonb_build_object('test','resolver_a'),
      gen_random_uuid(),'system',f.actor_user_id
    ),
    subscription_b_id=public.register_sellertray_branch_subscription_term(
      f.tenant_id,f.branch_b_id,f.plan_b_version_id,'monthly','2026-09-10T00:00:00Z',
      null,null,null,false,null,null,null,'legacy_compatibility',jsonb_build_object('test','resolver_b'),
      gen_random_uuid(),'system',f.actor_user_id
    );

select extensions.ok(not has_function_privilege('authenticated','sellertray_private.assert_sellertray_complimentary_term_available_internal(uuid,uuid,timestamptz,timestamptz)','EXECUTE')
  and not has_function_privilege('service_role','sellertray_private.assert_sellertray_complimentary_term_available_internal(uuid,uuid,timestamptz,timestamptz)','EXECUTE'),
  'Complimentary commitment check remains private and owner-only');
select extensions.throws_ok((select format('select sellertray_private.assert_sellertray_complimentary_term_available_internal(%L,%L,%L,%L)',tenant_id,branch_b_id,'2026-10-15T00:00:00Z','2026-11-15T00:00:00Z') from c2_branch_resolver_fixture),
  '23514','Resolve the existing pending Branch subscription before requesting complimentary access',
  'Complimentary request cannot supersede a pending Branch commitment');
select extensions.lives_ok((select format('select sellertray_private.assert_sellertray_complimentary_term_available_internal(%L,%L,%L,%L)',tenant_id,branch_d_id,'2026-10-15T00:00:00Z','2026-11-15T00:00:00Z') from c2_branch_resolver_fixture),
  'Another Branch pending commitment does not restrict an uncommitted Branch');

do $$
begin
  perform public.transition_sellertray_branch_subscription(
    f.tenant_id,f.subscription_a_id,'active','2026-03-15T00:00:00Z','2027-03-15T00:00:00Z','2027-03-15T00:00:00Z',
    gen_random_uuid(),'Activate resolver Branch A annual term','system',f.actor_user_id
  ) from c2_branch_resolver_fixture f;

  perform public.transition_sellertray_branch_subscription(
    f.tenant_id,f.subscription_b_id,'provisional','2026-09-20T00:00:00Z','2026-09-30T00:00:00Z','2026-10-20T00:00:00Z',
    gen_random_uuid(),'Provisionally activate resolver Branch B','system',f.actor_user_id
  ) from c2_branch_resolver_fixture f;
end
$$;

select extensions.ok((select public.resolve_sellertray_branch_entitlement(tenant_id,branch_a_id,'2026-09-15T00:00:00Z')->>'accessMode'='full' from c2_branch_resolver_fixture),'Branch A remains fully entitled while the later Branch B commitment is still pending');
select extensions.ok((select public.resolve_sellertray_branch_entitlement(tenant_id,branch_b_id,'2026-09-15T00:00:00Z')->>'accessMode'='preparation' from c2_branch_resolver_fixture),'Branch B preparation does not inherit Branch A entitlement');

select extensions.throws_ok((select format('select sellertray_private.assert_sellertray_complimentary_term_available_internal(%L,%L,%L,%L)',tenant_id,branch_a_id,'2026-10-15T00:00:00Z','2026-11-15T00:00:00Z') from c2_branch_resolver_fixture),
  '23P01','Complimentary access cannot overlap an existing Branch subscription commitment','Existing active Branch term is protected');
select extensions.throws_ok((select format('select sellertray_private.assert_sellertray_complimentary_term_available_internal(%L,%L,%L,%L)',tenant_id,branch_b_id,'2026-10-01T00:00:00Z','2026-10-10T00:00:00Z') from c2_branch_resolver_fixture),
  '23P01','Complimentary access cannot overlap an existing Branch subscription commitment','Provisional expected full term remains protected after provisional window');
select extensions.lives_ok((select format('select sellertray_private.assert_sellertray_complimentary_term_available_internal(%L,%L,%L,%L)',tenant_id,branch_b_id,'2026-10-20T00:00:00Z','2026-11-20T00:00:00Z') from c2_branch_resolver_fixture),
  'Exact non-overlapping term-end boundary is available for review');

update c2_branch_resolver_fixture f
set b_sep25=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_b_id,'2026-09-25T00:00:00Z');
select extensions.ok((select b_sep25->>'effectiveStatus'='provisional' and b_sep25->>'accessMode'='full' from c2_branch_resolver_fixture),'A provisional Branch term resolves as full plan entitlement only inside its provisional window');

-- Full settlement is intentionally later than the provisional end. The as-of
-- resolver must show the gap as expired, not rewrite history after full activation.
do $$
begin
  perform public.transition_sellertray_branch_subscription(
    f.tenant_id,f.subscription_b_id,'active','2026-10-10T00:00:00Z','2026-10-20T00:00:00Z','2026-10-20T00:00:00Z',
    gen_random_uuid(),'Fully activate resolver Branch B','system',f.actor_user_id
  ) from c2_branch_resolver_fixture f;
end
$$;

update c2_branch_resolver_fixture f
set b_oct05=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_b_id,'2026-10-05T00:00:00Z'),
    b_oct15=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_b_id,'2026-10-15T00:00:00Z');

select extensions.ok((select b_oct05->>'effectiveStatus'='expired' and b_oct05->>'accessMode'='read_only' from c2_branch_resolver_fixture),'Historical as-of resolution preserves the gap after provisional entitlement expires');
select extensions.ok((select b_oct15->>'effectiveStatus'='active' and b_oct15->>'accessMode'='full' and b_oct15->>'nextRenewalAt'='2026-10-20T00:00:00+00:00' from c2_branch_resolver_fixture),'Branch B later resolves on its own monthly full-term anniversary');

-- Add-on applies only to Branch A and Business override wins over Plan/add-on base.
do $$
begin
  perform public.register_sellertray_branch_subscription_addon(
    f.tenant_id,f.subscription_a_id,f.addon_version_id,'monthly','2026-10-01T00:00:00Z','2026-12-01T00:00:00Z',
    null,null,gen_random_uuid(),f.actor_user_id,jsonb_build_object('test','resolver_addon')
  ) from c2_branch_resolver_fixture f;
end
$$;

-- Retiring the catalogued Plan version stops new commitments after the retirement
-- boundary but does not erase the exact version already committed to Branch A.
update public.sellertray_plan_profile_versions v
set status='retired',effective_until='2026-10-10T00:00:00Z',retired_by_user_id=f.actor_user_id,
    retired_at=now(),retirement_reason='Retire resolver test Plan A after commitment'
from c2_branch_resolver_fixture f
where v.id=f.plan_a_version_id;

select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L)',tenant_id,branch_a_id,plan_a_version_id,'monthly','testing','Synthetic test purpose') from c2_branch_resolver_fixture),
 '23514','A currently published Plan Profile Version is required','New complimentary request cannot use a retired Plan version');

update c2_branch_resolver_fixture f
set a_oct15=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_a_id,'2026-10-15T00:00:00Z'),
    d_oct15=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_d_id,'2026-10-15T00:00:00Z'),
    summary_oct15=public.get_sellertray_business_branch_subscription_summary(f.tenant_id,'2026-10-15T00:00:00Z');

select extensions.ok((select a_oct15->>'effectiveStatus'='active' and a_oct15->>'planProfileCode'='c2_resolver_a' and a_oct15->>'runtimeCutoverActive'='false' from c2_branch_resolver_fixture),'Branch A resolves from its exact committed Plan Profile Version without activating C2 runtime cutover');
select extensions.ok((select (x->>'effectiveEnabled')::boolean from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'features') x where x->>'code'='catalogue'),'Retiring a Plan Profile later does not erase an existing Branch term feature grant');
select extensions.ok((select not (x->>'configuredEnabled')::boolean and not (x->>'effectiveEnabled')::boolean and (x->>'overridden')::boolean from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'features') x where x->>'code'='whatsapp_commerce'),'Business feature override wins over the Plan Profile grant');
select extensions.ok((select (x->>'configuredEnabled')::boolean and (x->>'effectiveEnabled')::boolean and (x->>'addonGranted')::boolean from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'features') x where x->>'code'='ai_insights'),'Branch add-on contributes feature entitlement without changing another Branch');
select extensions.ok((select not (x->>'configuredEnabled')::boolean and (x->>'overridden')::boolean from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'capabilities') x where x->>'code'='sales.return'),'Business capability override wins over the Plan Profile grant');
select extensions.ok((select (x->>'configuredEnabled')::boolean and (x->>'effectiveEnabled')::boolean and (x->>'addonGranted')::boolean from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'capabilities') x where x->>'code'='reports.view'),'Branch add-on contributes capability entitlement through the shared resolver');
select extensions.ok((select (x->>'limitValue')::numeric=10 and x->>'usageState'='meter_unbound' and x->'usage'='null'::jsonb and x->'available'='null'::jsonb and not (x->>'enforcementReady')::boolean from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'limits') x where x->>'code'='device_count'),'Finite Branch limit exposes governed configuration without fabricating usage or availability before a canonical Branch meter is bound');
select extensions.ok((select (x->>'isUnlimited')::boolean and (x->>'enforcementReady')::boolean and x->>'usageState'='unlimited' from c2_branch_resolver_fixture f cross join lateral jsonb_array_elements(f.a_oct15->'limits') x where x->>'code'='staff_seats'),'Unlimited Branch limit is immediately resolvable without fabricated usage');
select extensions.ok((select d_oct15->>'resolutionMode'='legacy_compatibility_only' and d_oct15->>'subscriptionFound'='false' and jsonb_array_length(d_oct15->'features')=0 and (d_oct15->'legacyCompatibility'->>'canWrite')::boolean from c2_branch_resolver_fixture),'Legacy-only Branch exposes compatibility state but is not translated into speculative C2 entitlements');
select extensions.ok((select a_oct15->>'nextRenewalAt'='2027-03-15T00:00:00+00:00' and b_oct15->>'nextRenewalAt'='2026-10-20T00:00:00+00:00' from c2_branch_resolver_fixture),'Branches preserve independent renewal anniversaries');
select extensions.ok((select summary_oct15->>'isAggregateOnly'='true' and (summary_oct15->>'branchCount')::integer=3 and (summary_oct15->>'c2SubscriptionCount')::integer=2 and (summary_oct15->>'entitledBranchCount')::integer=2 and (summary_oct15->>'unprovisionedBranchCount')::integer=1 from c2_branch_resolver_fixture),'Business subscription view is aggregate-only across independent Branch states');
select extensions.ok((select summary_oct15->>'nearestRenewalAt'='2026-10-20T00:00:00+00:00' and not (summary_oct15 ? 'planProfileCode') from c2_branch_resolver_fixture),'Business aggregate shows the nearest Branch renewal without inventing one Business-wide plan');

-- Branch activity and lifecycle gates suppress effective entitlement without
-- deleting configured Plan/Add-on truth.
update public.branches b set is_active=false from c2_branch_resolver_fixture f where b.id=f.branch_a_id;
select extensions.throws_ok((select format('select sellertray_private.validate_sellertray_complimentary_request_internal(%L,%L,%L,%L,%L,%L)',tenant_id,branch_a_id,plan_b_version_id,'monthly','testing','Synthetic test purpose') from c2_branch_resolver_fixture),
 '42501','Active SellerTray Business and Branch are required','Inactive Branch is not a new complimentary request subject');
update c2_branch_resolver_fixture f set a_inactive=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_a_id,'2026-10-15T00:00:00Z');
select extensions.ok((select a_inactive->>'accessMode'='read_only' and (select (x->>'configuredEnabled')::boolean and not (x->>'effectiveEnabled')::boolean from jsonb_array_elements(a_inactive->'features') x where x->>'code'='catalogue') from c2_branch_resolver_fixture),'Inactive Branch becomes read-only while preserving configured entitlement history');
update public.branches b set is_active=true from c2_branch_resolver_fixture f where b.id=f.branch_a_id;

do $$
begin
  perform public.transition_sellertray_branch_subscription(
    f.tenant_id,f.subscription_a_id,'suspended','2026-10-16T00:00:00Z',null,null,
    gen_random_uuid(),'Suspend resolver Branch A independently','system',f.actor_user_id
  ) from c2_branch_resolver_fixture f;
end
$$;
update c2_branch_resolver_fixture f
set a_suspended=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_a_id,'2026-10-17T00:00:00Z'),
    b_oct17=public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_b_id,'2026-10-17T00:00:00Z');
select extensions.ok((select a_suspended->>'effectiveStatus'='suspended' and a_suspended->>'accessMode'='read_only' and (select (x->>'configuredEnabled')::boolean and not (x->>'effectiveEnabled')::boolean from jsonb_array_elements(a_suspended->'features') x where x->>'code'='catalogue') from c2_branch_resolver_fixture),'Suspension removes effective Branch entitlement without erasing configured Plan truth');
select extensions.ok((select b_oct17->>'effectiveStatus'='active' and b_oct17->>'accessMode'='full' from c2_branch_resolver_fixture),'Suspending Branch A does not suspend or alter Branch B');
select extensions.ok((select not ((a_oct15->'capabilities'->0) ? 'userAuthorized') from c2_branch_resolver_fixture),'Plan entitlement resolution does not silently replace separate user authorization truth');

-- Exact term-end boundary: the legacy compatibility row remains writable
-- before cutover, but must not manufacture effective C2 Branch entitlement.
select extensions.ok(
  (select public.resolve_sellertray_branch_entitlement(tenant_id,branch_b_id,'2026-10-19T23:59:59Z')->>'accessMode'='full'
   from c2_branch_resolver_fixture),
  'Branch B remains entitled immediately before its own full-term end'
);
select extensions.ok(
  (select e->>'effectiveStatus'='expired'
          and e->>'accessMode'='read_only'
          and e->>'runtimeCutoverActive'='false'
          and (e->'legacyCompatibility'->>'canWrite')::boolean
          and not exists (select 1 from jsonb_array_elements(e->'features') x where (x->>'effectiveEnabled')::boolean)
          and not exists (select 1 from jsonb_array_elements(e->'capabilities') x where (x->>'effectiveEnabled')::boolean)
   from c2_branch_resolver_fixture f
   cross join lateral (select public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_b_id,'2026-10-20T00:00:00Z') e) r),
  'Exact full-term end fails closed despite a writable legacy compatibility row'
);

-- Explanation is derived from the same C2 authority, not from the legacy flag.
select extensions.ok((select a_oct15->>'accessProjectionVersion'='1'
  and a_oct15 ? 'accessReasonCode' and a_oct15->'accessReasonCode'='null'::jsonb
  from c2_branch_resolver_fixture),'Full entitlement has a versioned projection without a denial reason');
select extensions.ok((select d_oct15->>'accessReasonCode'='subscription_missing'
  and d_oct15->>'accessMode'='unresolved' from c2_branch_resolver_fixture),
  'Missing Branch term is explicitly unresolved despite writable legacy compatibility');
select extensions.ok((select a_inactive->>'accessReasonCode'='branch_inactive'
  and a_inactive->>'effectiveStatus'='active' from c2_branch_resolver_fixture),
  'Inactive Branch reason is independent of recorded subscription lifecycle');
select extensions.ok((select a_suspended->>'accessReasonCode'='subscription_suspended'
  from c2_branch_resolver_fixture),'Suspension exposes stable reason');
select extensions.ok((select b_oct05->>'accessReasonCode'='subscription_expired'
  from c2_branch_resolver_fixture),'Historical provisional lapse exposes expiry reason');
select extensions.ok((select public.resolve_sellertray_branch_entitlement(tenant_id,branch_b_id,'2026-09-15T00:00:00Z')->>'accessReasonCode'='subscription_pending'
  from c2_branch_resolver_fixture),'Pending Branch has an explicit preparation reason');
-- Suspended Branch A has an active historical term before suspension, but a
-- currently inactive Branch must never inflate the aggregate entitlement count.
update public.branches b set is_active=false from c2_branch_resolver_fixture f where b.id=f.branch_a_id;
select extensions.ok((select (s->>'entitledBranchCount')::integer=1
  and (s->>'c2SubscriptionCount')::integer=2
  and s->>'nearestRenewalAt'='2026-10-20T00:00:00+00:00'
  from c2_branch_resolver_fixture f
  cross join lateral (select public.get_sellertray_business_branch_subscription_summary(f.tenant_id,'2026-10-15T00:00:00Z') s) r),
  'Aggregate counts actual full access rather than active lifecycle labels');
-- Exercise actual JWT identities rather than relying on a postgres session bypass.
-- Existing synthetic actor is not a merchant member yet.
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',actor_user_id::text,true) from c2_branch_resolver_fixture;
select extensions.throws_ok(
  (select format('select public.resolve_sellertray_branch_entitlement(%L::uuid,%L::uuid,%L::timestamptz)',tenant_id,branch_b_id,'2026-10-15T00:00:00Z') from c2_branch_resolver_fixture),
  '42501','SellerTray Branch read access required','Authenticated nonmember cannot resolve Branch access');
select extensions.throws_ok(
  (select format('select public.get_sellertray_business_branch_subscription_summary(%L::uuid,%L::timestamptz)',tenant_id,'2026-10-15T00:00:00Z') from c2_branch_resolver_fixture),
  '42501','Branch subscription summary requires an Owner or Manager','Missing membership fails closed on aggregate reads');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,actor_user_id,'staff' from c2_branch_resolver_fixture;
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok(
  (select format('select public.get_sellertray_business_branch_subscription_summary(%L::uuid,%L::timestamptz)',tenant_id,'2026-10-15T00:00:00Z') from c2_branch_resolver_fixture),
  '42501','Branch subscription summary requires an Owner or Manager','Cashier cannot read Business commercial aggregate');
select extensions.throws_ok(
  (select format('select public.resolve_sellertray_branch_entitlement(%L::uuid,%L::uuid,%L::timestamptz)',tenant_id,branch_b_id,'2026-10-15T00:00:00Z') from c2_branch_resolver_fixture),
  '42501','SellerTray Branch read access required','Cashier without Branch assignment cannot resolve nondefault Branch');
select set_config('request.jwt.claim.role','service_role',true);
update public.tenant_members m set role='owner' from c2_branch_resolver_fixture f where m.tenant_id=f.tenant_id and m.user_id=f.actor_user_id;
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.ok((select (public.get_sellertray_business_branch_subscription_summary(tenant_id,'2026-10-15T00:00:00Z')->>'branchCount')::integer=3
  from c2_branch_resolver_fixture),'Owner can read the Business aggregate under authenticated authority');

-- Approved Policy B remains a target commercial prerequisite, not a live grant.
select extensions.ok((select summary_oct15->>'candidateManagementCommercialEligible'='true'
  and summary_oct15->>'candidateManagementAuthority'='commercial_prerequisite_only'
  and summary_oct15->>'runtimeCutoverActive'='false' from c2_branch_resolver_fixture),
  'Business management commercial candidate uses entitled Branches without granting runtime authority');
select extensions.ok((select x->>'candidateManagementCommercialEligible'='true'
  and x->>'entitledBranchCount'='1'
  from c2_branch_resolver_fixture f cross join lateral
  (select public.get_sellertray_business_branch_subscription_summary(f.tenant_id,'2026-10-17T00:00:00Z') x) q),
  'One eligible Branch preserves Business management commercial prerequisite');
select extensions.ok((select x->>'candidateManagementCommercialEligible'='false'
  and x->>'entitledBranchCount'='0'
  from c2_branch_resolver_fixture f cross join lateral
  (select public.get_sellertray_business_branch_subscription_summary(f.tenant_id,'2027-03-16T00:00:00Z') x) q),
  'All expired or restricted Branches deny Business management commercial prerequisite');

-- Policy B enforcement rehearsal: replace the private switch and clock
-- inside a subtransaction only. Supplier writes and DDL roll back together.
-- Real Branch terms with the server evaluation clock fixed only in this
-- rolled-back proof. B has coverage, D has no term, then B expires.
-- Exercise both sides of a purchase draft change and the later posting
-- decisions. The existing Business gate remains writable throughout.
create function pg_temp.purchase_scope_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_branch_resolver_fixture%rowtype;
 baseline text;
 result jsonb:='{}';
 product uuid:=gen_random_uuid();
 supplier uuid:=gen_random_uuid();
 items jsonb;
 receipt jsonb;
 draft uuid;
 unplaced uuid;
 po uuid;
begin
 select * into strict f from c2_branch_resolver_fixture;
 baseline:=pg_get_functiondef('public.sellertray_branch_runtime_cutover_candidate_internal(uuid,uuid,uuid)'::regprocedure);
 begin
   insert into public.sellertray_suppliers(id,tenant_id,name) values(supplier,f.tenant_id,'Mixed Branch supplier');
   insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
     values(product,f.tenant_id,'Mixed purchase','C2-MIX',100,true,'Each',false);
   select jsonb_build_array(jsonb_build_object('catalogItemId',product,'uomId',u.id,'quantity',2,'unitCost',50))
     into strict items from public.catalog_item_uoms u where u.tenant_id=f.tenant_id and u.catalog_item_id=product and lower(u.uom_name)='each';
   draft:=(public.save_sellertray_purchase_order(f.tenant_id,null,f.branch_d_id,supplier,'ORIGINAL',null,null,items)->>'purchaseOrderId')::uuid;
   execute 'create or replace function sellertray_private.management_candidate_enforced()
     returns boolean language sql immutable security invoker set search_path='''' as ''select true''';
   execute replace(baseline,'now()','''2026-10-17T00:00:00Z''::timestamptz');
   begin
     perform public.save_sellertray_purchase_order(f.tenant_id,null,f.branch_d_id,supplier,'NO-TERM',null,null,items);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('missing',sqlerrm='Active Branch access required for this operation');
   end;
   begin
     perform public.save_sellertray_purchase_order(f.tenant_id,draft,f.branch_b_id,supplier,'MOVE',null,null,items);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('move',sqlerrm='Active Branch access required for this operation');
   end;
   unplaced:=(public.save_sellertray_purchase_order(f.tenant_id,null,f.branch_b_id,supplier,'LATER',null,null,items)->>'purchaseOrderId')::uuid;
   po:=(public.save_sellertray_purchase_order(f.tenant_id,null,f.branch_b_id,supplier,'ALLOWED',null,null,items)->>'purchaseOrderId')::uuid;
   perform public.place_sellertray_purchase_order(f.tenant_id,po);
   select jsonb_build_array(jsonb_build_object('purchaseOrderItemId',i.id,'quantity',1))
    into strict receipt from public.sellertray_purchase_order_items i where i.purchase_order_id=po;
   perform public.receive_sellertray_purchase_order(f.tenant_id,po,'FIRST',null,receipt);
   execute replace(baseline,'now()','''2027-03-16T00:00:00Z''::timestamptz');
   begin
     perform public.place_sellertray_purchase_order(f.tenant_id,unplaced);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('place',sqlerrm='Active Branch access required for this operation');
   end;
   begin
     perform public.receive_sellertray_purchase_order(f.tenant_id,po,'BLOCKED',null,receipt);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('receive',sqlerrm='Active Branch access required for this operation');
   end;
   result:=result||jsonb_build_object('replay',public.receive_sellertray_purchase_order(f.tenant_id,po,'FIRST',null,receipt)->>'idempotentReplay',
     'preserved',exists(select from public.sellertray_purchase_orders where id=draft and branch_id=f.branch_d_id and reference='ORIGINAL')
       and exists(select from public.sellertray_purchase_orders where id=unplaced and status='draft')
       and (select count(*)=1 and sum(quantity_delta)=1 from public.inventory_movements where tenant_id=f.tenant_id and catalog_item_id=product));
   raise exception 'Restore purchase fixture' using errcode='ZX899';
 exception when sqlstate 'ZX899' then return result;
 end;
end;
$proof$;
create temp table purchase_scope as select pg_temp.purchase_scope_proof() proof;
select extensions.ok(proof @> '{"missing":true}', 'A second Branch cannot lend access for new purchasing') from purchase_scope;
select extensions.ok(proof @> '{"move":true}', 'Moving a restricted draft to a covered Branch is denied') from purchase_scope;
select extensions.ok(proof @> '{"place":true,"receive":true}', 'Expiry blocks placement and further receiving') from purchase_scope;
select extensions.ok(proof @> '{"replay":"true","preserved":true}', 'Receipt retry preserves one stock entry and both original drafts') from purchase_scope;

create function pg_temp.stock_scope_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_branch_resolver_fixture%rowtype;
 baseline text;
 result jsonb:='{}';
 product uuid:=gen_random_uuid();
 unit_id uuid;
 lines jsonb;
 session_id uuid;
 sale_lines jsonb;
 sale_id uuid;
 client_id uuid:=gen_random_uuid();
 opening_id uuid;
begin
 select * into strict f from c2_branch_resolver_fixture;
 baseline:=pg_get_functiondef('public.sellertray_branch_runtime_cutover_candidate_internal(uuid,uuid,uuid)'::regprocedure);
 begin
   execute 'create or replace function sellertray_private.management_candidate_enforced()
     returns boolean language sql immutable security invoker set search_path='''' as ''select true''';
   execute replace(pg_get_functiondef('public.sellertray_customer_write_eligible_internal(uuid)'::regprocedure),
     'statement_timestamp()','''2026-10-17T00:00:00Z''::timestamptz');
   execute replace(baseline,'now()','''2026-10-17T00:00:00Z''::timestamptz');
   insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
     values(product,f.tenant_id,'Candidate inventory','C2-STOCK',100,true,'Each',false);
   select id into strict unit_id from public.catalog_item_uoms where tenant_id=f.tenant_id and catalog_item_id=product and lower(uom_name)='each';
   lines:=jsonb_build_array(jsonb_build_object('catalogItemId',product,'uomId',unit_id,'quantity',1));
   begin
     perform public.create_sellertray_stock_transfer(f.tenant_id,f.branch_b_id,f.branch_d_id,'B-D','Missing destination',lines,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('destination',sqlerrm='Active Branch access required for stock changes');
   end;
   begin
     perform public.create_sellertray_stock_transfer(f.tenant_id,f.branch_d_id,f.branch_b_id,'D-B','Missing source',lines,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('source',sqlerrm='Active Branch access required for stock changes');
   end;
   sale_lines:=jsonb_build_array(jsonb_build_object('catalog_item_id',product,'uom_id',unit_id,'quantity',1,
     'expected_selling_price',100,'expected_conversion_factor',1));
   begin
     perform public.create_sellertray_merchant_order_atomic(f.tenant_id,f.actor_user_id,'Test','08000000000',null,sale_lines,f.branch_d_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('manual',sqlerrm='Active Branch access required for this operation');
   end;
   begin
     perform public.create_sellertray_pos_order_atomic(f.tenant_id,f.branch_d_id,f.actor_user_id,null,null,null,'Denied',sale_lines);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('atomic',sqlerrm='Active Branch access required for this operation');
   end;
   begin
     perform public.create_sellertray_pos_order_idempotent(f.tenant_id,f.branch_d_id,f.actor_user_id,null,null,null,'Denied',sale_lines,gen_random_uuid());
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('offline',sqlerrm='Active Branch access required for this operation');
   end;
   select public.record_sellertray_inventory_movement(f.tenant_id,f.branch_b_id,sl.id,product,
     'opening',10,'Each',10,1,'opening_stock','C2-TEST','opening:C2-TEST',now(),f.actor_user_id,
     'Offline sale fixture','{}'::jsonb,null) into strict opening_id
   from public.stock_locations sl where sl.tenant_id=f.tenant_id and sl.branch_id=f.branch_b_id and sl.is_default;
   sale_id:=public.create_sellertray_pos_order_idempotent(f.tenant_id,f.branch_b_id,f.actor_user_id,null,null,null,'Valid',sale_lines,client_id);
   session_id:=(public.start_sellertray_stock_count(f.tenant_id,f.branch_b_id,'B-COUNT','Check variance',f.actor_user_id)->>'countId')::uuid;
   perform public.capture_sellertray_stock_count_item(f.tenant_id,session_id,product,unit_id,3,f.actor_user_id);
   result:=result||jsonb_build_object('review',public.submit_sellertray_stock_count(f.tenant_id,session_id,f.actor_user_id)->>'status');
   execute replace(pg_get_functiondef('public.sellertray_customer_write_eligible_internal(uuid)'::regprocedure),
     '2026-10-17T00:00:00Z','2027-03-16T00:00:00Z');
   execute replace(baseline,'now()','''2027-03-16T00:00:00Z''::timestamptz');
   begin
     perform public.update_sellertray_pos_draft_items(f.tenant_id,sale_id,sale_lines);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('edit',sqlerrm='Active Branch access required for this operation');
   end;
   begin
     perform public.checkout_sellertray_pos_sale(f.tenant_id,sale_id,'[]'::jsonb,true,f.actor_user_id,gen_random_uuid());
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('checkout',sqlerrm='Active Branch access required for this operation');
   end;
   result:=result||jsonb_build_object('replay',sale_id=public.create_sellertray_pos_order_idempotent(f.tenant_id,f.branch_b_id,f.actor_user_id,null,null,null,'Valid',sale_lines,client_id),
     'draft',exists(select from public.orders where id=sale_id and status='draft' and pos_checkout_command_id is null));
   begin
     perform public.apply_sellertray_stock_count(f.tenant_id,session_id,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('apply',sqlerrm='Active Branch access required for stock changes');
   end;
   result:=result||jsonb_build_object('history',public.get_sellertray_stock_count(f.tenant_id,session_id)->>'status',
     'neutral',(select count(*)=1 and bool_and(id=opening_id and quantity_delta=10) from public.inventory_movements where tenant_id=f.tenant_id and catalog_item_id=product)
       and not exists(select from public.stock_transfers where tenant_id=f.tenant_id and reference in ('B-D','D-B')));
   raise exception 'Restore inventory fixture' using errcode='ZX900';
 exception when sqlstate 'ZX900' then return result;
 end;
end;
$proof$;
create temp table stock_scope_result as select pg_temp.stock_scope_proof() proof;
select extensions.ok(proof @> '{"manual":true}', 'Uncovered Branch cannot create manual orders') from stock_scope_result;
select extensions.ok(proof @> '{"atomic":true,"offline":true}', 'Both POS entry points deny uncovered Branches') from stock_scope_result;
select extensions.ok(proof @> '{"edit":true}', 'Resume uses the persisted sale Branch at expiry') from stock_scope_result;
select extensions.ok(proof @> '{"checkout":true,"draft":true}', 'Expiry blocks pay-later checkout without posting') from stock_scope_result;
select extensions.ok(proof @> '{"replay":true}', 'An existing POS reference acknowledges the same sale after Branch expiry') from stock_scope_result;
select extensions.ok(proof @> '{"source":true}', 'An entitled destination cannot cover a missing source term') from stock_scope_result;
select extensions.ok(proof @> '{"destination":true}', 'An entitled source cannot cover a missing destination term') from stock_scope_result;
select extensions.ok(proof @> '{"review":"review","apply":true}', 'Expiry between count submission and application prevents posting') from stock_scope_result;
select extensions.ok(proof @> '{"history":"review","neutral":true}', 'History remains readable without stock mutation or new transfers') from stock_scope_result;
select extensions.ok(not sellertray_private.management_candidate_enforced()
 and not has_function_privilege('service_role','sellertray_private.check_stock_branch(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','sellertray_private.check_stock_cancellation(uuid,uuid,uuid,timestamptz,text,uuid)','EXECUTE'),
 'Stock rehearsal restores compatibility and helpers remain private');

create function pg_temp.branch_configuration_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_branch_resolver_fixture%rowtype;
 baseline text;
 result jsonb;
 item uuid:=gen_random_uuid();
 reg uuid;
 pr uuid;
 copies jsonb:='[{"type":"customer","label":"Customer Copy","sortOrder":1}]';
begin
 select * into strict f from c2_branch_resolver_fixture;
 baseline:=pg_get_functiondef('sellertray_private.check_branch_configuration(uuid,uuid,uuid,boolean,boolean)'::regprocedure);
 begin
   execute 'create or replace function sellertray_private.management_candidate_enforced()
     returns boolean language sql immutable security invoker set search_path='''' as ''select true''';
   execute replace(baseline,'statement_timestamp()','''2026-10-17T00:00:00Z''::timestamptz');
   insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
     values(item,f.tenant_id,'Configuration test','C2CFG',100,true,'Each',false);
   reg:=(public.save_sellertray_register(f.tenant_id,null,f.branch_b_id,'C2REG','Test register',false,true)->>'registerId')::uuid;
   pr:=(public.save_sellertray_printer(f.tenant_id,null,f.branch_b_id,reg,'Test printer','C2-PRINT',58,false,true,f.actor_user_id)->>'printerId')::uuid;
   perform public.save_sellertray_printer_receipt_settings(f.tenant_id,pr,copies,'Original');
   result:=jsonb_build_object('configured',reg is not null and pr is not null and
     (public.set_sellertray_low_stock_policy(f.tenant_id,f.branch_b_id,item,3,7,f.actor_user_id)->>'changed')::boolean);
   begin
     perform public.save_sellertray_register(f.tenant_id,null,f.branch_d_id,'MIS01','Uncovered',false,true);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('missing',sqlerrm='This Branch requires active access to change settings');
   end;
   begin
     perform public.set_sellertray_low_stock_policy(f.tenant_id,f.branch_d_id,item,3,7,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('missingPolicy',sqlerrm='This Branch requires active access to change settings');
   end;
   execute replace(baseline,'statement_timestamp()','''2027-03-16T00:00:00Z''::timestamptz');
   begin
     perform public.save_sellertray_register(f.tenant_id,reg,f.branch_b_id,'C2REG','Forbidden',false,true);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('register',sqlerrm='This Branch requires active access to change settings');
   end;
   begin
     perform public.save_sellertray_printer(f.tenant_id,pr,f.branch_b_id,reg,'Forbidden','C2-PRINT',80,false,true,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('printer',sqlerrm='This Branch requires active access to change settings');
   end;
   begin
     perform public.save_sellertray_printer_receipt_settings(f.tenant_id,pr,copies,'Forbidden');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('copies',sqlerrm='This Branch requires active access to change settings');
   end;
   begin
     perform public.set_sellertray_low_stock_policy(f.tenant_id,f.branch_b_id,item,4,9,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('stock',sqlerrm='This Branch requires active access to change settings');
   end;
   result:=result||jsonb_build_object('unchanged',
     exists(select from public.sellertray_printers where id=pr and display_name='Test printer'
       and merchant_receipt_footer='Original' and paper_width_mm=58)
     and exists(select from public.sellertray_registers where id=reg and name='Test register')
     and (select count(*)=1 from public.branch_inventory_policy_events where tenant_id=f.tenant_id and catalog_item_id=item));
   execute replace(baseline,'statement_timestamp()','''2026-09-25T00:00:00Z''::timestamptz');
   result:=result||jsonb_build_object('provisional',
     (public.set_sellertray_low_stock_policy(f.tenant_id,f.branch_b_id,item,4,9,f.actor_user_id)->>'changed')::boolean);
   raise exception 'Restore configuration' using errcode='ZX903';
 exception when sqlstate 'ZX903' then return result;
 end;
end;
$proof$;
create temp table config_result as select pg_temp.branch_configuration_proof() proof;
select extensions.ok(proof @> '{"configured":true}', 'An entitled Branch accepts register, printer, receipt and stock settings') from config_result;
select extensions.ok(proof @> '{"missing":true,"missingPolicy":true}', 'Branch D cannot borrow Branch B coverage') from config_result;
select extensions.ok(proof @> '{"register":true,"printer":true}', 'Expired Branch cannot reconfigure devices') from config_result;
select extensions.ok(proof @> '{"copies":true}', 'Receipt settings use the stored printer Branch') from config_result;
select extensions.ok(proof @> '{"stock":true,"unchanged":true}', 'Denied writes preserve device details and stock policy history') from config_result;
select extensions.ok(proof @> '{"provisional":true}', 'Valid provisional coverage permits a threshold change') from config_result;
select extensions.ok(not sellertray_private.management_candidate_enforced()
 and not has_function_privilege('authenticated','sellertray_private.check_branch_configuration(uuid,uuid,uuid,boolean,boolean)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.check_branch_configuration(uuid,uuid,uuid,boolean,boolean)','EXECUTE'),
 'No external Branch configuration switch or helper access');

-- Exercise both Mobile save routes as the authenticated Owner. The default
-- Branch is suspended, D has no term and B is the last eligible Branch.
-- Roll back the clock, switch, role and writes before the other proofs.
create function pg_temp.settings_expiry_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_branch_resolver_fixture%rowtype;
 baseline text:=pg_get_functiondef('sellertray_private.check_shared_management(uuid,uuid,boolean)'::regprocedure);
 deadline timestamptz;
 result jsonb:='{}';
 saved jsonb;
begin
 select * into strict f from c2_branch_resolver_fixture;
 select entitlement_period_end into strict deadline from public.sellertray_branch_subscriptions
 where tenant_id=f.tenant_id and id=f.subscription_b_id;
 begin
   execute 'create or replace function sellertray_private.management_candidate_enforced()
     returns boolean language sql immutable security invoker set search_path='''' as ''select true''';
   execute replace(baseline,'statement_timestamp()',format('%L::timestamptz',deadline-interval '1 microsecond'));
   set local role authenticated;
   saved:=public.save_sellertray_business_profile(
     p_tenant_id=>f.tenant_id,p_name=>'Last eligible edit',p_business_email=>'fixture@example.test',
     p_business_phone=>null,p_business_type=>'Retail',p_logo_url=>null,p_currency=>'NGN',p_timezone=>'Africa/Lagos');
   update public.tenant_notification_settings set notify_ready=false where tenant_id=f.tenant_id;
   result:=jsonb_build_object('saved',saved->>'name'='Last eligible edit','preferenceSaved',found);
   reset role;

   execute replace(baseline,'statement_timestamp()',format('%L::timestamptz',deadline));
   result:=result||jsonb_build_object('legacyWritable',public.orderdesk_subscription_can_write(f.tenant_id));
   set local role authenticated;
   begin
     perform public.save_sellertray_business_profile(f.tenant_id,'Late edit',null,null,null,null,'NGN','Africa/Lagos');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('profileDenied',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     update public.tenant_notification_settings set notify_ready=true where tenant_id=f.tenant_id;
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('preferenceDenied',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   reset role;
   result:=result||jsonb_build_object('preserved',exists(
     select from public.tenants t join public.tenant_notification_settings n on n.tenant_id=t.id
     where t.id=f.tenant_id and t.name='Last eligible edit' and t.business_email='fixture@example.test' and not n.notify_ready));
   raise exception 'Restore settings fixture' using errcode='ZX917';
 exception when sqlstate 'ZX917' then return result;
 end;
end;
$proof$;
create temp table settings_expiry_result as select pg_temp.settings_expiry_proof() proof;
select extensions.ok(proof @> '{"saved":true,"preferenceSaved":true}',
 'Owner saves profile and preferences one microsecond before final Branch expiry') from settings_expiry_result;
select extensions.ok(proof @> '{"legacyWritable":true,"profileDenied":true}',
 'Exact Branch expiry blocks the profile RPC despite writable compatibility access') from settings_expiry_result;
select extensions.ok(proof @> '{"preferenceDenied":true,"preserved":true}',
 'Exact expiry blocks the direct preference update and preserves both last valid settings') from settings_expiry_result;
select extensions.ok(not sellertray_private.management_candidate_enforced() and exists(
 select from public.tenants t join c2_branch_resolver_fixture f on f.tenant_id=t.id where t.name='C2 Branch Resolver Test'),
 'Settings rehearsal restores the original Business and compatibility authority');

create function pg_temp.management_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_branch_resolver_fixture%rowtype;
 baseline text;
 result jsonb;
 supplier uuid;
 customer uuid;
 invitee uuid:=gen_random_uuid();
 second_user uuid:=gen_random_uuid();
 accepted_id uuid;
 pending_id uuid;
 cashier uuid:=gen_random_uuid();
 category uuid;
 home uuid;
 product uuid:=gen_random_uuid();
 unit_id uuid;
begin
 select * into strict f from c2_branch_resolver_fixture;
 baseline:=pg_get_functiondef('sellertray_private.check_shared_management(uuid,uuid,boolean)'::regprocedure);
 begin
   execute 'create or replace function sellertray_private.management_candidate_enforced()
     returns boolean language sql immutable security invoker set search_path='''' as ''select true''';
   execute replace(pg_get_functiondef('public.sellertray_customer_write_eligible_internal(uuid)'::regprocedure),
     'statement_timestamp()','''2026-10-17T00:00:00Z''::timestamptz');
   execute replace(baseline,'statement_timestamp()','''2026-10-17T00:00:00Z''::timestamptz');
   insert into public.catalog_items(id,tenant_id,name,sku,price_ngn,is_active,stock_uom,allow_fractional_stock)
     values(product,f.tenant_id,'Shared product','C2-SHARED',100,false,'Each',false);
   perform public.set_sellertray_product_active(f.tenant_id,product,true);
   insert into public.catalog_item_uoms(tenant_id,catalog_item_id,uom_name,conversion_factor,selling_price,allow_fractional,is_default_selling)
     values(f.tenant_id,product,'Pack',5,500,false,false) returning id into unit_id;
   supplier:=(public.save_sellertray_supplier(f.tenant_id,null,'Candidate supplier',null,null,null,null,null,true)->>'supplierId')::uuid;
   insert into auth.users(id,email,aud,role,created_at,updated_at)
    values(cashier,cashier::text||'@example.test','authenticated','authenticated',now(),now());
   insert into public.tenant_members(tenant_id,user_id,role) values(f.tenant_id,cashier,'staff');
   select id into strict home from public.branches where tenant_id=f.tenant_id and is_default;
   category:=(public.manage_sellertray_expense_category(f.tenant_id,'create',null,'Recovery test category')->>'id')::uuid;
   result:=jsonb_build_object('oneActive',supplier is not null,'configured',
     category is not null and public.save_sellertray_tax_settings(f.tenant_id,true,7.5,true)->>'configurationId' is not null);
   insert into auth.users(id,email,aud,role,created_at,updated_at)
    select u,u::text||'@example.test','authenticated','authenticated',now(),now()
    from unnest(array[invitee,second_user]) u;
   accepted_id:=(public.invite_orderdesk_team_member(f.tenant_id,f.actor_user_id,invitee::text||'@example.test','manager')->>'invitationId')::uuid;
   pending_id:=(public.invite_orderdesk_team_member(f.tenant_id,f.actor_user_id,second_user::text||'@example.test','staff')->>'invitationId')::uuid;
   begin
     perform public.accept_orderdesk_team_invitation(pending_id,invitee);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('wrongIdentity',sqlerrm='This invitation belongs to another identity');
   end;
   begin
     update public.tenant_members set role='manager' where tenant_id=f.tenant_id and user_id=f.actor_user_id;
     perform public.accept_orderdesk_team_invitation(accepted_id,invitee);
     raise exception 'Demoted sender unexpectedly granted Manager access';
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('demoted',sqlerrm='Invitation requires a current authorised sender');
   end;
   perform public.accept_orderdesk_team_invitation(accepted_id,invitee);
   result:=result||jsonb_build_object('accepted',exists(select from public.tenant_members
     where tenant_id=f.tenant_id and user_id=invitee and role='manager'));
   perform public.change_orderdesk_team_member(f.tenant_id,f.actor_user_id,invitee,'remove',null);
   update public.tenant_notification_settings set notify_ready=false where tenant_id=f.tenant_id;
   result:=result||jsonb_build_object('preferences',exists(select from public.tenant_notification_settings
     where tenant_id=f.tenant_id and not notify_ready));
   customer:=public.create_sellertray_customer(f.tenant_id,'Identity proof','+2348000012345',null);
   perform public.upsert_sellertray_whatsapp_catalog_settings(f.tenant_id,f.actor_user_id,'C2-CATALOG');
   perform public.set_sellertray_whatsapp_catalog_item_mapping(f.tenant_id,f.actor_user_id,product,'C2-CATALOG','MIXED-1','manual');
   result:=result||jsonb_build_object('mapped',exists(select from public.catalog_items
      where tenant_id=f.tenant_id and id=product and whatsapp_product_retailer_id='MIXED-1'));
   begin
     perform public.clear_sellertray_whatsapp_catalog_item_mapping(f.tenant_id,cashier,product);
   exception when raise_exception then
     if sqlerrm not like 'Only the business Owner or Manager%' then raise; end if;
     result:=result||'{"staffDenied":true}'::jsonb;
   end;
   execute replace(pg_get_functiondef('public.sellertray_customer_write_eligible_internal(uuid)'::regprocedure),
     '2026-10-17T00:00:00Z','2027-03-16T00:00:00Z');
   execute replace(baseline,'statement_timestamp()','''2027-03-16T00:00:00Z''::timestamptz');
   begin
     perform public.accept_orderdesk_team_invitation(pending_id,second_user);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('acceptBlocked',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   result:=result||jsonb_build_object('pendingIntact',
     exists(select from public.tenant_invitations where id=pending_id and status='pending')
     and not exists(select from public.tenant_members where tenant_id=f.tenant_id and user_id=second_user)
     and not exists(select from public.sellertray_membership_events where invitation_id=pending_id and event_type='invitation_accepted'));
   result:=result||jsonb_build_object('acceptRetry',
     public.accept_orderdesk_team_invitation(accepted_id,invitee)->>'idempotent'='true');
   result:=result||jsonb_build_object('noRestore',
     not exists(select from public.tenant_members where tenant_id=f.tenant_id and user_id=invitee)
     and (select count(*)=1 from public.sellertray_membership_events where invitation_id=accepted_id and event_type='invitation_accepted'));
   begin
     perform public.cancel_orderdesk_team_invitation(f.tenant_id,invitee,pending_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('cancelBlocked',true);
   end;
   perform public.cancel_orderdesk_team_invitation(f.tenant_id,f.actor_user_id,pending_id);
   result:=result||jsonb_build_object('cancelled',exists(select from public.tenant_invitations where id=pending_id and status='cancelled'));
   begin
     update public.tenant_notification_settings set notify_ready=true where tenant_id=f.tenant_id;
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('preferenceDenied',sqlerrm='An entitled Branch is required for shared Business changes'
       and exists(select from public.tenant_notification_settings where tenant_id=f.tenant_id and not notify_ready));
   end;
   begin
     perform public.create_sellertray_customer(f.tenant_id,'Denied customer','+2348000012346',null);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('createDenied',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.update_sellertray_customer_profile(f.tenant_id,customer,'Denied edit',null);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('editDenied',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   result:=result||jsonb_build_object('sameIdentity',
     public.resolve_sellertray_pos_customer(f.tenant_id,customer,null,null)=customer and
     exists(select from public.customers where id=customer and tenant_id=f.tenant_id and display_name='Identity proof'));
   begin
     perform public.clear_sellertray_whatsapp_catalog_item_mapping(f.tenant_id,f.actor_user_id,product);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('mappingPreserved',exists(select from public.catalog_items
       where tenant_id=f.tenant_id and id=product and whatsapp_product_retailer_id='MIXED-1'));
   end;
   begin
     perform public.set_sellertray_product_active(f.tenant_id,product,false);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('product',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.delete_sellertray_product_uom(f.tenant_id,product,unit_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('unit',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.set_sellertray_payment_method_branches(f.tenant_id,gen_random_uuid(),array[f.branch_b_id],f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('assignment',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.create_sellertray_product_from_barcode(f.tenant_id,'Forbidden product','TESTBC',null,'Each',100,'1234567890123',false);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('barcode',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   result:=result||jsonb_build_object('preserved',exists(select from public.catalog_items ci
     join public.catalog_item_uoms u on u.catalog_item_id=ci.id and u.tenant_id=ci.tenant_id
     where ci.id=product and ci.is_active and u.id=unit_id and u.conversion_factor=5));
   begin
     perform public.save_sellertray_supplier(f.tenant_id,supplier,'Forbidden edit',null,null,null,null,null,true);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('blocked',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.create_sellertray_business_uom(f.tenant_id,'Forbidden pack');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('uomBlocked',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.save_sellertray_business_profile(f.tenant_id,'Forbidden profile');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('profileBlocked',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.set_sellertray_member_branch_access(f.tenant_id,cashier,f.branch_b_id,true);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('branchGrantBlocked',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.set_sellertray_member_capability(f.tenant_id,cashier,'can_adjust_stock',true,f.actor_user_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('capabilityBlocked',sqlerrm='An entitled Branch is required for shared Business changes');
   end;

   begin
     perform public.sellertray_save_pos_policy(f.tenant_id,false,false,false,false,'payment_manager');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('posPolicy',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.sellertray_save_operational_policy(f.tenant_id,'before_fulfillment',false,true,false,true,
       false,false,false,'actionable_only');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('operationsPolicy',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   perform public.set_sellertray_member_branch_access(f.tenant_id,cashier,home,false);
   begin
     perform public.save_sellertray_tax_settings(f.tenant_id,true,5,true);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('tax',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.manage_sellertray_expense_category(f.tenant_id,'rename',category,'Denied edit');
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('category',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.reset_sellertray_member_branch_access(f.tenant_id,cashier);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('reset',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.set_sellertray_whatsapp_branch(f.tenant_id,f.branch_b_id);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('route',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.upsert_sellertray_payment_method(f.tenant_id,f.actor_user_id,null,'bank_transfer','Test',false,false,1,'test',null,null,null,null,null);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('method',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.save_sellertray_gateway_credentials(f.tenant_id,f.actor_user_id,gen_random_uuid(),'paystack',null,null,null,1);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('gateway',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.upsert_sellertray_whatsapp_connection(f.tenant_id,f.actor_user_id,null,null,null,null,null,null,null,null,null,null,null,1,null);
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('connection',sqlerrm='An entitled Branch is required for shared Business changes');
   end;
   begin
     perform public.clear_sellertray_gateway_credentials(f.tenant_id,gen_random_uuid(),gen_random_uuid());
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('noGateway',true);
   end;
   begin
     perform public.disconnect_sellertray_whatsapp_connection(f.tenant_id,gen_random_uuid());
   exception when insufficient_privilege then
     result:=result||jsonb_build_object('noWhatsapp',true);
   end;
   result:=result||jsonb_build_object('revoked',exists(select from public.branch_user_access
     where tenant_id=f.tenant_id and user_id=cashier and branch_id=home and not can_operate)
     and not public.sellertray_user_can_read_branch(f.tenant_id,home,cashier));
   perform public.clear_sellertray_gateway_credentials(f.tenant_id,f.actor_user_id,gen_random_uuid());
   perform public.disconnect_sellertray_whatsapp_connection(f.tenant_id,f.actor_user_id);
   result:=result||jsonb_build_object('disconnect',true);
   result:=result||jsonb_build_object('unchanged',exists(select from public.sellertray_suppliers
     where tenant_id=f.tenant_id and id=supplier and name='Candidate supplier'));
   raise exception 'Restore compatibility authority' using errcode='ZX908';
 exception when sqlstate 'ZX908' then return result;
 end;
end;
$proof$;
create temp table management_result as select pg_temp.management_proof() proof;
select extensions.ok(proof @> '{"preferences":true}', 'An Owner with an entitled Branch can update Business notifications') from management_result;
select extensions.ok(proof @> '{"preferenceDenied":true}', 'Expiry of the last term freezes the existing preferences') from management_result;
select extensions.ok(proof @> '{"wrongIdentity":true}', 'Acceptance still requires the invited identity') from management_result;
select extensions.ok(proof @> '{"demoted":true}', 'A former Owner cannot grant Manager access after demotion') from management_result;
select extensions.ok(proof @> '{"accepted":true}', 'One entitled Branch permits authorised acceptance') from management_result;
select extensions.ok(proof @> '{"acceptBlocked":true}', 'Losing the last term stops pending Staff acceptance') from management_result;
select extensions.ok(proof @> '{"pendingIntact":true}', 'Denied acceptance preserves pending status without membership or acceptance event') from management_result;
select extensions.ok(proof @> '{"acceptRetry":true,"noRestore":true}', 'Retry cannot restore removed access or duplicate acceptance') from management_result;
select extensions.ok(proof @> '{"cancelBlocked":true}', 'Removed member cannot cancel pending invitations') from management_result;
select extensions.ok(proof @> '{"cancelled":true}', 'Current Owner can withdraw a pending invitation after Branch expiry') from management_result;
select extensions.ok(proof @> '{"oneActive":true}', 'An authorised Owner may manage suppliers with one eligible Branch') from management_result;
select extensions.ok(proof @> '{"blocked":true,"unchanged":true}', 'No eligible Branch prevents supplier edits and preserves history') from management_result;
select extensions.ok(proof @> '{"uomBlocked":true,"profileBlocked":true}', 'Shared UOM and Business settings deny all-expired candidate changes') from management_result;
select extensions.ok(proof @> '{"branchGrantBlocked":true,"capabilityBlocked":true}', 'No eligible Branch blocks Staff Branch and capability grants') from management_result;
select extensions.ok(proof @> '{"configured":true}', 'One eligible Branch permits authorised tax and expense setup') from management_result;
select extensions.ok(proof @> '{"category":true,"tax":true}', 'Restricted Business cannot change expense categories or tax settings') from management_result;
select extensions.ok(proof @> '{"reset":true,"revoked":true}', 'Explicit Cashier denial survives an attempted default-Branch reset') from management_result;
select extensions.ok(proof @> '{"route":true,"connection":true}', 'Restricted Business cannot change WhatsApp setup or routing') from management_result;
select extensions.ok(proof @> '{"method":true,"gateway":true}', 'Restricted Business cannot change payment methods or connect gateways') from management_result;
select extensions.ok(proof @> '{"noGateway":true,"noWhatsapp":true,"disconnect":true}', 'Only a current Owner can disconnect credentials without commercial access') from management_result;
select extensions.ok(proof @> '{"product":true,"unit":true,"preserved":true}', 'All-expired settings preserve active product and pack conversion') from management_result;
select extensions.ok(proof @> '{"mapped":true,"staffDenied":true}', 'One entitled Branch permits catalogue management without granting Staff access') from management_result;
select extensions.ok(proof @> '{"mappingPreserved":true}', 'Losing all terms preserves existing WhatsApp mappings') from management_result;
select extensions.ok(proof @> '{"createDenied":true,"editDenied":true}', 'Expired Business cannot create or edit shared customer records') from management_result;
select extensions.ok(proof @> '{"sameIdentity":true}', 'Existing customer lookup keeps the original identity and name') from management_result;
select extensions.ok(proof @> '{"barcode":true}', 'Barcode creation cannot bypass product management') from management_result;
select extensions.ok(proof @> '{"assignment":true}', 'Payment assignment checks Business entitlement before updating mappings') from management_result;
select extensions.ok(proof @> '{"posPolicy":true}', 'Restricted Business cannot change POS policy') from management_result;
select extensions.ok(proof @> '{"operationsPolicy":true}', 'Restricted Business cannot change fulfilment policy') from management_result;
select extensions.ok(not sellertray_private.management_candidate_enforced()
 and not has_function_privilege('authenticated','sellertray_private.check_shared_management(uuid,uuid,boolean)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.management_candidate_enforced()','EXECUTE'),
 'The rehearsal restores compatibility and exposes no client cutover control');

-- Current display projection uses server time and identity, not a
-- caller-selected C2 time. Legacy compatibility is still the live gate.
select extensions.ok((select x->>'runtimeAuthority'='business_compatibility' and x->>'runtimeCutoverActive'='false'
 and x->>'tenantId'=f.tenant_id::text and x->>'branchId'=f.branch_b_id::text
 and (x->>'resolvedAt')::timestamptz=now()
 from c2_branch_resolver_fixture f cross join lateral
 (select public.get_sellertray_current_branch_access(f.tenant_id,f.branch_b_id) x) q),
 'Current Branch access is server-timed and does not claim runtime cutover');
select extensions.ok((select x->>'accessMode'='read_only' and x->>'reasonCode'='branch_inactive'
 and x->>'recoveryAction'='review_branch'
 from c2_branch_resolver_fixture f cross join lateral
 (select public.get_sellertray_current_branch_access(f.tenant_id,f.branch_a_id) x) q),
 'Inactive Branch exposes a distinct current access restriction');
select extensions.throws_ok((select format('select public.get_sellertray_current_branch_access(%L,%L)',gen_random_uuid(),branch_b_id)
 from c2_branch_resolver_fixture),'42501','SellerTray Branch read access required','Cross-Business Branch identity is denied');
select extensions.ok(not has_function_privilege('anon','public.get_sellertray_current_branch_access(uuid,uuid)','EXECUTE')
 and not has_function_privilege('service_role','public.get_sellertray_current_branch_access(uuid,uuid)','EXECUTE'),
 'Current merchant projection cannot be called anonymously or by service-role impersonation');

select extensions.ok((select x->>'actorUserId'=f.actor_user_id::text
 and (x->>'offlineValidUntil')::timestamptz <= (x->>'resolvedAt')::timestamptz+interval '24 hours'
 from c2_branch_resolver_fixture f cross join lateral
 (select public.get_sellertray_current_branch_access(f.tenant_id,f.branch_b_id) x) q
 where x->>'accessMode'='full'),'Current writable projection is actor-bound and offline deadline is bounded');
select extensions.ok((select x->'offlineValidUntil'='null'::jsonb
 from c2_branch_resolver_fixture f cross join lateral
 (select public.get_sellertray_current_branch_access(f.tenant_id,f.branch_a_id) x) q),
 'Inactive Branch cannot receive an offline lease');

-- Execute the real projection at a deterministic point just before B expires.
-- Restore the production clock and switch even on a successful rehearsal.
create function pg_temp.lease_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_branch_resolver_fixture%rowtype;
 baseline text:=pg_get_functiondef('public.get_sellertray_current_branch_access(uuid,uuid)'::regprocedure);
 result jsonb;
begin
 select * into strict f from c2_branch_resolver_fixture;
 begin
   execute $ddl$create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
$ddl$;
   execute replace(baseline,'v_now timestamptz:=now();','v_now timestamptz:=''2026-10-19T23:30Z'';');
   result:=jsonb_build_object('active',public.get_sellertray_current_branch_access(f.tenant_id,f.branch_b_id),
     'missing',public.get_sellertray_current_branch_access(f.tenant_id,f.branch_d_id));
   execute replace(baseline,'v_now timestamptz:=now();','v_now timestamptz:=''2026-10-20T00:00Z'';');
   result:=result||jsonb_build_object('expired',public.get_sellertray_current_branch_access(f.tenant_id,f.branch_b_id));
   raise exception 'Restore projection' using errcode='ZX781';
 exception when sqlstate 'ZX781' then return result;
 end;
end;
$proof$;
create temp table lease_result as select pg_temp.lease_proof() proof;
select extensions.ok(proof#>>'{active,accessMode}'='full'
 and (proof#>>'{active,offlineValidUntil}')::timestamptz='2026-10-20T00:00Z'::timestamptz,
 'Covered Branch gets only the remaining thirty minutes of its term') from lease_result;
select extensions.ok(proof->'missing' @> '{"accessMode":"read_only","offlineValidUntil":null}',
 'Uncovered sibling receives no offline lease') from lease_result;
select extensions.ok(proof->'expired' @> '{"accessMode":"read_only","offlineValidUntil":null}',
 'At the exact Branch expiry instant no offline lease is issued') from lease_result;

-- The current commercial gate and target evidence remain distinct. In
-- particular a legacy-only writable Branch is not a C2-entitled Branch.
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok((select public.sellertray_current_branch_operational_access_internal(tenant_id,branch_d_id,actor_user_id)
  and not public.sellertray_current_branch_operational_access_internal(tenant_id,branch_a_id,actor_user_id)
  and not public.sellertray_current_branch_operational_access_internal(tenant_id,branch_d_id,gen_random_uuid())
  from c2_branch_resolver_fixture),'Current operation requires writable Business, active Branch and current assigned actor');
select extensions.ok((select x->>'currentCanWrite'='true' and x->>'candidateCanWrite'='false'
  and x->>'runtimeCutoverActive'='false' and x->>'candidateReasonCode'='subscription_missing'
  from c2_branch_resolver_fixture f cross join lateral
  (select public.sellertray_branch_runtime_cutover_candidate_internal(f.tenant_id,f.branch_d_id,f.actor_user_id) x) q),
  'Legacy-only Branch keeps current access but cannot manufacture target entitlement');
select extensions.throws_ok((select format('select public.sellertray_branch_runtime_cutover_candidate_internal(%L,%L,%L)',
  tenant_id,branch_b_id,gen_random_uuid()) from c2_branch_resolver_fixture),
  '42501','SellerTray Branch read access required','Target inspection cannot use an unrelated actor');
select extensions.ok(not has_function_privilege('authenticated','public.sellertray_current_branch_operational_access_internal(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.sellertray_branch_runtime_cutover_candidate_internal(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.sellertray_branch_runtime_cutover_candidate_internal(uuid,uuid,uuid)','EXECUTE'),
 'Internal actor-bearing operational and candidate checks cannot be invoked by merchant clients');
select extensions.ok((select bool_and(position('sellertray_current_branch_operational_access_internal(' in pg_get_functiondef(signature::regprocedure))>0)
  from (values ('public.create_sellertray_pos_order_atomic(uuid,uuid,uuid,uuid,text,text,text,jsonb)'),
    ('public.create_sellertray_pos_order_idempotent(uuid,uuid,uuid,uuid,text,text,text,jsonb,uuid)'),
    ('public.apply_sellertray_inventory_operation(uuid,uuid,uuid,uuid,text,numeric,text,text,text,text,uuid)'),
    ('public.checkout_sellertray_pos_sale(uuid,uuid,jsonb,boolean,uuid,uuid)'),
    ('public.record_sellertray_shift_cash_movement(uuid,uuid,text,numeric,text,text,text,text,uuid)'),
    ('public.receive_sellertray_purchase_order(uuid,uuid,text,text,jsonb)')) commands(signature)),
  'All six enumerated command boundaries consume the current shared operational check');
select extensions.throws_ok((select format('select public.create_sellertray_pos_order_atomic(%L::uuid,%L::uuid,%L::uuid,null::uuid,null::text,null::text,null::text,%L::jsonb)',
 tenant_id,branch_a_id,actor_user_id,'[]') from c2_branch_resolver_fixture),
 '42501','You do not have access to sell from this Branch','Actual POS command cannot start a sale in an inactive Branch');
-- AI uses the selected Branch for service access, without changing legacy
-- Business-wide management report semantics or inventing a target grant.
select set_config('request.jwt.claim.sub',(select actor_user_id::text from c2_branch_resolver_fixture),true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.ok((select a->>'currentAllowed'='true' and a->>'targetEntitlementAllows'='false'
 and a->>'branchId'=f.branch_d_id::text and a->>'dataScope'='business_management_reports'
 from c2_branch_resolver_fixture f cross join lateral
 (select public.get_sellertray_ai_insight_access(f.tenant_id,f.branch_d_id) a) q),
 'Legacy-only active Branch permits current AI but does not manufacture a C2 AI grant');
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
select extensions.ok((select not (public.get_sellertray_ai_insight_access(tenant_id,branch_d_id)->>'currentAllowed')::boolean
 from c2_branch_resolver_fixture),'Candidate requires the AI grant on the selected Branch');
select extensions.throws_ok((select format('select public.sellertray_ai_insight_context_for_branch(%L,%L,30)',tenant_id,branch_d_id)
 from c2_branch_resolver_fixture),'42501','AI access is restricted for this Branch. Review Billing or select an available Branch.',
 'Missing Branch grant prevents AI context assembly under active Business');
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select false$$;
select extensions.ok((select not (public.get_sellertray_ai_insight_access(tenant_id,branch_a_id)->>'currentAllowed')::boolean
 from c2_branch_resolver_fixture),'Inactive Branch cannot use current AI service');
select extensions.throws_ok((select format('select public.get_sellertray_ai_insight_access(%L,%L)',tenant_id,gen_random_uuid())
 from c2_branch_resolver_fixture),'42501','SellerTray Branch read access required','Unknown Branch cannot authorize AI');
select extensions.throws_ok((select format('select public.get_sellertray_ai_insight_access(%L,%L)',gen_random_uuid(),branch_d_id)
 from c2_branch_resolver_fixture),'42501','Owner or Manager report access is required for SellerTray AI insights','Unrelated Business denied before AI context');
select extensions.ok(not has_function_privilege('anon','public.get_sellertray_ai_insight_access(uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.sellertray_ai_insight_context_for_branch(uuid,uuid,integer)','EXECUTE'),
 'AI access and context require authenticated merchant identity');
update public.tenant_subscriptions s set status='suspended' from c2_branch_resolver_fixture f where s.tenant_id=f.tenant_id;
select extensions.throws_ok((select format('select public.sellertray_ai_insight_context_for_branch(%L,%L,30)',tenant_id,branch_d_id)
 from c2_branch_resolver_fixture),'42501','AI access is restricted for this Branch. Review Billing or select an available Branch.',
 'Actual AI context fails closed after current commercial restriction');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok((select not public.sellertray_current_branch_operational_access_internal(tenant_id,branch_d_id,actor_user_id)
  from c2_branch_resolver_fixture),'Current commercial restriction remains enforced on an otherwise permitted Branch');
select extensions.throws_ok((select format('select public.create_sellertray_pos_order_idempotent(%L::uuid,%L::uuid,%L::uuid,null::uuid,null::text,null::text,null::text,%L::jsonb,%L::uuid)',
 tenant_id,branch_d_id,actor_user_id,'[]',gen_random_uuid()) from c2_branch_resolver_fixture),
 '42501','SellerTray subscription is read-only','Actual replay draft command revalidates current commercial access');


select extensions.ok(
  position('sellertray_current_branch_commercial_access_internal' in pg_get_functiondef('public.sellertray_current_branch_operational_access_internal(uuid,uuid,uuid)'::regprocedure))>0
  and position('orderdesk_subscription_can_write' in pg_get_functiondef('public.sellertray_current_branch_commercial_access_internal(uuid,uuid)'::regprocedure))>0
  and position('sellertray_user_can_operate_branch' in pg_get_functiondef('public.sellertray_current_branch_operational_access_internal(uuid,uuid,uuid)'::regprocedure))>0,
  'Common predicate retains commercial AND operator Branch authority underlying existing source contracts');
select extensions.ok((select bool_and(position('sellertray_current_branch_operational_access_internal(' in pg_get_functiondef(signature::regprocedure))>0)
  from (values ('public.create_sellertray_stock_transfer(uuid,uuid,uuid,text,text,jsonb,uuid)'),
    ('public.dispatch_sellertray_stock_transfer(uuid,uuid,uuid)'),
    ('public.receive_sellertray_stock_transfer(uuid,uuid,uuid)'),
    ('public.cancel_sellertray_stock_transfer(uuid,uuid,text,uuid)'),
    ('public.start_sellertray_stock_count(uuid,uuid,text,text,uuid)'),
    ('public.capture_sellertray_stock_count_item(uuid,uuid,uuid,uuid,numeric,uuid)'),
    ('public.submit_sellertray_stock_count(uuid,uuid,uuid)'),
    ('public.apply_sellertray_stock_count(uuid,uuid,uuid)'),
    ('public.return_sellertray_pos_sale(uuid,uuid,uuid,text,jsonb,text,text)'),
    ('public.record_sellertray_business_expense(uuid,uuid,text,uuid,uuid,text,numeric,text,text,text,uuid)'),
    ('public.collect_sellertray_customer_receivable(uuid,uuid,uuid,numeric,uuid)'),
    ('public.confirm_sellertray_offline_payment(uuid,uuid,text)')) commands(signature)),
  'All twelve additional stock, return, expense and human-payment commands consume shared current access');
select extensions.ok((select bool_and(position('sellertray_user_can_manage_order_payment' in pg_get_functiondef(signature::regprocedure))>0)
  from (values ('public.collect_sellertray_customer_receivable(uuid,uuid,uuid,numeric,uuid)'),('public.confirm_sellertray_offline_payment(uuid,uuid,text)')) commands(signature)),
  'Both human-payment commands retain the existing separate order-payment permission');
select extensions.throws_ok((select format('select public.start_sellertray_stock_count(%L,%L,%L,%L,%L)',
 tenant_id,branch_d_id,'C2 restricted count','Test current access',actor_user_id) from c2_branch_resolver_fixture),
 '42501','SellerTray subscription is read-only','Stock-count creation is blocked by current commercial restriction');
select extensions.throws_ok((select format('select public.create_sellertray_stock_transfer(%L,%L,%L,%L,%L,%L::jsonb,%L)',
 tenant_id,branch_b_id,branch_d_id,'C2 restricted transfer','Test current access','[{}]',actor_user_id) from c2_branch_resolver_fixture),
 '42501','SellerTray subscription is read-only','Stock transfer creation is blocked by current commercial restriction');

-- Synthetic canonical complimentary commitment. No active grant or
-- provider/payment record is created; the whole fixture rolls back.
alter table c2_branch_resolver_fixture add column complimentary_id uuid default gen_random_uuid();
insert into public.sellertray_branch_subscriptions(
  id,tenant_id,branch_id,plan_profile_version_id,billing_cycle,committed_at,
  provenance_kind,provenance,creation_command_id,created_actor_kind,created_by_user_id,
  complimentary_requested_start,complimentary_requested_end
)
select complimentary_id,tenant_id,branch_d_id,plan_b_version_id,'monthly',now(),
 'complimentary',jsonb_build_object('purpose','testing','reason','Synthetic pending complimentary commitment'),
 gen_random_uuid(),'platform_admin',actor_user_id,now(),now()+interval '720 hours'
from c2_branch_resolver_fixture;
insert into public.sellertray_branch_subscription_events(
  tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,actor_kind,actor_user_id,reason,details
)
select s.tenant_id,s.id,s.branch_id,s.creation_command_id,'created',s.committed_at,'platform_admin',s.created_by_user_id,
 'Synthetic pending complimentary commitment',jsonb_build_object('provenanceKind','complimentary')
from public.sellertray_branch_subscriptions s join c2_branch_resolver_fixture f on s.id=f.complimentary_id;

select extensions.ok((select x->>'provenanceKind'='complimentary' and x->>'complimentary'='true'
  and x->>'accessMode'='preparation' and x->'nextRenewalAt'='null'::jsonb
  and x->>'settlementQualified'='false' and x->>'fullySettled'='false'
  and x->>'runtimeCutoverActive'='false'
  from c2_branch_resolver_fixture f cross join lateral
  (select public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_d_id,now()) x) q),
  'Canonical complimentary commitment is explicitly non-paid and remains in preparation');
select extensions.ok((select a_oct15->>'provenanceKind'='legacy_compatibility' and a_oct15->>'complimentary'='false'
  and a_oct15->>'nextRenewalAt'='2027-03-15T00:00:00+00:00' from c2_branch_resolver_fixture),
  'Existing legacy term provenance and renewal remain unchanged');
select extensions.throws_ok((select format('update public.sellertray_branch_subscriptions set complimentary_requested_end=complimentary_requested_end+interval ''24 hours'' where id=%L',complimentary_id) from c2_branch_resolver_fixture),
 '55000','Complimentary subscription requested period is immutable','Existing complimentary commitment cannot be extended by editing its dates');
select extensions.throws_ok((select format('select public.transition_sellertray_branch_subscription(%L,%L,%L,now(),now()+interval ''720 hours'',now()+interval ''720 hours'',gen_random_uuid(),%L,%L,%L)',
 tenant_id,complimentary_id,'active','Synthetic prohibited activation','platform_admin',actor_user_id) from c2_branch_resolver_fixture),
 '23514',null,'Generic lifecycle cannot activate complimentary commitment before authorized command is ready');
select extensions.throws_ok((select format('update public.sellertray_branch_subscriptions set settlement_qualified_at=now(),fully_settled_at=now() where id=%L',complimentary_id) from c2_branch_resolver_fixture),
 '23514',null,'Complimentary commitment cannot be represented as paid settlement');
select extensions.ok((select s.lifecycle_status='pending' and s.entitlement_period_start is null and s.commercial_order_id is null
 and s.settlement_qualified_at is null and s.fully_settled_at is null
 from public.sellertray_branch_subscriptions s join c2_branch_resolver_fixture f on s.id=f.complimentary_id),
 'Denied activation and payment edits preserve the pending non-paid commitment');
select extensions.throws_ok((select format('insert into public.sellertray_branch_subscriptions(tenant_id,branch_id,plan_profile_version_id,billing_cycle,committed_at,provenance_kind,provenance,creation_command_id,created_actor_kind,created_by_user_id,complimentary_requested_start,complimentary_requested_end) values (%L,%L,%L,%L,now(),%L,%L::jsonb,gen_random_uuid(),%L,%L,now(),now()+interval ''2184 hours'')',
 tenant_id,branch_d_id,plan_b_version_id,'monthly','complimentary','{"purpose":"testing","reason":"Synthetic invalid duration"}','platform_admin',actor_user_id) from c2_branch_resolver_fixture),
 '23514',null,'Canonical database constraint independently denies a 91-day commitment');
select extensions.throws_ok((select format('select public.register_sellertray_branch_subscription_term(%L,%L,%L,%L,now(),null,null,null,false,null,null,null,%L,%L::jsonb,gen_random_uuid(),%L,%L)',
 tenant_id,branch_d_id,plan_b_version_id,'monthly','complimentary','{"purpose":"testing","reason":"Synthetic prohibited registration"}','platform_admin',actor_user_id) from c2_branch_resolver_fixture),
 '22023','Valid Branch Subscription provenance, command and actor kind are required','Existing generic term registration cannot create complimentary access');

-- Approved Policy C requires explicit, scoped Admin capability and MFA.
alter table c2_branch_resolver_fixture add column complimentary_cancel_command uuid default gen_random_uuid();
insert into public.platform_admins(user_id,role) select actor_user_id,'admin' from c2_branch_resolver_fixture;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',actor_user_id::text,true) from c2_branch_resolver_fixture;
select set_config('request.jwt.claims',jsonb_build_object('sub',actor_user_id,'role','authenticated','aal','aal1')::text,true) from c2_branch_resolver_fixture;
select extensions.ok(not has_function_privilege('authenticated','sellertray_private.authorize_sellertray_complimentary_admin_internal(uuid,uuid,text)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.authorize_sellertray_complimentary_admin_internal(uuid,uuid,text)','EXECUTE')
 and not has_function_privilege('authenticated','sellertray_private.cancel_sellertray_pending_complimentary_internal(uuid,uuid,uuid,text)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.cancel_sellertray_pending_complimentary_internal(uuid,uuid,uuid,text)','EXECUTE'),
 'New complimentary administration commands remain owner-only');
-- Exercise the public authenticated command as well as its private authority.
select extensions.ok(has_function_privilege('authenticated','public.sellertray_admin_complimentary(uuid,uuid,text,uuid,text,uuid,text,text,integer,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.sellertray_admin_complimentary(uuid,uuid,text,uuid,text,uuid,text,text,integer,uuid)','EXECUTE')
 and not has_function_privilege('service_role','public.sellertray_admin_complimentary(uuid,uuid,text,uuid,text,uuid,text,text,integer,uuid)','EXECUTE'),
 'Complimentary command requires the authenticated end-user transport');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L)',tenant_id,branch_d_id,'prepare_grant') from c2_branch_resolver_fixture),
 '42501','Verified administrator MFA is required','Public grant review denies AAL1');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L)',tenant_id,branch_d_id,'prepare_revoke') from c2_branch_resolver_fixture),
 '42501','Verified administrator MFA is required','Public revoke review denies AAL1');
select extensions.throws_ok((select format('select sellertray_private.authorize_sellertray_complimentary_admin_internal(%L,%L,%L)',tenant_id,branch_d_id,'revoke') from c2_branch_resolver_fixture),
 '42501','Verified administrator MFA is required','AAL1 cannot authorize complimentary administration');
select set_config('request.jwt.claims',jsonb_build_object('sub',actor_user_id,'role','authenticated','aal','aal2')::text,true) from c2_branch_resolver_fixture;
select extensions.ok((select not public.platform_admin_has_capability(actor_user_id,'admin.complimentary.grant',tenant_id,now())
 and not public.platform_admin_has_capability(actor_user_id,'admin.complimentary.revoke',tenant_id,now())
 and public.platform_admin_has_capability(actor_user_id,'admin.plans.manage',tenant_id,now()) from c2_branch_resolver_fixture),
 'Complimentary capabilities require explicit assignment even for Admin while unrelated fallback is preserved');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L)',tenant_id,branch_d_id,'prepare_grant') from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','Public review requires explicit grant capability even with MFA');
select extensions.throws_ok((select format('select sellertray_private.cancel_sellertray_pending_complimentary_internal(%L,%L,%L,%L)',tenant_id,complimentary_id,complimentary_cancel_command,'Synthetic pending cancellation') from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','MFA alone cannot cancel complimentary commitment');
insert into public.platform_admin_capability_grant_versions(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,effective_from,created_by_user_id,reason)
select actor_user_id,'admin.complimentary.revoke','tenant',tenant_id,true,now()-interval '2 minutes',actor_user_id,'Synthetic scoped revocation capability'
from c2_branch_resolver_fixture;
select extensions.ok((select sellertray_private.authorize_sellertray_complimentary_admin_internal(tenant_id,branch_d_id,'revoke')=actor_user_id
 and not public.platform_admin_has_capability(actor_user_id,'admin.complimentary.grant',tenant_id,now())
 and not public.platform_admin_has_capability(actor_user_id,'admin.complimentary.revoke',gen_random_uuid(),now()) from c2_branch_resolver_fixture),
 'Explicit revocation permission is Business scoped and does not authorize a grant');
select extensions.throws_ok((select format('select sellertray_private.authorize_sellertray_complimentary_admin_internal(%L,%L,%L)',tenant_id,gen_random_uuid(),'revoke') from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','Incorrect Branch is denied');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L)',tenant_id,gen_random_uuid(),'prepare_revoke') from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','Public review rejects a Branch outside the Business');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L)',tenant_id,branch_d_id,'prepare_revoke') from c2_branch_resolver_fixture),
 '23514','No current complimentary term','Pending complimentary commitment cannot be presented as an active grant');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L,%L)',tenant_id,branch_d_id,'prepare_revoke',gen_random_uuid()) from c2_branch_resolver_fixture),
 '22023','Review cannot include a command','Read-only review cannot carry a mutation command');
select extensions.ok((select x->>'status'='cancelled' and x->>'alreadyApplied'='false' from c2_branch_resolver_fixture f cross join lateral
 (select sellertray_private.cancel_sellertray_pending_complimentary_internal(f.tenant_id,f.complimentary_id,f.complimentary_cancel_command,'Synthetic pending cancellation') x) q),
 'Scoped MFA administrator can cancel a synthetic pending commitment');
select extensions.ok((select x->>'status'='cancelled' and x->>'alreadyApplied'='true' from c2_branch_resolver_fixture f cross join lateral
 (select sellertray_private.cancel_sellertray_pending_complimentary_internal(f.tenant_id,f.complimentary_id,f.complimentary_cancel_command,'Synthetic pending cancellation') x) q),
 'Matching cancellation replay is idempotent');
select extensions.throws_ok((select format('select sellertray_private.cancel_sellertray_pending_complimentary_internal(%L,%L,%L,%L)',tenant_id,complimentary_id,complimentary_cancel_command,'Different cancellation reason') from c2_branch_resolver_fixture),
 '23505','Branch Subscription lifecycle command is already used for different facts','Changed cancellation facts cannot reuse a command');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a join c2_branch_resolver_fixture f on f.tenant_id=a.tenant_id
 where a.action='complimentary_commitment_cancelled' and a.detail->>'commandId'=f.complimentary_cancel_command::text),
 'Pending cancellation and replay create exactly one Admin audit entry');
select extensions.ok((select s.lifecycle_status='cancelled' and s.activated_at is null and s.settlement_qualified_at is null
 from public.sellertray_branch_subscriptions s join c2_branch_resolver_fixture f on s.id=f.complimentary_id),
 'Cancellation creates no paid or operational entitlement');
insert into public.platform_admin_capability_grant_versions(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,effective_from,created_by_user_id,reason)
select actor_user_id,'admin.complimentary.revoke','tenant',tenant_id,false,now()-interval '1 minute',actor_user_id,'Synthetic explicit revocation denial'
from c2_branch_resolver_fixture;
select extensions.throws_ok((select format('select sellertray_private.cancel_sellertray_pending_complimentary_internal(%L,%L,%L,%L)',tenant_id,complimentary_id,complimentary_cancel_command,'Synthetic pending cancellation') from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','Explicit denial blocks even exact replay');
select extensions.throws_ok((select format('select public.sellertray_admin_complimentary(%L,%L,%L,%L,%L,null,null,null,null,%L)',tenant_id,branch_d_id,'revoke',complimentary_cancel_command,'Synthetic pending cancellation',complimentary_id) from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','Explicitly revoked capability blocks public command replay');
select extensions.throws_ok((select format('select public.transition_sellertray_branch_subscription(%L,%L,%L,now(),null,null,%L,%L,%L,%L)',tenant_id,complimentary_id,'cancelled',complimentary_cancel_command,'Synthetic pending cancellation','platform_admin',actor_user_id) from c2_branch_resolver_fixture),
 '42501','Scoped complimentary administration capability required','Generic lifecycle route also denies revoked authority');

select extensions.ok(not has_function_privilege('anon','sellertray_private.assess_sellertray_complimentary_prerequisites_internal(uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','sellertray_private.assess_sellertray_complimentary_prerequisites_internal(uuid,uuid)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.assess_sellertray_complimentary_prerequisites_internal(uuid,uuid)','EXECUTE'),
 'Complimentary prerequisite assessment remains owner-only');
select extensions.ok((select x->>'prerequisitesSatisfied'='false' and x->>'settledSetupEvidenceFound'='false'
 and x->>'masterAgreementAccepted'='false' and x->>'grantAuthorized'='false'
 and x->>'runtimeCutoverActive'='false'
 from c2_branch_resolver_fixture f cross join lateral
 (select sellertray_private.assess_sellertray_complimentary_prerequisites_internal(f.tenant_id,f.branch_d_id) x) q),
 'A Branch without legal or setup evidence cannot receive complimentary activation');
select extensions.throws_ok((select format('select sellertray_private.assess_sellertray_complimentary_prerequisites_internal(%L,%L)',gen_random_uuid(),branch_d_id) from c2_branch_resolver_fixture),
 '42501','Active SellerTray Business and Branch are required','Cross-Business assessment is denied');

select extensions.ok((select summary_oct15->>'complimentaryEntitledBranchCount'='0'
 and summary_oct15->>'nonComplimentaryEntitledBranchCount'='2' from c2_branch_resolver_fixture),
 'Existing legacy/provisional coverage remains separately counted without claiming paid revenue');

select * from extensions.finish();
rollback;
