begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(112);

create temp table oa5_billing_runtime_fixture (
  admin_user_id uuid not null,
  owner_user_id uuid not null,
  manager_user_id uuid not null,
  tenant_id uuid not null,
  branch_id uuid,
  agreement_version_id uuid,
  acceptance_command_id uuid not null,
  purchase_command_id uuid not null,
  purchase jsonb
) on commit drop;

insert into oa5_billing_runtime_fixture(
  admin_user_id,owner_user_id,manager_user_id,tenant_id,
  acceptance_command_id,purchase_command_id
) values (
  gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
  gen_random_uuid(),gen_random_uuid()
);

insert into auth.users(id,email,aud,role,created_at,updated_at)
select admin_user_id,'oa5-billing-admin-'||substr(admin_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from oa5_billing_runtime_fixture
union all
select owner_user_id,'oa5-billing-owner-'||substr(owner_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from oa5_billing_runtime_fixture
union all
select manager_user_id,'oa5-billing-manager-'||substr(manager_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from oa5_billing_runtime_fixture;

insert into public.platform_admins(user_id,role)
select admin_user_id,'admin' from oa5_billing_runtime_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,
       'OA5 Billing Runtime Authority Business',
       'oa5-billing-runtime-'||substr(tenant_id::text,1,8),
       'O5B',
       'trial'
from oa5_billing_runtime_fixture;

insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner' from oa5_billing_runtime_fixture
union all
select tenant_id,manager_user_id,'manager' from oa5_billing_runtime_fixture;

update oa5_billing_runtime_fixture f
set branch_id=b.id
from public.branches b
where b.tenant_id=f.tenant_id and b.is_default=true;

select public.publish_sellertray_subscription_price_pair_admin(
  'business','NGN',1000,7.5,now()-interval '1 minute',
  'OA5 Billing runtime authority subscription price',admin_user_id
)
from oa5_billing_runtime_fixture;

select public.publish_sellertray_branch_setup_price_admin(
  'NGN',2500,7.5,now()-interval '1 minute',
  'OA5 Billing runtime authority Branch setup price',admin_user_id
)
from oa5_billing_runtime_fixture;

update oa5_billing_runtime_fixture f
set agreement_version_id=public.publish_sellertray_master_agreement_admin(
  'oa5-billing-runtime-'||substr(f.admin_user_id::text,1,8),
  'SellerTray Master Agreement',
  'OA5 Billing runtime authority regression agreement.',
  now()-interval '30 seconds',
  'Publish OA5 Billing runtime authority regression agreement',
  f.admin_user_id
);

select public.accept_sellertray_master_agreement(
  f.tenant_id,
  f.agreement_version_id,
  'OA5 Billing Owner',
  jsonb_build_object('channel','merchant_web','authority_confirmed',true),
  f.acceptance_command_id,
  f.owner_user_id
)
from oa5_billing_runtime_fixture f;

-- First reproduce the live legacy outlier shape that motivated the status audit:
-- a manual active flag with no governed order, period or entitlement evidence.
update public.tenant_subscriptions s
set status='active',
    current_period_start=null,
    current_period_end=null,
    grace_ends_at=null,
    updated_at=now()
from oa5_billing_runtime_fixture f
where s.tenant_id=f.tenant_id;

select extensions.ok(
  (select s.status='active'
          and s.current_period_start is null
          and s.current_period_end is null
          and not exists(
            select 1 from public.sellertray_commercial_entitlement_events e
            where e.tenant_id=s.tenant_id
          )
          and not exists(
            select 1 from public.sellertray_commercial_orders o
            where o.tenant_id=s.tenant_id
          )
   from public.tenant_subscriptions s
   join oa5_billing_runtime_fixture f on f.tenant_id=s.tenant_id),
  'fixture reproduces legacy active status without governed purchase or entitlement truth'
);

select extensions.ok(
  (select public.get_sellertray_onboarding_state_core(f.tenant_id) #>> '{nextAction,code}'='select_plan'
          and public.get_sellertray_onboarding_state_core(f.tenant_id) #>> '{nextAction,surface}'='merchant_web'
   from oa5_billing_runtime_fixture f),
  'onboarding projection alone can still say select_plan for the stale active compatibility shape'
);

select extensions.ok(
  (select not public.sellertray_business_is_preparing(f.tenant_id)
   from oa5_billing_runtime_fixture f),
  'semantic preparation authority rejects the stale active compatibility shape'
);

select extensions.ok(
  (select not (public.get_sellertray_commercial_billing_center(f.tenant_id,f.owner_user_id)->>'canPurchaseInitial')::boolean
   from oa5_billing_runtime_fixture f),
  'Billing does not broaden first-purchase authority merely because onboarding projects select_plan'
);

-- Restore the actual pre-C2 preparation compatibility state. No free-trial
-- product behavior is inferred from this storage value; the semantic helper owns
-- the meaning consumed by Billing.
update public.tenant_subscriptions s
set status='trial',
    current_period_start=null,
    current_period_end=null,
    grace_ends_at=null,
    updated_at=now()
from oa5_billing_runtime_fixture f
where s.tenant_id=f.tenant_id;

select extensions.ok(
  (select public.sellertray_business_is_preparing(f.tenant_id)
   from oa5_billing_runtime_fixture f),
  'semantic preparation authority accepts the proven pre-C2 first-purchase state'
);

select extensions.ok(
  (select (public.get_sellertray_commercial_billing_center(f.tenant_id,f.owner_user_id)->>'canPurchaseInitial')::boolean
   from oa5_billing_runtime_fixture f),
  'Billing Owner eligibility consumes semantic preparation authority'
);

select extensions.ok(
  (select not (public.get_sellertray_commercial_billing_center(f.tenant_id,f.manager_user_id)->>'canPurchaseInitial')::boolean
   from oa5_billing_runtime_fixture f),
  'Billing Manager remains unable to create the initial purchase'
);

select extensions.ok(
  (select public.get_sellertray_commercial_billing_center(f.tenant_id,f.owner_user_id)->>'initialPurchaseActionCode'='select_plan'
          and public.get_sellertray_commercial_billing_center(f.tenant_id,f.owner_user_id)->>'initialPurchaseActionSurface'='merchant_web'
   from oa5_billing_runtime_fixture f),
  'Billing response contract continues to expose canonical initial-purchase action metadata'
);

update oa5_billing_runtime_fixture f
set purchase=public.create_sellertray_initial_installment_purchase_merchant(
  f.tenant_id,
  'business',
  'NGN',
  array[f.branch_id],
  'two_installment_70_30',
  f.purchase_command_id,
  f.owner_user_id
);
-- Real Merchant first-purchase entry now owns automatic exact registration
-- and one managed preparation pass. Its result is independent of acceptance
-- and payment. A missing template is a recoverable exception, not legacy.
select extensions.ok(
 (select count(*)=1 and bool_and(p.subject_kind='installment_obligation'
   and p.subject_id=(f.purchase->>'installmentObligationId')::uuid
   and p.orchestration_actor_user_id=f.owner_user_id
   and p.status in ('resolved','retryable','manual_attention'))
  from public.sellertray_agreement_package_processing p
  where p.tenant_id=f.tenant_id and p.commercial_order_id=(f.purchase->>'commercialOrderId')::uuid),
 'Fresh Owner purchase automatically registers and attempts its exact installment document')
from oa5_billing_runtime_fixture f;


select extensions.ok(
  (select purchase->>'commercialOrderId' is not null
          and purchase->>'idempotentReplay'='false'
   from oa5_billing_runtime_fixture),
  'Merchant first-purchase command accepts the same semantic preparation state advertised by Billing'
);

select extensions.ok(
  (select (
    public.create_sellertray_initial_installment_purchase_merchant(
      f.tenant_id,'business','NGN',array[f.branch_id],
      'two_installment_70_30',f.purchase_command_id,f.owner_user_id
    )->>'commercialOrderId'
  )=(f.purchase->>'commercialOrderId')
  from oa5_billing_runtime_fixture f),
  'exact Merchant purchase command replay remains idempotent after onboarding advances'
);

select extensions.is(
  (select count(*)::integer
   from public.sellertray_commercial_orders o
   join oa5_billing_runtime_fixture f on f.tenant_id=o.tenant_id),
  1,
  'canonical eligibility convergence never duplicates the initial commercial order'
);

select extensions.ok(
  (select not (public.get_sellertray_commercial_billing_center(f.tenant_id,f.owner_user_id)->>'canPurchaseInitial')::boolean
   from oa5_billing_runtime_fixture f),
  'Billing closes initial-purchase eligibility after the governed order exists'
);

select extensions.ok(
  strpos(
    lower(pg_get_functiondef('public.get_sellertray_commercial_billing_center(uuid,uuid)'::regprocedure)),
    'sellertray_business_is_preparing(p_tenant_id)'
  )>0
  and strpos(
    replace(lower(pg_get_functiondef('public.get_sellertray_commercial_billing_center(uuid,uuid)'::regprocedure)),' ',''),
    's.status=''trial'''
  )=0,
  'Billing Center uses semantic preparation authority instead of a raw trial predicate'
);

select extensions.ok(
  strpos(
    replace(lower(pg_get_functiondef('public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)'::regprocedure)),' ',''),
    's.status=''trial'''
  )>0
  and strpos(
    lower(pg_get_functiondef('public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)'::regprocedure)),
    'pre-c2 runtime compatibility state'
  )>0
  and strpos(
    lower(pg_get_functiondef('public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)'::regprocedure)),
    'get_sellertray_onboarding_state_core'
  )=0,
  'shared first-purchase core retains the pre-C2 write compatibility guard'
);

select extensions.ok(
  (select p.prosecdef
   from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where n.nspname='public' and p.oid='public.get_sellertray_commercial_billing_center(uuid,uuid)'::regprocedure)
  and not (select p.prosecdef
           from pg_proc p join pg_namespace n on n.oid=p.pronamespace
           where n.nspname='public' and p.oid='public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)'::regprocedure),
  'Billing SECURITY DEFINER and shared-core invoker boundaries remain unchanged'
);

select extensions.ok(
  has_function_privilege('service_role','public.get_sellertray_commercial_billing_center(uuid,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.get_sellertray_commercial_billing_center(uuid,uuid)','EXECUTE')
  and not has_function_privilege('anon','public.get_sellertray_commercial_billing_center(uuid,uuid)','EXECUTE')
  and has_function_privilege('service_role','public.create_sellertray_initial_installment_purchase_merchant(uuid,text,text,uuid[],text,uuid,uuid)','EXECUTE')
  and has_function_privilege('service_role','public.create_sellertray_initial_installment_purchase_admin(uuid,text,text,uuid[],text,text,text,uuid)','EXECUTE')
  and not exists(select 1 from (values ('service_role'),('authenticated'),('anon')) r(role_name)
    where has_function_privilege(role_name,'public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)','EXECUTE')
       or has_function_privilege(role_name,'public.create_sellertray_initial_installment_purchase_admin_impl(uuid,text,text,uuid[],text,text,text,uuid)','EXECUTE')),
  'Billing and authorized Merchant/Admin entry points remain service-role only; raw purchase helpers are owner-only in the candidate'
);

-- The source candidate deliberately closes the previous direct service
-- grants, rather than exposing a second unauthorised queue registration path.
-- Prove both invoker helpers register only on their completed fresh return,
-- and the wrappers remain the sole managed service entry points.
select extensions.ok(
 not exists(select 1 from (values
  ('public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)'),
  ('public.create_sellertray_initial_installment_purchase_admin_impl(uuid,text,text,uuid[],text,text,text,uuid)')
 ) v(signature) join pg_catalog.pg_proc p on p.oid=to_regprocedure(v.signature)
 cross join lateral (select pg_get_functiondef(p.oid) d) x
 where p.prosecdef or strpos(x.d,'register_agreement_processing_internal')<=strpos(x.d,'''idempotentReplay'',true')
   or strpos(x.d,'register_agreement_processing_internal')<=strpos(x.d,'''sellertray_create_initial_installment_purchase''')
   or strpos(x.d,'register_agreement_processing_internal')>=strpos(x.d,'''idempotentReplay'',false'))
 and not exists(select 1 from (values
  ('public.create_sellertray_initial_installment_purchase_merchant(uuid,text,text,uuid[],text,uuid,uuid)'),
  ('public.create_sellertray_initial_installment_purchase_admin(uuid,text,text,uuid[],text,text,text,uuid)')
 ) v(signature) join pg_catalog.pg_proc p on p.oid=to_regprocedure(v.signature)
 cross join lateral (select pg_get_functiondef(p.oid) d) x
 where not p.prosecdef or strpos(x.d,'register_agreement_processing_internal')<>0
   or strpos(x.d,'ensure_sellertray_agreement_package_managed')=0),
 'Both legacy producers register after durable creation evidence and never on exact replay; their authorized wrappers initiate one managed preparation');

-- Qualify the Admin producer independently of the existing Merchant fixture.
-- Use the already published synthetic price and keep the separate Business
-- unaccepted so the actual Master prerequisite must remain effective.
create function pg_temp.prove_legacy_admin_producer() returns jsonb language plpgsql as $admin_proof$
declare
 f oa5_billing_runtime_fixture%rowtype;
 v_tenant uuid:=gen_random_uuid();
 v_branch uuid;
 v_reference text:='ST-ADMIN-PROOF-'||gen_random_uuid()::text;
 v_purchase jsonb;
 v_replay jsonb;
 v_processing jsonb;
 v_order uuid;
 v_obligation uuid;
 v_wrapper_denied boolean:=false;
 v_impl_denied boolean:=false;
 v_proof jsonb;
begin
 select * into strict f from oa5_billing_runtime_fixture;
 begin
   insert into public.tenants(id,name,slug,merchant_code,subscription_status)
     values(v_tenant,'OA5 Admin producer proof','oa5-admin-producer-'||left(v_tenant::text,8),'O5X','trial');
   insert into public.tenant_members(tenant_id,user_id,role) values(v_tenant,f.owner_user_id,'owner');
   select id into strict v_branch from public.branches where tenant_id=v_tenant and is_default;
   begin
     perform public.create_sellertray_initial_installment_purchase_admin(v_tenant,'business','NGN',array[v_branch],
       'two_installment_70_30',v_reference,'Synthetic unauthorized Admin wrapper invocation',f.owner_user_id);
   exception when insufficient_privilege then v_wrapper_denied:=true; end;
   begin
     perform public.create_sellertray_initial_installment_purchase_admin_impl(v_tenant,'business','NGN',array[v_branch],
       'two_installment_70_30',v_reference,'Synthetic unauthorized Admin helper invocation',f.owner_user_id);
   exception when insufficient_privilege then v_impl_denied:=true; end;
   v_purchase:=public.create_sellertray_initial_installment_purchase_admin(v_tenant,'business','NGN',array[v_branch],
     'two_installment_70_30',v_reference,'Synthetic authorized Admin producer proof',f.admin_user_id);
   v_order:=(v_purchase->>'commercialOrderId')::uuid;
   v_obligation:=(v_purchase->>'installmentObligationId')::uuid;
   select to_jsonb(p) into strict v_processing from public.sellertray_agreement_package_processing p
     where p.tenant_id=v_tenant and p.commercial_order_id=v_order and p.installment_obligation_id=v_obligation;
   v_replay:=public.create_sellertray_initial_installment_purchase_admin(v_tenant,'business','NGN',array[v_branch],
     'two_installment_70_30',v_reference,'Synthetic authorized Admin producer proof',f.admin_user_id);
   v_proof:=jsonb_build_object(
     'authority',v_wrapper_denied and v_impl_denied,
     'registration',v_purchase->>'idempotentReplay'='false'
       and v_processing @> jsonb_build_object('subject_kind','installment_obligation','subject_id',v_obligation,
         'orchestration_actor_user_id',f.admin_user_id,'status','retryable','attempt_count',0,'last_result_code','master_acceptance_required')
       and (select count(*)=1 from public.sellertray_agreement_package_processing p where p.tenant_id=v_tenant),
     'replay',v_replay @> jsonb_build_object('commercialOrderId',v_order,'installmentObligationId',v_obligation,'idempotentReplay',true)
       and v_processing=(select to_jsonb(p) from public.sellertray_agreement_package_processing p where p.tenant_id=v_tenant and p.commercial_order_id=v_order)
       and (select count(*)=1 from public.sellertray_commercial_orders o where o.tenant_id=v_tenant),
     'noFabrication',not exists(select 1 from public.sellertray_master_agreement_acceptances a where a.tenant_id=v_tenant)
       and not exists(select 1 from public.sellertray_commercial_order_forms o where o.tenant_id=v_tenant)
       and not exists(select 1 from public.sellertray_commercial_direct_payment_confirmations p where p.tenant_id=v_tenant)
       and not exists(select 1 from public.sellertray_commercial_installment_payment_confirmations p where p.tenant_id=v_tenant)
       and not exists(select 1 from public.sellertray_commercial_entitlement_events e where e.tenant_id=v_tenant),
     'diagnostics',jsonb_build_object('purchase',v_purchase,'processing',v_processing,'replay',v_replay));
   raise exception 'Rollback Admin producer proof' using errcode='ZX928';
 exception when sqlstate 'ZX928' then return v_proof;
 end;
end;
$admin_proof$;
create temp table legacy_admin_producer_proof as select pg_temp.prove_legacy_admin_producer() proof;
select extensions.diag((proof->'diagnostics')::text) from legacy_admin_producer_proof
 where not (proof @> '{"authority":true,"registration":true,"replay":true,"noFabrication":true}'::jsonb);
select extensions.ok((select proof @> '{"authority":true,"registration":true}' from legacy_admin_producer_proof),
 'Admin first-purchase wrapper retains role checks, registers one exact installment-obligation subject and waits for Master acceptance without consuming an attempt');
select extensions.ok((select proof @> '{"replay":true,"noFabrication":true}' from legacy_admin_producer_proof),
 'Admin exact purchase replay retains the original processing row without fabricating legal or payment authority');

select extensions.ok(
  to_regprocedure('public.sellertray_business_is_preparing(uuid)') is not null
  and to_regprocedure('public.get_sellertray_commercial_billing_center(uuid,uuid)') is not null
  and to_regprocedure('public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)') is not null
  and to_regprocedure('public.create_sellertray_initial_installment_purchase_merchant(uuid,text,text,uuid[],text,uuid,uuid)') is not null,
  'semantic preparation, Billing and first-purchase function signatures remain intact'
);

select extensions.ok(
  (select count(*)=1
   from public.tenant_subscriptions s
   join oa5_billing_runtime_fixture f on f.tenant_id=s.tenant_id),
  'regression leaves one compatibility subscription row and creates no competing subscription truth'
);

-- A future compatibility trial date cannot unlock an incomplete governed purchase.
-- This is a rollback-only synthetic fixture, not a hosted subscription action.
update public.tenant_subscriptions s
set status='trial',trial_ends_at=now()+interval '30 days'
from oa5_billing_runtime_fixture f
where s.tenant_id=f.tenant_id;

select extensions.ok(
  (select public.sellertray_has_governed_subscription_purchase(f.tenant_id)
          and not public.orderdesk_subscription_can_write(f.tenant_id)
   from oa5_billing_runtime_fixture f),
  'Future legacy trial expiry does not restore operational writes after governed purchase'
);
select extensions.ok(
  (select count(*)=0
   from public.sellertray_commercial_entitlement_events e
   join oa5_billing_runtime_fixture f on f.tenant_id=e.tenant_id),
  'Changing synthetic compatibility trial expiry does not fabricate commercial entitlement evidence'
);

-- C2 read-only assessment: no mutation or access grant is implied.
select extensions.ok(
  has_function_privilege('service_role','public.assess_sellertray_commercial_purchase_recovery_internal(uuid,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.assess_sellertray_commercial_purchase_recovery_internal(uuid,uuid)','EXECUTE')
  and not has_function_privilege('anon','public.assess_sellertray_commercial_purchase_recovery_internal(uuid,uuid)','EXECUTE'),
  'Recovery assessment is internal only');
select extensions.ok((select r->>'reviewCode'='review_unpaid_purchase'
  and r->>'cancellationAuthorized'='false' and r->>'replacementAuthorized'='false'
  and r->>'requiresAuthorizedReview'='true' and r->>'runtimeCutoverActive'='false'
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),
  'Unpaid initial purchase is classified for review, never authorized for cancellation');
select extensions.throws_ok(
  (select format('select public.assess_sellertray_commercial_purchase_recovery_internal(%L::uuid,%L::uuid)',gen_random_uuid(),purchase->>'commercialOrderId') from oa5_billing_runtime_fixture),
  '22023','Commercial purchase not found for this Business','Order lookup is scoped to the supplied Business');
select extensions.throws_ok(
  'select public.assess_sellertray_commercial_purchase_recovery_internal(null,null)',
  '22023','Business and commercial purchase are required','Missing recovery subject is rejected');
select extensions.ok((select not public.orderdesk_subscription_can_write(f.tenant_id)
  and not exists (select 1 from public.sellertray_commercial_entitlement_events e where e.tenant_id=f.tenant_id)
  and (select count(*) from public.sellertray_commercial_orders o where o.tenant_id=f.tenant_id)=1
  from oa5_billing_runtime_fixture f),'Recovery assessment preserves the original purchase and restricted runtime');
-- Recovery request evidence does not authorize any commercial mutation.
alter table oa5_billing_runtime_fixture add column recovery_request jsonb;
select extensions.ok(
  has_function_privilege('service_role','public.request_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,text,text,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.request_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,text,text,uuid)','EXECUTE')
  and not has_function_privilege('anon','public.request_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,text,text,uuid)','EXECUTE')
  and not has_table_privilege('authenticated','public.sellertray_commercial_recovery_requests','SELECT')
  and not has_table_privilege('service_role','public.sellertray_commercial_recovery_requests','UPDATE'),
  'Recovery request storage and command stay behind service authority');
select extensions.throws_ok(
  (select format('select public.request_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',gen_random_uuid(),'cancel','Request for review',manager_user_id) from oa5_billing_runtime_fixture),
  '42501','Only the Business Owner can request purchase recovery','Manager cannot request commercial recovery');
select extensions.throws_ok(
  (select format('select public.request_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L)',tenant_id,gen_random_uuid(),gen_random_uuid(),'cancel','Request for review',owner_user_id) from oa5_billing_runtime_fixture),
  '22023','Commercial purchase not found for this Business','Recovery request cannot attach another or missing order');
update oa5_billing_runtime_fixture f set recovery_request=
  public.request_sellertray_commercial_purchase_recovery_internal(
    f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,f.acceptance_command_id,
    'cancel','Request for review',f.owner_user_id);
select extensions.ok((select recovery_request->>'idempotentReplay'='false'
  and recovery_request#>>'{assessmentAtRequest,reviewCode}'='review_unpaid_purchase'
  and recovery_request->>'cancellationAuthorized'='false'
  and recovery_request->>'replacementAuthorized'='false'
  and not public.orderdesk_subscription_can_write(tenant_id)
  from oa5_billing_runtime_fixture),'Owner request stores assessment but cannot cancel or unlock operations');
select extensions.throws_ok(
  (select format('select public.request_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',acceptance_command_id,'replace','Request for review',owner_user_id) from oa5_billing_runtime_fixture),
  '23505','Recovery request command id already belongs to different facts','Conflicting request replay is rejected');
select extensions.throws_ok(
  (select format('update public.sellertray_commercial_recovery_requests set reason=%L where id=%L','Changed history',recovery_request->>'requestId') from oa5_billing_runtime_fixture),
  '55000','SellerTray commercial history is immutable','Recorded recovery request cannot be rewritten');

-- Review is scoped, immutable and non-executing.
alter table oa5_billing_runtime_fixture add column recovery_review jsonb;
alter table oa5_billing_runtime_fixture add column review_command uuid default gen_random_uuid();
select extensions.ok(
  has_function_privilege('service_role','public.review_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,jsonb,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.review_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,jsonb,uuid)','EXECUTE')
  and not has_function_privilege('anon','public.review_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,jsonb,uuid)','EXECUTE')
  and not has_table_privilege('service_role','public.sellertray_commercial_recovery_reviews','UPDATE'),
  'Recovery review is service-only and append-only');
select extensions.throws_ok(
  (select format('select public.review_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',recovery_request->>'requestId',review_command,'unpaid_candidate','Review unpaid request',recovery_request->'assessmentAtRequest',owner_user_id) from oa5_billing_runtime_fixture),
  '42501','Commercial installment management capability required','Business Owner cannot perform ProcessEdge review');
select extensions.throws_ok(
  (select format('select public.review_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',gen_random_uuid(),review_command,'unpaid_candidate','Review unpaid request',recovery_request->'assessmentAtRequest',admin_user_id) from oa5_billing_runtime_fixture),
  '22023','Recovery request not found for this purchase','Review requires exact request subject');
update oa5_billing_runtime_fixture f set recovery_review=public.review_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.recovery_request->>'requestId')::uuid,f.review_command,
  'unpaid_candidate','Review unpaid request',f.recovery_request->'assessmentAtRequest',f.admin_user_id);
select extensions.ok((select recovery_review->>'outcome'='unpaid_candidate'
  and recovery_review->>'idempotentReplay'='false'
  and recovery_review->>'cancellationAuthorized'='false'
  and recovery_review->>'replacementAuthorized'='false'
  and not public.orderdesk_subscription_can_write(tenant_id)
  from oa5_billing_runtime_fixture),'Review records an unpaid candidate without cancelling or granting access');
select extensions.throws_ok(
  (select format('update public.sellertray_commercial_recovery_reviews set reason=%L where id=%L','Changed review',recovery_review->>'reviewId') from oa5_billing_runtime_fixture),
  '55000','SellerTray commercial history is immutable','Review cannot be rewritten');

-- A provider charge may have no local checkout match. Do not classify it
-- as safe merely because the canonical settlement has not yet received money.
insert into public.billing_provider_events(provider,event_fingerprint,event_type,tenant_id,provider_reference,processed_at)
select 'paystack','recovery-orphan-'||tenant_id::text,'charge.success',tenant_id,'unmatched-'||tenant_id::text,now()
from oa5_billing_runtime_fixture;
select extensions.ok((select r->>'reviewCode'='verify_provider_payment_history'
  and (r->>'unmatchedChargeSuccessCount')::integer=1
  and (r->>'providerVerificationRequired')::boolean
  and not (r->>'cancellationAuthorized')::boolean
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),
  'Tenant-attributed unmatched provider success prevents unpaid-only review');

-- Historical locally failed legacy checkout is not proof of no collection.
insert into public.billing_checkout_sessions(
  tenant_id,plan_code,requested_by_user_id,billing_email,provider,reference,status
)
select tenant_id,'business',owner_user_id,'recovery-qa@example.com','paystack',
       'legacy-recovery-'||tenant_id::text,'failed'
from oa5_billing_runtime_fixture;
select extensions.ok((select r->>'reviewCode'='verify_provider_payment_history'
  and (r->>'unlinkedCheckoutCount')::integer=1
  and (r->>'providerVerificationRequired')::boolean
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),
  'Locally failed unlinked legacy attempt remains a provider review risk');

-- Rollback-only synthetic payment evidence: exercise the real settlement
-- authority, not a made-up assessment input or a hosted payment.
select public.record_sellertray_commercial_direct_payment_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,gen_random_uuid(),
  'test-recovery-'||f.tenant_id::text,'bank_transfer',100,now(),
  'Synthetic partial payment for recovery assessment',jsonb_build_object('test',true),f.admin_user_id)
from oa5_billing_runtime_fixture f;
select extensions.ok((select r->>'reviewCode'='review_partial_payment'
  and (r#>>'{settlement,totalConfirmedPaymentAmount}')::numeric=100
  and (r#>>'{settlement,outstandingAmount}')::numeric>0
  and r->>'replacementAuthorized'='false'
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),
  'Partially paid purchase requires review and preserves actual settlement evidence');
select extensions.ok((select (r->>'providerVerificationRequired')::boolean
  and (r->>'unmatchedChargeSuccessCount')::integer=1
  and (r->>'unlinkedCheckoutCount')::integer=1
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),
  'Partial settlement does not erase independent unresolved provider evidence');
select public.record_sellertray_commercial_direct_payment_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,gen_random_uuid(),
  'test-recovery-balance-'||f.tenant_id::text,'bank_transfer',
  (public.get_sellertray_commercial_settlement_state(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid)->>'outstandingAmount')::numeric,
  now(),'Synthetic balance payment for recovery assessment',jsonb_build_object('test',true),f.admin_user_id)
from oa5_billing_runtime_fixture f;
select extensions.ok((select r->>'reviewCode'='review_settled_purchase'
  and (r#>>'{settlement,outstandingAmount}')::numeric=0
  and (r->>'providerVerificationRequired')::boolean
  and not (r->>'replacementAuthorized')::boolean
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),
  'Fully settled purchase is not classified as unpaid even without completed setup');
select extensions.ok((select r->>'idempotentReplay'='true'
  and r->>'requestId'=f.recovery_request->>'requestId'
  and r->'assessmentAtRequest'=f.recovery_request->'assessmentAtRequest'
  and r->>'replacementAuthorized'='false'
  from oa5_billing_runtime_fixture f
  cross join lateral (select public.request_sellertray_commercial_purchase_recovery_internal(
    f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,f.acceptance_command_id,
    'cancel','Request for review',f.owner_user_id) r) q),
  'Exact replay after full settlement returns original request evidence, not a new authorization');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_recovery_requests q
  join oa5_billing_runtime_fixture f on f.tenant_id=q.tenant_id),
  'Recovery request retry records exactly one immutable fact');
-- A later payment must invalidate a new review using an old assessment.
select extensions.throws_ok(
  (select format('select public.review_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',recovery_request->>'requestId',gen_random_uuid(),'unpaid_candidate','Review stale unpaid request',recovery_request->'assessmentAtRequest',admin_user_id) from oa5_billing_runtime_fixture),
  '23514','Commercial recovery evidence changed; refresh the assessment before reviewing','New review cannot use stale pre-payment evidence');
select extensions.throws_ok(
  (select format('select public.review_sellertray_commercial_purchase_recovery_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',recovery_request->>'requestId',gen_random_uuid(),'unpaid_candidate','Review settled request',public.assess_sellertray_commercial_purchase_recovery_internal(tenant_id,(purchase->>'commercialOrderId')::uuid),admin_user_id) from oa5_billing_runtime_fixture),
  '23514','Commercial purchase requires further evidence review','Fresh settled evidence cannot qualify as an unpaid candidate');
select extensions.ok((select r->>'idempotentReplay'='true'
  and r->>'reviewId'=f.recovery_review->>'reviewId'
  and r->'assessmentAtReview'=f.recovery_review->'assessmentAtReview'
  and r->>'cancellationAuthorized'='false'
  from oa5_billing_runtime_fixture f cross join lateral (
    select public.review_sellertray_commercial_purchase_recovery_internal(
      f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.recovery_request->>'requestId')::uuid,f.review_command,
      'unpaid_candidate','Review unpaid request',f.recovery_request->'assessmentAtRequest',f.admin_user_id) r
  ) q),'Exact review replay after settlement preserves historical review without authority');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a
  join oa5_billing_runtime_fixture f on f.tenant_id=a.tenant_id
  where a.action='sellertray_commercial_recovery_reviewed' and a.detail->>'reviewId'=f.recovery_review->>'reviewId'),
  'Review writes exactly one attributable Admin audit record across retry');
-- Previously reviewed purchase has since settled: cancellation is rejected.
select extensions.throws_ok(
  (select format('select public.cancel_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',recovery_review->>'reviewId',gen_random_uuid(),'Cancel stale purchase',admin_user_id) from oa5_billing_runtime_fixture),
  '23514','Commercial recovery evidence changed or requires further review','Cancellation revalidates actual settlement after review');
select extensions.ok(
  has_function_privilege('service_role','public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid)','EXECUTE')
  and not has_function_privilege('anon','public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid)','EXECUTE')
  and not has_table_privilege('service_role','public.sellertray_commercial_purchase_cancellations','UPDATE'),
  'Cancellation execution remains internal and append-only');

-- Independent synthetic unpaid purchase, using the genuine purchase command.
create temp table c2_cancel_fixture as select admin_user_id,owner_user_id,agreement_version_id,
  gen_random_uuid() as tenant_id,null::uuid as branch_id,
  gen_random_uuid() as command_id,null::jsonb as purchase,null::jsonb as request,
  null::jsonb as review,null::jsonb as cancellation
from oa5_billing_runtime_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'C2 Cancellation QA','c2-cancel-'||substr(tenant_id::text,1,8),'C2X','trial' from c2_cancel_fixture;
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner' from c2_cancel_fixture;
update c2_cancel_fixture f set branch_id=b.id from public.branches b where b.tenant_id=f.tenant_id and b.is_default;
update public.tenant_subscriptions s set status='trial',current_period_start=null,current_period_end=null,grace_ends_at=null
from c2_cancel_fixture f where s.tenant_id=f.tenant_id;
select public.accept_sellertray_master_agreement(f.tenant_id,f.agreement_version_id,'QA Owner',
  '{"channel":"merchant_web","authority_confirmed":true}'::jsonb,gen_random_uuid(),f.owner_user_id) from c2_cancel_fixture f;
update c2_cancel_fixture f set purchase=public.create_sellertray_initial_installment_purchase_merchant(
  f.tenant_id,'business','NGN',array[f.branch_id],'two_installment_70_30',gen_random_uuid(),f.owner_user_id);
update c2_cancel_fixture f set request=public.request_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,gen_random_uuid(),'cancel','Cancel unpaid purchase',f.owner_user_id);
update c2_cancel_fixture f set review=public.review_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.request->>'requestId')::uuid,gen_random_uuid(),
  'unpaid_candidate','Reviewed unpaid purchase',f.request->'assessmentAtRequest',f.admin_user_id);
select extensions.throws_ok(
  (select format('select public.cancel_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',review->>'reviewId',command_id,'Cancel unpaid purchase',owner_user_id) from c2_cancel_fixture),
  '42501','Commercial installment management capability required','Owner cannot execute cancellation');
select extensions.ok((select r#>>'{execution,eligibleForExecutionReview}'='true' and r#>>'{execution,requestedAction}'='cancel'
  and r->>'cancellationAuthorized'='false' from c2_cancel_fixture f cross join lateral (select public.get_sellertray_commercial_recovery_status_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,f.admin_user_id,true) r) q),'Current unpaid review projects candidate without granting authority');
select extensions.throws_ok((select format('select public.execute_sellertray_admin_purchase_recovery_internal(%L,%L,%L,%L,%L,%L,%L)',
 tenant_id,purchase->>'commercialOrderId',review->>'reviewId',command_id,'replace','Wrong intent',admin_user_id) from c2_cancel_fixture),
 '23514','Current recovery execution evidence changed; inspect purchase again','Execution must match current Owner intent');
select extensions.throws_ok((select format('select public.execute_sellertray_admin_purchase_recovery_internal(%L,%L,%L,%L,%L,%L,%L)',
 tenant_id,purchase->>'commercialOrderId',review->>'reviewId',command_id,'cancel','Merchant execution',owner_user_id) from c2_cancel_fixture),
 '42501','Commercial installment management capability required','Execution wrapper rejects merchant');
update c2_cancel_fixture f set cancellation=public.execute_sellertray_admin_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.review->>'reviewId')::uuid,f.command_id,
  'cancel','Cancel unpaid purchase',f.admin_user_id);
select extensions.ok((select cancellation->>'status'='cancelled' and cancellation->>'idempotentReplay'='false'
  and cancellation->>'replacementAuthorized'='false' and not public.orderdesk_subscription_can_write(tenant_id)
  from c2_cancel_fixture),'Cancellation is recorded without restoring runtime access');
select extensions.ok((select r->>'purchaseDisposition'='cancelled'
  and (r->>'collectibleOutstandingAmount')::numeric=0
  and (r#>>'{historicalSettlement,outstandingAmount}')::numeric>0
  and (r#>>'{historicalSettlement,totalConfirmedPaymentAmount}')::numeric=0
  from c2_cancel_fixture f cross join lateral (select public.get_sellertray_commercial_purchase_disposition_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),'Cancelled obligation is noncollectible but historical financial facts remain unchanged');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_orders o join c2_cancel_fixture f on o.tenant_id=f.tenant_id),
  'Cancellation preserves original purchase history');
select extensions.ok((select r->>'idempotentReplay'='true' and r->>'cancellationId'=f.cancellation->>'cancellationId'
  from c2_cancel_fixture f cross join lateral (select public.cancel_sellertray_unpaid_commercial_purchase_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.review->>'reviewId')::uuid,f.command_id,'Cancel unpaid purchase',f.admin_user_id) r) q),
  'Exact cancellation replay returns same fact');
select extensions.throws_ok(
  (select format('select public.cancel_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',review->>'reviewId',gen_random_uuid(),'Cancel unpaid purchase',admin_user_id) from c2_cancel_fixture),
  '23514','Commercial purchase is already cancelled','New cancellation command cannot duplicate disposition');
select extensions.throws_ok(
  (select format('update public.sellertray_commercial_purchase_cancellations set reason=%L where id=%L','Changed cancellation',cancellation->>'cancellationId') from c2_cancel_fixture),
  '55000','SellerTray commercial history is immutable','Cancellation is immutable');
select extensions.throws_ok(
  (select format('select public.record_sellertray_commercial_direct_payment_internal(%L,%L,%L,%L,%L,100,now(),%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',gen_random_uuid(),'qa-cancel-payment-'||tenant_id::text,'bank_transfer','Synthetic late payment','{"test":true}',admin_user_id) from c2_cancel_fixture),
  '23514','Cancelled commercial purchase cannot receive new commercial commitments','Cancelled order cannot receive a new ordinary direct payment');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a join c2_cancel_fixture f on a.tenant_id=f.tenant_id
  where a.action='sellertray_commercial_purchase_cancelled' and a.detail->>'cancellationId'=f.cancellation->>'cancellationId'),
  'Cancellation emits exactly one Admin audit fact');

-- A cancelled purchase may still have a previously queued processing row.
-- Simulate a stale due retry in a rolled-back subtransaction; the real
-- cancellation above remains the authority and must not be undone.
create function pg_temp.prove_cancelled_agreement_retry() returns jsonb
language plpgsql as $proof$
declare
 f c2_cancel_fixture%rowtype;
 v_order uuid;
 v_obligation uuid;
 v_processing uuid;
 v_before jsonb;
 v_forms jsonb;
 v_result jsonb;
 v_proof jsonb;
 v_registration_denied boolean:=false;
begin
 select * into strict f from c2_cancel_fixture;
 v_order:=(f.purchase->>'commercialOrderId')::uuid;
 v_obligation:=(f.purchase->>'installmentObligationId')::uuid;
 begin
   select id into strict v_processing
     from public.sellertray_agreement_package_processing
     where tenant_id=f.tenant_id and commercial_order_id=v_order
       and installment_obligation_id=v_obligation;
   update public.sellertray_agreement_package_processing
     set status='retryable',next_retry_at=now()-interval '1 second',resolved_at=null
     where id=v_processing;
   select to_jsonb(p) into strict v_before
     from public.sellertray_agreement_package_processing p where p.id=v_processing;
   select coalesce(jsonb_agg(to_jsonb(o) order by o.id),'[]'::jsonb) into v_forms
     from public.sellertray_commercial_order_forms o
     where o.tenant_id=f.tenant_id and o.commercial_order_id=v_order;
   v_result:=sellertray_private.process_next_agreement_package_internal(f.tenant_id);
   begin
     perform sellertray_private.register_agreement_processing_internal(f.tenant_id,v_order,v_obligation);
   exception when check_violation then v_registration_denied:=true;
   end;
   v_proof:=jsonb_build_object(
     'idle',v_result @> '{"processed":0}',
     'registrationDenied',v_registration_denied,
     'queueUnchanged',v_before=(select to_jsonb(p) from public.sellertray_agreement_package_processing p where p.id=v_processing),
     'formsUnchanged',v_forms=(select coalesce(jsonb_agg(to_jsonb(o) order by o.id),'[]'::jsonb)
       from public.sellertray_commercial_order_forms o where o.tenant_id=f.tenant_id and o.commercial_order_id=v_order),
     'stillCancelled',exists(select 1 from public.sellertray_commercial_purchase_cancellations c
       where c.tenant_id=f.tenant_id and c.commercial_order_id=v_order),
     'noRuntimeWrite',not public.orderdesk_subscription_can_write(f.tenant_id)
   );
   raise exception 'Rollback cancelled agreement retry proof' using errcode='ZX911';
 exception when sqlstate 'ZX911' then return v_proof;
 end;
end;
$proof$;
select extensions.ok(pg_temp.prove_cancelled_agreement_retry() @>
 '{"idle":true,"registrationDenied":true,"queueUnchanged":true,"formsUnchanged":true,"stillCancelled":true,"noRuntimeWrite":true}',
 'Cancelled purchase cannot be registered or retried; historical documents and access remain unchanged');

-- Replacement requires explicit Owner intent and a current governed Order Form.
-- The existing cancel review must not authorize a successor.
select extensions.ok(
  has_function_privilege('service_role','public.replace_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid[],text,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.replace_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid[],text,uuid)','EXECUTE')
  and not has_function_privilege('service_role','public.execute_sellertray_unpaid_purchase_disposition_internal(uuid,uuid,uuid,uuid,text,uuid,text)','EXECUTE')
  and not has_table_privilege('service_role','public.sellertray_commercial_purchase_replacements','INSERT'),
  'Replacement is service-only and raw disposition/lineage writers are not exposed');
select extensions.throws_ok(
  (select format('select public.replace_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',review->>'reviewId',gen_random_uuid(),'business',array[branch_id],'Replace cancelled purchase',owner_user_id) from c2_cancel_fixture),
  '42501','Commercial installment management capability required','Owner cannot execute replacement');
select extensions.throws_ok(
  (select format('select public.replace_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',review->>'reviewId',gen_random_uuid(),'business',array[branch_id],'Replace cancelled purchase',admin_user_id) from c2_cancel_fixture),
  '23514','Current Owner replacement request is required','Cancellation intent is not replacement intent');
alter table c2_cancel_fixture add column replace_request jsonb;
alter table c2_cancel_fixture add column replace_review jsonb;
update c2_cancel_fixture f set replace_request=public.request_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,gen_random_uuid(),'replace','Replace cancelled purchase',f.owner_user_id);
update c2_cancel_fixture f set replace_review=public.review_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.replace_request->>'requestId')::uuid,gen_random_uuid(),
  'unpaid_candidate','Review replacement request',f.replace_request->'assessmentAtRequest',f.admin_user_id);
select extensions.throws_ok(
  (select format('select public.replace_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L,%L,%L)',tenant_id,purchase->>'commercialOrderId',replace_review->>'reviewId',gen_random_uuid(),'business',array[gen_random_uuid()],'Replace cancelled purchase',admin_user_id) from c2_cancel_fixture),
  '23514','Replacement requires an active plan and active Branches belonging to this Business','Replacement cannot select another or missing Branch');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_orders o join c2_cancel_fixture f on o.tenant_id=f.tenant_id),
  'Rejected replacement creates no competing order');
select extensions.ok((select not public.orderdesk_subscription_can_write(tenant_id) from c2_cancel_fixture),
  'Recovery intent does not restore runtime access');

-- Fresh synthetic replacement, never a real hosted merchant.
create temp table c2_replace_fixture as select admin_user_id,owner_user_id,agreement_version_id,
  gen_random_uuid() as tenant_id,null::uuid as branch_id,
  gen_random_uuid() as command_id,null::jsonb as purchase,null::jsonb as request,
  null::jsonb as review,null::jsonb as cancellation
from oa5_billing_runtime_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'C2 Replacement QA','c2-replace-'||substr(tenant_id::text,1,8),'C2Y','trial' from c2_replace_fixture;
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner' from c2_replace_fixture;
update c2_replace_fixture f set branch_id=b.id from public.branches b where b.tenant_id=f.tenant_id and b.is_default;
update public.tenant_subscriptions s set status='trial',current_period_start=null,current_period_end=null,grace_ends_at=null
from c2_replace_fixture f where s.tenant_id=f.tenant_id;
select public.accept_sellertray_master_agreement(f.tenant_id,f.agreement_version_id,'QA Owner',
  '{"channel":"merchant_web","authority_confirmed":true}'::jsonb,gen_random_uuid(),f.owner_user_id) from c2_replace_fixture f;
update c2_replace_fixture f set purchase=public.create_sellertray_initial_installment_purchase_merchant(
  f.tenant_id,'business','NGN',array[f.branch_id],'two_installment_70_30',gen_random_uuid(),f.owner_user_id);
update c2_replace_fixture f set request=public.request_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,gen_random_uuid(),'replace','Replace unpaid purchase',f.owner_user_id);
update c2_replace_fixture f set review=public.review_sellertray_commercial_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.request->>'requestId')::uuid,gen_random_uuid(),
  'unpaid_candidate','Reviewed replacement request',f.request->'assessmentAtRequest',f.admin_user_id);

insert into public.sellertray_commercial_agreement_template_versions(
  agreement_family,version_code,title,content_body,content_sha256,
  effective_from,published_by_user_id,publication_scope,
  production_authorized_at,production_authorized_by_user_id,production_authorization_reason
)
select 'installment_agreement','c2-replace-qa-'||left(tenant_id::text,8),
  'Replacement QA Order Form','SellerTray replacement QA Order Form',repeat('0',64),
  now()-interval '1 minute',admin_user_id,'production',now()-interval '30 seconds',
  admin_user_id,'Rollback-only pgTAP Order Form authority'
from c2_replace_fixture;

-- Inject failure at the final lineage insert, AFTER cancellation, new order
-- and contract issuance. The whole command must roll back.
create function pg_temp.reject_replacement_lineage() returns trigger language plpgsql as $qa_failure$
begin
  raise exception 'Synthetic late replacement failure' using errcode='P0001';
end;
$qa_failure$;
create trigger qa_reject_replacement_lineage before insert on public.sellertray_commercial_purchase_replacements
for each row execute function pg_temp.reject_replacement_lineage();
select extensions.throws_ok(
  (select format('select public.replace_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L,%L,%L)',
    tenant_id,purchase->>'commercialOrderId',review->>'reviewId',command_id,'business',array[branch_id],'Replace unpaid purchase',admin_user_id) from c2_replace_fixture),
  'P0001','Synthetic late replacement failure','Failure after new legal and financial facts rolls back the whole replacement');
drop trigger qa_reject_replacement_lineage on public.sellertray_commercial_purchase_replacements;
select extensions.ok((select not exists(select 1 from public.sellertray_commercial_purchase_cancellations c where c.tenant_id=f.tenant_id)
  and (select count(*) from public.sellertray_commercial_orders o where o.tenant_id=f.tenant_id)=1
  and not exists(select 1 from public.sellertray_commercial_purchase_replacements l where l.tenant_id=f.tenant_id)
  from c2_replace_fixture f),'Failed replacement leaves original purchase open without duplicate order or cancellation');
alter table c2_replace_fixture add column replacement jsonb;
select extensions.ok((select r->>'eligibleForExecutionReview'='true'
  and r#>>'{replacementSelection,planCode}'='business' and r#>'{replacementSelection,branchIds}'=to_jsonb(array[f.branch_id])
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_purchase_recovery_execution_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,f.admin_user_id) r) q),'Replacement derives exact original plan and Branches');
update c2_replace_fixture f set replacement=public.execute_sellertray_admin_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.review->>'reviewId')::uuid,
  f.command_id,'replace','Replace unpaid purchase',f.admin_user_id);
select extensions.ok((select replacement->>'idempotentReplay'='false'
  and replacement->>'commercialOrderId'<>purchase->>'commercialOrderId'
  and replacement->>'requiresOrderFormConfirmation'='true'
  and not public.orderdesk_subscription_can_write(tenant_id)
  from c2_replace_fixture),'Replacement executes atomically without granting runtime access');
select extensions.ok((select count(*)=2 from public.sellertray_commercial_orders o join c2_replace_fixture f on o.tenant_id=f.tenant_id),
  'Original and successor are both retained');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_purchase_replacements l join c2_replace_fixture f on l.tenant_id=f.tenant_id
  where l.original_order_id=(f.purchase->>'commercialOrderId')::uuid and l.replacement_order_id=(f.replacement->>'commercialOrderId')::uuid),
  'Lineage permanently identifies the exact predecessor and successor');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_order_forms o join c2_replace_fixture f
  on o.tenant_id=f.tenant_id and o.commercial_order_id=(f.replacement->>'commercialOrderId')::uuid
  where not exists(select 1 from public.sellertray_order_form_confirmations c where c.tenant_id=o.tenant_id and c.order_form_id=o.id)),
  'Successor receives a fresh unconfirmed Order Form');
select extensions.throws_ok(
  (select format('select public.reserve_sellertray_installment_checkout(%L,%L,%L,%L,%L)',f.tenant_id,s.id,gen_random_uuid(),f.owner_user_id,'qa@example.com')
   from c2_replace_fixture f join public.sellertray_commercial_installment_obligations o on o.tenant_id=f.tenant_id and o.commercial_order_id=(f.replacement->>'commercialOrderId')::uuid
   join public.sellertray_commercial_installment_schedule s on s.tenant_id=o.tenant_id and s.installment_obligation_id=o.id and s.sequence_no=1),
  '23514','Review and confirm this SellerTray Order Form before payment','Replacement cannot reach payment before fresh confirmation');
select extensions.throws_ok(
  (select format('select public.reserve_sellertray_installment_checkout(%L,%L,%L,%L,%L)',f.tenant_id,s.id,gen_random_uuid(),f.owner_user_id,'qa@example.com')
   from c2_replace_fixture f join public.sellertray_commercial_installment_obligations o on o.tenant_id=f.tenant_id and o.commercial_order_id=(f.purchase->>'commercialOrderId')::uuid
   join public.sellertray_commercial_installment_schedule s on s.tenant_id=o.tenant_id and s.installment_obligation_id=o.id and s.sequence_no=1),
  '23514','This SellerTray purchase has been cancelled or replaced and cannot be paid','Old checkout command receives explicit cancellation denial');
select extensions.ok((select r->>'idempotentReplay'='true' and r->>'replacementId'=f.replacement->>'replacementId'
  from c2_replace_fixture f cross join lateral (select public.replace_sellertray_unpaid_commercial_purchase_internal(
    f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.review->>'reviewId')::uuid,f.command_id,'business',array[f.branch_id],'Replace unpaid purchase',f.admin_user_id) r) q),
  'Exact replacement replay returns original lineage');
select extensions.throws_ok(
  (select format('select public.replace_sellertray_unpaid_commercial_purchase_internal(%L,%L,%L,%L,%L,%L,%L,%L)',
    tenant_id,purchase->>'commercialOrderId',review->>'reviewId',gen_random_uuid(),'business',array[branch_id],'Replace unpaid purchase',admin_user_id) from c2_replace_fixture),
  '23514','Commercial purchase already has a replacement','Different command cannot create a second successor');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a join c2_replace_fixture f on a.tenant_id=f.tenant_id
  where a.action='sellertray_commercial_purchase_replaced'),'Exactly one replacement audit fact after replay');
select extensions.ok((select r#>>'{purchaseRecovery,purchaseDisposition}'='replaced'
  and r#>>'{purchaseRecovery,replacementOrderId}'=f.replacement->>'commercialOrderId'
  and (r#>>'{purchaseRecovery,collectibleOutstandingAmount}')::numeric=0
  and (r#>>'{settlement,outstandingAmount}')::numeric>0
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_commercial_settlement_detail_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid) r) q),'Shared commercial detail separates collectible amount from historical replaced obligation');
select extensions.ok((select r#>>'{purchaseRecovery,purchaseDisposition}'='open'
  and r#>>'{purchaseRecovery,originalOrderId}'=f.purchase->>'commercialOrderId'
  and (r#>>'{purchaseRecovery,collectibleOutstandingAmount}')::numeric>0
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_commercial_settlement_detail_internal(
  f.tenant_id,(f.replacement->>'commercialOrderId')::uuid) r) q),'Successor detail retains payable amount and original purchase reference');
select extensions.ok(not has_table_privilege('service_role','public.sellertray_commercial_purchase_cancellations','INSERT'),
  'Service role cannot directly insert cancellation facts outside governed commands');

select extensions.ok((select r#>>'{request,requestedAction}'='replace'
  and r#>>'{review,outcome}'='unpaid_candidate' and r->>'purchaseDisposition'='replaced'
  and not (r ? 'currentAssessment') and not (r->'review' ? 'reason')
  and not (r->'review' ? 'assessmentAtReview') and r->>'canRequestRecovery'='false'
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_commercial_recovery_status_internal(
    f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,f.owner_user_id,false) r) q),
  'Owner sees latest request and outcome but not internal review evidence');
select extensions.ok((select r->>'canRequestRecovery'='true' and r->>'purchaseDisposition'='open'
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_commercial_recovery_status_internal(
    f.tenant_id,(f.replacement->>'commercialOrderId')::uuid,f.owner_user_id,false) r) q),
  'Successor remains available for Owner recovery requests');
select extensions.ok((select r ? 'currentAssessment' and r#>>'{review,reason}'='Reviewed replacement request'
  and r->>'cancellationAuthorized'='false'
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_commercial_recovery_status_internal(
    f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,f.admin_user_id,true) r) q),
  'Scoped ProcessEdge review status includes current evidence without authorizing execution');
select extensions.throws_ok(
  (select format('select public.get_sellertray_commercial_recovery_status_internal(%L,%L,%L,true)',
    tenant_id,purchase->>'commercialOrderId',owner_user_id) from c2_replace_fixture),
  '42501','Commercial installment management capability required','Merchant cannot impersonate ProcessEdge review');
select extensions.throws_ok(
  (select format('select public.get_sellertray_commercial_recovery_status_internal(%L,%L,%L,false)',
    tenant_id,purchase->>'commercialOrderId',gen_random_uuid()) from c2_replace_fixture),
  '42501','Merchant billing access requires an Owner or Manager','Unrelated user cannot inspect recovery');
select extensions.ok(not has_function_privilege('authenticated','public.get_sellertray_commercial_recovery_status_internal(uuid,uuid,uuid,boolean)','EXECUTE')
  and not has_function_privilege('anon','public.get_sellertray_commercial_recovery_status_internal(uuid,uuid,uuid,boolean)','EXECUTE'),
  'Status query requires trusted transport');
-- A signed but unlinked late provider callback is not assigned to a
-- Business by speculation. Retain its monetary facts without settling any
-- purchase or granting access. Use the synthetic cancelled fixture only.
select public.record_sellertray_provider_charge_observation_internal(
  repeat('a',64),'qa-orphan-recovery','qa-provider-transaction',105000,'NGN',now());
select extensions.ok((select amount_subunit=105000 and currency='NGN' and provider_paid_at=now()
  and tenant_id is null and commercial_order_id is null and checkout_session_id is null
  from public.sellertray_provider_charge_observations where event_fingerprint=repeat('a',64)),
  'Unattributed provider charge retains reported money without inventing a Business or order');
select extensions.ok((public.record_sellertray_provider_charge_observation_internal(
  repeat('a',64),'qa-orphan-recovery','qa-provider-transaction',105000,'NGN',now())->>'idempotentReplay')::boolean,
  'Exact signed observation replay is idempotent');
select extensions.throws_ok(
  $qa$select public.record_sellertray_provider_charge_observation_internal(
    repeat('a',64),'qa-orphan-recovery','qa-provider-transaction',205000,'NGN',now())$qa$,
  '23505','Provider callback fingerprint already belongs to different facts','Changed amount cannot rewrite a signed observation');
select extensions.ok(
  not has_table_privilege('service_role','public.sellertray_provider_charge_observations','INSERT')
  and not has_function_privilege('authenticated','public.record_sellertray_provider_charge_observation_internal(text,text,text,bigint,text,timestamptz)','EXECUTE')
  and not has_table_privilege('authenticated','public.sellertray_provider_charge_observations','SELECT'),
  'Observation facts are not client-accessible or directly service writable');
select extensions.throws_ok(
  $qa$update public.sellertray_provider_charge_observations set amount_subunit=1 where event_fingerprint=repeat('a',64)$qa$,
  '55000','SellerTray commercial history is immutable','Provider charge observation remains immutable');
select extensions.ok((select (public.get_sellertray_commercial_settlement_state(f.tenant_id,
  (f.purchase->>'commercialOrderId')::uuid)->>'totalConfirmedPaymentAmount')::numeric=0
  and not public.orderdesk_subscription_can_write(f.tenant_id) from c2_replace_fixture f),
  'Unmatched callback cannot settle a replaced order or activate runtime');

select extensions.ok((select r#>>'{commercialOrder,id}'=f.replacement->>'commercialOrderId'
  and r#>>'{purchaseRecovery,originalOrderId}'=f.purchase->>'commercialOrderId'
  and r#>>'{purchaseRecovery,purchaseDisposition}'='open'
  and (r#>>'{settlement,outstandingAmount}')::numeric>0
  from c2_replace_fixture f cross join lateral (select public.get_sellertray_onboarding_state_core(f.tenant_id) r) q),
  'Onboarding follows exact replacement lineage and its current unpaid obligation');
select extensions.ok((select r#>>'{commercialOrder,id}'=f.purchase->>'commercialOrderId'
  and r#>>'{nextAction,code}'='review_purchase_recovery'
  and r#>>'{nextAction,surface}'='merchant_web'
  and (r#>>'{settlement,outstandingAmount}')::numeric=0
  and (r#>>'{settlement,historicalOutstandingAmount}')::numeric>0
  and r#>>'{settlement,fullySettled}'='false'
  and not public.orderdesk_subscription_can_write(f.tenant_id)
  from c2_cancel_fixture f cross join lateral (select public.get_sellertray_onboarding_state_core(f.tenant_id) r) q),
  'Cancelled-only onboarding retains history and routes to recovery without paid or active status');
select extensions.ok(position('review_purchase_recovery' in pg_get_functiondef(
  'public.get_sellertray_merchant_web_handoff_target(uuid)'::regprocedure))>0,
  'Existing Mobile handoff routes recovery to Merchant Billing');
select extensions.ok((select not exists(
  select 1 from jsonb_array_elements(public.platform_admin_commercial_installment_portfolio(f.admin_user_id,o.order_reference,'open',null,null,20)->'items') j
  where j->>'commercialOrderId'=o.id::text)
  from c2_replace_fixture f join public.sellertray_commercial_orders o on o.tenant_id=f.tenant_id and o.id=(f.purchase->>'commercialOrderId')::uuid),
  'Replaced obligation is excluded before collection queue pagination');
select extensions.ok((select exists(
  select 1 from jsonb_array_elements(public.platform_admin_commercial_installment_portfolio(f.admin_user_id,o.order_reference,'all',null,null,20)->'items') j
  where j->>'commercialOrderId'=o.id::text and j->>'portfolioState'='replaced'
    and (j->>'outstandingAmount')::numeric=0
    and (j->>'historicalOutstandingAmount')::numeric>0
    and j->>'nextSequenceNo' is null)
  from c2_replace_fixture f join public.sellertray_commercial_orders o on o.tenant_id=f.tenant_id and o.id=(f.purchase->>'commercialOrderId')::uuid),
  'All portfolio retains replaced purchase and historic amount without collectible obligation');

select extensions.ok((select r->>'idempotentReplay'='true' and r->>'replacementId'=f.replacement->>'replacementId'
  from c2_replace_fixture f cross join lateral (select public.execute_sellertray_admin_purchase_recovery_internal(
  f.tenant_id,(f.purchase->>'commercialOrderId')::uuid,(f.review->>'reviewId')::uuid,f.command_id,'replace','Replace unpaid purchase',f.admin_user_id) r) q),
  'Admin execution replays original replacement even after closure');
select extensions.ok(not has_function_privilege('authenticated','public.execute_sellertray_admin_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.get_sellertray_purchase_recovery_execution_internal(uuid,uuid,uuid)','EXECUTE'),
 'Admin execution and candidate query remain service-only');

-- Reporting must use the same payable balance as settlement, including
-- direct payments, not gateway-only installment arithmetic.
select extensions.ok((select exists(
 select 1 from jsonb_array_elements(public.platform_admin_commercial_installment_portfolio(f.admin_user_id,o.order_reference,'settled',null,null,20)->'items') j
 where j->>'commercialOrderId'=o.id::text and (j->>'outstandingAmount')::numeric=0
 and (j->>'paidAmount')::numeric=(public.get_sellertray_commercial_settlement_state(f.tenant_id,o.id)->>'totalConfirmedPaymentAmount')::numeric
 and j->>'nextSequenceNo' is null)
 from oa5_billing_runtime_fixture f join public.sellertray_commercial_orders o on o.id=(f.purchase->>'commercialOrderId')::uuid),
 'Fully direct-settled purchase appears as settled with no collectible installment');
select extensions.ok((select not exists(
 select 1 from jsonb_array_elements(public.platform_admin_commercial_installment_portfolio(f.admin_user_id,o.order_reference,'open',null,null,20)->'items') j
 where j->>'commercialOrderId'=o.id::text)
 from oa5_billing_runtime_fixture f join public.sellertray_commercial_orders o on o.id=(f.purchase->>'commercialOrderId')::uuid),
 'Fully direct-settled purchase cannot appear in open collection queue');
select extensions.ok((select (j->>'balance')::numeric=(
 select coalesce(sum((public.get_sellertray_commercial_purchase_disposition_internal(io.tenant_id,io.commercial_order_id)->>'collectibleOutstandingAmount')::numeric),0)
 from public.sellertray_commercial_installment_obligations io join public.tenants t on t.id=io.tenant_id and t.retired_at is null where io.currency='NGN')
 from oa5_billing_runtime_fixture f cross join lateral jsonb_array_elements(public.platform_admin_business_summary(f.admin_user_id,30)->'outstanding') j
 where j->>'currency'='NGN'),'Dashboard collectible total equals canonical disposition across obligations');
select extensions.ok((select (j->>'closed_order_value')::numeric=(
 select coalesce(sum(o.total_gross_amount),0) from public.sellertray_commercial_orders o
 join public.tenants t on t.id=o.tenant_id and t.retired_at is null
 join public.sellertray_commercial_purchase_cancellations c on c.tenant_id=o.tenant_id and c.commercial_order_id=o.id
 where o.currency='NGN' and o.ordered_at>=now()-interval '30 days' and o.ordered_at<now())
 and (j->>'commercial_order_value')::numeric=(
 select coalesce(sum(o.total_gross_amount),0) from public.sellertray_commercial_orders o
 join public.tenants t on t.id=o.tenant_id and t.retired_at is null
 where o.currency='NGN' and o.ordered_at>=now()-interval '30 days' and o.ordered_at<now()
 and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c where c.tenant_id=o.tenant_id and c.commercial_order_id=o.id))
 from oa5_billing_runtime_fixture f cross join lateral jsonb_array_elements(public.platform_admin_business_summary(f.admin_user_id,30)->'money') j
 where j->>'currency'='NGN' and j->>'period'='current'),
 'Period gross value splits open and closed purchases without duplicate commitment');
select extensions.ok((select (j->>'direct_collections')::numeric=(
 select coalesce(sum(p.amount),0) from public.sellertray_commercial_direct_payment_confirmations p
 join public.tenants t on t.id=p.tenant_id and t.retired_at is null
 where p.currency='NGN' and p.paid_at>=now()-interval '30 days' and p.paid_at<now())
 from oa5_billing_runtime_fixture f cross join lateral jsonb_array_elements(public.platform_admin_business_summary(f.admin_user_id,30)->'money') j
 where j->>'currency'='NGN' and j->>'period'='current'),
 'Direct collections are separately summed by immutable paid date');
select extensions.ok((select not exists(select 1 from jsonb_array_elements(public.platform_admin_business_attention(f.admin_user_id)->'items') j
 where j->>'tenant_id'=f.tenant_id::text and j->>'signal'='setup_incomplete') from c2_cancel_fixture f),
 'Closed purchase no longer generates incomplete setup attention');

select * from extensions.finish();
rollback;
