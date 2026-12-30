begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- C2-7: exercise real publication, Branch order, governed Order Form issue,
-- separately accepted Master, confirmed package and native term registration.
-- Test changes roll back; C1/OA2 remains the runtime compatibility authority.
create temp table c2_legal_proof_fixture(
 tenant_id uuid not null,
 other_tenant_id uuid not null,
 owner_id uuid not null,
 outsider_id uuid not null,
 admin_id uuid not null,
 plan_id uuid not null,
 plan_version_id uuid not null,
 branch_id uuid,
 order_result jsonb,
 master_id uuid,
 later_master_id uuid,
 reviewed_package_id uuid,
 wrong_package_id uuid,
 template_id uuid,
 form_id uuid,
 master_acceptance_id uuid,
 confirmation_result jsonb,
 legacy_before jsonb,
 missing_master_denied boolean not null default false,
 unconfirmed_form_denied boolean not null default false,
 outsider_denied boolean not null default false,
 signer_spoof_denied boolean not null default false,
 wrong_package_denied boolean not null default false,
 policy_order_result jsonb,
 policy_form_id uuid,
 policy_package_id uuid,
 policy_replacement_form_id uuid,
 policy_replacement_package_id uuid,
 policy_confirmation_result jsonb,
 policy_direct_denied boolean not null default false,
 policy_reviewed_denied boolean not null default false,
 confirmed_supersession_denied boolean not null default false,
 latest_manual_denied boolean not null default false,
 paystack_checkout_id uuid,
 paystack_checkout_method_id uuid
) on commit drop;

insert into c2_legal_proof_fixture(
 tenant_id,other_tenant_id,owner_id,outsider_id,admin_id,plan_id,plan_version_id
) values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
         gen_random_uuid(),gen_random_uuid(),gen_random_uuid());

insert into auth.users(id,email,aud,role,created_at,updated_at)
select owner_id,'c2-legal-owner-'||substr(owner_id::text,1,8)||'@example.com',
 'authenticated','authenticated',now(),now() from c2_legal_proof_fixture
union all
select outsider_id,'c2-legal-outsider-'||substr(outsider_id::text,1,8)||'@example.com',
 'authenticated','authenticated',now(),now() from c2_legal_proof_fixture
union all
select admin_id,'c2-legal-admin-'||substr(admin_id::text,1,8)||'@example.com',
 'authenticated','authenticated',now(),now() from c2_legal_proof_fixture;

insert into public.platform_admins(user_id,role)
select admin_id,'admin' from c2_legal_proof_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'C2 Legal Proof Business',
 'c2-legal-'||substr(tenant_id::text,1,8),'CLP','active'
from c2_legal_proof_fixture
union all
select other_tenant_id,'C2 Other Business',
 'c2-other-'||substr(other_tenant_id::text,1,8),'COT','active'
from c2_legal_proof_fixture;

insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_id,'owner' from c2_legal_proof_fixture
union all
select other_tenant_id,outsider_id,'owner' from c2_legal_proof_fixture;

update c2_legal_proof_fixture f
set branch_id=(select b.id from public.branches b
  where b.tenant_id=f.tenant_id and b.is_default limit 1),
legacy_before=(select to_jsonb(s) from public.tenant_subscriptions s
  where s.tenant_id=f.tenant_id);

insert into public.sellertray_plan_profiles(id,code,default_display_name,status,created_by_user_id)
select plan_id,'c2_legal_order','C2 Legal Plan','active',admin_id from c2_legal_proof_fixture;
insert into public.sellertray_plan_profile_versions(
 id,plan_profile_id,version,status,display_name,description,merchant_summary,
 allowed_billing_cycles,effective_from,change_reason,
 created_by_user_id,published_by_user_id,published_at)
select plan_version_id,plan_id,1,'published','C2 Legal Plan v1',
 'Published Branch profile for legal registration test.','C2 Legal Plan',
 array['yearly']::text[],'2026-01-01T00:00:00Z'::timestamptz,
 'C2 legal test publication',admin_id,admin_id,now()
from c2_legal_proof_fixture;

insert into public.sellertray_commercial_price_versions(
 price_kind,charge_type_code,plan_code,plan_profile_version_id,addon_version_id,
 billing_cycle,currency,gross_amount,effective_from,status,change_reason,
 created_by_user_id,approved_by_user_id,approved_at,price_scope)
select 'subscription','branch_subscription',null,plan_version_id,null::uuid,
 'yearly','NGN',10000,'2026-01-01T00:00:00Z'::timestamptz,'published',
 'C2 legal test Branch price',admin_id,admin_id,now(),'standard'
from c2_legal_proof_fixture
union all
select 'branch_setup','branch_setup',null,null,null::uuid,
 null,'NGN',5000,'2026-01-01T00:00:00Z'::timestamptz,'published',
 'C2 legal test setup price',admin_id,admin_id,now(),'standard'
from c2_legal_proof_fixture;

-- Preview resolves the published Branch offer without creating a purchase.
select extensions.ok(
 p->>'purchaseEnabled'='false' and p->>'previewOnly'='true'
 and p->>'branchId'=f.branch_id::text and (p->>'setupRequired')::boolean
 and exists(select 1 from jsonb_array_elements(p->'options') option
   where option->>'planVersionId'=f.plan_version_id::text
     and option->>'billingCycle'='yearly' and option->>'currency'='NGN'
     and (option->>'subscriptionAmount')::numeric=10000
     and (option->>'setupAmount')::numeric=5000
     and (option->>'totalAmount')::numeric=15000
     and (select sum((line->>'amount')::numeric) from jsonb_array_elements(option->'installments') line)=15000)
 and not exists(select 1 from public.sellertray_commercial_orders o where o.tenant_id=f.tenant_id),
 'Read-only Branch preview resolves exact plan, setup and reconciled installment amounts without purchase creation')
from c2_legal_proof_fixture f cross join lateral
 (select public.get_sellertray_branch_purchase_preview_service(f.tenant_id,f.branch_id,f.owner_id) p) q;
select extensions.throws_ok(format(
 'select public.get_sellertray_branch_purchase_preview_service(%L,%L,%L)',tenant_id,branch_id,outsider_id),
 '42501','Branch plan comparison requires Business and Branch access','Other Business cannot compare a Branch offer')
from c2_legal_proof_fixture;
select extensions.ok(
 has_function_privilege('service_role','public.get_sellertray_branch_purchase_preview_service(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.get_sellertray_branch_purchase_preview_service(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.get_sellertray_branch_purchase_preview_service(uuid,uuid,uuid)','EXECUTE'),
 'Branch comparison uses verified service boundary only');

select set_config('request.jwt.claim.role','service_role',true);
update c2_legal_proof_fixture f
set order_result=public.create_sellertray_c2_branch_commercial_order(
  f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object(
    'branchId',f.branch_id,'planProfileVersionId',f.plan_version_id,
    'billingCycle','yearly','setupRequired',true)),
  'c2-legal-'||substr(f.tenant_id::text,1,8),
  gen_random_uuid(),'system',f.admin_id);

update c2_legal_proof_fixture f set
 master_id=public.publish_sellertray_master_agreement_admin(
  'c2-legal-'||substr(f.tenant_id::text,1,8),
  'SellerTray Master Agreement','Test Master legal content.',
  now()-interval '5 minutes','C2 legal confirmation regression',f.admin_id),
 template_id=public.publish_sellertray_order_form_template_admin(
  'subscription_order','c2-legal-'||substr(f.tenant_id::text,1,8),
  'SellerTray Merchant Order Form','Test Merchant Order Form content.',
  now()-interval '5 minutes','C2 legal confirmation regression',f.admin_id);

update c2_legal_proof_fixture f
set form_id=public.issue_sellertray_commercial_order_form_admin(
 f.tenant_id,(f.order_result->>'commercialOrderId')::uuid,null,
 f.template_id,'c2-form-'||substr(f.tenant_id::text,1,8),
 null,'C2 Branch Order Form issuance',f.admin_id);

select extensions.is(
 (select required_master_agreement_version_id
  from public.sellertray_commercial_order_forms o
  join c2_legal_proof_fixture f on o.id=f.form_id),
 (select master_id from c2_legal_proof_fixture),
 'C2 Merchant Order Form pins the published Master Agreement version');

select extensions.ok(
 (select o.commercial_snapshot->'branch_commitments'->0->>'installment_template_id' =
         f.order_result->'subjects'->0->>'installmentTemplateId'
  from public.sellertray_commercial_order_forms o
  join c2_legal_proof_fixture f on f.form_id=o.id),
 'Confirmed purchase evidence retains the exact selected installment template');

do $test$
declare f c2_legal_proof_fixture%rowtype;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.confirm_sellertray_agreement_package(
   f.tenant_id,f.form_id,'Business Owner',
   jsonb_build_object('authority_confirmed',true),
   gen_random_uuid(),f.owner_id);
 exception when sqlstate '23514' then
  update c2_legal_proof_fixture set missing_master_denied=true;
 end;
end $test$;
select extensions.ok((select missing_master_denied from c2_legal_proof_fixture),
 'Order Form confirmation cannot manufacture Master Agreement acceptance');

update c2_legal_proof_fixture f
set master_acceptance_id=public.accept_sellertray_master_agreement(
 f.tenant_id,f.master_id,'Business Owner',
 jsonb_build_object('authority_confirmed',true,'channel','merchant_web'),
 gen_random_uuid(),f.owner_id);

-- Roll back the staged merchant command proof so neither the existing legal
-- lifecycle nor the committed two-session dispatcher fixture is altered.
create function pg_temp.prove_merchant_branch_purchase() returns jsonb language plpgsql as $merchant_proof$
declare
  f c2_legal_proof_fixture%rowtype;
  v_branch uuid:=gen_random_uuid();
  v_cmd uuid:=gen_random_uuid();
  v_offer jsonb;
  v_first jsonb;
  v_replay jsonb;
  v_result jsonb;
  v_owner_denied boolean:=false;
  v_stale_denied boolean:=false;
  v_conflict_denied boolean:=false;
  v_duplicate_denied boolean:=false;
  v_master_denied boolean:=false;
begin
  select * into strict f from c2_legal_proof_fixture;
  begin
    insert into public.branches(id,tenant_id,code,name,is_default,is_active)
    values(v_branch,f.tenant_id,'MBP','Merchant Branch proof',false,true);
    select a into strict v_offer from jsonb_array_elements(
      public.get_sellertray_branch_purchase_preview_service(f.tenant_id,v_branch,f.owner_id)->'options') a
      where a->>'planVersionId'=f.plan_version_id::text and a->>'currency'='NGN'
        and a->>'isDefault'='true';
    begin
      perform sellertray_private.create_merchant_branch_purchase_internal(f.tenant_id,v_branch,v_offer,v_cmd,f.outsider_id);
    exception when insufficient_privilege then v_owner_denied:=true;
    end;
    begin
      perform sellertray_private.create_merchant_branch_purchase_internal(f.tenant_id,v_branch,
        v_offer||'{"totalAmount":1}'::jsonb,v_cmd,f.owner_id);
    exception when check_violation then v_stale_denied:=true;
    end;
    v_first:=sellertray_private.create_merchant_branch_purchase_internal(f.tenant_id,v_branch,v_offer,v_cmd,f.owner_id);
    v_replay:=sellertray_private.create_merchant_branch_purchase_internal(f.tenant_id,v_branch,v_offer,v_cmd,f.owner_id);
    begin
      perform sellertray_private.create_merchant_branch_purchase_internal(f.tenant_id,v_branch,
        v_offer||'{"totalAmount":1}'::jsonb,v_cmd,f.owner_id);
    exception when unique_violation then v_conflict_denied:=true;
    end;
    begin
      perform sellertray_private.create_merchant_branch_purchase_internal(f.tenant_id,v_branch,v_offer,gen_random_uuid(),f.owner_id);
    exception when check_violation then v_duplicate_denied:=true;
    end;
    begin
      perform sellertray_private.create_merchant_branch_purchase_internal(f.other_tenant_id,
        (select id from public.branches where tenant_id=f.other_tenant_id and is_default),v_offer,gen_random_uuid(),f.outsider_id);
    exception when check_violation then v_master_denied:=true;
    end;
    v_result:=jsonb_build_object(
      'ownerDenied',v_owner_denied,'staleDenied',v_stale_denied,'conflictDenied',v_conflict_denied,
      'duplicateDenied',v_duplicate_denied,'masterDenied',v_master_denied,
      'exactReplay',v_first->>'commercialOrderId'=v_replay->>'commercialOrderId'
        and v_first->>'idempotentReplay'='false' and v_replay->>'idempotentReplay'='true',
      'total',v_first->>'totalGrossAmount'=v_offer->>'totalAmount'
        or (v_first->>'totalGrossAmount')::numeric=(v_offer->>'totalAmount')::numeric,
      'oneOrder',(select count(*)=1 from public.sellertray_branch_commercial_order_subjects
        where tenant_id=f.tenant_id and branch_id=v_branch),
      'oneRegistration',(select count(*)=1 and bool_and(status='pending' and attempt_count=0)
        from public.sellertray_agreement_package_processing where tenant_id=f.tenant_id
          and commercial_order_id=(v_first->>'commercialOrderId')::uuid),
      'noTerm',not exists(select 1 from public.sellertray_branch_subscriptions where tenant_id=f.tenant_id and branch_id=v_branch),
      'noPayment',not exists(select 1 from public.sellertray_commercial_installment_payment_confirmations
        where tenant_id=f.tenant_id and commercial_order_id=(v_first->>'commercialOrderId')::uuid),
      'noLegacyChange',f.legacy_before=(select to_jsonb(s) from public.tenant_subscriptions s where s.tenant_id=f.tenant_id)
    );
    raise exception 'Rollback merchant Branch purchase proof' using errcode='ZX912';
  exception when sqlstate 'ZX912' then return v_result;
  end;
end;
$merchant_proof$;
select extensions.ok(pg_temp.prove_merchant_branch_purchase() @>
 '{"ownerDenied":true,"staleDenied":true,"conflictDenied":true,"duplicateDenied":true,"masterDenied":true,"exactReplay":true,"total":true,"oneOrder":true,"oneRegistration":true,"noTerm":true,"noPayment":true,"noLegacyChange":true}',
 'Staged merchant Branch purchase binds reviewed terms, prevents duplicate commitments and preserves legal/payment/runtime separation');
select extensions.ok(
 not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.create_merchant_branch_purchase_internal(uuid,uuid,jsonb,uuid,uuid)','EXECUTE')),
 'Native merchant purchase command is owner-only until approved entry cutover');

update c2_legal_proof_fixture f set
 reviewed_package_id=public.create_sellertray_agreement_package(f.tenant_id,f.form_id,f.master_id),
 later_master_id=public.publish_sellertray_master_agreement_admin(
  'c2-legal-next-'||substr(f.tenant_id::text,1,8),
  'SellerTray Master Agreement','New Master content published after the Order Form.',
  now()-interval '1 minute','Legal review pinning regression',f.admin_id);

update c2_legal_proof_fixture f set
 wrong_package_id=public.create_sellertray_agreement_package(f.tenant_id,f.form_id,f.later_master_id);

-- Completed native creation must already have one durable whole-order
-- registration, even before any template or Master is available.
select extensions.ok(
 (select count(*)=1 and bool_and(p.subject_kind='commercial_order'
    and p.subject_id=(f.order_result->>'commercialOrderId')::uuid
    and p.installment_obligation_id is null and p.status='pending' and p.attempt_count=0
    and p.orchestration_actor_user_id=f.admin_id)
  from public.sellertray_agreement_package_processing p
  where p.tenant_id=f.tenant_id and p.commercial_order_id=(f.order_result->>'commercialOrderId')::uuid),
 'Completed C2 creation registers exactly one whole-order processing subject')
from c2_legal_proof_fixture f;

-- CI agreement dispatcher fixture boundary (the concurrency runner commits
-- this synthetic prefix only in the disposable database).
select set_config('request.jwt.claim.role','',true);
select set_config('request.jwt.claim.sub','',true);
select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',outsider_id)::text,true)
from c2_legal_proof_fixture;
select extensions.throws_ok(
 format('select public.get_sellertray_agreement_package_center(%L,%L)',tenant_id,owner_id),
 '42501','Agreement access requires the current authenticated user',
 'JWT claims-only authenticated caller cannot impersonate another Business Owner')
from c2_legal_proof_fixture;
select set_config('request.jwt.claims','',true);
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok(
 not has_function_privilege('anon','public.get_sellertray_agreement_package_center(uuid,uuid)','EXECUTE')
 and has_function_privilege('authenticated','public.get_sellertray_agreement_package_center(uuid,uuid)','EXECUTE')
 and has_function_privilege('service_role','public.get_sellertray_agreement_package_center(uuid,uuid)','EXECUTE'),
 'Merchant center retains authenticated self-read but denies anonymous execution');
-- Private producer/worker proof. Keep this separate from the original
-- manually registered exception so the existing compatibility assertions
-- remain unchanged. No scheduler or hosted test identities are used.
select extensions.ok(
 not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
   where has_function_privilege(role_name,'sellertray_private.register_agreement_processing_internal(uuid,uuid,uuid)','EXECUTE')
      or has_function_privilege(role_name,'sellertray_private.process_next_agreement_package_internal(uuid)','EXECUTE')
      or has_function_privilege(role_name,'sellertray_private.claim_next_agreement_package_internal(uuid)','EXECUTE')
      or has_function_privilege(role_name,'sellertray_private.dispatch_next_agreement_package_internal()','EXECUTE')),
 'Agreement registration and worker are owner-only');

create function pg_temp.prove_agreement_queue_worker() returns jsonb language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 v_id uuid;
 v_pending uuid;
 v_order uuid;
 v_first jsonb;
 v_wait jsonb;
 v_manual jsonb;
 v_replay jsonb;
 v_direct jsonb;
 v_cmd uuid:=gen_random_uuid();
 v_proof jsonb;
 v_wrong_subject boolean:=false;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
   v_order:=(f.order_result->>'commercialOrderId')::uuid;
   begin
     perform sellertray_private.register_agreement_processing_internal(f.tenant_id,v_order,
       (f.order_result->'subjects'->0->>'installmentObligationId')::uuid);
   exception when check_violation then v_wrong_subject:=true;
   end;
   v_id:=sellertray_private.register_agreement_processing_internal(f.tenant_id,v_order,null);
   v_first:=sellertray_private.dispatch_next_agreement_package_internal();
   select jsonb_build_object(
     'exactSubject',v_wrong_subject and (select count(*)=1 from public.sellertray_agreement_package_processing where tenant_id=f.tenant_id and commercial_order_id=v_order),
     'pinned',v_first->>'agreementPackageId'=f.reviewed_package_id::text,
     'resolved',v_first->>'processingStatus'='resolved',
     'registrationReplay',v_id=sellertray_private.register_agreement_processing_internal(f.tenant_id,v_order,null),
     'oneAttempt',(select attempt_count=1 from public.sellertray_agreement_package_processing where id=v_id),
     'noSecondWork',sellertray_private.process_next_agreement_package_internal(f.tenant_id) @> '{"processed":0}',
     'isolated',sellertray_private.process_next_agreement_package_internal(f.other_tenant_id) @> '{"processed":0}'
   ) into v_proof;

   v_order:=(public.create_sellertray_c2_branch_commercial_order(
     f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object(
       'branchId',f.branch_id,'planProfileVersionId',f.plan_version_id,
       'billingCycle','yearly','setupRequired',true)),
     'c2-worker-wait-'||left(f.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id)->>'commercialOrderId')::uuid;
   v_pending:=sellertray_private.register_agreement_processing_internal(f.tenant_id,v_order,null);
   v_wait:=sellertray_private.dispatch_next_agreement_package_internal();
   v_direct:=public.ensure_sellertray_agreement_package_for_commercial_order(f.tenant_id,v_order,null,f.admin_id);
   v_manual:=public.reconcile_sellertray_agreement_processing_subject_admin(
     f.tenant_id,v_pending,f.admin_id,'QA recovery waits for Master',v_cmd);
   v_replay:=public.reconcile_sellertray_agreement_processing_subject_admin(
     f.tenant_id,v_pending,f.admin_id,'QA recovery waits for Master',v_cmd);
   v_proof:=v_proof||jsonb_build_object(
     'directWait',v_direct @> '{"status":"master_acceptance_required","ready":false}',
     'manualWait',v_manual @> '{"status":"master_acceptance_required","processingStatus":"retryable","idempotentReplay":false}',
     'manualReplay',v_replay @> '{"idempotentReplay":true}' and v_manual-'idempotentReplay'=v_replay-'idempotentReplay',
     'oneManualAudit',(select count(*)=1 from public.platform_admin_audit where tenant_id=f.tenant_id and detail->>'commandId'=v_cmd::text),
     'waitMaster',v_wait @> '{"processingStatus":"retryable","status":"master_acceptance_required"}',
     'notLegacy',sellertray_private.get_agreement_subject_readiness_internal(f.tenant_id,v_order,null) @> '{"orderFormState":"preparing"}',
     'noForm',not exists(select 1 from public.sellertray_commercial_order_forms where tenant_id=f.tenant_id and commercial_order_id=v_order),
     'noAttempt',(select attempt_count=0 and next_retry_at>now() from public.sellertray_agreement_package_processing where id=v_pending),
     'notDue',sellertray_private.dispatch_next_agreement_package_internal() @> '{"processed":0}',
     'merchantPending',exists(select 1 from jsonb_array_elements(
       public.get_sellertray_agreement_package_center(f.tenant_id,f.owner_id)->'purchaseReadiness') r
       where r->>'commercialOrderId'=v_order::text and r->>'orderFormState'='preparing'
         and not (r ? 'agreementProcessingStatus') and not (r ? 'lastErrorDetail')),
     'merchantIsolation',public.get_sellertray_agreement_package_center(f.other_tenant_id,f.outsider_id)
       ->'purchaseReadiness'='[]'::jsonb,
     'noSubscription',not exists(select 1 from public.sellertray_branch_subscriptions where tenant_id=f.tenant_id)
   );
   -- Exhausted automatic retries must enter manual recovery without issuing
   -- legal evidence or incrementing attempts. A subsequent dispatch is idle.
   update public.sellertray_agreement_package_processing
     set status='retryable',attempt_count=8,next_retry_at=now()-interval '1 second'
     where id=v_pending;
   v_wait:=sellertray_private.dispatch_next_agreement_package_internal();
   v_proof:=v_proof||jsonb_build_object(
     'retryLimit',v_wait @> '{"processed":1,"processingStatus":"manual_attention","status":"automatic_retry_limit_reached"}',
     'attemptsPreserved',(select attempt_count=8 and status='manual_attention'
       and next_retry_at is null from public.sellertray_agreement_package_processing where id=v_pending),
     'manualNotRetried',sellertray_private.dispatch_next_agreement_package_internal() @> '{"processed":0}',
     'noFormAfterLimit',not exists(select 1 from public.sellertray_commercial_order_forms
       where tenant_id=f.tenant_id and commercial_order_id=v_order)
   );
   raise exception 'Rollback queue worker proof' using errcode='ZX910';
 exception when sqlstate 'ZX910' then return v_proof;
 end;
end;
$proof$;
create temp table c2_queue_worker_proof as select pg_temp.prove_agreement_queue_worker() proof;
select extensions.ok(proof @> '{"exactSubject":true,"pinned":true,"resolved":true,"registrationReplay":true,"oneAttempt":true,"noSecondWork":true,"isolated":true}',
 'Private worker resolves the exact C2 whole order without duplicate attempts or another Business effect')
from c2_queue_worker_proof;
select extensions.ok(proof @> '{"waitMaster":true,"directWait":true,"manualWait":true,"manualReplay":true,"oneManualAudit":true,"notLegacy":true,"noForm":true,"noAttempt":true,"notDue":true,"merchantPending":true,"merchantIsolation":true,"noSubscription":true}',
 'Missing current Master acceptance waits without manufacturing legal evidence or consuming a preparation attempt')
from c2_queue_worker_proof;
select extensions.ok(proof @> '{"retryLimit":true,"attemptsPreserved":true,"manualNotRetried":true,"noFormAfterLimit":true}',
 'Exhausted automatic retries stop at eight attempts and require manual attention without issuing a form')
from c2_queue_worker_proof;

select extensions.is(
 (sellertray_private.get_agreement_subject_readiness_internal(f.tenant_id,(f.order_result->>'commercialOrderId')::uuid,
 (f.order_result->'subjects'->0->>'installmentObligationId')::uuid)->>'orderFormId')::uuid,
 f.form_id,'Native Branch obligation resolves the same complete-order legal subject')
from c2_legal_proof_fixture f;

select extensions.ok(
 not has_schema_privilege('service_role','sellertray_private','USAGE')
 and not has_function_privilege('service_role','sellertray_private.get_agreement_subject_readiness_internal(uuid,uuid,uuid)','EXECUTE')
 and has_function_privilege('service_role','public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)','EXECUTE'),
 'Service checkout can read exact agreement readiness without access to the private schema or browser exposure');

-- Recovery contract: simulate a previously registered zero-touch exception.
-- No scheduler, provider call, accepted document, or live entitlement is fabricated.
update public.sellertray_agreement_package_processing p
set status='retryable',attempt_count=1,last_result_code='master_agreement_missing'
from c2_legal_proof_fixture f
where p.tenant_id=f.tenant_id and p.commercial_order_id=(f.order_result->>'commercialOrderId')::uuid
  and p.subject_kind='commercial_order' and p.installment_obligation_id is null;

select extensions.ok(
 not has_function_privilege('anon','public.get_sellertray_order_forms_admin(uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.get_sellertray_order_forms_admin(uuid,uuid)','EXECUTE')
 and has_function_privilege('service_role','public.get_sellertray_order_forms_admin(uuid,uuid)','EXECUTE'),
 'Agreement admin overview is service-only');
select extensions.ok(
 not has_function_privilege('anon','public.reconcile_sellertray_agreement_package_admin(uuid,uuid,uuid,text)','EXECUTE')
 and not has_function_privilege('authenticated','public.reconcile_sellertray_agreement_package_admin(uuid,uuid,uuid,text)','EXECUTE')
 and has_function_privilege('service_role','public.reconcile_sellertray_agreement_package_admin(uuid,uuid,uuid,text)','EXECUTE'),
 'Agreement recovery mutation is service-only');
select extensions.ok(
 not has_function_privilege('anon','public.get_sellertray_agreement_processing_admin(uuid,uuid,text,integer)','EXECUTE')
 and not has_function_privilege('authenticated','public.get_sellertray_agreement_processing_admin(uuid,uuid,text,integer)','EXECUTE')
 and not has_function_privilege('anon','public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid)','EXECUTE'),
 'Processing state and managed orchestration cannot be invoked directly by browser roles');

select extensions.is((public.get_sellertray_order_forms_admin(f.admin_id,f.tenant_id)
  ->'agreementProcessing'->'summary'->>'retryable')::integer,1,
 'Scoped overview projects one registered exception') from c2_legal_proof_fixture f;
select extensions.is((public.get_sellertray_order_forms_admin(f.admin_id,f.other_tenant_id)
  ->'agreementProcessing'->'summary'->>'retryable')::integer,0,
 'Another Business does not expose the selected Business exceptions') from c2_legal_proof_fixture f;
select extensions.throws_ok(
 format('select public.get_sellertray_order_forms_admin(%L,%L)',owner_id,tenant_id),
 '42501','Agreement read capability required',
 'Merchant owner cannot impersonate a ProcessEdge Admin') from c2_legal_proof_fixture;

-- An explicit scoped grant enables Support read, not mutation or another Business.
create temp table c2_agreement_support_fixture(id uuid default gen_random_uuid()) on commit drop;
insert into c2_agreement_support_fixture default values;
insert into auth.users(id,email,aud,role,created_at,updated_at)
select id,'c2-agreement-support-'||substr(id::text,1,8)||'@example.com',
 'authenticated','authenticated',now(),now() from c2_agreement_support_fixture;
insert into public.platform_admins(user_id,role)
select id,'support' from c2_agreement_support_fixture;
insert into public.platform_admin_capability_grant_versions(
 grantee_user_id,capability_code,scope_kind,tenant_id,enabled,created_by_user_id,reason)
select s.id,'admin.agreements.read','tenant',f.tenant_id,true,f.admin_id,'Scoped agreement QA'
from c2_agreement_support_fixture s cross join c2_legal_proof_fixture f;
select extensions.ok(
 (public.get_sellertray_order_forms_admin(s.id,f.tenant_id)->>'canRecoverAgreementPackages')::boolean is false,
 'Scoped Agreement read does not grant recovery authority')
from c2_agreement_support_fixture s cross join c2_legal_proof_fixture f;
select extensions.throws_ok(
 format('select public.get_sellertray_order_forms_admin(%L,%L)',s.id,f.other_tenant_id),
 '42501','Agreement read capability required','Support read does not cross Business scope')
from c2_agreement_support_fixture s cross join c2_legal_proof_fixture f;
select extensions.throws_ok(
 format('select public.reconcile_sellertray_agreement_package_admin(%L,%L,%L,%L)',
 f.tenant_id,f.order_result->>'commercialOrderId',s.id,'QA recovery attempt'),
 '42501','Agreement reconciliation capability required','Scoped Support read cannot recover')
from c2_agreement_support_fixture s cross join c2_legal_proof_fixture f;


-- Subject-specific recovery: the exact processing identity and command receipt
-- remain independent of the merchant's agreement, payment and entitlement facts.
select extensions.ok(
 not has_function_privilege('anon','public.reconcile_sellertray_agreement_processing_subject_admin(uuid,uuid,uuid,text,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.reconcile_sellertray_agreement_processing_subject_admin(uuid,uuid,uuid,text,uuid)','EXECUTE')
 and has_function_privilege('service_role','public.reconcile_sellertray_agreement_processing_subject_admin(uuid,uuid,uuid,text,uuid)','EXECUTE')
 and not has_table_privilege('anon','public.sellertray_agreement_recovery_commands','SELECT')
 and not has_table_privilege('authenticated','public.sellertray_agreement_recovery_commands','INSERT')
 and not has_table_privilege('service_role','public.sellertray_agreement_recovery_commands','INSERT'),
 'Subject recovery is service-only and its command evidence is not directly writable');

select extensions.is(
 (public.get_sellertray_order_forms_admin(f.admin_id,f.tenant_id)
 ->'agreementProcessing'->'items'->0->>'orderReference'),
 (f.order_result->>'orderReference'),
 'Exception projection identifies the governed purchase reference')
from c2_legal_proof_fixture f;

select extensions.throws_ok(
 format('select public.reconcile_sellertray_agreement_processing_subject_admin(%L,%L,%L,%L,%L)',
 f.tenant_id,p.id,s.id,'QA subject recovery',gen_random_uuid()),
 '42501','Agreement reconciliation capability required','Read-only Support cannot recover an exact subject')
from c2_legal_proof_fixture f cross join c2_agreement_support_fixture s
join public.sellertray_agreement_package_processing p on p.tenant_id=f.tenant_id;

select extensions.throws_ok(
 format('select public.reconcile_sellertray_agreement_processing_subject_admin(%L,%L,%L,%L,%L)',
 f.other_tenant_id,p.id,f.admin_id,'QA cross-Business recovery',gen_random_uuid()),
 'P0002','Agreement Package exception not found for this Business',
 'Exact processing identity cannot be recovered through another Business')
from c2_legal_proof_fixture f
join public.sellertray_agreement_package_processing p on p.tenant_id=f.tenant_id;

-- Subtransaction preserves the original v1 compatibility recovery test below.
create function pg_temp.prove_subject_recovery_replay()
returns jsonb language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 p public.sellertray_agreement_package_processing%rowtype;
 v_command uuid := gen_random_uuid();
 v_first jsonb;
 v_replay jsonb;
 v_proof jsonb;
 v_changed_denied boolean := false;
 v_new_command_denied boolean := false;
 v_immutable boolean := false;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict p from public.sellertray_agreement_package_processing q
 where q.tenant_id=f.tenant_id and q.commercial_order_id=(f.order_result->>'commercialOrderId')::uuid;
 begin
   v_first:=public.reconcile_sellertray_agreement_processing_subject_admin(
     f.tenant_id,p.id,f.admin_id,'QA exact subject recovery',v_command);
   v_replay:=public.reconcile_sellertray_agreement_processing_subject_admin(
     f.tenant_id,p.id,f.admin_id,'QA exact subject recovery',v_command);
   begin
     perform public.reconcile_sellertray_agreement_processing_subject_admin(
       f.tenant_id,p.id,f.admin_id,'QA changed command facts',v_command);
   exception when unique_violation then v_changed_denied:=true;
   end;
   begin
     perform public.reconcile_sellertray_agreement_processing_subject_admin(
       f.tenant_id,p.id,f.admin_id,'QA new command after resolution',gen_random_uuid());
   exception when sqlstate 'P0002' then v_new_command_denied:=true;
   end;
   begin
     update public.sellertray_agreement_recovery_commands set reason='QA changed audit evidence'
     where command_id=v_command;
   exception when sqlstate '55000' then v_immutable:=true;
   end;
   select jsonb_build_object(
     'pinned',v_first->>'agreementPackageId'=f.reviewed_package_id::text,
     'resolved',v_first->>'processingStatus'='resolved',
     'sameResult',v_first-'idempotentReplay'=v_replay-'idempotentReplay',
     'replay',v_first->>'idempotentReplay'='false' and v_replay->>'idempotentReplay'='true',
     'oneAttempt',(select attempt_count=p.attempt_count+1 from public.sellertray_agreement_package_processing where id=p.id),
     'oneAudit',(select count(*)=1 from public.platform_admin_audit a
       where a.tenant_id=f.tenant_id and a.actor_user_id=f.admin_id
         and a.detail->>'commandId'=v_command::text),
     'oneReceipt',(select count(*)=1 from public.sellertray_agreement_recovery_commands where command_id=v_command),
     'changedDenied',v_changed_denied,'newCommandDenied',v_new_command_denied,
     'immutable',v_immutable,
     'noSubscription',(select count(*)=0 from public.sellertray_branch_subscriptions where tenant_id=f.tenant_id)
   ) into v_proof;
   raise exception 'Rollback subject recovery proof' using errcode='ZX908';
 exception when sqlstate 'ZX908' then return v_proof;
 end;
end;
$proof$;
create temp table c2_subject_recovery_proof as select pg_temp.prove_subject_recovery_replay() as proof;
select extensions.ok(proof @> '{"pinned":true,"resolved":true,"sameResult":true,"replay":true,"oneAttempt":true,"oneAudit":true,"oneReceipt":true,"noSubscription":true}',
 'Exact subject recovery returns the pinned evidence, and replay does not repeat attempt or audit') from c2_subject_recovery_proof;
select extensions.ok(proof @> '{"changedDenied":true,"newCommandDenied":true,"immutable":true}',
 'Command fact changes, new commands on resolved subjects and receipt mutation fail closed') from c2_subject_recovery_proof;

-- Real managed orchestration error injection: a package insert fails, the
-- existing retryable projection is persisted, and a command that also fails
-- is still replay-safe. Roll back the separate order, trigger and all evidence.
create function pg_temp.c2_recovery_package_failure() returns trigger language plpgsql as $failure$
begin
 raise exception 'Synthetic Agreement Package insert failure' using errcode='23514';
end;
$failure$;
create function pg_temp.prove_unresolved_subject_replay()
returns jsonb language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 v_order uuid;
 v_form uuid;
 v_processing uuid;
 v_command uuid := gen_random_uuid();
 v_initial jsonb;
 v_first jsonb;
 v_replay jsonb;
 v_proof jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
   v_order:=(public.create_sellertray_c2_branch_commercial_order(
     f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object(
       'branchId',f.branch_id,'planProfileVersionId',f.plan_version_id,
       'billingCycle','yearly','setupRequired',true)),
     'c2-recovery-retry-'||left(f.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id)->>'commercialOrderId')::uuid;
   v_form:=public.issue_sellertray_commercial_order_form_admin(
     f.tenant_id,v_order,null,f.template_id,'retry-proof-'||left(f.tenant_id::text,8),
     null,'Synthetic recovery proof',f.admin_id);
   create trigger c2_qa_recovery_package_failure before insert on public.sellertray_agreement_packages
     for each row execute function pg_temp.c2_recovery_package_failure();
   v_initial:=public.ensure_sellertray_agreement_package_managed(f.tenant_id,v_order,null,f.admin_id);
   select id into strict v_processing from public.sellertray_agreement_package_processing
   where tenant_id=f.tenant_id and commercial_order_id=v_order;
   v_first:=public.reconcile_sellertray_agreement_processing_subject_admin(
     f.tenant_id,v_processing,f.admin_id,'QA retry unresolved package',v_command);
   v_replay:=public.reconcile_sellertray_agreement_processing_subject_admin(
     f.tenant_id,v_processing,f.admin_id,'QA retry unresolved package',v_command);
   select jsonb_build_object(
     'initialRetryable',v_initial->>'processingStatus'='retryable',
     'stillRetryable',v_first->>'processingStatus'='retryable',
     'sameResult',v_first-'idempotentReplay'=v_replay-'idempotentReplay',
     'replay',v_first->>'idempotentReplay'='false' and v_replay->>'idempotentReplay'='true',
     'twoAttempts',(select attempt_count=2 from public.sellertray_agreement_package_processing where id=v_processing),
     'oneAudit',(select count(*)=1 from public.platform_admin_audit where tenant_id=f.tenant_id and detail->>'commandId'=v_command::text),
     'oneReceipt',(select count(*)=1 from public.sellertray_agreement_recovery_commands where command_id=v_command),
     'noPackage',(select count(*)=0 from public.sellertray_agreement_packages where tenant_id=f.tenant_id and order_form_id=v_form),
     'noConfirmation',(select count(*)=0 from public.sellertray_order_form_confirmations where tenant_id=f.tenant_id and order_form_id=v_form)
   ) into v_proof;
   raise exception 'Rollback unresolved subject proof' using errcode='ZX909';
 exception when sqlstate 'ZX909' then return v_proof;
 end;
end;
$proof$;
create temp table c2_unresolved_subject_proof as select pg_temp.prove_unresolved_subject_replay() as proof;
select extensions.ok(proof @> '{"initialRetryable":true,"stillRetryable":true,"sameResult":true,"replay":true,"twoAttempts":true,"oneAudit":true,"oneReceipt":true,"noPackage":true,"noConfirmation":true}',
 'Unresolved managed failure has one command receipt and exact replay cannot increment its attempt or fabricate legal evidence')
from c2_unresolved_subject_proof;

-- Deny an invalid reason before touching a registered exception.
select extensions.throws_ok(
 format('select public.reconcile_sellertray_agreement_package_admin(%L,%L,%L,%L)',
 tenant_id,order_result->>'commercialOrderId',admin_id,'bad'),
 '22023','Agreement reconciliation reason must be between 6 and 1000 characters',
 'Recovery requires an auditable reason') from c2_legal_proof_fixture;

select extensions.is(
 (public.reconcile_sellertray_agreement_package_admin(
 tenant_id,(order_result->>'commercialOrderId')::uuid,admin_id,'QA recover existing exception')
 ->>'agreementPackageId')::uuid,reviewed_package_id,
 'Recovery reuses the exact package pinned to the issued C2 Order Form')
from c2_legal_proof_fixture;
select extensions.is(
 (select status from public.sellertray_agreement_package_processing p
   where p.tenant_id=f.tenant_id and p.commercial_order_id=(f.order_result->>'commercialOrderId')::uuid),
 'resolved','Recovery clears the exception only after canonical package readiness')
from c2_legal_proof_fixture f;
select extensions.throws_ok(
 format('select public.reconcile_sellertray_agreement_package_admin(%L,%L,%L,%L)',
 tenant_id,order_result->>'commercialOrderId',admin_id,'QA recover existing exception'),
 'P0002','No zero-touch Agreement Package exception is registered for this commercial order',
 'Replay of a resolved exception cannot introduce another recovery mutation')
from c2_legal_proof_fixture;
select extensions.is(
 (select count(*)::integer from public.platform_admin_audit a where
   a.tenant_id=f.tenant_id and a.actor_user_id=f.admin_id
   and a.action='sellertray_agreement_package_reconciled'
   and a.detail->>'commercialOrderId'=f.order_result->>'commercialOrderId'),
 1,'Recovery writes exactly one attributed audit event for the resolved exception')
from c2_legal_proof_fixture f;
select extensions.is(
 (select count(*)::integer from public.sellertray_agreement_packages p
  where p.tenant_id=f.tenant_id and p.order_form_id=f.form_id),2,
 'Recovery does not create a duplicate package or rewrite historical package evidence')
from c2_legal_proof_fixture f;
select extensions.is(
 (select count(*)::integer from public.sellertray_branch_subscriptions p where p.tenant_id=f.tenant_id),
 0,'Agreement recovery alone does not register or activate subscriptions')
from c2_legal_proof_fixture f;

select extensions.is(
 (select public.resolve_sellertray_master_agreement_version_id(now()) from c2_legal_proof_fixture),
 (select later_master_id from c2_legal_proof_fixture),
 'A newly published Master supersedes the Order Form pinned Master for new purchases');

select extensions.is(
 (select (public.get_sellertray_agreement_package_center(f.tenant_id,f.owner_id)
   ->'orderForms'->0->>'requiredMasterAgreementVersionId')::uuid
   from c2_legal_proof_fixture f),
 (select master_id from c2_legal_proof_fixture),
 'Merchant Agreement Center identifies the Master version pinned to the C2 Order Form');
select extensions.ok(
 (select (public.get_sellertray_agreement_package_center(f.tenant_id,f.owner_id)
    ->>'masterAcceptanceRequired')::boolean
     and (public.get_sellertray_agreement_package_center(f.tenant_id,f.owner_id)
    ->'orderForms'->0->>'requiredMasterAccepted')::boolean
  from c2_legal_proof_fixture f),
 'Later current Master acceptance is independent of the already accepted pinned Order Form Master');

do $test$
declare f c2_legal_proof_fixture%rowtype;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.confirm_sellertray_agreement_package_reviewed(
   f.tenant_id,f.form_id,f.wrong_package_id,
   (select package_fingerprint from public.sellertray_agreement_packages
    where id=f.wrong_package_id),
   'Business Owner',jsonb_build_object('authority_confirmed',true),
   gen_random_uuid(),f.owner_id);
 exception when sqlstate '23514' then
  update c2_legal_proof_fixture set wrong_package_denied=true;
 end;
end $test$;
select extensions.ok(
 (select wrong_package_denied from c2_legal_proof_fixture),
 'A newer unpinned Master package cannot be confirmed for an older C2 Order Form');

do $test$
declare f c2_legal_proof_fixture%rowtype;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.register_sellertray_branch_subscription_term(
   f.tenant_id,f.branch_id,f.plan_version_id,'yearly',now(),
   (f.order_result->>'commercialOrderId')::uuid,
   (f.order_result->'subjects'->0->>'branchSubscriptionLineId')::uuid,
   (f.order_result->'subjects'->0->>'installmentObligationId')::uuid,
   true,f.master_id,f.form_id,null,'commercial_order',
   jsonb_build_object('test','unconfirmed-form'),gen_random_uuid(),
   'system',f.admin_id);
 exception when sqlstate '23514' then
  update c2_legal_proof_fixture set unconfirmed_form_denied=true;
 end;
end $test$;
select extensions.ok((select unconfirmed_form_denied from c2_legal_proof_fixture),
 'Even an accepted Master cannot authorize an unconfirmed Branch Order Form');

select extensions.ok(
 has_function_privilege('authenticated',
 'public.confirm_sellertray_agreement_package(uuid,uuid,text,jsonb,uuid,uuid)','EXECUTE'),
 'Authenticated owners may confirm a purchase only as their own identity');

select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',
 (select outsider_id::text from c2_legal_proof_fixture),true);

do $test$
declare f c2_legal_proof_fixture%rowtype;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.confirm_sellertray_agreement_package(
   f.tenant_id,f.form_id,'Impersonated Owner',
   jsonb_build_object('authority_confirmed',true),
   gen_random_uuid(),f.owner_id);
 exception when sqlstate '42501' then
  update c2_legal_proof_fixture set signer_spoof_denied=true;
 end;
end $test$;
select extensions.ok(
 (select signer_spoof_denied from c2_legal_proof_fixture),
 'An authenticated user cannot sign by passing a different owner UUID');

do $test$
declare f c2_legal_proof_fixture%rowtype;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.confirm_sellertray_agreement_package(
   f.tenant_id,f.form_id,'Other Business Owner',
   jsonb_build_object('authority_confirmed',true),
   gen_random_uuid(),f.outsider_id);
 exception when sqlstate '42501' then
  update c2_legal_proof_fixture set outsider_denied=true;
 end;
end $test$;
select extensions.ok((select outsider_denied from c2_legal_proof_fixture),
 'An owner from another Business cannot confirm this Branch Order Form');

select extensions.is(
 (select count(*)::integer from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f on s.tenant_id=f.tenant_id),0,
 'An unconfirmed Branch purchase cannot create a pending subscription');

select set_config('request.jwt.claim.sub',
 (select owner_id::text from c2_legal_proof_fixture),true);

update c2_legal_proof_fixture f
set confirmation_result=public.confirm_sellertray_agreement_package_reviewed(
 f.tenant_id,f.form_id,f.reviewed_package_id,
 (select p.package_fingerprint from public.sellertray_agreement_packages p
  where p.id=f.reviewed_package_id),
 'Business Owner',jsonb_build_object('authority_confirmed',true),
 gen_random_uuid(),f.owner_id);

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claim.sub','',true);

select extensions.is(
 (select (confirmation_result->>'agreementPackageId')::uuid from c2_legal_proof_fixture),
 (select reviewed_package_id from c2_legal_proof_fixture),
 'Confirmed legal package identity equals the originally reviewed pinned package');

select extensions.is(
 (select jsonb_array_length(confirmation_result->'branchSubscriptions')
  from c2_legal_proof_fixture),1,
 'A confirmed C2 purchase registers its single Branch commitment');
select extensions.is(
 (select count(*)::integer
  from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f on s.tenant_id=f.tenant_id),1,
 'One native Branch Subscription term is registered');
select extensions.is(
 (select s.lifecycle_status
  from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f on s.tenant_id=f.tenant_id),
 'pending',
 'Confirmed legal commitment alone cannot activate Branch entitlement');
select extensions.ok(
 (select s.branch_id=f.branch_id
    and s.plan_profile_version_id=f.plan_version_id
    and s.billing_cycle='yearly'
    and s.commercial_order_id=(f.order_result->>'commercialOrderId')::uuid
    and s.order_form_id=f.form_id
    and s.required_master_agreement_version_id=f.master_id
    and s.master_agreement_acceptance_id=f.master_acceptance_id
  from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f on s.tenant_id=f.tenant_id),
 'Native Branch Subscription preserves exact purchased and accepted legal identities');

select extensions.is(
 (select (public.confirm_sellertray_agreement_package_reviewed(
  f.tenant_id,f.form_id,f.reviewed_package_id,
  (select p.package_fingerprint from public.sellertray_agreement_packages p
   where p.id=f.reviewed_package_id),
  'Business Owner',jsonb_build_object('authority_confirmed',true),
  c.command_id,f.owner_id)->>'orderFormConfirmationId')::uuid
  from c2_legal_proof_fixture f
  join public.sellertray_order_form_confirmations c on c.order_form_id=f.form_id),
 (select (confirmation_result->>'orderFormConfirmationId')::uuid
  from c2_legal_proof_fixture),
 'Exact purchase confirmation replay returns original confirmation');
select extensions.is(
 (select count(*)::integer from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f on s.tenant_id=f.tenant_id),1,
 'Confirmation replay does not create another Branch Subscription');
select extensions.is(
 (select count(*)::integer from public.sellertray_order_form_confirmations c
  join c2_legal_proof_fixture f on c.tenant_id=f.tenant_id),1,
 'Purchase confirmation evidence stays idempotent');
select extensions.is(
 (select count(*)::integer from public.sellertray_branch_subscription_addons a
  join c2_legal_proof_fixture f on a.tenant_id=f.tenant_id),0,
 'Legal confirmation alone does not grant add-on entitlements');
select extensions.ok(
 (select legacy_before is not distinct from
   (select to_jsonb(s) from public.tenant_subscriptions s where s.tenant_id=f.tenant_id)
  from c2_legal_proof_fixture f),
 'C2 legal registration leaves Business-wide legacy subscription unchanged');
select extensions.is(
 (select count(*)::integer from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f on s.tenant_id=f.other_tenant_id),0,
 'No native subscription leaks into another Business');

select extensions.is(
 (select public.get_sellertray_installment_billing_states_for_tenant(f.tenant_id,f.owner_id)
  from c2_legal_proof_fixture f),
 '[]'::jsonb,
 'Legacy Merchant billing reader ignores a native Branch installment obligation');
select extensions.is(
 (select public.get_sellertray_installment_billing_states_for_admin(f.tenant_id,f.admin_id)
  from c2_legal_proof_fixture f),
 '[]'::jsonb,
 'Legacy Admin billing reader ignores a native Branch installment obligation');

-- An exhausted historical queue must recognize already confirmed legal
-- evidence, even after another Master becomes current. Never reissue,
-- consume an attempt, or change the registered pending Branch term.
create function pg_temp.prove_confirmed_retry_exhaustion() returns jsonb
language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 v_order uuid;
 v_processing uuid;
 v_before jsonb;
 v_after jsonb;
 v_result jsonb;
 v_proof jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 v_order:=(f.order_result->>'commercialOrderId')::uuid;
 begin
   select id into strict v_processing
     from public.sellertray_agreement_package_processing
     where tenant_id=f.tenant_id and commercial_order_id=v_order
       and installment_obligation_id is null;
   update public.sellertray_agreement_package_processing
     set status='retryable',attempt_count=8,next_retry_at=now()-interval '1 second',resolved_at=null
     where id=v_processing;
   select jsonb_build_object(
     'forms',(select jsonb_agg(to_jsonb(o) order by o.id) from public.sellertray_commercial_order_forms o
       where o.tenant_id=f.tenant_id and o.commercial_order_id=v_order),
     'packages',(select jsonb_agg(to_jsonb(p) order by p.id) from public.sellertray_agreement_packages p
       where p.tenant_id=f.tenant_id and p.commercial_order_id=v_order),
     'confirmations',(select jsonb_agg(to_jsonb(c) order by c.id) from public.sellertray_order_form_confirmations c
       where c.tenant_id=f.tenant_id and c.order_form_id=f.form_id),
     'terms',(select jsonb_agg(to_jsonb(s) order by s.id) from public.sellertray_branch_subscriptions s
       where s.tenant_id=f.tenant_id and s.commercial_order_id=v_order),
     'legacy',(select to_jsonb(t) from public.tenant_subscriptions t where t.tenant_id=f.tenant_id)
   ) into v_before;
   v_result:=sellertray_private.process_next_agreement_package_internal(f.tenant_id);
   select jsonb_build_object(
     'forms',(select jsonb_agg(to_jsonb(o) order by o.id) from public.sellertray_commercial_order_forms o
       where o.tenant_id=f.tenant_id and o.commercial_order_id=v_order),
     'packages',(select jsonb_agg(to_jsonb(p) order by p.id) from public.sellertray_agreement_packages p
       where p.tenant_id=f.tenant_id and p.commercial_order_id=v_order),
     'confirmations',(select jsonb_agg(to_jsonb(c) order by c.id) from public.sellertray_order_form_confirmations c
       where c.tenant_id=f.tenant_id and c.order_form_id=f.form_id),
     'terms',(select jsonb_agg(to_jsonb(s) order by s.id) from public.sellertray_branch_subscriptions s
       where s.tenant_id=f.tenant_id and s.commercial_order_id=v_order),
     'legacy',(select to_jsonb(t) from public.tenant_subscriptions t where t.tenant_id=f.tenant_id)
   ) into v_after;
   v_proof:=jsonb_build_object(
     'resolved',v_result @> '{"processed":1,"processingStatus":"resolved"}'
       and v_result->>'processingId'=v_processing::text,
     'noNewAttempt',(select attempt_count=8 and status='resolved' and next_retry_at is null
       and resolved_at is not null and last_result_code='existing_confirmation_verified'
       from public.sellertray_agreement_package_processing where id=v_processing),
     'evidenceUnchanged',v_before=v_after,
     'noSecondWork',sellertray_private.process_next_agreement_package_internal(f.tenant_id) @> '{"processed":0}'
   );
   raise exception 'Rollback confirmed exhausted retry proof' using errcode='ZX912';
 exception when sqlstate 'ZX912' then return v_proof;
 end;
end;
$proof$;
select extensions.ok(pg_temp.prove_confirmed_retry_exhaustion() @>
 '{"resolved":true,"noNewAttempt":true,"evidenceUnchanged":true,"noSecondWork":true}',
 'Confirmed purchase at retry limit resolves without reissuance, new attempt or change to legal/entitlement history');

-- Configure a versioned ProcessEdge payment method in the rollback-only
-- fixture, then select and confirm payment through the native governed RPCs.
insert into public.sellertray_commercial_payment_method_versions(
 payment_method_id,version,display_name,method_type,confirmation_mode,
 configuration,effective_from,change_reason,created_by_user_id,command_id
)
select m.id,coalesce((
  select max(v.version)+1
  from public.sellertray_commercial_payment_method_versions v
  where v.payment_method_id=m.id
 ),1),'C2 Branch bank transfer','bank_transfer','manual_confirmation',
 '{}'::jsonb,now()-interval '1 day',
 'C2 completed-setup settlement regression',f.admin_id,gen_random_uuid()
from public.sellertray_commercial_payment_methods m
cross join c2_legal_proof_fixture f
where m.code='bank_transfer';

create function pg_temp.complete_c2_setup(f c2_legal_proof_fixture,purchase uuid,cmd uuid,tag text)
returns jsonb language plpgsql as $handover$
declare
 area uuid;
 worker uuid;
 appt uuid;
 reg uuid;
 printer uuid;
 evidence jsonb:='{"schemaVersion":1,"checklist":{"branchConfigured":true,"merchantWalkthrough":true},"equipment":[{"kind":"bluetooth_printer","provisioning":"supplied","identifier":"BT-123456","pairingTestResult":"passed","testReceiptPrinted":true,"handoverCondition":"New and undamaged"}],"receivedBy":"Merchant Owner","acknowledgement":"Signed handover receipt H123"}';
 completion jsonb;
begin
   evidence:=jsonb_set(evidence,'{equipment,0,identifier}',to_jsonb('BT-123456-'||tag));
   area:=public.platform_admin_upsert_setup_service_area(f.admin_id,f.tenant_id,null,'C2TEST'||tag,'Lagos',true,'Test coverage');
   worker:=public.platform_admin_upsert_setup_worker(f.admin_id,f.tenant_id,null,'C2-W'||tag,'Installer One',true,1,0,array[area],'Test installer');
   perform public.platform_admin_assign_branch_setup_service_area(f.admin_id,f.tenant_id,f.branch_id,area,'Assign coverage');
   appt:=public.platform_admin_schedule_branch_setup(f.admin_id,f.tenant_id,purchase,f.branch_id,worker,area,
      now()+interval '1 day',now()+interval '1 day 1 hour',null,null,gen_random_uuid(),'Schedule Branch setup');
   insert into public.sellertray_registers(tenant_id,branch_id,code,name,is_default,is_active)
   values(f.tenant_id,f.branch_id,'C2MAIN'||tag,'C2 main register',false,true) returning id into reg;
   insert into public.sellertray_printers(tenant_id,branch_id,register_id,display_name,transport,hardware_identifier,
     paper_width_mm,is_default,is_active,created_by_user_id)
   values(f.tenant_id,f.branch_id,reg,'C2 printer','bluetooth','BT-123456-'||tag,58,true,true,f.owner_id) returning id into printer;
   insert into public.sellertray_print_jobs(tenant_id,branch_id,register_id,printer_id,job_type,
     request_key,status,transport,printer_name,hardware_identifier,paper_width_mm,
     content_snapshot,requested_by_user_id,requested_at,started_at,completed_at)
   values(f.tenant_id,f.branch_id,reg,printer,'test','c2-proof-'||printer,'printed','bluetooth','C2 printer','BT-123456-'||tag,
     58,'{"formatVersion":1,"documentType":"test","title":"C2 receipt test"}',f.owner_id,now(),now(),now());
   evidence:=evidence||'{"earlyCompletionApproval":{"reason":"Merchant requested and approved early handover"}}'::jsonb;
       completion:=public.platform_admin_transition_branch_setup(f.admin_id,f.tenant_id,appt,'completed',cmd,'Setup complete',evidence);
       perform public.platform_admin_transition_branch_setup(f.admin_id,f.tenant_id,appt,'completed',cmd,'Setup complete',evidence);
   return completion;
end;
$handover$;

-- Exercise the actual appointment writer in a nested rollback so both
-- event orders can reuse the same signed setup-bearing purchase.
create function pg_temp.c2_setup_proof(pay_first boolean, late_acceptance boolean default false) returns boolean language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 method uuid;
 obligation uuid;
 purchase uuid;
 cmd uuid:=gen_random_uuid();
 completion jsonb;
 seen boolean;
begin
 select * into strict f from c2_legal_proof_fixture;
 purchase:=(f.order_result->>'commercialOrderId')::uuid;
 obligation:=(f.order_result->'subjects'->0->>'installmentObligationId')::uuid;
 begin
   if not late_acceptance then
     perform public.accept_sellertray_master_agreement(f.tenant_id,f.later_master_id,'Business Owner',
       jsonb_build_object('authority_confirmed',true,'channel','merchant_web'),gen_random_uuid(),f.owner_id);
   end if;
   select v.id into strict method from public.sellertray_commercial_payment_method_versions v
   join public.sellertray_commercial_payment_methods m on m.id=v.payment_method_id
   where m.code='bank_transfer' and v.created_by_user_id=f.admin_id order by v.created_at desc,v.id desc limit 1;
   perform public.select_sellertray_commercial_payment_method(f.tenant_id,obligation,method,gen_random_uuid(),f.admin_id);
   for step in 1..2 loop
     if (step=1)=pay_first then
       perform public.record_sellertray_c2_direct_payment_confirmation(f.tenant_id,obligation,method,
         'full-'||cmd,15000,now(),'Synthetic full purchase settlement','{}',gen_random_uuid(),f.admin_id);
     else
       completion:=pg_temp.complete_c2_setup(f,purchase,cmd,'S');
     end if;
     set constraints public.c2_after_direct_confirmation,public.c2_after_branch_readiness immediate;
     set constraints public.c2_after_direct_confirmation,public.c2_after_branch_readiness deferred;
     if step=1 then
       select s.lifecycle_status='pending' and s.activated_at is null into strict seen
       from public.sellertray_branch_subscriptions s where s.installment_obligation_id=obligation;
     end if;
   end loop;
   if late_acceptance then
     seen:=seen and (select count(*)=2 and bool_and(outcome='agreement_required')
       from sellertray_private.branch_settlement_receipts where obligation_id=obligation)
       and exists(select from public.sellertray_branch_subscriptions where installment_obligation_id=obligation and lifecycle_status='pending');
     perform public.accept_sellertray_master_agreement(f.tenant_id,f.later_master_id,'Business Owner',
       jsonb_build_object('authority_confirmed',true,'channel','merchant_web'),gen_random_uuid(),f.owner_id);
     seen:=seen and public.platform_admin_retry_setup_activation(f.admin_id,f.tenant_id,obligation,
       'Recheck after current agreement acceptance')->>'outcome'='transitioned';
   end if;
   seen:=seen and completion->'reconciliation' @> jsonb_build_object('obligationId',obligation,'branchId',f.branch_id)
     and exists(select from public.sellertray_branch_subscriptions s where s.installment_obligation_id=obligation
       and s.lifecycle_status='active' and s.setup_readiness_id=(completion->>'readinessId')::uuid)
     and (select count(*)=2 and count(*) filter(where outcome='transitioned')=case when late_acceptance then 0 else 1 end
          from sellertray_private.branch_settlement_receipts where obligation_id=obligation)
     and f.legacy_before is not distinct from (select to_jsonb(t) from public.tenant_subscriptions t where t.tenant_id=f.tenant_id);
   raise exception 'Rollback setup alternative' using errcode='ZX904';
 exception when sqlstate 'ZX904' then return seen;
 end;
end;
$proof$;
select extensions.ok(pg_temp.c2_setup_proof(true),'Payment before completed setup activates only the signed Branch once');
select extensions.ok(pg_temp.c2_setup_proof(false),'Completed setup before delayed payment waits for settlement then activates once');

select extensions.ok(pg_temp.c2_setup_proof(true,true),'Payment and readiness preserve the agreement gate until acceptance and scoped recovery');

-- Isolate the charge-waiver predicate using governed-shaped immutable
-- readiness/payment facts. Full OA4 tests separately cover the authorised
-- appointment -> structured completion -> readiness writer.
select extensions.ok(
 (select public.sellertray_branch_requires_commercial_setup(f.tenant_id,f.branch_id,null)
  from c2_legal_proof_fixture f),
 'A confirmed C2 purchase without completed setup must still charge setup');

insert into public.sellertray_commercial_branch_setup_readiness(
 tenant_id,commercial_order_id,branch_id,command_id,evidence,
 actor_user_id,reason,ready_at
)
select f.tenant_id,(f.order_result->>'commercialOrderId')::uuid,f.branch_id,
 gen_random_uuid(),jsonb_build_object('test','completed-setup-readiness-fixture'),
 f.admin_id,'Completed setup for Branch waiver predicate regression',now()
from c2_legal_proof_fixture f;

select extensions.ok(
 (select public.sellertray_branch_requires_commercial_setup(f.tenant_id,f.branch_id,null)
  from c2_legal_proof_fixture f),
 'Completed setup without any confirmed payment cannot waive a later setup fee');

do $test$
declare
 f c2_legal_proof_fixture%rowtype;
 v_payment_method_version_id uuid;
 v_obligation_id uuid;
begin
 select * into strict f from c2_legal_proof_fixture;
 select v.id into strict v_payment_method_version_id
 from public.sellertray_commercial_payment_method_versions v
 join public.sellertray_commercial_payment_methods m on m.id=v.payment_method_id
 where m.code='bank_transfer'
   and v.created_by_user_id=f.admin_id
 order by v.created_at desc,v.id desc
 limit 1;

 v_obligation_id:=(f.order_result->'subjects'->0->>'installmentObligationId')::uuid;
 perform public.select_sellertray_commercial_payment_method(
   f.tenant_id,v_obligation_id,v_payment_method_version_id,
   gen_random_uuid(),f.admin_id
 );
 perform public.record_sellertray_c2_direct_payment_confirmation(
   f.tenant_id,v_obligation_id,v_payment_method_version_id,
   'c2-setup-settled-'||substr(f.tenant_id::text,1,8),
   5000,now(),'Qualified Branch setup payment for regression',
   jsonb_build_object('test','confirmed-settlement-fixture'),
   gen_random_uuid(),f.admin_id
 );
end;
$test$;

select extensions.ok(
 (select not public.sellertray_branch_requires_commercial_setup(f.tenant_id,f.branch_id,null)
  from c2_legal_proof_fixture f),
 'Confirmed purchase plus Branch readiness and sufficient settled setup amount waive repeat setup');

select extensions.is(
 (select (public.create_sellertray_c2_branch_commercial_order(
   f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object(
     'branchId',f.branch_id,'planProfileVersionId',f.plan_version_id,
     'billingCycle','yearly','setupRequired',false)),
   'c2-setup-complete-'||substr(f.tenant_id::text,1,8),
   gen_random_uuid(),'system',f.admin_id
  )->>'totalGrossAmount')::numeric
  from c2_legal_proof_fixture f),
 10000::numeric,
 'A later Branch purchase charges subscription only after genuine completed and paid setup evidence');


-- Confirmed C2 forms may not be superseded before issuing a new commercial
-- order: reject the replacement up front rather than trapping both forms.
do $test$
declare f c2_legal_proof_fixture%rowtype; v_message text;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.issue_sellertray_commercial_order_form_admin(
   f.tenant_id,(f.order_result->>'commercialOrderId')::uuid,null,
   f.template_id,'c2-replace-confirmed-'||substr(f.tenant_id::text,1,8),
   f.form_id,'Attempt to replace an already confirmed C2 Order Form',f.admin_id);
 exception when sqlstate '23514' then
  get stacked diagnostics v_message=message_text;
  if position('confirmed forms cannot be replaced directly' in v_message)>0 then
   update c2_legal_proof_fixture set confirmed_supersession_denied=true;
  end if;
 end;
end $test$;

select extensions.ok(
 (select confirmed_supersession_denied from c2_legal_proof_fixture),
 'Already-confirmed C2 Form cannot be superseded into an unusable replacement');
select extensions.ok(
 (select not exists(
   select 1 from public.sellertray_commercial_order_forms replacement
   where replacement.tenant_id=f.tenant_id
     and replacement.supersedes_order_form_id=f.form_id
 ) from c2_legal_proof_fixture f),
 'Rejected supersession leaves the existing confirmed Form current');

-- Backdate this synthetic template because order creation uses transaction
-- time and the production editor deliberately publishes at wall clock time.
insert into public.sellertray_installment_schedule_templates(
 template_code,version,display_name,provisional_entitlement_months,qualifying_settlement_sequence,
 effective_from,created_by_user_id,change_reason)
 select 'custom_c2_payment_proof',1,'Three flexible payments',4,2,now()-interval '2 days',
 admin_id,'Exercise non-preset payment qualification' from c2_legal_proof_fixture;
insert into public.sellertray_installment_schedule_template_lines(template_id,sequence_no,percentage,due_offset_days)
 select t.id,l.seq,l.pct,l.due from public.sellertray_installment_schedule_templates t
 cross join (values(1,40,0),(2,30,14),(3,30,28)) l(seq,pct,due)
 where t.template_code='custom_c2_payment_proof';
select public.publish_sellertray_installment_policy_v2_admin(
 'tenant',f.tenant_id,null,null,'yearly',true,
 (select id from public.sellertray_installment_schedule_templates where template_code='full_payment_100' and version=1),
 array[(select id from public.sellertray_installment_schedule_templates where template_code='custom_c2_payment_proof')],
 now()-interval '1 day',null,'Test custom Branch schedule qualification',f.admin_id,gen_random_uuid()
) from c2_legal_proof_fixture f;

-- A separate unconfirmed C2 order deliberately selects a policy-approved
-- 40/30/30 version. ProcessEdge subsequently removes that alternative.
update c2_legal_proof_fixture f set policy_order_result=
 public.create_sellertray_c2_branch_commercial_order(
   f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object(
    'branchId',f.branch_id,'planProfileVersionId',f.plan_version_id,
    'billingCycle','yearly','setupRequired',false,
    'installmentTemplateId',(select id from public.sellertray_installment_schedule_templates
       where template_code='custom_c2_payment_proof' and version=1))),
   'c2-revoked-schedule-'||substr(f.tenant_id::text,1,8),
   gen_random_uuid(),'system',f.admin_id);

update c2_legal_proof_fixture f set policy_form_id=
 public.issue_sellertray_commercial_order_form_admin(
  f.tenant_id,(f.policy_order_result->>'commercialOrderId')::uuid,null,
  f.template_id,'c2-revoked-form-'||substr(f.tenant_id::text,1,8),
  null,'Order Form before configured installment withdrawal',f.admin_id);

update c2_legal_proof_fixture f set policy_package_id=
 public.create_sellertray_agreement_package(f.tenant_id,f.policy_form_id,f.later_master_id);

select public.accept_sellertray_master_agreement(
 f.tenant_id,f.later_master_id,'Business Owner',
 jsonb_build_object('authority_confirmed',true,'channel','merchant_web'),
 gen_random_uuid(),f.owner_id
) from c2_legal_proof_fixture f;

select extensions.is(
 (select (public.get_sellertray_installment_contract_checkout_policy(
  f.tenant_id,(f.policy_order_result->'subjects'->0->>'installmentObligationId')::uuid,now()
 )->>'draftEligible')::boolean from c2_legal_proof_fixture f),
 true,
 'A 40/30/30 purchase is eligible while its alternative policy is published');

select public.publish_sellertray_installment_policy_v2_admin(
 'commercial_order',f.tenant_id,(f.policy_order_result->>'commercialOrderId')::uuid,
 null,'yearly',false,
 (select t.id from public.sellertray_installment_schedule_templates t
  where t.template_code='full_payment_100' and t.version=1),
 '{}'::uuid[],now()-interval '15 seconds',null,
 'Withdraw optional schedule before first legal confirmation',
 f.admin_id,gen_random_uuid()
) from c2_legal_proof_fixture f;

select extensions.is(
 (select (public.get_sellertray_installment_contract_checkout_policy(
  f.tenant_id,(f.policy_order_result->'subjects'->0->>'installmentObligationId')::uuid,now()
 )->>'draftEligible')::boolean from c2_legal_proof_fixture f),
 false,
 'A policy change withdraws the unconfirmed 40/30/30 schedule');

do $test$
declare f c2_legal_proof_fixture%rowtype; v_message text;
begin
 select * into strict f from c2_legal_proof_fixture;
 begin
  perform public.confirm_sellertray_agreement_package(
   f.tenant_id,f.policy_form_id,'Business Owner',
   jsonb_build_object('authority_confirmed',true),gen_random_uuid(),f.owner_id);
 exception when sqlstate '23514' then
  get stacked diagnostics v_message=message_text;
  if position('no longer available' in v_message)>0 then
   update c2_legal_proof_fixture set policy_direct_denied=true;
  end if;
 end;
 begin
  perform public.confirm_sellertray_agreement_package_reviewed(
   f.tenant_id,f.policy_form_id,f.policy_package_id,
   (select p.package_fingerprint from public.sellertray_agreement_packages p
    where p.id=f.policy_package_id),
   'Business Owner',jsonb_build_object('authority_confirmed',true),
   gen_random_uuid(),f.owner_id);
 exception when sqlstate '23514' then
  get stacked diagnostics v_message=message_text;
  if position('no longer available' in v_message)>0 then
   update c2_legal_proof_fixture set policy_reviewed_denied=true;
  end if;
 end;
end $test$;

select extensions.ok(
 (select policy_direct_denied from c2_legal_proof_fixture),
 'Direct first confirmation rejects the withdrawn installment alternative');
select extensions.ok(
 (select policy_reviewed_denied from c2_legal_proof_fixture),
 'Reviewed first confirmation rejects the withdrawn installment alternative');
select extensions.is(
 (select count(*)::integer from public.sellertray_order_form_confirmations c
  join c2_legal_proof_fixture f on c.order_form_id=f.policy_form_id),
 0,
 'Rejected confirmations do not create any commercial confirmation evidence');


-- An unconfirmed replacement remains valid, unlike a replacement of a
-- confirmed native term. Reauthorise the same selected schedule version
-- through a new immutable policy version and confirm the replacement.
select public.publish_sellertray_installment_policy_v2_admin(
 'commercial_order',f.tenant_id,(f.policy_order_result->>'commercialOrderId')::uuid,
 null,'yearly',true,
 (select t.id from public.sellertray_installment_schedule_templates t
  where t.template_code='full_payment_100' and t.version=1),
 array[(select t.id from public.sellertray_installment_schedule_templates t
  where t.template_code='custom_c2_payment_proof' and t.version=1)],
 now()-interval '10 seconds',null,
 'Reauthorise scheduled alternative to confirm reviewed replacement',
 f.admin_id,gen_random_uuid()
) from c2_legal_proof_fixture f;

update c2_legal_proof_fixture f set policy_replacement_form_id=
 public.issue_sellertray_commercial_order_form_admin(
  f.tenant_id,(f.policy_order_result->>'commercialOrderId')::uuid,null,
  f.template_id,'c2-valid-replacement-'||substr(f.tenant_id::text,1,8),
  f.policy_form_id,'Replace still-unconfirmed C2 Order Form',f.admin_id);

select extensions.ok(
 (select exists(
   select 1 from public.sellertray_commercial_order_forms replacement
   where replacement.tenant_id=f.tenant_id
     and replacement.id=f.policy_replacement_form_id
     and replacement.supersedes_order_form_id=f.policy_form_id
 ) from c2_legal_proof_fixture f),
 'An unconfirmed C2 Order Form can be replaced while preserving its history');

update c2_legal_proof_fixture f set policy_replacement_package_id=
 public.create_sellertray_agreement_package(
  f.tenant_id,f.policy_replacement_form_id,f.later_master_id);

update c2_legal_proof_fixture f set policy_confirmation_result=
 public.confirm_sellertray_agreement_package_reviewed(
  f.tenant_id,f.policy_replacement_form_id,f.policy_replacement_package_id,
  (select p.package_fingerprint from public.sellertray_agreement_packages p
   where p.id=f.policy_replacement_package_id),
  'Business Owner',jsonb_build_object('authority_confirmed',true),
  gen_random_uuid(),f.owner_id);

select extensions.is(
 (select jsonb_array_length(policy_confirmation_result->'branchSubscriptions')
  from c2_legal_proof_fixture),1,
 'A reauthorised alternative registers one pending term from the replacement Form');

select extensions.is(
 (select s.lifecycle_status
  from public.sellertray_branch_subscriptions s
  join c2_legal_proof_fixture f
    on s.tenant_id=f.tenant_id and s.order_form_id=f.policy_replacement_form_id),
 'pending',
 'Restored policy and confirmed replacement never activate a Branch without reconciliation');

-- A later policy withdrawal cannot alter a confirmed legal/payment schedule.
select public.publish_sellertray_installment_policy_v2_admin(
 'commercial_order',f.tenant_id,(f.policy_order_result->>'commercialOrderId')::uuid,
 null,'yearly',false,
 (select t.id from public.sellertray_installment_schedule_templates t
  where t.template_code='full_payment_100' and t.version=1),
 '{}'::uuid[],now()-interval '1 second',null,
 'Post confirmation alternative withdrawal preserves prior legal commitment',
 f.admin_id,gen_random_uuid()
) from c2_legal_proof_fixture f;

select extensions.is(
 (select (public.get_sellertray_installment_contract_checkout_policy(
  f.tenant_id,(f.policy_order_result->'subjects'->0->>'installmentObligationId')::uuid,now()
 )->>'checkoutEligible')::boolean from c2_legal_proof_fixture f),
 true,
 'Post-confirmation policy changes do not revoke the earlier confirmed schedule');

select extensions.is(
 (select (public.confirm_sellertray_agreement_package_reviewed(
  f.tenant_id,f.policy_replacement_form_id,f.policy_replacement_package_id,
  (select p.package_fingerprint from public.sellertray_agreement_packages p
   where p.id=f.policy_replacement_package_id),
  'Business Owner',jsonb_build_object('authority_confirmed',true),
  c.command_id,f.owner_id)->>'orderFormConfirmationId')::uuid
  from c2_legal_proof_fixture f
  join public.sellertray_order_form_confirmations c
    on c.order_form_id=f.policy_replacement_form_id),
 (select (policy_confirmation_result->>'orderFormConfirmationId')::uuid
  from c2_legal_proof_fixture),
 'Confirmed Order Form remains idempotently replayable after installment withdrawal');


-- A reviewed C2 Form resolves a legible Branch identity and immutable
-- installment schedule without relying on mutable Branch settings at PDF time.
select extensions.is(
 (select oform.commercial_snapshot->'branch_commitments'->0->>'branch_name'
  from public.sellertray_commercial_order_forms oform
  join c2_legal_proof_fixture f on f.form_id=oform.id),
 (select b.name
  from public.branches b
  join c2_legal_proof_fixture f on b.tenant_id=f.tenant_id and b.id=f.branch_id),
 'Frozen C2 Order Form snapshot includes its merchant-facing Branch name');

select extensions.ok(
 (select jsonb_array_length(oform.commercial_snapshot->'branch_commitments'->0->'settlement'->'schedule')>0
  from public.sellertray_commercial_order_forms oform
  join c2_legal_proof_fixture f on f.form_id=oform.id),
 'Frozen Branch settlement schedule includes installments for reviewed PDF display');

-- The older Paystack selection must NEVER be used after a newer manual method.
-- Test only governed method-selection and reservation commands; no Paystack
-- external request is made and the test transaction rolls back.
insert into public.sellertray_commercial_payment_method_versions(
 payment_method_id,version,display_name,method_type,confirmation_mode,
 provider_code,configuration,effective_from,change_reason,created_by_user_id,command_id
)
select m.id,coalesce((select max(v.version)+1
 from public.sellertray_commercial_payment_method_versions v
 where v.payment_method_id=m.id),1),
 'C2 Branch Paystack test method','paystack','automatic',
 'paystack','{}'::jsonb,now()-interval '1 day',
 'C2 latest payment selection checkout regression',f.admin_id,gen_random_uuid()
from public.sellertray_commercial_payment_methods m
cross join c2_legal_proof_fixture f
where m.code='paystack';

do $test$
declare
 f c2_legal_proof_fixture%rowtype;
 v_paystack uuid;
 v_manual uuid;
 v_obligation uuid;
 v_next uuid;
 v_result jsonb;
 v_error text;
begin
 select * into strict f from c2_legal_proof_fixture;
 v_obligation:=(f.order_result->'subjects'->0->>'installmentObligationId')::uuid;
 select v.id into strict v_paystack
 from public.sellertray_commercial_payment_method_versions v
 join public.sellertray_commercial_payment_methods m on m.id=v.payment_method_id
 where m.code='paystack' and v.created_by_user_id=f.admin_id
 order by v.created_at desc,v.id desc limit 1;
 select v.id into strict v_manual
 from public.sellertray_commercial_payment_method_versions v
 join public.sellertray_commercial_payment_methods m on m.id=v.payment_method_id
 where m.code='bank_transfer' and v.created_by_user_id=f.admin_id
 order by v.created_at desc,v.id desc limit 1;

 perform public.select_sellertray_commercial_payment_method(
  f.tenant_id,v_obligation,v_paystack,gen_random_uuid(),f.owner_id);
 perform public.select_sellertray_commercial_payment_method(
  f.tenant_id,v_obligation,v_manual,gen_random_uuid(),f.owner_id);
 v_next:=(public.get_sellertray_commercial_obligation_settlement_state(
  f.tenant_id,v_obligation)->>'nextInstallmentScheduleId')::uuid;

 begin
  perform public.reserve_sellertray_installment_checkout(
   f.tenant_id,v_next,gen_random_uuid(),f.owner_id,
   'c2-checkout-test@example.com');
 exception when sqlstate '23514' then
  get stacked diagnostics v_error=message_text;
  if position('Select the available Paystack' in v_error)>0 then
   update c2_legal_proof_fixture set latest_manual_denied=true;
  end if;
 end;

 -- Selecting Paystack once more makes it the actual latest choice.
 perform public.select_sellertray_commercial_payment_method(
  f.tenant_id,v_obligation,v_paystack,gen_random_uuid(),f.owner_id);
 v_result:=public.reserve_sellertray_installment_checkout(
  f.tenant_id,v_next,gen_random_uuid(),f.owner_id,'c2-checkout-test@example.com');
 update c2_legal_proof_fixture set
  paystack_checkout_id=(v_result->>'sessionId')::uuid,
  paystack_checkout_method_id=(v_result->>'commercialPaymentMethodVersionId')::uuid;
end $test$;

select extensions.ok(
 (select latest_manual_denied from c2_legal_proof_fixture),
 'Checkout denies Paystack when a newer bank-transfer selection supersedes it');
select extensions.is(
 (select paystack_checkout_method_id from c2_legal_proof_fixture),
 (select v.id
  from public.sellertray_commercial_payment_method_versions v
  join public.sellertray_commercial_payment_methods m on m.id=v.payment_method_id
  join c2_legal_proof_fixture f on f.admin_id=v.created_by_user_id
  where m.code='paystack' order by v.created_at desc,v.id desc limit 1),
 'New checkout binds the latest selected Paystack payment-method version');
select extensions.is(
 (select s.status from public.billing_checkout_sessions s
  join c2_legal_proof_fixture f on f.paystack_checkout_id=s.id),
 'preparing',
 'Payment-method validation only creates a preparing checkout and no financial confirmation');

select extensions.throws_ok($sql$
  select public.reconcile_sellertray_installment_entitlement(
    tenant_id,(order_result->'subjects'->0->>'installmentObligationId')::uuid)
  from c2_legal_proof_fixture
$sql$,'23514','Branch settlement requires independent Branch entitlement reconciliation',
 'A native Branch obligation cannot reach legacy Business entitlement reconciliation');
select extensions.ok((select f.legacy_before is not distinct from (select to_jsonb(t) from public.tenant_subscriptions t
  where t.tenant_id=f.tenant_id) from c2_legal_proof_fixture f),
 'Denied Branch reconciliation preserves the Business subscription');

select extensions.ok(not has_function_privilege('authenticated','public.inspect_sellertray_branch_settlement_internal(uuid,uuid)','execute')
 and not has_function_privilege('anon','public.inspect_sellertray_branch_settlement_internal(uuid,uuid)','execute'),
 'Branch settlement inspection is not client callable');
select extensions.throws_ok($sql$
 select public.inspect_sellertray_branch_settlement_internal(other_tenant_id,
   (order_result->'subjects'->0->>'installmentObligationId')::uuid) from c2_legal_proof_fixture
$sql$,'42501','Branch obligation not found','Cross-Business settlement is denied');
select extensions.ok((select public.inspect_sellertray_branch_settlement_internal(tenant_id,
 (order_result->'subjects'->0->>'installmentObligationId')::uuid) @>
 jsonb_build_object('branchId',branch_id,'confirmedAmount',5000,'subscriptionStatus','pending',
 'runtimeCutoverActive',false) from c2_legal_proof_fixture),
 'Direct setup payment is visible on the exact pending Branch without activating it');

select public.begin_sellertray_installment_checkout_initialization(paystack_checkout_id)
 from c2_legal_proof_fixture;
select public.complete_sellertray_installment_checkout_initialization(s.id,s.reference,'https://checkout.example/c2-branch')
 from public.billing_checkout_sessions s join c2_legal_proof_fixture f on f.paystack_checkout_id=s.id;
create temp table c2_confirmed as
 select s.id,s.amount,s.installment_obligation_id,public.confirm_sellertray_installment_payment_from_checkout(
 s.id,s.reference,'paystack-c2-synthetic',s.amount,s.currency,now(),repeat('b',64)) payment_id
 from public.billing_checkout_sessions s join c2_legal_proof_fixture f on f.paystack_checkout_id=s.id;
select extensions.ok((select public.confirm_sellertray_installment_payment_from_checkout(
 s.id,s.reference,'paystack-c2-synthetic',s.amount,s.currency,now(),repeat('b',64))=c.payment_id
 from public.billing_checkout_sessions s join c2_confirmed c on c.id=s.id),
 'Exact gateway retry reuses the Branch confirmation');
select extensions.ok((select public.inspect_sellertray_branch_settlement_internal(f.tenant_id,c.installment_obligation_id)
 @> jsonb_build_object('branchId',f.branch_id,'confirmedAmount',5000+c.amount,
 'subscriptionStatus','pending','runtimeCutoverActive',false)
 from c2_legal_proof_fixture f join c2_confirmed c on c.id=f.paystack_checkout_id),
 'Direct and gateway evidence reconcile exactly once to the pending Branch');
select extensions.ok((select f.legacy_before is not distinct from
 (select to_jsonb(t) from public.tenant_subscriptions t where t.tenant_id=f.tenant_id)
 from c2_legal_proof_fixture f),'Gateway and direct payment leave legacy Business authority intact');

select extensions.ok((select exists(
  select 1 from jsonb_array_elements(d->'gatewayPayments') j
  where j->>'id'=c.payment_id::text and j->>'branchId'=f.branch_id::text
    and j->>'installmentObligationId'=c.installment_obligation_id::text
    and (j->>'amount')::numeric=c.amount
  ) from c2_legal_proof_fixture f join c2_confirmed c on c.id=f.paystack_checkout_id
  cross join lateral (select public.get_sellertray_commercial_settlement_detail_internal(
    f.tenant_id,(select commercial_order_id from public.sellertray_commercial_installment_obligations
      where id=c.installment_obligation_id and tenant_id=f.tenant_id)) d) q),
  'Gateway payment history retains the exact paid Branch and obligation identity');

-- The worker remains owner-only while C2 is a candidate.
select extensions.ok(not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.reconcile_paid_branch_internal(uuid,uuid)','EXECUTE')),
 'No runtime client may activate a paid Branch through the candidate');
create temp table earned as
 select f.tenant_id,f.other_tenant_id,f.admin_id,f.branch_id,
 (f.policy_order_result->'subjects'->0->>'installmentObligationId')::uuid obligation,
 (f.order_result->'subjects'->0->>'installmentObligationId')::uuid original,
 (select v.id from public.sellertray_commercial_payment_method_versions v
  join public.sellertray_commercial_payment_methods m on m.id=v.payment_method_id
  where m.code='bank_transfer' and v.created_by_user_id=f.admin_id
  order by v.created_at desc,v.id desc limit 1) method
 from c2_legal_proof_fixture f;
select extensions.throws_ok($test$
 select sellertray_private.reconcile_paid_branch_internal(other_tenant_id,obligation) from earned
$test$,'42501','Branch obligation not found','Another Business cannot release the term');
select extensions.is((select sellertray_private.reconcile_paid_branch_internal(tenant_id,original)->>'outcome' from earned),
 'setup_required','Bare readiness without completed appointment evidence cannot release a paid Branch');
select extensions.is((select sellertray_private.reconcile_paid_branch_internal(tenant_id,obligation)->>'outcome' from earned),
 'payment_required','Unpaid signed Branch term stays pending');
select public.select_sellertray_commercial_payment_method(tenant_id,obligation,method,gen_random_uuid(),admin_id) from earned;
-- Use a nested rollback to exercise the alternative pay-in-full path with
-- exactly the same signed commitment, without changing its installment test.
set constraints public.c2_after_branch_readiness, public.c2_after_direct_confirmation, public.c2_after_gateway_confirmation immediate;
select extensions.ok((select count(distinct source_kind)=3 and bool_and(outcome='setup_required' and failure_code is null)
 from sellertray_private.branch_settlement_receipts r join earned e on e.original=r.obligation_id),
 'Gateway, direct and readiness events all recheck completed setup on the original Branch');
select extensions.ok(not has_function_privilege('service_role','sellertray_private.on_branch_settlement_fact()','EXECUTE')
 and not has_table_privilege('authenticated','sellertray_private.branch_settlement_receipts','SELECT'),
 'Clients cannot call the trigger or read private processing receipts');
set constraints public.c2_after_direct_confirmation deferred;
-- Rollback-only fault injection at the final entitlement write. Payment and
-- the processing receipt survive, then the existing scoped command repairs it.
create function pg_temp.c2_block_activation() returns trigger language plpgsql as $retry$
begin
 if new.lifecycle_status='active' and current_setting('test.c2_block',true)=new.id::text then
   raise exception 'Synthetic unavailable activation writer' using errcode='ZX902';
 end if;
 return new;
end;
$retry$;
create trigger c2_test_writer before update on public.sellertray_branch_subscriptions
 for each row execute function pg_temp.c2_block_activation();
create function pg_temp.c2_retry_proof() returns boolean language plpgsql as $retry$
declare
 f earned%rowtype;
 term uuid;
 seen boolean;
 result jsonb;
begin
 select * into strict f from earned;
 select id into strict term from public.sellertray_branch_subscriptions where installment_obligation_id=f.obligation;
 begin
   perform set_config('test.c2_block',term::text,true);
   perform public.record_sellertray_c2_direct_payment_confirmation(f.tenant_id,f.obligation,f.method,
     'retry-'||left(f.tenant_id::text,8),10000,now(),'Synthetic retry settlement','{}',gen_random_uuid(),f.admin_id);
   set constraints public.c2_after_direct_confirmation immediate;
   select s.lifecycle_status='pending' and s.settlement_qualified_at is null and exists(
     select from sellertray_private.branch_settlement_receipts r where r.obligation_id=f.obligation
       and r.outcome='review_required' and r.failure_code='ZX902')
   into strict seen from public.sellertray_branch_subscriptions s where s.id=term;
   result:=public.platform_admin_retry_setup_activation(f.admin_id,f.tenant_id,f.obligation,'Writer remains unavailable');
   seen:=seen and result @> '{"retryRequired":true,"outcome":"review_required","failureCode":"ZX902"}';
   perform set_config('test.c2_block','',true);
   result:=public.platform_admin_retry_setup_activation(f.admin_id,f.tenant_id,f.obligation,'Retry repaired activation');
   seen:=seen and result @> '{"retryRequired":false,"outcome":"transitioned","subscriptionStatus":"active"}';
   result:=public.platform_admin_retry_setup_activation(f.admin_id,f.tenant_id,f.obligation,'Repeat repaired activation');
   seen:=seen and result @> '{"retryRequired":false,"outcome":"unchanged"}'
     and (select count(*)=1 from public.sellertray_commercial_direct_payment_confirmations where installment_obligation_id=f.obligation)
     and (select count(*)=1 from public.sellertray_branch_subscription_events where branch_subscription_id=term and event_type='activated')
     and (select count(*)=3 from public.platform_admin_audit where tenant_id=f.tenant_id
       and actor_user_id=f.admin_id and action='setup_activation_reconciliation_retry' and detail->>'obligationId'=f.obligation::text);
   raise exception 'Rollback synthetic recovery' using errcode='ZX903';
 exception when sqlstate 'ZX903' then return seen;
 end;
end;
$retry$;
select extensions.ok(pg_temp.c2_retry_proof(),'Failed activation preserves payment and retries audit three attempts with exactly one activation');
select extensions.is((select public.platform_admin_retry_setup_activation(admin_id,tenant_id,original,'Check incomplete setup')->>'outcome' from earned),
 'setup_required','Recovery cannot substitute for completed appointment evidence');
select extensions.throws_ok($q$select public.platform_admin_retry_setup_activation(f.owner_id,e.tenant_id,e.obligation,'Merchant recovery attempt')
 from earned e cross join c2_legal_proof_fixture f$q$,'42501',null,'Merchant cannot retry native activation');
select extensions.throws_ok($q$select public.platform_admin_retry_setup_activation(admin_id,other_tenant_id,obligation,'Wrong Business retry') from earned$q$,
 '42501',null,'Recovery rejects an obligation belonging to another Business');
create function pg_temp.upfront_branch_proof() returns boolean language plpgsql as $test$
declare f earned%rowtype; seen boolean:=false;
begin
 select * into strict f from earned;
 begin
   perform public.record_sellertray_c2_direct_payment_confirmation(
     f.tenant_id,f.obligation,f.method,'upfront-'||left(f.tenant_id::text,8),10000,now(),
     'Synthetic upfront settlement','{}',gen_random_uuid(),f.admin_id);
   set constraints public.c2_after_direct_confirmation immediate;
   select s.lifecycle_status='active' and s.settlement_qualified_at=s.fully_settled_at
     and s.activated_at=s.fully_settled_at and s.entitlement_period_end=s.activated_at+interval '1 year'
     and not exists(select 1 from public.sellertray_branch_subscription_events ev
       where ev.branch_subscription_id=s.id and ev.event_type='provisional_activated')
   into strict seen from public.sellertray_branch_subscriptions s where s.installment_obligation_id=f.obligation;
   raise exception 'rollback alternative payment path' using errcode='ZX901';
 exception when sqlstate 'ZX901' then return seen;
 end;
end;
$test$;
select extensions.ok(pg_temp.upfront_branch_proof(),
 'Upfront full settlement grants one annual candidate term without a provisional event');
select public.record_sellertray_c2_direct_payment_confirmation(tenant_id,obligation,method,
 'earned-1-'||left(tenant_id::text,8),6999,now(),'Synthetic governed installment payment',
 '{"fixture":"branch-reconciliation"}'::jsonb,gen_random_uuid(),admin_id) from earned;
set constraints public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_direct_confirmation deferred;
select extensions.is((select s.lifecycle_status from public.sellertray_branch_subscriptions s join earned e
 on s.tenant_id=e.tenant_id and s.installment_obligation_id=e.obligation),
 'pending','Confirmed total 6999 yields pending under signed 40/30/30 terms');
select public.record_sellertray_c2_direct_payment_confirmation(tenant_id,obligation,method,
 'earned-2-'||left(tenant_id::text,8),1,now(),'Synthetic governed installment payment',
 '{"fixture":"branch-reconciliation"}'::jsonb,gen_random_uuid(),admin_id) from earned;
set constraints public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_direct_confirmation deferred;
select extensions.is((select s.lifecycle_status from public.sellertray_branch_subscriptions s join earned e
 on s.tenant_id=e.tenant_id and s.installment_obligation_id=e.obligation),
 'provisional','Confirmed total 7000 yields provisional under signed 40/30/30 terms');
select extensions.ok((select s.entitlement_period_end=s.activated_at+interval '4 months'
 and s.expected_full_term_end=s.activated_at+interval '1 year' and s.fully_settled_at is null
 and s.settlement_qualified_at is not null from public.sellertray_branch_subscriptions s
 join earned e on s.installment_obligation_id=e.obligation),
 'Provisional duration comes from the signed template even after policy withdrawal');
select extensions.is((select sellertray_private.reconcile_paid_branch_internal(tenant_id,obligation)->>'outcome' from earned),
 'unchanged','Provisional retry cannot extend the period');
select extensions.throws_ok($sql$
 select public.transition_sellertray_branch_subscription(s.tenant_id,s.id,'active',statement_timestamp(),
   s.expected_full_term_end,s.expected_full_term_end,gen_random_uuid(),'Unpaid upgrade regression','system',null)
 from public.sellertray_branch_subscriptions s join earned e on e.obligation=s.installment_obligation_id
$sql$,'23514','Full Branch activation requires full settlement evidence',
 'Generic transition cannot promote an unpaid provisional term');
select extensions.ok((select s.lifecycle_status='provisional' and s.fully_settled_at is null
 and public.sellertray_branch_subscription_effective_status(s.id,s.entitlement_period_end)='expired'
 from public.sellertray_branch_subscriptions s join earned e on e.obligation=s.installment_obligation_id),
 'Denied upgrade preserves expiry at the exact unpaid boundary');
select public.record_sellertray_c2_direct_payment_confirmation(tenant_id,obligation,method,
 'earned-3-'||left(tenant_id::text,8),3000,now(),'Synthetic governed installment payment',
 '{"fixture":"branch-reconciliation"}'::jsonb,gen_random_uuid(),admin_id) from earned;
set constraints public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_direct_confirmation deferred;
select extensions.is((select s.lifecycle_status from public.sellertray_branch_subscriptions s join earned e
 on s.tenant_id=e.tenant_id and s.installment_obligation_id=e.obligation),
 'active','Confirmed total 10000 yields active under signed 40/30/30 terms');
select extensions.is((select sellertray_private.reconcile_paid_branch_internal(tenant_id,obligation)->>'outcome' from earned),
 'unchanged','Full payment replay is a no-op');
select extensions.ok((select s.entitlement_period_end=s.activated_at+interval '1 year'
 and s.expected_full_term_end=s.entitlement_period_end and s.fully_settled_at>=s.settlement_qualified_at
 and s.activated_at=s.settlement_qualified_at from public.sellertray_branch_subscriptions s
 join earned e on s.installment_obligation_id=e.obligation),
 'Full settlement preserves the original anniversary and qualification evidence');
select extensions.ok((select count(*)=2 and count(distinct ev.event_type)=2
 from public.sellertray_branch_subscription_events ev join public.sellertray_branch_subscriptions s
 on s.id=ev.branch_subscription_id join earned e on e.obligation=s.installment_obligation_id
 where ev.event_type in ('provisional_activated','activated') and ev.actor_kind='system'),
 'Exactly one provisional and one final event survive retries');
select extensions.ok((select s.lifecycle_status='pending' and s.activated_at is null
 from public.sellertray_branch_subscriptions s join earned e on e.original=s.installment_obligation_id),
 'A different commitment in the same Branch is untouched');
select extensions.ok((select f.legacy_before is not distinct from
 (select to_jsonb(t) from public.tenant_subscriptions t where t.tenant_id=f.tenant_id)
 from c2_legal_proof_fixture f),'Candidate reconciliation preserves compatibility access');

select extensions.ok((select count(*)=3 and count(*) filter(where outcome='transitioned')=2
 and count(*) filter(where outcome='payment_required')=1 and bool_and(failure_code is null)
 from sellertray_private.branch_settlement_receipts r join earned e on e.obligation=r.obligation_id),
 'Each direct payment produces one receipt and only two transitions');
-- One signed order, two independent setup and payment histories.
create temp table expansion as
 select f.tenant_id,gen_random_uuid() a,gen_random_uuid() b,
 null::uuid purchase,null::uuid form_id,null::uuid package_id,
 null::jsonb a_before,null::jsonb b_before,
 (select count(*) from public.sellertray_master_agreement_acceptances where tenant_id=f.tenant_id) accepted
 from c2_legal_proof_fixture f;
insert into public.branches(id,tenant_id,code,name,is_default,is_active)
 select a,tenant_id,'EXP1','Expansion One',false,true from expansion union all
 select b,tenant_id,'EXP2','Expansion Two',false,true from expansion;

update expansion x set purchase=(public.create_sellertray_c2_branch_commercial_order(
 f.tenant_id,'NGN',jsonb_build_array(
 jsonb_build_object('branchId',x.a,'planProfileVersionId',f.plan_version_id,'billingCycle','yearly','setupRequired',true),
 jsonb_build_object('branchId',x.b,'planProfileVersionId',f.plan_version_id,'billingCycle','yearly','setupRequired',true,
 'installmentTemplateId',(select id from public.sellertray_installment_schedule_templates where template_code='custom_c2_payment_proof'))),
 'expansion-'||left(x.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id)->>'commercialOrderId')::uuid
 from c2_legal_proof_fixture f;
select extensions.ok(
 (select count(*)=1 and bool_and(p.subject_id=x.purchase and p.installment_obligation_id is null
    and p.status='pending' and p.attempt_count=0)
  from public.sellertray_agreement_package_processing p
  where p.tenant_id=x.tenant_id and p.commercial_order_id=x.purchase)
 and (select count(*)=2 from public.sellertray_branch_commercial_order_subjects b
  where b.tenant_id=x.tenant_id and b.commercial_order_id=x.purchase),
 'Multi-Branch purchase registers one complete legal subject, not one per schedule or Branch')
from expansion x;

update expansion x set form_id=public.issue_sellertray_commercial_order_form_admin(
 x.tenant_id,x.purchase,null,f.template_id,'expansion-form-'||left(x.tenant_id::text,8),null,
 'Expansion Branch purchase',f.admin_id) from c2_legal_proof_fixture f;
update expansion x set package_id=public.create_sellertray_agreement_package(x.tenant_id,x.form_id,f.later_master_id)
 from c2_legal_proof_fixture f;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',owner_id::text,true) from c2_legal_proof_fixture;
select public.confirm_sellertray_agreement_package_reviewed(x.tenant_id,x.form_id,x.package_id,
 (select package_fingerprint from public.sellertray_agreement_packages where id=x.package_id),
 'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id)
 from expansion x cross join c2_legal_proof_fixture f;
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claim.sub','',true);
create temp view expansion_terms as
 select s.* from public.sellertray_branch_subscriptions s join expansion x
 on x.purchase=s.commercial_order_id and s.tenant_id=x.tenant_id;
select extensions.ok((select count(*)=2 and count(distinct installment_obligation_id)=2
 and bool_and(lifecycle_status='pending') from expansion_terms),
 'One confirmation creates two pending terms with separate obligations');
select extensions.ok((select accepted=(select count(*) from public.sellertray_master_agreement_acceptances where tenant_id=x.tenant_id)
 from expansion x),'Expansion reuses the unchanged Master Agreement');
select public.select_sellertray_commercial_payment_method(s.tenant_id,s.installment_obligation_id,e.method,gen_random_uuid(),e.admin_id)
 from expansion_terms s cross join earned e;

-- The Owner's exact payment-method command is a selection only. The existing
-- expansion fixture already has confirmed Forms and manual selections.
select extensions.ok(
 has_function_privilege('service_role','public.select_sellertray_commercial_payment_method_merchant(uuid,uuid,uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.select_sellertray_commercial_payment_method_merchant(uuid,uuid,uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.select_sellertray_commercial_payment_method_merchant(uuid,uuid,uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.merchant_commercial_payment_options_internal()','EXECUTE'),
 'Merchant commercial method command is service-only and catalogue helper stays private');

select extensions.throws_ok(format(
 'select public.select_sellertray_commercial_payment_method_merchant(%L,%L,%L,%L,%L)',
 f.tenant_id,s.installment_obligation_id,f.paystack_checkout_method_id,gen_random_uuid(),f.outsider_id),
 '42501','Only the Business Owner can select a commercial payment method','Other Business Owner cannot choose a Branch payment method')
from c2_legal_proof_fixture f join expansion x on x.tenant_id=f.tenant_id
join expansion_terms s on s.branch_id=x.a;

create function pg_temp.prove_merchant_method_selection() returns jsonb language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 x expansion%rowtype;
 v_a uuid;
 v_b uuid;
 v_cmd uuid:=gen_random_uuid();
 v_first uuid;
 v_replay uuid;
 v_before jsonb;
 v_after jsonb;
 v_result jsonb;
 v_conflict boolean:=false;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict x from expansion;
 select installment_obligation_id into strict v_a from expansion_terms where branch_id=x.a;
 select installment_obligation_id into strict v_b from expansion_terms where branch_id=x.b;
 begin
   v_before:=public.get_sellertray_commercial_obligation_settlement_state(f.tenant_id,v_b);
   v_first:=public.select_sellertray_commercial_payment_method_merchant(f.tenant_id,v_a,
     f.paystack_checkout_method_id,v_cmd,f.owner_id);
   v_replay:=public.select_sellertray_commercial_payment_method_merchant(f.tenant_id,v_a,
     f.paystack_checkout_method_id,v_cmd,f.owner_id);
   begin
     perform public.select_sellertray_commercial_payment_method_merchant(f.tenant_id,v_b,
       f.paystack_checkout_method_id,v_cmd,f.owner_id);
   exception when unique_violation then v_conflict:=true;
   end;
   v_after:=public.get_sellertray_commercial_obligation_settlement_state(f.tenant_id,v_a);
   v_result:=jsonb_build_object(
     'sameSelection',v_first=v_replay,
     'oneCommand',(select count(*)=1 from public.sellertray_commercial_payment_method_selections
       where tenant_id=f.tenant_id and command_id=v_cmd),
     'conflictDenied',v_conflict,
     'exactBranch',v_after#>>'{paymentMethodSelection,paymentMethodVersionId}'=f.paystack_checkout_method_id::text,
     'otherBranchUnchanged',v_before=public.get_sellertray_commercial_obligation_settlement_state(f.tenant_id,v_b),
     'notPaid',(v_after->>'totalConfirmedPaymentAmount')::numeric=0,
     'noCheckout',not exists(select 1 from public.billing_checkout_sessions
        where tenant_id=f.tenant_id and installment_obligation_id=v_a),
     'noPrivateConfig',not exists(select 1 from jsonb_array_elements(
        sellertray_private.merchant_commercial_payment_options_internal()) m
        where m ? 'configuration' or m ? 'providerCode' or m ? 'changeReason')
   );
   raise exception 'Rollback merchant selection proof' using errcode='ZX911';
 exception when sqlstate 'ZX911' then return v_result;
 end;
end;
$proof$;
select extensions.ok(pg_temp.prove_merchant_method_selection() @>
 '{"sameSelection":true,"oneCommand":true,"conflictDenied":true,"exactBranch":true,"otherBranchUnchanged":true,"notPaid":true,"noCheckout":true,"noPrivateConfig":true}',
 'Owner selection is exact, isolated, replay-safe and creates no payment or checkout');

create function pg_temp.expansion_setup(which_branch uuid,tag text) returns jsonb language plpgsql as $setup$
declare f c2_legal_proof_fixture%rowtype;
begin
 select * into strict f from c2_legal_proof_fixture;
 f.branch_id:=which_branch;
 return pg_temp.complete_c2_setup(f,(select purchase from expansion),gen_random_uuid(),tag);
end;
$setup$;
create function pg_temp.expansion_pay(which_branch uuid,amount_paid numeric,ref text) returns void language sql as $pay$
 select public.record_sellertray_c2_direct_payment_confirmation(s.tenant_id,s.installment_obligation_id,e.method,
 'exp-'||ref||'-'||left(s.tenant_id::text,8),amount_paid,now(),'Expansion payment proof','{}',gen_random_uuid(),e.admin_id)
 from expansion_terms s cross join earned e where s.branch_id=which_branch;
$pay$;

select pg_temp.expansion_setup(a,'A') from expansion;
select pg_temp.expansion_pay(a,15000,'A') from expansion;
set constraints public.c2_after_branch_readiness,public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_branch_readiness,public.c2_after_direct_confirmation deferred;
update expansion x set a_before=to_jsonb(s) from expansion_terms s where s.branch_id=x.a;
select extensions.ok((select a_before->>'lifecycle_status'='active' and s.lifecycle_status='pending'
 and s.setup_readiness_id is null and s.activated_at is null from expansion x join expansion_terms s on s.branch_id=x.b),
 'Full payment and setup for A leave B pending');

-- At the mixed settlement boundary, the read model must not confuse the
-- fully paid Branch with its outstanding sibling, or lose payment attribution.
select extensions.ok((select
  (d#>>'{settlement,totalConfirmedPaymentAmount}')::numeric=15000
  and (d#>>'{settlement,outstandingAmount}')::numeric=15000
  and (d#>>'{purchaseRecovery,collectibleOutstandingAmount}')::numeric=15000
  and jsonb_array_length(d->'branchObligations')=2
  and exists(select 1 from jsonb_array_elements(d->'branchObligations') j
    where j->>'branchId'=x.a::text and j->>'settlementStatus'='settled'
      and (j->>'totalConfirmedPaymentAmount')::numeric=15000
      and (j->>'outstandingAmount')::numeric=0 and j->'nextInstallmentScheduleId'='null'::jsonb)
  and exists(select 1 from jsonb_array_elements(d->'branchObligations') j
    where j->>'branchId'=x.b::text and j->>'settlementStatus'='unsettled'
      and (j->>'totalConfirmedPaymentAmount')::numeric=0
      and (j->>'outstandingAmount')::numeric=15000 and (j->>'nextPayableAmount')::numeric=6000
      and j->'nextInstallmentScheduleId'<>'null'::jsonb)
  and jsonb_array_length(d->'directPayments')=1
  and exists(select 1 from jsonb_array_elements(d->'directPayments') j
    join expansion_terms t on t.branch_id=x.a and t.installment_obligation_id=(j->>'installmentObligationId')::uuid
    where j->>'branchId'=x.a::text and j->>'branchName'='Expansion One' and (j->>'amount')::numeric=15000)
  from expansion x cross join lateral
  (select public.get_sellertray_commercial_settlement_detail_internal(x.tenant_id,x.purchase) d) q),
  'Mixed Branch Billing shows exact outstanding balance and the paid Branch history without borrowing settlement');

select pg_temp.expansion_pay(b,6000,'B1') from expansion;
select pg_temp.expansion_setup(b,'B') from expansion;
set constraints public.c2_after_branch_readiness,public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_branch_readiness,public.c2_after_direct_confirmation deferred;
select extensions.ok((select lifecycle_status='pending' and activated_at is null from expansion_terms where branch_id=(select b from expansion)),
 'B setup and first 40 percent do not qualify under its own signed schedule');
select pg_temp.expansion_pay(b,4500,'B2') from expansion;
set constraints public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_direct_confirmation deferred;
update expansion x set b_before=to_jsonb(s) from expansion_terms s where s.branch_id=x.b;
select extensions.ok((select b_before->>'lifecycle_status'='provisional'
 and (b_before->>'activated_at')::timestamptz>(a_before->>'activated_at')::timestamptz
 and (b_before->>'entitlement_period_end')::timestamptz=(b_before->>'activated_at')::timestamptz+interval '4 months'
 and a_before=to_jsonb(s) from expansion x join expansion_terms s on s.branch_id=x.a),
 'B starts its own provisional window without changing A');
select pg_temp.expansion_pay(b,4500,'B3') from expansion;
set constraints public.c2_after_direct_confirmation immediate;
set constraints public.c2_after_direct_confirmation deferred;
select extensions.ok((select s.lifecycle_status='active' and s.activated_at=(x.b_before->>'activated_at')::timestamptz
 and s.entitlement_period_end=s.activated_at+interval '1 year' and x.a_before=to_jsonb(sa)
 and s.setup_readiness_id<>sa.setup_readiness_id from expansion x join expansion_terms s on s.branch_id=x.b
 join expansion_terms sa on sa.branch_id=x.a),'Final payment preserves B anniversary and A history');
select extensions.ok((select public.sellertray_branch_subscription_effective_status(sa.id,sa.entitlement_period_end)='expired'
 and public.sellertray_branch_subscription_effective_status(sb.id,sa.entitlement_period_end)='active'
 and public.sellertray_branch_subscription_effective_status(sb.id,sb.entitlement_period_end)='expired'
 from expansion x join expansion_terms sa on sa.branch_id=x.a join expansion_terms sb on sb.branch_id=x.b),
 'At the exact A expiry boundary B remains independently active until its own end');
select extensions.ok((select f.legacy_before is not distinct from (select to_jsonb(t) from public.tenant_subscriptions t
 where t.tenant_id=f.tenant_id) from c2_legal_proof_fixture f),'Expansion does not rewrite legacy Business access');

-- Merchant billing must use both server-derived Branch settlement states.
-- At this point both obligations have independently settled.
select extensions.ok((select jsonb_array_length(d->'branchObligations')=2
 and d->>'orderFormState'='confirmed' and d->>'orderFormId'=x.form_id::text
 and d->'installmentObligationId'='null'::jsonb and d->'billingState'='null'::jsonb
 and (select count(distinct obligation.state->>'installmentObligationId')=2
      and bool_and((obligation.state->>'outstandingAmount')::numeric=0)
      from jsonb_array_elements(d->'branchObligations') as obligation(state))
 from expansion x cross join lateral
 (select public.get_sellertray_commercial_settlement_detail_internal(x.tenant_id,x.purchase) d) q),
 'Merchant billing projects the whole-order confirmation and both exact Branch settlements without a legacy billing reader');

-- Only this synthetic transaction's test clock may advance. The worker and
-- canonical writer ship without a caller-controlled clock.
create function pg_temp.c2_recurring_addon_event_clock() returns trigger language plpgsql as $test_clock$
begin
 new.recorded_at:=current_setting('test.c2_recurring_due')::timestamptz;
 return new;
end;
$test_clock$;
create function pg_temp.prove_recurring_addon_renewal(p_recovery boolean default false) returns jsonb language plpgsql as $recurring_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 v_branch uuid:=gen_random_uuid();
 v_definition uuid:=gen_random_uuid();
 v_version uuid:=gen_random_uuid();
 v_price uuid:=gen_random_uuid();
 v_order uuid;
 v_form uuid;
 v_package uuid;
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_successor public.sellertray_branch_subscriptions%rowtype;
 v_method uuid;
 v_offer jsonb;
 v_preview jsonb;
 v_result jsonb;
 v_cmd uuid:=gen_random_uuid();
 v_assignment jsonb;
 v_unpaid boolean;
 v_omission_denied boolean:=false;
 v_due_result jsonb;
 v_fn regprocedure;
 v_body text;
 v_proof jsonb;
 v_recovery_at timestamptz;
 v_no_early boolean;
begin
 select * into strict f from c2_legal_proof_fixture;
 select method into strict v_method from earned;
 begin
   insert into public.branches(id,tenant_id,code,name,is_default,is_active)
     values(v_branch,f.tenant_id,'ADDONEXP','Recurring add-on outlet',false,true);
   insert into public.sellertray_addon_definitions(id,code,default_display_name,status,created_by_user_id)
     values(v_definition,'c2_recurring_renewal','Recurring add-on','active',f.admin_id);
   insert into public.sellertray_addon_versions(id,addon_definition_id,version,status,display_name,description,
     allowed_billing_cycles,effective_from,change_reason,created_by_user_id,published_by_user_id,published_at)
     values(v_version,v_definition,1,'published','Recurring add-on','Recurring add-on proof',array['yearly']::text[],
       now()-interval '1 day','Synthetic add-on proof',f.admin_id,f.admin_id,now());
   insert into public.sellertray_commercial_price_versions(id,price_kind,charge_type_code,addon_version_id,
     billing_cycle,currency,gross_amount,effective_from,status,change_reason,created_by_user_id,approved_by_user_id,approved_at,price_scope)
     values(v_price,'addon','addon',v_version,'yearly','NGN',2500,now()-interval '1 day','published',
       'Synthetic recurring price',f.admin_id,f.admin_id,now(),'standard');
   v_order:=(public.create_sellertray_c2_branch_commercial_order(f.tenant_id,'NGN',jsonb_build_array(
     jsonb_build_object('branchId',v_branch,'planProfileVersionId',f.plan_version_id,'billingCycle','yearly',
       'setupRequired',true,'addonSelections',jsonb_build_array(jsonb_build_object('addonVersionId',v_version,'billingCycle','yearly')))),
     'addon-origin-'||left(f.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id)->>'commercialOrderId')::uuid;
   for step in 1..2 loop
     perform set_config('request.jwt.claim.role','service_role',true);
     perform set_config('request.jwt.claim.sub','',true);
     perform set_config('request.jwt.claims','{"role":"service_role"}',true);
     v_form:=public.issue_sellertray_commercial_order_form_admin(f.tenant_id,v_order,null,f.template_id,
       'addon-form-'||step||'-'||left(f.tenant_id::text,8),null,'Recurring add-on proof',f.admin_id);
     v_package:=public.create_sellertray_agreement_package(f.tenant_id,v_form,f.later_master_id);
     perform set_config('request.jwt.claim.role','authenticated',true);
     perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
     perform set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal2')::text,true);
     perform public.confirm_sellertray_agreement_package_reviewed(f.tenant_id,v_form,v_package,
       (select package_fingerprint from public.sellertray_agreement_packages where id=v_package),
       'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id);
     perform set_config('request.jwt.claim.role','service_role',true);
     perform set_config('request.jwt.claim.sub','',true);
     perform set_config('request.jwt.claims','{"role":"service_role"}',true);
     if step=1 then
       select s.* into strict v_term from public.sellertray_branch_subscriptions s
         where s.tenant_id=f.tenant_id and s.commercial_order_id=v_order;
       f.branch_id:=v_branch;
       perform pg_temp.complete_c2_setup(f,v_order,gen_random_uuid(),'ADD');
       set constraints public.c2_after_branch_readiness immediate;
       v_unpaid:=not exists(select 1 from public.sellertray_branch_subscription_addons a where a.branch_subscription_id=v_term.id);
       perform public.select_sellertray_commercial_payment_method(f.tenant_id,v_term.installment_obligation_id,v_method,gen_random_uuid(),f.admin_id);
       perform public.record_sellertray_c2_direct_payment_confirmation(f.tenant_id,v_term.installment_obligation_id,v_method,
         'addon-origin-payment-'||left(f.tenant_id::text,8),17500,now(),'Synthetic add-on payment','{}',gen_random_uuid(),f.admin_id);
       set constraints public.c2_after_direct_confirmation immediate;
       select s.* into strict v_term from public.sellertray_branch_subscriptions s where s.id=v_term.id;
       select to_jsonb(a) into strict v_assignment from public.sellertray_branch_subscription_addons a
         where a.tenant_id=f.tenant_id and a.branch_subscription_id=v_term.id;
       if p_recovery then
         v_recovery_at:=v_term.entitlement_period_end+interval '2 days';
         perform set_config('test.c2_recurring_due',v_recovery_at::text,true);
         create trigger c2_test_recurring_event_clock before insert on public.sellertray_branch_subscription_events
           for each row execute function pg_temp.c2_recurring_addon_event_clock();
         foreach v_fn in array array[
           'sellertray_private.project_branch_renewal_internal(uuid,uuid,jsonb,boolean)'::regprocedure,
           'sellertray_private.prepare_merchant_branch_commitment_internal(uuid,uuid,jsonb,uuid,uuid,uuid)'::regprocedure,
           'sellertray_private.branch_recurring_renewal_lines_internal(uuid,uuid,timestamptz)'::regprocedure
         ] loop
           v_body:=pg_get_functiondef(v_fn);
           execute replace(v_body,'clock_timestamp()',format('%L::timestamptz',v_recovery_at));
         end loop;
         v_body:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
         execute replace(v_body,'statement_timestamp()',format('%L::timestamptz',v_recovery_at));
       end if;
       v_preview:=public.get_sellertray_branch_purchase_preview_service(f.tenant_id,v_branch,f.owner_id);
       select a into strict v_offer from jsonb_array_elements(v_preview->'renewal'->'options') a where a->>'isDefault'='true';
       begin
         perform sellertray_private.create_merchant_branch_renewal_internal(f.tenant_id,v_branch,v_term.id,
           v_offer-'addonLines',gen_random_uuid(),f.owner_id);
       exception when check_violation then v_omission_denied:=true;
       end;
       v_result:=sellertray_private.create_merchant_branch_renewal_internal(f.tenant_id,v_branch,v_term.id,v_offer,v_cmd,f.owner_id);
       v_order:=(v_result->>'commercialOrderId')::uuid;
     else
       select s.* into strict v_successor from public.sellertray_branch_subscriptions s
         where s.tenant_id=f.tenant_id and s.commercial_order_id=v_order;
       v_no_early:=not exists(select 1 from public.sellertray_branch_subscription_addons a where a.branch_subscription_id=v_successor.id)
         and v_successor.lifecycle_status='pending';
       perform public.select_sellertray_commercial_payment_method(f.tenant_id,v_successor.installment_obligation_id,v_method,gen_random_uuid(),f.admin_id);
       perform public.record_sellertray_c2_direct_payment_confirmation(f.tenant_id,v_successor.installment_obligation_id,v_method,
         'addon-renew-payment-'||left(f.tenant_id::text,8),12500,now(),'Synthetic add-on renewal payment','{}',gen_random_uuid(),f.admin_id);
       set constraints public.c2_after_direct_confirmation immediate;
     end if;
   end loop;
   v_proof:=jsonb_build_object('unpaidNoAddon',v_unpaid,'active',v_term.lifecycle_status='active',
     'exactAssignment',v_assignment @> jsonb_build_object('branch_id',v_branch,'addon_version_id',v_version,
       'entitlement_from',v_term.entitlement_period_start,'entitlement_until',v_term.entitlement_period_end),
     'offer',(v_offer->>'totalAmount')::numeric=12500 and v_offer->'addonLines' @>
       jsonb_build_array(jsonb_build_object('addonVersionId',v_version,'priceVersionId',v_price,'amount',2500)),
     'omissionDenied',v_omission_denied,'exactTotal',(v_result->>'totalGrossAmount')::numeric=12500,
     'replay',sellertray_private.create_merchant_branch_renewal_internal(f.tenant_id,v_branch,v_term.id,v_offer,v_cmd,f.owner_id)
       @>jsonb_build_object('commercialOrderId',v_order,'idempotentReplay',true),
     'pending',exists(select 1 from sellertray_private.prepaid_branch_renewals q
       where q.successor_id=v_successor.id and q.predecessor_id=v_term.id and q.due_at=v_term.entitlement_period_end),
     'noEarlyAddon',not exists(select 1 from public.sellertray_branch_subscription_addons a where a.branch_subscription_id=v_successor.id),
     'historyUnchanged',v_assignment=(select to_jsonb(a) from public.sellertray_branch_subscription_addons a where a.branch_subscription_id=v_term.id));
   if p_recovery then
     v_proof:=v_proof||jsonb_build_object(
       'recoveryOffer',v_preview->'renewal' @> '{"status":"recovery_offer_available","expiredRecovery":true}'
         and v_offer->>'termStartPolicy'='after_verified_settlement',
       'noEarlyAddon',v_no_early,
       'newWindow',exists(select 1 from public.sellertray_branch_subscription_addons a
         join public.sellertray_branch_subscriptions s on s.tenant_id=a.tenant_id and s.id=a.branch_subscription_id
         where a.tenant_id=f.tenant_id and a.branch_subscription_id=v_successor.id
           and s.lifecycle_status='active' and a.addon_version_id=v_version and a.billing_cycle='yearly'
           and a.entitlement_from=v_recovery_at and a.entitlement_until=v_recovery_at+interval '1 year'
           and a.entitlement_from=s.entitlement_period_start and a.entitlement_until=s.entitlement_period_end),
       'noQueue',not exists(select 1 from sellertray_private.prepaid_branch_renewals q where q.successor_id=v_successor.id),
       'paidCommitment',sellertray_private.branch_expired_recovery_commitment_valid_internal(f.tenant_id,v_term.id,v_successor.id),
       'settlementReplay',sellertray_private.reconcile_paid_branch_internal(f.tenant_id,v_successor.installment_obligation_id)->>'outcome'='unchanged');
     raise exception 'Rollback expired recurring add-on proof' using errcode='ZX920';
   end if;
   perform set_config('test.c2_recurring_due',v_term.entitlement_period_end::text,true);
   foreach v_fn in array array[
     'sellertray_private.process_due_branch_renewals_internal(uuid,integer)'::regprocedure,
     'sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure
   ] loop
     v_body:=pg_get_functiondef(v_fn);
     if strpos(v_body,'statement_timestamp()')=0 then raise exception 'Missing candidate clock'; end if;
     execute replace(v_body,'statement_timestamp()',format('%L::timestamptz',v_term.entitlement_period_end));
   end loop;
   create trigger c2_test_recurring_event_clock before insert on public.sellertray_branch_subscription_events
     for each row execute function pg_temp.c2_recurring_addon_event_clock();
   v_due_result:=sellertray_private.process_due_branch_renewals_internal(f.tenant_id,10);
   v_proof:=v_proof||jsonb_build_object('dueActivation',v_due_result @> '{"processed":1,"activated":1}',
     'continuousAddon',exists(select 1 from public.sellertray_branch_subscription_addons a
       join public.sellertray_branch_subscriptions s on s.tenant_id=a.tenant_id and s.id=a.branch_subscription_id
       where a.tenant_id=f.tenant_id and a.branch_subscription_id=v_successor.id
         and s.lifecycle_status='active' and a.addon_version_id=v_version and a.billing_cycle='yearly'
         and a.entitlement_from=v_term.entitlement_period_end
         and a.entitlement_until=v_term.entitlement_period_end+interval '1 year'
         and a.entitlement_until=s.entitlement_period_end),
     'dueReplay',sellertray_private.process_due_branch_renewals_internal(f.tenant_id,10) @> '{"processed":0,"activated":0}',
     'priorStillImmutable',v_assignment=(select to_jsonb(a) from public.sellertray_branch_subscription_addons a where a.branch_subscription_id=v_term.id));
   raise exception 'Rollback recurring add-on proof' using errcode='ZX920';
 exception when sqlstate 'ZX920' then return v_proof;
 end;
end;
$recurring_proof$;
select extensions.ok(pg_temp.prove_recurring_addon_renewal() @>
 '{"unpaidNoAddon":true,"active":true,"exactAssignment":true,"offer":true,"omissionDenied":true,"exactTotal":true,"replay":true,"pending":true,"noEarlyAddon":true,"historyUnchanged":true,"dueActivation":true,"continuousAddon":true,"dueReplay":true,"priorStillImmutable":true}',
 'Paid recurring add-on assignment and exact same-plan renewal use signed lines with anniversary continuity and no early or duplicate access');
select extensions.ok(pg_temp.prove_recurring_addon_renewal(true) @>
 '{"unpaidNoAddon":true,"active":true,"exactAssignment":true,"offer":true,"omissionDenied":true,"exactTotal":true,"replay":true,"recoveryOffer":true,"noEarlyAddon":true,"historyUnchanged":true,"newWindow":true,"noQueue":true,"paidCommitment":true,"settlementReplay":true}',
 'Expired recurring bundle starts a fresh paid Branch and add-on window without bridging the lapse or rewriting prior assignments');

-- A second signed purchase renews only A. Its receipt cannot grant early access.
create temp table renewal as select x.tenant_id,sa.id prior_id,sa.branch_id,sa.entitlement_period_end deadline,
 to_jsonb(sa) old_a,to_jsonb(sb) old_b,null::uuid purchase,null::uuid form_id,null::uuid package_id
 from expansion x join expansion_terms sa on sa.branch_id=x.a join expansion_terms sb on sb.branch_id=x.b;
-- Qualify late recovery independently from prepaid renewal. Only candidate
-- eligibility/reconciliation clocks are advanced inside a rolled-back
-- subtransaction; existing payment, setup, agreement and term validators stay
-- enabled. No injectable clock ships in the candidate.
create function pg_temp.c2_recovery_event_time() returns trigger language plpgsql as $event$
begin
 new.recorded_at:=current_setting('test.c2_recovery_at')::timestamptz;
 return new;
end;
$event$;
create function pg_temp.prove_expired_branch_recovery(p_record_expiry boolean) returns jsonb language plpgsql as $recovery_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 r renewal%rowtype;
 v_now timestamptz;
 v_fn regprocedure;
 v_body text;
 v_active_offer jsonb;
 v_offer jsonb;
 v_preview jsonb;
 v_result jsonb;
 v_order uuid;
 v_form uuid;
 v_package uuid;
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_prior_before jsonb;
 v_sibling_before jsonb;
 v_method uuid;
 v_cmd uuid:=gen_random_uuid();
 v_stale_denied boolean:=false;
 v_outsider_denied boolean:=false;
 v_duplicate_denied boolean:=false;
 v_suspension_denied boolean:=false;
 v_unpaid boolean:=false;
 v_pending boolean:=false;
 v_repriced boolean:=false;
 v_unreviewed_denied boolean:=false;
 v_new_price uuid;
 v_price_decision uuid;
 v_repriced_before jsonb;
 v_repriced_after jsonb;
 v_proof jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict r from renewal;
 select method into strict v_method from earned;
 v_now:=r.deadline+interval '2 days';
 select a into strict v_active_offer
   from jsonb_array_elements(public.get_sellertray_branch_purchase_preview_service(
     r.tenant_id,r.branch_id,f.owner_id)->'renewal'->'options') a where a->>'isDefault'='true';
 begin
   perform set_config('test.c2_recovery_at',v_now::text,true);
   create trigger c2_test_recovery_event_clock before insert on public.sellertray_branch_subscription_events
     for each row execute function pg_temp.c2_recovery_event_time();
   -- An elapsed suspension must not masquerade as normal expiry even after
   -- its stored status advances to expired.
   begin
     perform public.transition_sellertray_branch_subscription(r.tenant_id,r.prior_id,'suspended',
       r.deadline-interval '1 second',null,null,gen_random_uuid(),'Synthetic suspension proof','system',null);
     perform public.transition_sellertray_branch_subscription(r.tenant_id,r.prior_id,'expired',
       r.deadline,null,null,gen_random_uuid(),'Synthetic suspended expiry proof','system',null);
     v_suspension_denied:=not sellertray_private.branch_expired_recovery_eligible_internal(r.tenant_id,r.prior_id,v_now);
     raise exception 'Restore prior state' using errcode='ZX921';
   exception when sqlstate 'ZX921' then null;
   end;
   if p_record_expiry then
     perform public.transition_sellertray_branch_subscription(r.tenant_id,r.prior_id,'expired',
       r.deadline,null,null,gen_random_uuid(),'Synthetic normal expiry proof','system',null);
   end if;
   select to_jsonb(s) into strict v_prior_before from expansion_terms s where s.id=r.prior_id;
   select to_jsonb(s) into strict v_sibling_before from expansion_terms s where s.branch_id<>r.branch_id;
   foreach v_fn in array array[
     'sellertray_private.project_branch_renewal_internal(uuid,uuid,jsonb,boolean)'::regprocedure,
     'sellertray_private.prepare_merchant_branch_commitment_internal(uuid,uuid,jsonb,uuid,uuid,uuid)'::regprocedure,
     'sellertray_private.branch_recurring_renewal_lines_internal(uuid,uuid,timestamptz)'::regprocedure,
     'sellertray_private.branch_usage_evidence_internal(uuid,uuid,uuid)'::regprocedure,
     'sellertray_private.record_branch_renewal_treatment_internal(uuid,uuid,uuid,text,uuid,jsonb)'::regprocedure
   ] loop
     v_body:=pg_get_functiondef(v_fn);
     if strpos(v_body,'clock_timestamp()')=0 then raise exception 'Missing recovery eligibility clock'; end if;
     execute replace(v_body,'clock_timestamp()',format('%L::timestamptz',v_now));
   end loop;
   v_body:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
   execute replace(v_body,'statement_timestamp()',format('%L::timestamptz',v_now));
   -- Prove the existing scoped pricing decision also handles a lapse with a
   -- changed current price. Roll back the override before the unchanged-price
   -- end-to-end purchase to preserve its deterministic historical fixture.
   begin
     v_new_price:=public.publish_sellertray_commercial_v2_price_override_admin(
       f.tenant_id,(select source_price_version_id from public.sellertray_commercial_order_price_snapshots
         where id=(v_prior_before->>'commercial_order_line_id')::uuid),
       9500,now()-interval '1 second',null,'Synthetic expired renewal override proof',gen_random_uuid(),f.admin_id);
     v_repriced_before:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal';
     -- Bypass attempt through the older service-only canonical creator: its
     -- price is current, but it has no reviewed renewal price receipt. Even
     -- a signed and settled purchase must stay pending for review.
     begin
       perform set_config('request.jwt.claim.role','service_role',true);
       perform set_config('request.jwt.claim.sub','',true);
       perform set_config('request.jwt.claims','{"role":"service_role"}',true);
       v_result:=public.create_sellertray_c2_branch_commercial_order(r.tenant_id,'NGN',jsonb_build_array(
         jsonb_build_object('branchId',r.branch_id,'planProfileVersionId',(v_prior_before->>'plan_profile_version_id')::uuid,
           'billingCycle','yearly','setupRequired',false,'supersedesBranchSubscriptionId',r.prior_id,
           'installmentTemplateId',(v_active_offer->>'templateId')::uuid)),
         'unreviewed-expired-'||left(r.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id);
       v_order:=(v_result->>'commercialOrderId')::uuid;
       v_form:=public.issue_sellertray_commercial_order_form_admin(r.tenant_id,v_order,null,f.template_id,
         'unreviewed-expired-form-'||left(r.tenant_id::text,8),null,'Synthetic service bypass proof',f.admin_id);
       v_package:=public.create_sellertray_agreement_package(r.tenant_id,v_form,f.later_master_id);
       perform set_config('request.jwt.claim.role','authenticated',true);
       perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
       perform set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal2')::text,true);
       perform public.confirm_sellertray_agreement_package_reviewed(r.tenant_id,v_form,v_package,
         (select package_fingerprint from public.sellertray_agreement_packages where id=v_package),
         'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id);
       perform set_config('request.jwt.claim.role','service_role',true);
       perform set_config('request.jwt.claim.sub','',true);
       perform set_config('request.jwt.claims','{"role":"service_role"}',true);
       select s.* into strict v_term from public.sellertray_branch_subscriptions s
         where s.tenant_id=r.tenant_id and s.commercial_order_id=v_order and s.branch_id=r.branch_id;
       perform public.select_sellertray_commercial_payment_method(r.tenant_id,v_term.installment_obligation_id,v_method,gen_random_uuid(),f.admin_id);
       perform public.record_sellertray_c2_direct_payment_confirmation(r.tenant_id,v_term.installment_obligation_id,v_method,
         'unreviewed-expired-payment-'||left(r.tenant_id::text,8),9500,now(),'Synthetic unreviewed settlement','{}',gen_random_uuid(),f.admin_id);
       set constraints public.c2_after_direct_confirmation immediate;
       v_unreviewed_denied:=not sellertray_private.branch_expired_recovery_commitment_valid_internal(
         r.tenant_id,r.prior_id,v_term.id)
         and exists(select 1 from public.sellertray_branch_subscriptions s where s.id=v_term.id
           and s.lifecycle_status='pending' and s.entitlement_period_start is null)
         and sellertray_private.reconcile_paid_branch_internal(r.tenant_id,v_term.installment_obligation_id)->>'outcome'='renewal_review';
       raise exception 'Rollback unreviewed service order' using errcode='ZX924';
     exception when sqlstate 'ZX924' then null;
     end;
     perform set_config('request.jwt.claim.sub',f.admin_id::text,true);
     perform set_config('request.jwt.claim.role','authenticated',true);
     perform set_config('request.jwt.claims',jsonb_build_object('sub',f.admin_id,'role','authenticated','aal','aal2')::text,true);
     v_price_decision:=sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,
       v_new_price,'Synthetic late renewal price treatment',gen_random_uuid());
     v_repriced_after:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal';
     v_repriced:=v_repriced_before @> '{"status":"subscriber_treatment_required","options":[]}'
       and v_repriced_after @> '{"status":"recovery_offer_available"}'
       and exists(select 1 from jsonb_array_elements(v_repriced_after->'options') a
         where a @> jsonb_build_object('subscriptionPriceVersionId',v_new_price,'totalAmount',9500,
           'termStartPolicy','after_verified_settlement'))
       and exists(select 1 from public.platform_admin_audit a where a.tenant_id=r.tenant_id
         and a.actor_user_id=f.admin_id and a.action='sellertray_record_branch_renewal_price_decision'
         and a.detail->>'decisionId'=v_price_decision::text);
     raise exception 'Restore original price' using errcode='ZX923';
   exception when sqlstate 'ZX923' then null;
   end;
   v_preview:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id);
   select a into strict v_offer from jsonb_array_elements(v_preview->'renewal'->'options') a where a->>'isDefault'='true';
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,
       v_active_offer,gen_random_uuid(),f.owner_id);
   exception when check_violation then v_stale_denied:=true;
   end;
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,
       v_offer,gen_random_uuid(),f.outsider_id);
   exception when insufficient_privilege then v_outsider_denied:=true;
   end;
   v_result:=sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,v_cmd,f.owner_id);
   v_order:=(v_result->>'commercialOrderId')::uuid;
   v_pending:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal') @>
     '{"status":"renewal_pending","options":[],"expiredRecovery":true}'::jsonb;
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,gen_random_uuid(),f.owner_id);
   exception when check_violation then v_duplicate_denied:=true;
   end;
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   v_form:=public.issue_sellertray_commercial_order_form_admin(r.tenant_id,v_order,null,f.template_id,
     'expired-recovery-'||left(r.tenant_id::text,8),null,'Synthetic late Branch renewal',f.admin_id);
   v_package:=public.create_sellertray_agreement_package(r.tenant_id,v_form,f.later_master_id);
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal2')::text,true);
   perform public.confirm_sellertray_agreement_package_reviewed(r.tenant_id,v_form,v_package,
     (select package_fingerprint from public.sellertray_agreement_packages where id=v_package),
     'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id);
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   select s.* into strict v_term from public.sellertray_branch_subscriptions s
     where s.tenant_id=r.tenant_id and s.commercial_order_id=v_order and s.branch_id=r.branch_id;
   v_unpaid:=v_term.lifecycle_status='pending' and v_term.entitlement_period_start is null
     and sellertray_private.reconcile_paid_branch_internal(r.tenant_id,v_term.installment_obligation_id)->>'outcome'='payment_required';
   perform public.select_sellertray_commercial_payment_method(r.tenant_id,v_term.installment_obligation_id,v_method,gen_random_uuid(),f.admin_id);
   perform public.record_sellertray_c2_direct_payment_confirmation(r.tenant_id,v_term.installment_obligation_id,v_method,
     'expired-renewal-'||left(r.tenant_id::text,8),10000,now(),'Synthetic late renewal settlement','{}',gen_random_uuid(),f.admin_id);
   set constraints public.c2_after_direct_confirmation immediate;
   select s.* into strict v_term from public.sellertray_branch_subscriptions s where s.id=v_term.id;
   v_proof:=jsonb_build_object(
     'preview',v_preview->'renewal' @> jsonb_build_object('status','recovery_offer_available','expiredRecovery',true,
       'predecessorId',r.prior_id,'renewalEnabled',false),
     'freshOffer',v_offer @> '{"termStartPolicy":"after_verified_settlement","setupPriceVersionId":null,"totalAmount":10000}',
     'unpaid',v_unpaid,'staleDenied',v_stale_denied,'outsiderDenied',v_outsider_denied,
     'duplicateDenied',v_duplicate_denied,'pending',v_pending,'suspensionDenied',v_suspension_denied,'repriced',v_repriced,'unreviewedDenied',v_unreviewed_denied,
     'newTerm',v_term.lifecycle_status='active' and v_term.supersedes_branch_subscription_id=r.prior_id
       and v_term.entitlement_period_start=v_now and v_term.entitlement_period_end=v_now+interval '1 year',
     'gap',public.sellertray_branch_subscription_effective_status(r.prior_id,r.deadline)='expired'
       and public.sellertray_branch_subscription_effective_status(v_term.id,v_now-interval '1 second')<>'active'
       and public.sellertray_branch_subscription_effective_status(v_term.id,v_now)='active',
     'noQueue',not exists(select 1 from sellertray_private.prepaid_branch_renewals q where q.successor_id=v_term.id),
     'history',v_prior_before=(select to_jsonb(s) from expansion_terms s where s.id=r.prior_id)
       and v_sibling_before=(select to_jsonb(s) from expansion_terms s where s.branch_id<>r.branch_id),
     'replay',sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,v_cmd,f.owner_id)
       @> jsonb_build_object('commercialOrderId',v_order,'idempotentReplay',true)
       and sellertray_private.reconcile_paid_branch_internal(r.tenant_id,v_term.installment_obligation_id)->>'outcome'='unchanged');
   raise exception 'Rollback expired recovery proof' using errcode='ZX922';
 exception when sqlstate 'ZX922' then return v_proof;
 end;
end;
$recovery_proof$;
create temp table expired_recovery_proof as
 select recorded,pg_temp.prove_expired_branch_recovery(recorded) proof from (values(false),(true)) x(recorded);
select extensions.ok(proof @>
 '{"preview":true,"freshOffer":true,"unpaid":true,"staleDenied":true,"outsiderDenied":true,"duplicateDenied":true,"pending":true,"suspensionDenied":true,"repriced":true,"unreviewedDenied":true,"newTerm":true,"gap":true,"noQueue":true,"history":true,"replay":true}',
 'Expired paid Branch recovery preserves the gap, isolates siblings and requires settlement; recorded expiry='||recorded::text)
 from expired_recovery_proof;
select extensions.ok(not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.branch_expired_recovery_eligible_internal(uuid,uuid,timestamptz,uuid)','EXECUTE')
 or has_function_privilege(role_name,'sellertray_private.branch_expired_recovery_commitment_valid_internal(uuid,uuid,uuid)','EXECUTE')),
 'Expired recovery eligibility remains private until approved runtime cutover');

-- Reuse current native terms and the immutable source-message Branch.
-- A different Branch's usage, past-term activity and management membership
-- must not be counted as the selected Branch's current staff/activity evidence.
create function pg_temp.prove_branch_usage_evidence() returns jsonb language plpgsql as $usage_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 r renewal%rowtype;
 v_b uuid;
 v_staff uuid:=gen_random_uuid();
 v_customer uuid:=gen_random_uuid();
 v_a_message uuid:=gen_random_uuid();
 v_b_message uuid:=gen_random_uuid();
 v_old_message uuid:=gen_random_uuid();
 v_insight_a uuid:=gen_random_uuid();
 v_insight_a_fail uuid:=gen_random_uuid();
 v_insight_b uuid:=gen_random_uuid();
 v_insight_legacy uuid:=gen_random_uuid();
 v_other_branch uuid;
 v_before jsonb;
 v_conflict boolean:=false;
 v_payload_conflict boolean:=false;
 v_legacy_conflict boolean:=false;
 v_wrong_branch_denied boolean:=false;
 v_wrong_actor_denied boolean:=false;
 v_staff_denied boolean:=false;
 v_null_branch_denied boolean:=false;
 v_fk_denied boolean:=false;
 v_reassign_denied boolean:=false;
 v_backfill_denied boolean:=false;
 v_a jsonb;
 v_other jsonb;
 v_missing jsonb;
 v_contract jsonb;
 v_other_contract jsonb;
 v_missing_contract jsonb;
 v_configured_contract jsonb;
 v_proof jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict r from renewal;
 select branch_id into strict v_b from expansion_terms where branch_id<>r.branch_id;
 begin
   insert into auth.users(id,email,aud,role,created_at,updated_at)
     values(v_staff,'usage-proof-'||v_staff::text||'@example.com','authenticated','authenticated',now(),now());
   insert into public.tenant_members(tenant_id,user_id,role) values(r.tenant_id,v_staff,'staff');
   insert into public.branch_user_access(tenant_id,branch_id,user_id,can_operate)
     values(r.tenant_id,r.branch_id,v_staff,true),(r.tenant_id,v_b,v_staff,false);
   insert into public.customers(id,tenant_id,wa_id,display_name,phone)
     values(v_customer,r.tenant_id,'2348000000099','Usage proof customer','2348000000099');
   insert into public.inbound_messages(id,tenant_id,branch_id,customer_id,provider_message_id,message_type,text_body,raw_payload,received_at)
     values(v_a_message,r.tenant_id,r.branch_id,v_customer,'wamid.c2.usage.a','text','test','{}',clock_timestamp()),
       (v_b_message,r.tenant_id,v_b,v_customer,'wamid.c2.usage.b','text','test','{}',clock_timestamp()),
       (v_old_message,r.tenant_id,r.branch_id,v_customer,'wamid.c2.usage.old','text','test','{}',
         (r.old_a->>'entitlement_period_start')::timestamptz-interval '1 second');
   insert into public.usage_events(tenant_id,source_message_id,event_code,quantity,currency,occurred_at)
     values(r.tenant_id,v_a_message,'AI_ORDER_ACTIVITY',2,'NGN',clock_timestamp()),
       (r.tenant_id,v_b_message,'AI_ORDER_ACTIVITY',3,'NGN',clock_timestamp()),
       (r.tenant_id,v_old_message,'AI_ORDER_ACTIVITY',9,'NGN',(r.old_a->>'entitlement_period_start')::timestamptz-interval '1 second');
   -- Qualify the current server contract and the legacy signature on the
   -- exact same ledger. Synthetic historical and unattributed rows remain
   -- visible to the legacy server, never allocated to a current Branch.
   select id into strict v_other_branch from public.branches where tenant_id=f.other_tenant_id and is_default;
   perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_a,r.tenant_id,r.branch_id,f.owner_id,
     'synthetic','success',200,30,20,10,2,5,0,15,50);
   select to_jsonb(a) into strict v_before from public.sellertray_ai_insight_attempts a where request_id=v_insight_a;
   perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_a,r.tenant_id,r.branch_id,f.owner_id,
     'synthetic','success',200,30,20,10,2,5,0,15,50);
   -- The old Edge signature still records unassigned telemetry and cannot
   -- overwrite an attributed request through its historical no-op retry.
   perform public.record_sellertray_ai_insight_attempt(v_insight_legacy,r.tenant_id,f.owner_id,
     'legacy','success',200,30,20,10,2,5,0,15,50);
   perform public.record_sellertray_ai_insight_attempt(v_insight_a,r.tenant_id,f.owner_id,
     'legacy','context_error',null,30,20,null,null,null,null,null,200);

   perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_a_fail,r.tenant_id,r.branch_id,f.owner_id,
     'synthetic','rate_limited',null,30,20,null,null,null,null,null,1);
   perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_b,r.tenant_id,v_b,f.owner_id,
     'synthetic','context_error',null,30,20,null,null,null,null,null,1);
   insert into public.sellertray_ai_insight_attempts(request_id,tenant_id,service_branch_id,actor_user_id,outcome,context_days,question_length,created_at)
     values(gen_random_uuid(),r.tenant_id,r.branch_id,f.owner_id,'success',30,20,(r.old_a->>'entitlement_period_start')::timestamptz-interval '1 second'),
       (gen_random_uuid(),r.tenant_id,null,f.owner_id,'success',30,20,clock_timestamp()),
       (gen_random_uuid(),f.other_tenant_id,v_other_branch,f.outsider_id,'success',30,20,clock_timestamp());

   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_a,r.tenant_id,v_b,f.owner_id,
        'synthetic','success',200,30,20,10,2,5,0,15,50);
   exception when unique_violation then v_conflict:=true; end;
   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_a,r.tenant_id,r.branch_id,f.owner_id,
        'synthetic','provider_error',502,30,20,10,2,5,0,15,50);
   exception when unique_violation then v_payload_conflict:=true; end;
   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(v_insight_legacy,r.tenant_id,r.branch_id,f.owner_id,
        'legacy','success',200,30,20,10,2,5,0,15,50);
   exception when unique_violation then v_legacy_conflict:=true; end;
   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(gen_random_uuid(),r.tenant_id,v_other_branch,f.owner_id,
        'synthetic','success',200,30,20,10,2,5,0,15,50);
   exception when insufficient_privilege then v_wrong_branch_denied:=true; end;
   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(gen_random_uuid(),r.tenant_id,r.branch_id,f.outsider_id,
        'synthetic','success',200,30,20,10,2,5,0,15,50);
   exception when insufficient_privilege then v_wrong_actor_denied:=true; end;
   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(gen_random_uuid(),r.tenant_id,r.branch_id,v_staff,
        'synthetic','success',200,30,20,10,2,5,0,15,50);
   exception when insufficient_privilege then v_staff_denied:=true; end;
   begin
     perform public.record_sellertray_ai_insight_attempt_for_branch(gen_random_uuid(),r.tenant_id,null,f.owner_id,
        'synthetic','success',200,30,20,10,2,5,0,15,50);
   exception when invalid_parameter_value then v_null_branch_denied:=true; end;
   begin
     insert into public.sellertray_ai_insight_attempts(request_id,tenant_id,service_branch_id,actor_user_id,outcome,context_days,question_length)
       values(gen_random_uuid(),r.tenant_id,v_other_branch,f.owner_id,'success',30,20);
   exception when foreign_key_violation then v_fk_denied:=true; end;
   begin
     update public.sellertray_ai_insight_attempts set service_branch_id=v_b where request_id=v_insight_a;
   exception when check_violation then v_reassign_denied:=true; end;
   begin
     update public.sellertray_ai_insight_attempts set service_branch_id=r.branch_id where request_id=v_insight_legacy;
   exception when check_violation then v_backfill_denied:=true; end;

   -- Existing parser telemetry is deduplicated by immutable source message
   -- and provider. The old-term record must not inflate the current term.
   insert into public.ai_parser_attempts(tenant_id,source_message_id,provider,outcome,created_at)
     values(r.tenant_id,v_a_message,'openai','success',clock_timestamp()),
       (r.tenant_id,v_b_message,'openai','provider_error',clock_timestamp()),
       (r.tenant_id,v_old_message,'openai','success',(r.old_a->>'entitlement_period_start')::timestamptz-interval '1 second');
   insert into public.ai_parser_attempts(tenant_id,source_message_id,provider,outcome,created_at)
     values(r.tenant_id,v_a_message,'openai','provider_error',clock_timestamp())
     on conflict(source_message_id,provider) do nothing;

   v_a:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'usageEvidence';
   v_other:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,v_b,f.owner_id)->'usageEvidence';
   v_missing:=sellertray_private.branch_usage_evidence_internal(r.tenant_id,r.branch_id,null);
   v_contract:=v_a->'meterReadiness';
   v_other_contract:=v_other->'meterReadiness';
   v_missing_contract:=v_missing->'meterReadiness';
   -- A configured catalogue string and reset period are not a verified meter.
   update public.sellertray_limit_definitions set status='active',meter_code='recorded_ai_order_activity',reset_period='billing_cycle'
     where code='ai_usage';
   v_configured_contract:=sellertray_private.branch_meter_readiness_internal(v_a);
   v_proof:=jsonb_build_object(
     'telemetryIdentity',(select v_before=to_jsonb(a) from public.sellertray_ai_insight_attempts a where request_id=v_insight_a)
       and (select count(*)=1 from public.sellertray_ai_insight_attempts a where request_id=v_insight_a)
       and (select service_branch_id is null and outcome='success' from public.sellertray_ai_insight_attempts where request_id=v_insight_legacy)
       and v_conflict and v_payload_conflict and v_legacy_conflict and v_reassign_denied and v_backfill_denied,
     'telemetryAuthority',v_wrong_branch_denied and v_wrong_actor_denied and v_staff_denied and v_null_branch_denied and v_fk_denied,
     'telemetryEvidence',v_a @> '{"recordedBranchAiInsightAttempts":2,"recordedBranchAiInsightSuccesses":1,"recordedWhatsappAiParserAttempts":1}'::jsonb
       and v_other @> '{"recordedBranchAiInsightAttempts":1,"recordedBranchAiInsightSuccesses":0,"recordedWhatsappAiParserAttempts":1}'::jsonb
       and v_missing @> '{"recordedBranchAiInsightAttempts":null,"recordedBranchAiInsightSuccesses":null,"recordedWhatsappAiParserAttempts":null}'::jsonb
       and v_contract->'limits' @> '[{"code":"ai_usage","commercialUsage":null,"enforcementReady":false,"observations":[
         {"sourceCode":"recorded_branch_ai_insight_attempts","unitCode":"insight_attempt_records","observedValue":2,"coverage":"recorded_attributed_attempts_only"},
         {"sourceCode":"recorded_branch_ai_insight_successes","unitCode":"successful_insight_records","observedValue":1},
         {"sourceCode":"recorded_whatsapp_ai_parser_attempts","unitCode":"parser_message_provider_records","observedValue":1,"coverage":"deduplicated_parser_records_not_all_requests"}]}]'::jsonb,
     'a',v_a @> jsonb_build_object('termId',r.prior_id,'staffWithReadAccess',1,
       'recordedInboundMessages',1,'recordedAiOrderActivityUnits',2,'quotaMeasurementVerified',false,'enforcementReady',false,'reportExports',null),
     'b',v_other @> '{"staffWithReadAccess":0,"recordedInboundMessages":1,"recordedAiOrderActivityUnits":3}'::jsonb,
     'resources',(v_a->>'activeRegisters')::bigint=(select count(*) from public.sellertray_registers
       where tenant_id=r.tenant_id and branch_id=r.branch_id and is_active)
       and (v_a->>'activePrinterRecords')::bigint=(select count(*) from public.sellertray_printers
         where tenant_id=r.tenant_id and branch_id=r.branch_id and is_active),
     'unknown',v_missing @> '{"termId":null,"recordedInboundMessages":null,"recordedAiOrderActivityUnits":null,"reportExports":null,"enforcementReady":false}'::jsonb,
     'contract',v_contract @> '{"contractVersion":1,"quotaMeasurementVerified":false,"enforcementReady":false}'::jsonb
       and (select count(*) from jsonb_array_elements(v_contract->'limits') x where x->>'code' in
         ('ai_usage','whatsapp_usage','staff_seats','device_count','report_exports'))=5
       and not exists(select 1 from jsonb_array_elements(v_contract->'limits') x
         where x->>'code' in ('ai_usage','whatsapp_usage','staff_seats','device_count','report_exports')
           and not (x @> '{"commercialUsage":null,"available":null,"meterCode":null,"resetPeriod":null,"enforcementReady":false,"commercialState":"definition_not_active"}'::jsonb)),
     'sourceUnits',v_contract->'limits' @> '[
       {"code":"staff_seats","observations":[{"sourceCode":"staff_branch_read_access","unitCode":"users","windowKind":"current_snapshot","coverage":"seat_population_unapproved","observedValue":1}]},
       {"code":"device_count","observations":[{"unitCode":"registers","coverage":"not_physical_device_identity"},{"unitCode":"printer_records","coverage":"not_physical_device_identity"}]},
       {"code":"ai_usage","unitCode":"requests","observations":[{"unitCode":"order_activity_units","observedValue":2,"coverage":"not_all_ai_requests","windowKind":"settled_term_to_observation"}]},
       {"code":"whatsapp_usage","unitCode":"events","observations":[{"unitCode":"inbound_messages","observedValue":1,"coverage":"not_all_governed_whatsapp_events"}]},
       {"code":"report_exports","blockers":["no_observation_source"]}]'::jsonb
       and (select x->'observations'='[]'::jsonb from jsonb_array_elements(v_contract->'limits') x where x->>'code'='report_exports'),
     'sibling',v_other_contract->'limits' @> '[{"code":"ai_usage","observations":[{"observedValue":3}]},{"code":"staff_seats","observations":[{"observedValue":0,"observationState":"observed"}]}]'::jsonb,
     'missingWindow',v_missing_contract->'limits' @> '[
       {"code":"ai_usage","observations":[{"observedValue":null,"observationState":"no_settled_current_term"}]},
       {"code":"whatsapp_usage","observations":[{"observedValue":null,"observationState":"no_settled_current_term"}]},
       {"code":"staff_seats","observations":[{"observedValue":1,"observationState":"observed"}]}]'::jsonb,
     'bindingNotVerified',v_configured_contract->'limits' @> '[{"code":"ai_usage","meterCode":"recorded_ai_order_activity","resetPeriod":"billing_cycle","commercialState":"meter_not_verified","commercialUsage":null,"available":null,"enforcementReady":false,"blockers":["binding_not_verified","source_coverage_unverified"]}]'::jsonb);
   raise exception 'Rollback Branch usage proof' using errcode='ZX917';
 exception when sqlstate 'ZX917' then return v_proof;
 end;
end;
$usage_proof$;
create temp table branch_meter_proof as select pg_temp.prove_branch_usage_evidence() proof;
select extensions.ok((select proof @> '{"a":true,"b":true,"resources":true,"unknown":true}' from branch_meter_proof),
 'Current Branch usage evidence uses exact tenant, immutable message Branch and term, not a quota or invented zero');
select extensions.ok((select proof @> '{"telemetryIdentity":true}' from branch_meter_proof),
 'AI Insights uses one immutable request ledger; matching replay is a no-op and conflicting, sibling or retrospective assignment is denied');
select extensions.ok((select proof @> '{"telemetryAuthority":true}' from branch_meter_proof),
 'Attributed telemetry requires Business management and selected Branch permission, rejects absent or cross-Business identity and enforces same-Business FK');
select extensions.ok((select proof @> '{"telemetryEvidence":true}' from branch_meter_proof),
 'Current term separates Branch-attributed Insight outcomes, parser records and existing order units without counting legacy unassigned, old-period or other Business data');
select extensions.ok((select proof @> '{"contract":true,"sourceUnits":true,"sibling":true,"missingWindow":true,"bindingNotVerified":true}' from branch_meter_proof),
 'Candidate meter contract preserves source units, exact Branch, absent term versus measured zero, and never promotes an unverified binding');
select extensions.ok(not exists(select 1 from public.sellertray_limit_definitions
 where code in ('staff_seats','device_count','ai_usage','whatsapp_usage','report_exports')
 and (status<>'candidate' or meter_code is not null or reset_period is not null)),
 'No candidate limit activation, binding or commercial reset period seeded by the meter foundation');
select extensions.throws_ok(
 $reset_test$update public.sellertray_limit_definitions set reset_period='invented' where code='ai_usage'$reset_test$,
 '23514',null,'Unsupported commercial reset periods are rejected');
select extensions.ok(not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.branch_usage_evidence_internal(uuid,uuid,uuid)','EXECUTE')
 or has_function_privilege(role_name,'sellertray_private.branch_plan_change_reviews_internal(uuid,uuid,uuid,jsonb)','EXECUTE')
 or has_function_privilege(role_name,'sellertray_private.branch_meter_readiness_internal(jsonb)','EXECUTE')),
 'Usage and proposed impact helpers remain private behind existing verified comparison boundary');

-- Isolate the actual WhatsApp queue/message source qualification in rollback
-- fixtures. Do not invoke a provider, worker or hosted queue.
create function pg_temp.prove_branch_whatsapp_activity() returns jsonb language plpgsql as $wa_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 r renewal%rowtype;
 v_b uuid;
 v_other_branch uuid;
 v_customer uuid:=gen_random_uuid();
 v_wrong_customer uuid:=gen_random_uuid();
 v_other_customer uuid:=gen_random_uuid();
 v_a_good uuid:=gen_random_uuid();
 v_a_fail uuid:=gen_random_uuid();
 v_a_pending uuid:=gen_random_uuid();
 v_a_processing uuid:=gen_random_uuid();
 v_b_good uuid:=gen_random_uuid();
 v_b_fail uuid:=gen_random_uuid();
 v_old_message uuid:=gen_random_uuid();
 v_deleted_message uuid:=gen_random_uuid();
 v_other_message uuid:=gen_random_uuid();
 v_order_a uuid:=gen_random_uuid();
 v_order_b uuid:=gen_random_uuid();
 v_now timestamptz;
 v_old timestamptz;
 v_claimed boolean;
 v_cross_tenant_denied boolean:=false;
 v_deleted_queue uuid;
 v_deleted_preserved boolean;
 v_a jsonb;
 v_b_usage jsonb;
 v_no_term jsonb;
 v_a_readiness jsonb;
 v_before jsonb;
 v_after jsonb;
 v_result jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict r from renewal;
 select branch_id into strict v_b from expansion_terms where branch_id<>r.branch_id;
 select id into strict v_other_branch from public.branches where tenant_id=f.other_tenant_id and is_default;
 v_now:=clock_timestamp();
 v_old:=least((r.old_a->>'entitlement_period_start')::timestamptz,
   (r.old_b->>'entitlement_period_start')::timestamptz)-interval '1 second';
 begin
   insert into public.customers(id,tenant_id,wa_id,display_name,phone)
     values(v_customer,r.tenant_id,'2348000000071','WA proof customer','2348000000071'),
       (v_wrong_customer,r.tenant_id,'2348000000072','WA other customer','2348000000072'),
       (v_other_customer,f.other_tenant_id,'2348000000073','WA other Business customer','2348000000073');
   insert into public.inbound_messages(id,tenant_id,branch_id,customer_id,provider_message_id,message_type,text_body,raw_payload,
     received_at,processing_status,processing_attempts,processing_completed_at)
     values(v_a_good,r.tenant_id,r.branch_id,v_customer,'wamid.c2.wa.good','text','test','{}',v_now,'failed',2,null),
       (v_a_fail,r.tenant_id,r.branch_id,v_customer,'wamid.c2.wa.failed','text','test','{}',v_now,'failed',1,null),
       (v_a_pending,r.tenant_id,r.branch_id,v_customer,'wamid.c2.wa.pending','text','test','{}',v_now,'received',0,null),
       (v_a_processing,r.tenant_id,r.branch_id,v_customer,'wamid.c2.wa.processing','text','test','{}',v_now,'processing',1,null),
       (v_b_good,r.tenant_id,v_b,v_customer,'wamid.c2.wa.bgood','text','test','{}',v_now,'completed',1,v_now),
       (v_b_fail,r.tenant_id,v_b,v_customer,'wamid.c2.wa.bfailed','text','test','{}',v_now,'failed',1,null),
       (v_old_message,r.tenant_id,r.branch_id,v_customer,'wamid.c2.wa.old','text','test','{}',v_old,'completed',1,v_old),
       (v_deleted_message,r.tenant_id,r.branch_id,v_customer,'wamid.c2.wa.deleted','text','test','{}',v_old,'completed',1,v_old),
       (v_other_message,f.other_tenant_id,v_other_branch,v_other_customer,'wamid.c2.wa.other','text','test','{}',v_now,'completed',1,v_now);
   -- Reclaim the one existing failed message; its terminal state changes,
   -- but neither its retained Branch nor count/identity changes.
   v_claimed:=public.claim_sellertray_inbound_message(v_a_good);
   update public.inbound_messages set processing_status='completed',processing_completed_at=clock_timestamp()
    where id=v_a_good and processing_status='processing';
   v_claimed:=v_claimed and not public.claim_sellertray_inbound_message(v_a_good);

   -- The broader legal fixture intentionally keeps the legacy subscription
   -- restricted. Prepare a synthetic operational scope only within this
   -- rollback proof, without bypassing the current subscription write guard.
   update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
     where tenant_id=r.tenant_id;
   insert into public.orders(id,tenant_id,branch_id,customer_id,source_message_id,status,source,currency)
     values(v_order_a,r.tenant_id,r.branch_id,v_customer,v_a_good,'needs_review','whatsapp','NGN'),
       (v_order_b,r.tenant_id,v_b,v_customer,v_b_good,'needs_review','whatsapp','NGN');
   -- Synthetic provider identities deliberately exercise duplicates, missing
   -- IDs, source conflicts and late sends. No Meta request is made.
   insert into public.outbound_notifications(tenant_id,order_id,customer_id,source_inbound_message_id,event_key,delivery_status,
     from_phone_number_id,to_wa_id,message_body,provider_message_id,attempt_count,created_at,sent_at)
     values
       (r.tenant_id,v_order_a,v_customer,null,'order_received','sent','synthetic-phone','2348000000071','test','wamid.out.a1',1,v_now,v_now),
       (r.tenant_id,null,v_customer,v_a_good,'customer_enquiry_reply','sent','synthetic-phone','2348000000071','test','wamid.out.a2',2,v_now,v_now),
       (r.tenant_id,v_order_a,v_customer,v_a_good,'order_status_reply','sent','synthetic-phone','2348000000071','test','wamid.out.a2',1,v_now,v_now),
       (r.tenant_id,null,v_customer,v_a_fail,'workflow_clarification','failed','synthetic-phone','2348000000071','test',null,3,v_now,null),
       (r.tenant_id,null,v_customer,v_a_pending,'customer_enquiry_reply','pending','synthetic-phone','2348000000071','test',null,0,v_now,null),
       (r.tenant_id,v_order_a,v_customer,null,'order_accepted','template_required','synthetic-phone','2348000000071','test',null,1,v_now,null),
       (r.tenant_id,v_order_a,v_customer,v_a_good,'order_receipt','sent','synthetic-phone','2348000000071','test',null,1,v_now,v_now),
       (r.tenant_id,v_order_a,v_customer,null,'order_ready','skipped','synthetic-phone','2348000000071','test',null,0,v_now,null),
       (r.tenant_id,null,v_customer,v_a_processing,'workflow_clarification','sent','synthetic-phone','2348000000071','test','wamid.out.conflict',1,v_now,v_now),
       (r.tenant_id,v_order_a,v_customer,null,'order_out_for_delivery','sent','synthetic-phone','2348000000071','test','wamid.out.late',1,v_old,v_now),
       (r.tenant_id,v_order_a,v_customer,null,'order_cancelled','sent','synthetic-phone','2348000000071','test','wamid.out.old',1,v_old,v_old),
       (r.tenant_id,v_order_a,v_customer,null,'order_rejected','sent','synthetic-phone','2348000000071','test','wamid.out.span',1,v_now,v_now),
       (r.tenant_id,null,v_customer,v_old_message,'workflow_clarification','sent','synthetic-phone','2348000000071','test','wamid.out.span',1,v_old,v_old),
       (r.tenant_id,null,v_customer,v_b_good,'customer_enquiry_reply','sent','synthetic-phone','2348000000071','test','wamid.out.conflict',1,v_now,v_now),
       (r.tenant_id,null,v_customer,v_b_fail,'workflow_clarification','failed','synthetic-phone','2348000000071','test',null,1,v_now,null),
       (r.tenant_id,v_order_b,v_customer,null,'order_received','sent','synthetic-phone','2348000000071','test','wamid.out.b1',1,v_now,v_now),
       (r.tenant_id,v_order_a,v_customer,v_b_good,'order_status_reply','sent','synthetic-phone','2348000000071','test','wamid.out.ambiguous',1,v_now,v_now),
       (r.tenant_id,null,v_wrong_customer,v_a_good,'payment_status_reply','sent','synthetic-phone','2348000000072','test','wamid.out.wrongcustomer',1,v_now,v_now),
       (r.tenant_id,v_order_a,v_customer,null,'order_status_reply','sent','synthetic-phone','2348000000071','test','wamid.out.nosource',1,v_now,v_now),
       (r.tenant_id,null,v_customer,null,'workflow_clarification','sent','synthetic-phone','2348000000071','test','wamid.out.unassigned',1,v_now,v_now),
       (f.other_tenant_id,null,v_other_customer,v_other_message,'customer_enquiry_reply','sent','synthetic-phone','2348000000073','test','wamid.out.a1',1,v_now,v_now);
   insert into public.outbound_notifications(tenant_id,customer_id,source_inbound_message_id,event_key,delivery_status,
     from_phone_number_id,to_wa_id,message_body,provider_message_id,attempt_count,created_at,sent_at)
     values(r.tenant_id,v_customer,v_deleted_message,'customer_enquiry_reply','sent','synthetic-phone','2348000000071',
       'test','wamid.out.deleted',1,v_old,v_now) returning id into v_deleted_queue;
   delete from public.inbound_messages where tenant_id=r.tenant_id and id=v_deleted_message;
   v_deleted_preserved:=(select source_inbound_message_id is null from public.outbound_notifications where id=v_deleted_queue)
     and (select evidence_branch_id is null from sellertray_private.whatsapp_outbound_observation_sources where id=v_deleted_queue);

   begin
     insert into public.outbound_notifications(tenant_id,customer_id,source_inbound_message_id,event_key,delivery_status,
       from_phone_number_id,to_wa_id,message_body)
       values(r.tenant_id,v_customer,v_other_message,'payment_instructions','pending','synthetic-phone','2348000000071','test');
   exception when foreign_key_violation then v_cross_tenant_denied:=true; end;

   select jsonb_agg(to_jsonb(n) order by n.id) into v_before from public.outbound_notifications n where n.tenant_id=r.tenant_id;
   v_a:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'usageEvidence';
   v_b_usage:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,v_b,f.owner_id)->'usageEvidence';
   v_no_term:=sellertray_private.branch_usage_evidence_internal(r.tenant_id,r.branch_id,null);
   v_a_readiness:=v_a->'meterReadiness';
   select jsonb_agg(to_jsonb(n) order by n.id) into v_after from public.outbound_notifications n where n.tenant_id=r.tenant_id;
   v_result:=jsonb_build_object(
     'inbound',v_claimed and v_a @> '{"recordedInboundMessages":4,"recordedInboundCompleted":1,"recordedInboundFailed":1,"recordedInboundAwaiting":2,"recordedInboundRetried":1}'::jsonb
       and v_b_usage @> '{"recordedInboundMessages":2,"recordedInboundCompleted":1,"recordedInboundFailed":1,"recordedInboundAwaiting":0,"recordedInboundRetried":0}'::jsonb,
     'queue',v_a @> '{"recordedOutboundQueued":10,"recordedOutboundSentState":6,"recordedOutboundFailed":1,"recordedOutboundAwaiting":2,"recordedOutboundSkipped":1}'::jsonb
       and v_b_usage @> '{"recordedOutboundQueued":3,"recordedOutboundSentState":2,"recordedOutboundFailed":1,"recordedOutboundAwaiting":0,"recordedOutboundSkipped":0}'::jsonb,
     'ack',v_a @> '{"recordedOutboundProviderAcknowledged":3,"recordedOutboundProviderIdentityUnqualified":2,"recordedOutboundSentWithoutProviderIdentity":1}'::jsonb
       and v_b_usage @> '{"recordedOutboundProviderAcknowledged":1,"recordedOutboundProviderIdentityUnqualified":1,"recordedOutboundSentWithoutProviderIdentity":0}'::jsonb,
     'scope',v_cross_tenant_denied and coalesce(v_deleted_preserved,false)
       and (select count(*)=4 from sellertray_private.whatsapp_outbound_observation_sources n
         where n.tenant_id=r.tenant_id and n.provider_identity in ('wamid.out.ambiguous','wamid.out.wrongcustomer','wamid.out.nosource','wamid.out.unassigned')
           and n.evidence_branch_id is null)
       and v_before=v_after,
     'missing',v_no_term @> '{"recordedInboundCompleted":null,"recordedInboundFailed":null,"recordedInboundAwaiting":null,"recordedInboundRetried":null,"recordedOutboundQueued":null,"recordedOutboundSentState":null,"recordedOutboundFailed":null,"recordedOutboundAwaiting":null,"recordedOutboundSkipped":null,"recordedOutboundProviderAcknowledged":null,"recordedOutboundProviderIdentityUnqualified":null,"recordedOutboundSentWithoutProviderIdentity":null}'::jsonb,
     'contract',v_a_readiness->'limits' @> '[{"code":"whatsapp_usage","commercialUsage":null,"available":null,"enforcementReady":false,"observations":[
       {"sourceCode":"recorded_inbound_completed","coverage":"received_term_cohort_current_processing_state","observedValue":1},
       {"sourceCode":"recorded_outbound_queued","coverage":"unambiguous_source_linked_queue_cohort","observedValue":10},
       {"sourceCode":"recorded_outbound_provider_acknowledged","unitCode":"distinct_provider_message_identities","coverage":"qualified_recorded_provider_identity_not_delivery","observedValue":3},
       {"sourceCode":"recorded_outbound_identity_unqualified","coverage":"ambiguous_identity_excluded_from_acknowledged","observedValue":2}]}]'::jsonb
       and v_a_readiness @> '{"quotaMeasurementVerified":false,"enforcementReady":false}'::jsonb,
     'diagnostics',jsonb_build_object('a',v_a-'meterReadiness','b',v_b_usage-'meterReadiness',
       'claimed',v_claimed,'crossTenantDenied',v_cross_tenant_denied,'sourceDeletedPreserved',v_deleted_preserved,'unchanged',v_before=v_after));
   raise exception 'Rollback WhatsApp activity evidence proof' using errcode='ZX926';
 exception when sqlstate 'ZX926' then return v_result;
 end;
end;
$wa_proof$;
create temp table branch_whatsapp_proof as select pg_temp.prove_branch_whatsapp_activity() proof;
select extensions.diag((proof->'diagnostics')::text) from branch_whatsapp_proof
 where not (proof @> '{"inbound":true,"queue":true,"ack":true,"scope":true,"missing":true,"contract":true}'::jsonb);
select extensions.ok((select proof @> '{"inbound":true}' from branch_whatsapp_proof),
 'Inbound processing retry changes one message state without inflating current-term message counts, with exact Branch isolation');
select extensions.ok((select proof @> '{"queue":true,"scope":true}' from branch_whatsapp_proof),
 'Outbound queue evidence excludes mismatched/missing source links, rejects new cross-Business references, preserves source deletion and never mutates queue');
select extensions.ok((select proof @> '{"ack":true}' from branch_whatsapp_proof),
 'Provider acknowledgements are deduplicated by identity, use sent time, exclude conflicting Branch/term and missing IDs, and are not delivery proof');
select extensions.ok((select proof @> '{"missing":true,"contract":true}' from branch_whatsapp_proof),
 'WhatsApp cohort and provider evidence is unavailable without current paid term and never supplies commercial usage or enforcement');
select extensions.ok(exists(select 1 from pg_constraint c where c.conrelid='public.outbound_notifications'::regclass
 and c.conname='outbound_notifications_source_message_same_tenant' and c.contype='f' and not c.convalidated),
 'New outbound source integrity is enforced without pretending legacy records were validated');
select extensions.ok(not exists(select 1 from (values('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.branch_whatsapp_activity_internal(uuid,uuid,timestamptz,timestamptz)','EXECUTE')
   or has_table_privilege(role_name,'sellertray_private.whatsapp_outbound_observation_sources','SELECT')),
 'WhatsApp observation authority remains private behind the existing verified Branch preview');

-- Current resource observations are deliberately separate from the unresolved
-- commercial seat/device definition. Exercise a clean synthetic Business and
-- its real invitation/role lifecycle entirely inside one rollback.
create function pg_temp.prove_branch_staff_and_device_evidence() returns jsonb language plpgsql as $resource_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 v_tenant uuid:=gen_random_uuid();
 v_main uuid;
 v_sibling uuid:=gen_random_uuid();
 v_inactive uuid:=gen_random_uuid();
 v_other_branch uuid;
 v_fallback uuid:=gen_random_uuid();
 v_multi uuid:=gen_random_uuid();
 v_deny uuid:=gen_random_uuid();
 v_removed uuid:=gen_random_uuid();
 v_promoted uuid:=gen_random_uuid();
 v_manager uuid:=gen_random_uuid();
 v_pending uuid:=gen_random_uuid();
 v_other_staff uuid:=gen_random_uuid();
 v_invitation uuid;
 v_reg_main uuid;
 v_reg_sibling uuid;
 v_reg_extra uuid:=gen_random_uuid();
 v_reg_inactive uuid:=gen_random_uuid();
 v_a jsonb;
 v_b jsonb;
 v_inactive_evidence jsonb;
 v_other jsonb;
 v_after jsonb;
 v_result jsonb;
 v_missing_scope_denied boolean:=false;
 v_staff_denied boolean:=false;
 v_other_denied boolean:=false;
 v_audit_before bigint;
 v_invites_before jsonb;
 v_members_before jsonb;
 v_read_only boolean;
begin
 select * into strict f from c2_legal_proof_fixture;
 select id into strict v_other_branch from public.branches where tenant_id=f.other_tenant_id and is_default;
 begin
   insert into public.tenants(id,name,slug,merchant_code,subscription_status)
     values(v_tenant,'Synthetic seat proof','c2-seat-'||left(v_tenant::text,8),'CST','active');
   update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null where tenant_id=v_tenant;
   select id into strict v_main from public.branches where tenant_id=v_tenant and is_default;
   insert into public.branches(id,tenant_id,code,name,is_default,is_active)
     values(v_sibling,v_tenant,'SECOND','Sibling',false,true),(v_inactive,v_tenant,'INACTIVE','Inactive',false,false);
   insert into auth.users(id,email,aud,role,created_at,updated_at)
     select x,'seat-proof-'||x::text||'@example.com','authenticated','authenticated',now(),now()
     from unnest(array[v_fallback,v_multi,v_deny,v_removed,v_promoted,v_manager,v_pending,v_other_staff]) x;
   insert into public.tenant_members(tenant_id,user_id,role)
     values(v_tenant,f.owner_id,'owner'),(v_tenant,v_fallback,'staff'),(v_tenant,v_multi,'staff'),
       (v_tenant,v_deny,'staff'),(v_tenant,v_removed,'staff'),(v_tenant,v_promoted,'staff'),
       (v_tenant,v_manager,'manager'),(f.other_tenant_id,v_other_staff,'staff'),(f.other_tenant_id,v_multi,'staff');
   insert into public.branch_user_access(tenant_id,branch_id,user_id,can_operate)
     values(v_tenant,v_main,v_multi,true),(v_tenant,v_sibling,v_multi,true),(v_tenant,v_inactive,v_multi,true),
       (v_tenant,v_main,v_deny,false),(v_tenant,v_sibling,v_deny,true),
       (v_tenant,v_main,v_removed,true),(v_tenant,v_main,v_promoted,true);
   -- Invite an existing Auth identity through the actual invitation command.
   -- Its existence does not itself grant membership or Branch scope.
   v_invitation:=(public.invite_orderdesk_team_member(v_tenant,f.owner_id,
       'seat-proof-'||v_pending::text||'@example.com','staff')->>'invitationId')::uuid;
   perform public.invite_orderdesk_team_member(v_tenant,f.owner_id,'seat-manager-pending@example.com','manager');
   insert into public.tenant_invitations(tenant_id,email,role,status,invited_by_user_id,expires_at,accepted_user_id)
     values(v_tenant,'seat-expired-pending@example.com','staff','pending',f.owner_id,now()-interval '1 day',null),
       (v_tenant,'seat-expired@example.com','staff','expired',f.owner_id,now()-interval '1 day',null),
       (v_tenant,'seat-cancelled@example.com','staff','cancelled',f.owner_id,now()+interval '1 day',null),
       (v_tenant,'seat-declined@example.com','staff','declined',f.owner_id,now()+interval '1 day',null),
       (v_tenant,'seat-accepted@example.com','staff','accepted',f.owner_id,now()+interval '1 day',v_removed),
       (f.other_tenant_id,'seat-other-pending@example.com','staff','pending',f.outsider_id,now()+interval '1 day',null);

   select id into strict v_reg_main from public.sellertray_registers where tenant_id=v_tenant and branch_id=v_main and is_default;
   select id into strict v_reg_sibling from public.sellertray_registers where tenant_id=v_tenant and branch_id=v_sibling and is_default;
   insert into public.sellertray_registers(id,tenant_id,branch_id,code,name,is_default,is_active)
     values(v_reg_extra,v_tenant,v_main,'EXTRA','Extra register',false,true),
       (v_reg_inactive,v_tenant,v_main,'RETIRED','Inactive register',false,false);
   -- A register can retain an active printer flag after deactivation.
   -- Count configuration accurately rather than claiming installed devices.
   insert into public.sellertray_printers(tenant_id,branch_id,register_id,display_name,transport,
       hardware_identifier,paper_width_mm,is_default,is_active,created_by_user_id)
     values(v_tenant,v_main,v_reg_main,'Printer one','bluetooth','seat-printer-1',58,false,true,f.owner_id),
       (v_tenant,v_main,v_reg_inactive,'Printer on inactive register','bluetooth','seat-printer-2',58,false,true,f.owner_id),
       (v_tenant,v_main,v_reg_extra,'Inactive printer','bluetooth','seat-printer-3',58,false,false,f.owner_id),
       (v_tenant,v_sibling,v_reg_sibling,'Sibling printer','bluetooth','seat-printer-4',58,false,true,f.owner_id);
   insert into public.sellertray_cash_shifts(tenant_id,branch_id,register_id,status,currency,opening_cash,opened_by_user_id)
     values(v_tenant,v_main,v_reg_main,'open','NGN',0,v_fallback),
       (v_tenant,v_sibling,v_reg_sibling,'open','NGN',0,v_multi);
   insert into public.sellertray_cash_shifts(tenant_id,branch_id,register_id,status,currency,opening_cash,
       opened_by_user_id,expected_cash,declared_cash,variance,closed_by_user_id,closed_at)
     values(v_tenant,v_main,v_reg_extra,'closed','NGN',0,v_manager,0,0,0,v_manager,now());

   select count(*) into v_audit_before from public.sellertray_membership_events where tenant_id=v_tenant;
   select jsonb_agg(to_jsonb(i) order by i.id) into v_invites_before from public.tenant_invitations i where i.tenant_id=v_tenant;
   select jsonb_agg(to_jsonb(m) order by m.user_id) into v_members_before from public.tenant_members m where m.tenant_id=v_tenant;
   v_a:=public.get_sellertray_branch_purchase_preview_service(v_tenant,v_main,f.owner_id)->'usageEvidence';
   v_b:=sellertray_private.branch_usage_evidence_internal(v_tenant,v_sibling,null);
   v_inactive_evidence:=sellertray_private.branch_usage_evidence_internal(v_tenant,v_inactive,null);
   v_other:=sellertray_private.branch_usage_evidence_internal(f.other_tenant_id,v_other_branch,null);
   v_read_only:=v_audit_before=(select count(*) from public.sellertray_membership_events where tenant_id=v_tenant)
     and v_invites_before=(select jsonb_agg(to_jsonb(i) order by i.id) from public.tenant_invitations i where i.tenant_id=v_tenant)
     and v_members_before=(select jsonb_agg(to_jsonb(m) order by m.user_id) from public.tenant_members m where m.tenant_id=v_tenant);
   begin
     perform sellertray_private.branch_usage_evidence_internal(f.other_tenant_id,v_main,null);
   exception when insufficient_privilege then v_missing_scope_denied:=true; end;
   begin
     perform public.get_sellertray_branch_purchase_preview_service(v_tenant,v_main,v_multi);
   exception when insufficient_privilege then v_staff_denied:=true; end;
   begin
     perform public.get_sellertray_branch_purchase_preview_service(v_tenant,v_main,v_other_staff);
   exception when insufficient_privilege then v_other_denied:=true; end;

   -- Acceptance grants a current membership, with the existing fallback;
   -- the invitation ceases to be pending. Role/removal use canonical writes.
   perform public.accept_orderdesk_team_invitation(v_invitation,v_pending);
   perform public.change_orderdesk_team_member(v_tenant,f.owner_id,v_removed,'remove',null);
   perform public.change_orderdesk_team_member(v_tenant,f.owner_id,v_promoted,'set_role','manager');
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal2')::text,true);
   perform public.set_sellertray_member_branch_access(v_tenant,v_fallback,v_main,false);
   v_after:=sellertray_private.branch_usage_evidence_internal(v_tenant,v_main,null);
   v_result:=jsonb_build_object(
     'branchScope',v_a @> '{"staffWithReadAccess":4,"staffWithOperatingScope":4,"staffWithExplicitOperatingScope":3,"staffWithDefaultOperatingScope":1,"staffWithReadScopeOnly":0}'::jsonb
       and v_b @> '{"staffWithReadAccess":2,"staffWithOperatingScope":2,"staffWithExplicitOperatingScope":2,"staffWithDefaultOperatingScope":0,"staffWithReadScopeOnly":0}'::jsonb
       and v_inactive_evidence @> '{"staffWithReadAccess":1,"staffWithOperatingScope":0,"staffWithExplicitOperatingScope":0,"staffWithDefaultOperatingScope":0,"staffWithReadScopeOnly":1}'::jsonb
       and v_other @> '{"staffWithReadAccess":2,"staffWithOperatingScope":2,"staffWithDefaultOperatingScope":2}'::jsonb,
     'businessContext',v_a->'staffPopulationContext' @> '{"scopeKind":"business","currentCashierMemberships":5,"currentManagerMemberships":1,"currentOwnerMemberships":1,"unexpiredPendingCashierInvitations":1,"unexpiredPendingManagerInvitations":1}'::jsonb
       and v_a->'staffPopulationContext'=v_b->'staffPopulationContext'
       and v_other->'staffPopulationContext' @> '{"currentCashierMemberships":2,"currentManagerMemberships":0,"currentOwnerMemberships":1,"unexpiredPendingCashierInvitations":1,"unexpiredPendingManagerInvitations":0}'::jsonb,
     'lifecycle',v_after @> '{"staffWithReadAccess":2,"staffWithOperatingScope":2,"staffWithExplicitOperatingScope":1,"staffWithDefaultOperatingScope":1,"staffWithReadScopeOnly":0}'::jsonb
       and v_after->'staffPopulationContext' @> '{"currentCashierMemberships":4,"currentManagerMemberships":2,"currentOwnerMemberships":1,"unexpiredPendingCashierInvitations":0,"unexpiredPendingManagerInvitations":1}'::jsonb
       and not exists(select 1 from public.branch_user_access a where a.tenant_id=v_tenant and a.user_id=v_removed)
       and exists(select 1 from public.sellertray_membership_events m where m.tenant_id=v_tenant and m.invitation_id=v_invitation and m.event_type='invitation_accepted'),
     'devices',v_a @> '{"activeRegisters":2,"registersWithOpenShifts":1,"activePrinterRecords":2,"activePrintersOnActiveRegisters":1,"verifiedPosInstallations":null}'::jsonb
       and v_b @> '{"activeRegisters":1,"registersWithOpenShifts":1,"activePrinterRecords":1,"activePrintersOnActiveRegisters":1,"verifiedPosInstallations":null}'::jsonb
       and v_inactive_evidence @> '{"registersWithOpenShifts":0,"activePrinterRecords":0,"activePrintersOnActiveRegisters":0,"verifiedPosInstallations":null}'::jsonb,
     'authority',v_missing_scope_denied and v_staff_denied and v_other_denied and v_read_only,
     'contract',v_a @> '{"termId":null,"quotaMeasurementVerified":false,"enforcementReady":false}'::jsonb
       and v_a->'meterReadiness'->'limits' @> '[
         {"code":"staff_seats","commercialUsage":null,"available":null,"enforcementReady":false,"observations":[
           {"sourceCode":"staff_branch_operating_scope","observedValue":4,"coverage":"branch_permission_not_commercial_availability"},
           {"sourceCode":"staff_default_operating_scope","observedValue":1,"coverage":"operating_scope_default_subset"}]},
         {"code":"device_count","commercialUsage":null,"available":null,"enforcementReady":false,"observations":[
           {"sourceCode":"register_records_with_open_shift","observedValue":1,"unitCode":"registers"},
           {"sourceCode":"verified_pos_installations","observationState":"unavailable","observedValue":null,"coverage":"durable_branch_installation_identity_unavailable"}]}]'::jsonb,
     'diagnostics',jsonb_build_object('main',v_a,'sibling',v_b,'inactive',v_inactive_evidence,'other',v_other,'after',v_after));
   raise exception 'Rollback current resource observation proof' using errcode='ZX927';
 exception when sqlstate 'ZX927' then return v_result;
 end;
end;
$resource_proof$;
create temp table branch_resource_proof as select pg_temp.prove_branch_staff_and_device_evidence() proof;
select extensions.diag((proof->'diagnostics')::text) from branch_resource_proof
 where not (proof @> '{"branchScope":true,"businessContext":true,"lifecycle":true,"devices":true,"authority":true,"contract":true}'::jsonb);
select extensions.ok((select proof @> '{"branchScope":true}' from branch_resource_proof),
 'Cashier scope is exact to Business and Branch, partitions explicit/default operating permissions, and distinguishes inactive historical read access');
select extensions.ok((select proof @> '{"businessContext":true}' from branch_resource_proof),
 'Business membership roles and unexpired pending invitation records are separate from Branch seats and exclude other Businesses and nonpending or expired invitations');
select extensions.ok((select proof @> '{"lifecycle":true}' from branch_resource_proof),
 'Governed invitation acceptance, staff removal, manager promotion and explicit denial update the current scope without erasing membership history');
select extensions.ok((select proof @> '{"devices":true}' from branch_resource_proof),
 'Logical registers, open shifts and printer configuration preserve exact Branch scope and never assert physical POS installation usage');
select extensions.ok((select proof @> '{"authority":true,"contract":true}' from branch_resource_proof),
 'Current resource observations are read-only, deny unauthorized preview, distinguish unavailable installation evidence and never activate a quota');
select extensions.ok(not exists(select 1 from (values('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.branch_staff_population_internal(uuid,uuid,timestamptz)','EXECUTE')),
 'Staff population helper remains private behind the existing verified Branch preview');

-- Qualify explicit changed-price treatment in a subtransaction, retaining
-- the original unchanged-price renewal fixture for the full lifecycle proof.
create function pg_temp.prove_renewal_price_treatment() returns jsonb language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 r renewal%rowtype;
 v_price uuid;
 v_offer jsonb;
 v_id uuid;
 v_withdraw uuid;
 v_cmd uuid:=gen_random_uuid();
 v_renew_cmd uuid:=gen_random_uuid();
 v_result jsonb;
 v_order uuid;
 v_proof jsonb;
 v_denied boolean:=false;
 v_mfa_denied boolean:=false;
 v_withdraw_denied boolean:=false;
 v_conflict boolean:=false;
 v_replay boolean;
 v_unapproved_preview boolean;
 v_approved_preview boolean;
 v_withdrawn_preview boolean;
 v_pending_preview boolean;
 v_grandfather_price uuid;
 v_grandfather_offer jsonb;
 v_grandfather_preview jsonb;
 v_grandfather_decision uuid;
 v_grandfather_result jsonb;
 v_grandfather_proof boolean;
 v_grandfather_cmd uuid:=gen_random_uuid();
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict r from renewal;
 begin
   -- Published merchant-specific price uses the canonical resolver, but
   -- does not by itself change an existing subscriber's renewal treatment.
   v_price:=public.publish_sellertray_commercial_v2_price_override_admin(
     f.tenant_id,(select source_price_version_id from public.sellertray_commercial_order_price_snapshots
       where id=(r.old_a->>'commercial_order_line_id')::uuid),
     9500,now()-interval '1 second',null,'Synthetic renewal override proof',gen_random_uuid(),f.admin_id);
   select a into strict v_offer from jsonb_array_elements(public.get_sellertray_branch_purchase_preview_service(
     r.tenant_id,r.branch_id,f.owner_id)->'options') a
     where a->>'subscriptionPriceVersionId'=v_price::text and a->>'isDefault'='true';
   v_unapproved_preview:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal') @>
     jsonb_build_object('predecessorId',r.prior_id,'status','subscriber_treatment_required','options','[]'::jsonb,'renewalEnabled',false);
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,v_renew_cmd,f.owner_id);
   exception when check_violation then v_denied:=true;
   end;
   perform set_config('request.jwt.claim.sub',f.admin_id::text,true);
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.admin_id,'role','authenticated','aal','aal1')::text,true);
   begin
     perform sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,v_price,'Synthetic next renewal approval',v_cmd);
   exception when insufficient_privilege then v_mfa_denied:=true;
   end;
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.admin_id,'role','authenticated','aal','aal2')::text,true);
   -- Roll back a complete grandfathered commitment independently, then
   -- continue the changed-price proof on the same original subscription.
   begin
     select source_price_version_id into strict v_grandfather_price from public.sellertray_commercial_order_price_snapshots
       where id=(r.old_a->>'commercial_order_line_id')::uuid;
     v_grandfather_decision:=sellertray_private.record_branch_renewal_price_decision_internal(
       r.tenant_id,r.prior_id,v_grandfather_price,'Synthetic grandfather approval',gen_random_uuid());
     v_grandfather_preview:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id);
     select a into strict v_grandfather_offer from jsonb_array_elements(v_grandfather_preview->'renewal'->'options') a
       where a->>'subscriptionPriceVersionId'=v_grandfather_price::text and a->>'isDefault'='true';
     v_grandfather_result:=sellertray_private.create_merchant_branch_renewal_internal(
       r.tenant_id,r.branch_id,r.prior_id,v_grandfather_offer,v_grandfather_cmd,f.owner_id);
     v_grandfather_proof:=(v_grandfather_result->>'totalGrossAmount')::numeric=10000
       and not exists(select 1 from jsonb_array_elements(v_grandfather_preview->'options') a
         where a->>'subscriptionPriceVersionId'=v_grandfather_price::text)
       and exists(select 1 from public.sellertray_commercial_order_price_snapshots l
         where l.tenant_id=r.tenant_id and l.commercial_order_id=(v_grandfather_result->>'commercialOrderId')::uuid
         and l.branch_id=r.branch_id and l.line_type='branch_subscription'
         and l.source_price_version_id=v_grandfather_price and l.gross_amount=10000)
       and exists(select 1 from sellertray_private.branch_renewal_price_receipts x
         where x.tenant_id=r.tenant_id and x.commercial_order_id=(v_grandfather_result->>'commercialOrderId')::uuid
         and x.decision_id=v_grandfather_decision)
       and sellertray_private.create_merchant_branch_renewal_internal(
         r.tenant_id,r.branch_id,r.prior_id,v_grandfather_offer,v_grandfather_cmd,f.owner_id)
         @>jsonb_build_object('commercialOrderId',v_grandfather_result->>'commercialOrderId','idempotentReplay',true)
       and r.old_a=(select to_jsonb(s) from expansion_terms s where s.id=r.prior_id)
       and r.old_b=(select to_jsonb(s) from expansion_terms s where s.branch_id<>r.branch_id);
     raise exception 'Rollback grandfather proof' using errcode='ZX915';
   exception when sqlstate 'ZX915' then null;
   end;
   v_id:=sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,v_price,'Synthetic next renewal approval',v_cmd);
   v_approved_preview:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal') @>
     jsonb_build_object('predecessorId',r.prior_id,'status','offer_available','options',jsonb_build_array(v_offer),'renewalEnabled',false);
   v_replay:=v_id=sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,v_price,'Synthetic next renewal approval',v_cmd);
   begin
     perform sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,null,'Conflicting command facts',v_cmd);
   exception when unique_violation then v_conflict:=true;
   end;
   v_withdraw:=sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,null,'Synthetic withdrawal proof',gen_random_uuid());
   v_withdrawn_preview:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal') @>
     '{"status":"subscriber_treatment_required","options":[]}'::jsonb;
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,v_renew_cmd,f.owner_id);
   exception when check_violation then v_withdraw_denied:=true;
   end;
   v_id:=sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,v_price,'Synthetic reapproval proof',gen_random_uuid());
   v_result:=sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,v_renew_cmd,f.owner_id);
   v_order:=(v_result->>'commercialOrderId')::uuid;
   perform sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,null,'Synthetic later withdrawal proof',gen_random_uuid());
   v_pending_preview:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal') @>
     '{"status":"renewal_pending","options":[]}'::jsonb;
   v_proof:=jsonb_build_object(
     'grandfatheredCommitment',v_grandfather_proof,
     'previewUnapproved',v_unapproved_preview,'previewApproved',v_approved_preview,
     'previewWithdrawn',v_withdrawn_preview,'previewPending',v_pending_preview,
     'unapprovedDenied',v_denied,'mfaDenied',v_mfa_denied,'withdrawnDenied',v_withdraw_denied,
     'decisionReplay',v_replay,'conflictDenied',v_conflict,
     'exactPrice',(v_result->>'totalGrossAmount')::numeric=9500,
     'receipt',exists(select 1 from sellertray_private.branch_renewal_price_receipts
       where tenant_id=r.tenant_id and commercial_order_id=v_order and decision_id=v_id),
     'replayAfterWithdrawal',sellertray_private.create_merchant_branch_renewal_internal(
       r.tenant_id,r.branch_id,r.prior_id,v_offer,v_renew_cmd,f.owner_id) @>
       jsonb_build_object('commercialOrderId',v_order,'idempotentReplay',true),
     'historyUnchanged',r.old_a=(select to_jsonb(s) from expansion_terms s where s.id=r.prior_id)
       and r.old_b=(select to_jsonb(s) from expansion_terms s where s.branch_id<>r.branch_id),
     'noTerm',not exists(select 1 from public.sellertray_branch_subscriptions
       where tenant_id=r.tenant_id and commercial_order_id=v_order),
     'audit',exists(select 1 from public.platform_admin_audit a where a.tenant_id=r.tenant_id
       and a.actor_user_id=f.admin_id and a.action='sellertray_record_branch_renewal_price_decision'
       and a.detail->>'decisionId'=v_id::text)
   );
   raise exception 'Rollback renewal pricing treatment proof' using errcode='ZX914';
 exception when sqlstate 'ZX914' then return v_proof;
 end;
end;
$proof$;
select extensions.ok(pg_temp.prove_renewal_price_treatment() @>
 '{"grandfatheredCommitment":true,"previewUnapproved":true,"previewApproved":true,"previewWithdrawn":true,"previewPending":true,"unapprovedDenied":true,"mfaDenied":true,"withdrawnDenied":true,"decisionReplay":true,"conflictDenied":true,"exactPrice":true,"receipt":true,"replayAfterWithdrawal":true,"historyUnchanged":true,"noTerm":true,"audit":true}',
 'Changed renewal price needs explicit scoped MFA approval; withdrawal, replay and history are governed');
select extensions.ok(not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.record_branch_renewal_price_decision_internal(uuid,uuid,uuid,text,uuid)','EXECUTE')
 or has_table_privilege(role_name,'sellertray_private.branch_renewal_price_decisions','SELECT')
 or has_table_privilege(role_name,'sellertray_private.branch_renewal_price_receipts','SELECT')
 or has_table_privilege(role_name,'sellertray_private.branch_grandfather_commands','SELECT')
 or has_function_privilege(role_name,'sellertray_private.resolve_branch_grandfather_command_internal(uuid,uuid,uuid,uuid,uuid,text,text,timestamptz)','EXECUTE')),
 'Renewal treatment decision, receipt and command remain private until approved entry');

-- Qualify a different plan at the next term boundary, independently of the
-- unchanged-price end-to-end fixture. All synthetic changes roll back.
create function pg_temp.prove_branch_plan_migration() returns jsonb language plpgsql as $migration_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 r renewal%rowtype;
 v_plan uuid:=gen_random_uuid();
 v_version uuid:=gen_random_uuid();
 v_price uuid:=gen_random_uuid();
 v_offer jsonb;
 v_impact jsonb;
 v_decision uuid;
 v_result jsonb;
 v_order uuid;
 v_form uuid;
 v_package uuid;
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_method uuid;
 v_unapproved boolean:=false;
 v_stale boolean:=false;
 v_scope_denied boolean:=false;
 v_scope_preview boolean:=false;
 v_after_approval_denied boolean:=false;
 v_preview boolean;
 v_proof jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict r from renewal;
 begin
   insert into public.sellertray_plan_profiles(id,code,default_display_name,status,created_by_user_id)
     values(v_plan,'c2_legal_migration','Synthetic next plan','active',f.admin_id);
   insert into public.sellertray_plan_profile_versions(id,plan_profile_id,version,status,display_name,description,merchant_summary,
     allowed_billing_cycles,effective_from,change_reason,created_by_user_id,published_by_user_id,published_at)
     values(v_version,v_plan,1,'published','Synthetic next plan','Synthetic plan for boundary proof','Next plan',
       array['yearly']::text[],now()-interval '1 day','Synthetic migration proof',f.admin_id,f.admin_id,now());
   insert into public.sellertray_commercial_price_versions(id,price_kind,charge_type_code,plan_profile_version_id,
     billing_cycle,currency,gross_amount,effective_from,status,change_reason,created_by_user_id,approved_by_user_id,approved_at,price_scope)
     values(v_price,'subscription','branch_subscription',v_version,'yearly','NGN',11000,now()-interval '1 day','published',
       'Synthetic migration price',f.admin_id,f.admin_id,now(),'standard');
   select a into strict v_offer from jsonb_array_elements(public.get_sellertray_branch_purchase_preview_service(
     r.tenant_id,r.branch_id,f.owner_id)->'options') a where a->>'subscriptionPriceVersionId'=v_price::text and a->>'isDefault'='true';
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,gen_random_uuid(),f.owner_id);
   exception when check_violation then v_unapproved:=true;
   end;
   v_impact:=sellertray_private.branch_scoped_plan_impact_internal(r.tenant_id,r.prior_id,v_version);
   if not (public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'planChangeReviews'
      @>jsonb_build_array(v_impact)) then
     raise exception 'Expected proposed impact before approval';
   end if;
   perform set_config('request.jwt.claim.sub',f.admin_id::text,true);
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.admin_id,'role','authenticated','aal','aal2')::text,true);
   begin
     perform sellertray_private.record_branch_plan_migration_internal(r.tenant_id,r.prior_id,v_price,
       'Synthetic stale impact',gen_random_uuid(),v_impact||'{"usageVerified":true}'::jsonb);
   exception when check_violation then v_stale:=true;
   end;
   -- A future target override must be reviewed even if the base grants
   -- and current usage look nonrestrictive. Roll back just this scenario.
   begin
     insert into public.sellertray_commercial_entitlement_override_versions(
       tenant_id,plan_profile_version_id,override_kind,feature_code,enabled,effective_from,change_reason,created_by_user_id)
     values(r.tenant_id,v_version,'feature','catalogue',false,clock_timestamp()+interval '1 day',
       'Synthetic future target override',f.admin_id);
     v_scope_preview:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'planChangeReviews')
       @> jsonb_build_array(jsonb_build_object('targetPlanVersionId',v_version,'restrictive',true,'effectiveEntitlementReviewRequired',true));
     begin
       perform sellertray_private.record_branch_plan_migration_internal(r.tenant_id,r.prior_id,v_price,
         'Synthetic override approval',gen_random_uuid(),
         sellertray_private.branch_scoped_plan_impact_internal(r.tenant_id,r.prior_id,v_version));
     exception when check_violation then v_scope_denied:=true;
     end;
     raise exception 'Rollback override review scenario' using errcode='ZX918';
   exception when sqlstate 'ZX918' then null;
   end;
   v_decision:=sellertray_private.record_branch_plan_migration_internal(r.tenant_id,r.prior_id,v_price,
     'Synthetic plan migration approval',gen_random_uuid(),v_impact);
   -- New scoped evidence after approval must invalidate the offered change,
   -- without deleting the original decision.
   begin
     insert into public.sellertray_commercial_entitlement_override_versions(
       tenant_id,plan_profile_version_id,override_kind,feature_code,enabled,effective_from,change_reason,created_by_user_id)
     values(r.tenant_id,f.plan_version_id,'feature','catalogue',true,clock_timestamp(),
       'Synthetic new predecessor override',f.admin_id);
     begin
       perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,
         v_offer,gen_random_uuid(),f.owner_id);
     exception when check_violation then v_after_approval_denied:=true;
     end;
     raise exception 'Rollback changed scope scenario' using errcode='ZX919';
   exception when sqlstate 'ZX919' then null;
   end;
   v_preview:=(public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id)->'renewal') @>
     jsonb_build_object('options',jsonb_build_array(v_offer),'planMigrationImpact',v_impact);
   v_result:=sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,gen_random_uuid(),f.owner_id);
   v_order:=(v_result->>'commercialOrderId')::uuid;
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   v_form:=public.issue_sellertray_commercial_order_form_admin(r.tenant_id,v_order,null,f.template_id,
     'migration-form-'||left(r.tenant_id::text,8),null,'Synthetic plan migration',f.admin_id);
   v_package:=public.create_sellertray_agreement_package(r.tenant_id,v_form,f.later_master_id);
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal2')::text,true);
   perform public.confirm_sellertray_agreement_package_reviewed(r.tenant_id,v_form,v_package,
     (select package_fingerprint from public.sellertray_agreement_packages where id=v_package),
     'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id);
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   select s.* into strict v_term from public.sellertray_branch_subscriptions s
     where s.tenant_id=r.tenant_id and s.commercial_order_id=v_order;
   select method into strict v_method from earned;
   perform public.select_sellertray_commercial_payment_method(r.tenant_id,v_term.installment_obligation_id,v_method,gen_random_uuid(),f.admin_id);
   perform public.record_sellertray_c2_direct_payment_confirmation(r.tenant_id,v_term.installment_obligation_id,v_method,
     'migration-'||left(r.tenant_id::text,8),11000,now(),'Synthetic prepaid migration','{}',gen_random_uuid(),f.admin_id);
   set constraints public.c2_after_direct_confirmation immediate;
   v_proof:=jsonb_build_object('unapprovedDenied',v_unapproved,'staleImpactDenied',v_stale,'preview',v_preview,
     'scopeDenied',v_scope_denied,'scopePreview',v_scope_preview,'afterApprovalDenied',v_after_approval_denied,
     'exactPrice',(v_result->>'totalGrossAmount')::numeric=11000,
     'receipt',sellertray_private.branch_plan_migration_receipt_valid_internal(r.tenant_id,v_order,r.prior_id,r.branch_id,v_version),
     'pending',exists(select 1 from public.sellertray_branch_subscriptions s
       join sellertray_private.prepaid_branch_renewals q on q.successor_id=s.id
       where s.id=v_term.id and s.lifecycle_status='pending' and s.activated_at is null and q.due_at=r.deadline
         and s.plan_profile_version_id=v_version),
     'historyUnchanged',r.old_a=(select to_jsonb(s) from expansion_terms s where s.id=r.prior_id)
       and r.old_b=(select to_jsonb(s) from expansion_terms s where s.branch_id<>r.branch_id),
     'noEarlyActivation',sellertray_private.process_due_branch_renewals_internal(r.tenant_id,10) @> '{"processed":0,"activated":0}');
   raise exception 'Rollback plan migration proof' using errcode='ZX916';
 exception when sqlstate 'ZX916' then return v_proof;
 end;
end;
$migration_proof$;
select extensions.ok(pg_temp.prove_branch_plan_migration() @>
 '{"unapprovedDenied":true,"staleImpactDenied":true,"preview":true,"scopeDenied":true,"scopePreview":true,"afterApprovalDenied":true,"exactPrice":true,"receipt":true,"pending":true,"historyUnchanged":true,"noEarlyActivation":true}',
 'Explicit nonrestrictive plan change needs exact reviewed impact, settles at the next Branch anniversary and preserves history');

-- A catalogue withdrawal is not a revocation of an already bought term.
-- Prove the active/prepaid, expired/fresh and active-commitment/late-payment
-- paths using the same approved replacement and immutable receipt. The test
-- clock is advanced only inside this rollback subtransaction.
create function pg_temp.prove_withdrawn_plan_replacement(p_mode text) returns jsonb language plpgsql as $withdrawal_proof$
declare
 f c2_legal_proof_fixture%rowtype;
 r renewal%rowtype;
 v_plan uuid:=gen_random_uuid();
 v_version uuid:=gen_random_uuid();
 v_price uuid:=gen_random_uuid();
 v_old_version uuid;
 v_old_price uuid;
 v_offer jsonb;
 v_preview jsonb;
 v_impact jsonb;
 v_decision uuid;
 v_order uuid;
 v_form uuid;
 v_package uuid;
 v_cmd uuid:=gen_random_uuid();
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_method uuid;
 v_old_cutoff timestamptz;
 v_target_cutoff timestamptz;
 v_start timestamptz;
 v_fn regprocedure;
 v_body text;
 v_before jsonb;
 v_after jsonb;
 v_prior_before jsonb;
 v_sibling_before jsonb;
 v_pending boolean:=false;
 v_guard_denied boolean:=false;
 v_new_order_denied boolean:=false;
 v_old_price_denied boolean:=false;
 v_unapproved_denied boolean:=false;
 v_mfa_denied boolean:=false;
 v_target_guard_denied boolean:=false;
 v_no_unapproved_offer boolean:=false;
 v_active_unchanged boolean:=false;
 v_impact_visible boolean:=false;
 v_reviewed boolean:=false;
 v_replay boolean:=false;
 v_paid_result jsonb;
 v_proof jsonb;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict r from renewal;
 select method into strict v_method from earned;
 select s.plan_profile_version_id,l.source_price_version_id,to_jsonb(s) into strict v_old_version,v_old_price,v_prior_before
   from expansion_terms s join public.sellertray_commercial_order_price_snapshots l on l.id=s.commercial_order_line_id
   where s.id=r.prior_id;
 select to_jsonb(s) into strict v_sibling_before from expansion_terms s where s.branch_id<>r.branch_id;
 v_start:=case when p_mode='prepaid' then r.deadline else r.deadline+interval '2 days' end;
 begin
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   v_before:=public.resolve_sellertray_branch_entitlement(r.tenant_id,r.branch_id,clock_timestamp());
   begin
     perform public.retire_sellertray_plan_profile_version_admin(v_old_version,
       (v_prior_before->>'committed_at')::timestamptz,'Synthetic retroactive cutoff attempt',f.admin_id);
   exception when check_violation then v_guard_denied:=true;
   end;
   -- The existing catalogue convention withdraws new offers on actual
   -- retirement even if the historical cutoff is scheduled for tomorrow.
   v_old_cutoff:=clock_timestamp()+interval '1 day';
   perform public.retire_sellertray_plan_profile_version_admin(v_old_version,v_old_cutoff,
     'Synthetic withdrawn predecessor',f.admin_id);
   v_after:=public.resolve_sellertray_branch_entitlement(r.tenant_id,r.branch_id,clock_timestamp());
   v_active_unchanged:=v_before @> jsonb_build_object('effectiveStatus','active','planProfileVersionId',v_old_version)
     and v_after @> jsonb_build_object('effectiveStatus','active','planProfileVersionId',v_old_version)
     and v_before->'features'=v_after->'features' and v_before->'capabilities'=v_after->'capabilities'
     and v_before->'limits'=v_after->'limits'
     and v_prior_before=(select to_jsonb(s) from expansion_terms s where s.id=r.prior_id)
     and v_sibling_before=(select to_jsonb(s) from expansion_terms s where s.branch_id<>r.branch_id);
   -- Old price rows are still valid historical identities: the canonical
   -- new-order gate, not mere browser filtering, must prevent reuse.
   begin
     perform public.create_sellertray_c2_branch_commercial_order(r.tenant_id,'NGN',jsonb_build_array(
       jsonb_build_object('branchId',r.branch_id,'planProfileVersionId',v_old_version,'billingCycle','yearly',
         'setupRequired',false,'supersedesBranchSubscriptionId',r.prior_id)),
       'withdrawn-old-attempt-'||left(r.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id);
   exception when check_violation then v_new_order_denied:=true;
   end;
   insert into public.sellertray_plan_profiles(id,code,default_display_name,status,created_by_user_id)
     values(v_plan,'c2_withdrawn_replacement','Reviewed replacement','active',f.admin_id);
   insert into public.sellertray_plan_profile_versions(id,plan_profile_id,version,status,display_name,description,merchant_summary,
     allowed_billing_cycles,effective_from,change_reason,created_by_user_id,published_by_user_id,published_at)
     values(v_version,v_plan,1,'published','Reviewed replacement','Replacement for withdrawn plan','Reviewed replacement',
       array['yearly']::text[],now()-interval '1 day','Synthetic replacement proof',f.admin_id,f.admin_id,now());
   insert into public.sellertray_commercial_price_versions(id,price_kind,charge_type_code,plan_profile_version_id,
     billing_cycle,currency,gross_amount,effective_from,status,change_reason,created_by_user_id,approved_by_user_id,approved_at,price_scope)
     values(v_price,'subscription','branch_subscription',v_version,'yearly','NGN',11000,now()-interval '1 day','published',
       'Synthetic replacement price',f.admin_id,f.admin_id,now(),'standard');
   if p_mode='expired' then
     foreach v_fn in array array[
       'sellertray_private.project_branch_renewal_internal(uuid,uuid,jsonb,boolean)'::regprocedure,
       'sellertray_private.prepare_merchant_branch_commitment_internal(uuid,uuid,jsonb,uuid,uuid,uuid)'::regprocedure,
       'sellertray_private.record_branch_renewal_treatment_internal(uuid,uuid,uuid,text,uuid,jsonb)'::regprocedure,
       'sellertray_private.branch_plan_change_reviews_internal(uuid,uuid,uuid,jsonb)'::regprocedure,
       'sellertray_private.branch_recurring_renewal_lines_internal(uuid,uuid,timestamptz)'::regprocedure
     ] loop
       v_body:=pg_get_functiondef(v_fn);
       execute replace(v_body,'clock_timestamp()',format('%L::timestamptz',v_start));
     end loop;
   end if;
   v_preview:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id);
   v_no_unapproved_offer:=v_preview->'renewal' @> '{"priorPlanWithdrawn":true,"status":"withdrawn_plan_review_required","options":[]}'
     and not exists(select 1 from jsonb_array_elements(v_preview->'options') a where a->>'planVersionId'=v_old_version::text);
   select a into strict v_offer from jsonb_array_elements(v_preview->'options') a
     where a->>'subscriptionPriceVersionId'=v_price::text and a->>'isDefault'='true';
   begin
     perform sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,
       v_offer||jsonb_build_object('replacesWithdrawnPlan',true)||case when p_mode='expired'
         then '{"termStartPolicy":"after_verified_settlement"}'::jsonb else '{}'::jsonb end,gen_random_uuid(),f.owner_id);
   exception when check_violation then v_unapproved_denied:=true;
   end;
   v_impact:=sellertray_private.branch_scoped_plan_impact_internal(r.tenant_id,r.prior_id,v_version);
   v_impact_visible:=v_preview->'planChangeReviews' @>jsonb_build_array(v_impact) and v_impact->>'restrictive'='false';
   perform set_config('request.jwt.claim.sub',f.admin_id::text,true);
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.admin_id,'role','authenticated','aal','aal1')::text,true);
   begin
     perform sellertray_private.record_branch_plan_migration_internal(r.tenant_id,r.prior_id,v_price,
       'Synthetic single-factor attempt',gen_random_uuid(),v_impact);
   exception when insufficient_privilege then v_mfa_denied:=true;
   end;
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.admin_id,'role','authenticated','aal','aal2')::text,true);
   begin
     perform sellertray_private.record_branch_renewal_price_decision_internal(r.tenant_id,r.prior_id,v_old_price,
       'Synthetic withdrawn price attempt',gen_random_uuid());
   exception when check_violation then v_old_price_denied:=true;
   end;
   v_decision:=sellertray_private.record_branch_plan_migration_internal(r.tenant_id,r.prior_id,v_price,
     'Synthetic replacement approval',gen_random_uuid(),v_impact);
   v_preview:=public.get_sellertray_branch_purchase_preview_service(r.tenant_id,r.branch_id,f.owner_id);
   select a into strict v_offer from jsonb_array_elements(v_preview->'renewal'->'options') a
     where a->>'subscriptionPriceVersionId'=v_price::text and a->>'isDefault'='true';
   v_reviewed:=v_offer @> '{"replacesWithdrawnPlan":true,"totalAmount":11000,"setupPriceVersionId":null}'
     and (p_mode<>'expired' or v_offer->>'termStartPolicy'='after_verified_settlement')
     and v_preview->'renewal'->'planMigrationImpact'=v_impact;
   v_order:=(sellertray_private.create_merchant_branch_renewal_internal(
     r.tenant_id,r.branch_id,r.prior_id,v_offer,v_cmd,f.owner_id)->>'commercialOrderId')::uuid;
   -- A second retirement after creation must not invalidate this exact
   -- commitment or its subsequently confirmed Order Form.
   begin
     perform public.retire_sellertray_plan_profile_version_admin(v_version,
       (select ordered_at from public.sellertray_commercial_orders where id=v_order),
       'Synthetic cutoff across pending order',f.admin_id);
   exception when check_violation then v_target_guard_denied:=true;
   end;
   v_target_cutoff:=clock_timestamp()+interval '1 day';
   perform public.retire_sellertray_plan_profile_version_admin(v_version,v_target_cutoff,
     'Synthetic withdrawal after commitment',f.admin_id);
   v_replay:=sellertray_private.create_merchant_branch_renewal_internal(r.tenant_id,r.branch_id,r.prior_id,v_offer,v_cmd,f.owner_id)
     @>jsonb_build_object('commercialOrderId',v_order,'idempotentReplay',true);
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   v_form:=public.issue_sellertray_commercial_order_form_admin(r.tenant_id,v_order,null,f.template_id,
     'withdrawn-replacement-'||left(r.tenant_id::text,8),null,'Synthetic withdrawn replacement',f.admin_id);
   v_package:=public.create_sellertray_agreement_package(r.tenant_id,v_form,f.later_master_id);
   perform set_config('request.jwt.claim.role','authenticated',true);
   perform set_config('request.jwt.claim.sub',f.owner_id::text,true);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',f.owner_id,'role','authenticated','aal','aal2')::text,true);
   perform public.confirm_sellertray_agreement_package_reviewed(r.tenant_id,v_form,v_package,
     (select package_fingerprint from public.sellertray_agreement_packages where id=v_package),
     'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id);
   perform set_config('request.jwt.claim.role','service_role',true);
   perform set_config('request.jwt.claim.sub','',true);
   perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   select s.* into strict v_term from public.sellertray_branch_subscriptions s where s.tenant_id=r.tenant_id and s.commercial_order_id=v_order;
   v_pending:=v_term.lifecycle_status='pending' and v_term.entitlement_period_start is null
     and sellertray_private.reconcile_paid_branch_internal(r.tenant_id,v_term.installment_obligation_id)->>'outcome'='payment_required';
   if p_mode<>'prepaid' then
     perform set_config('test.c2_recovery_at',v_start::text,true);
     create trigger c2_test_withdrawn_event_clock before insert on public.sellertray_branch_subscription_events
       for each row execute function pg_temp.c2_recovery_event_time();
     v_body:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
     execute replace(v_body,'statement_timestamp()',format('%L::timestamptz',v_start));
   end if;
   perform public.select_sellertray_commercial_payment_method(r.tenant_id,v_term.installment_obligation_id,v_method,gen_random_uuid(),f.admin_id);
   perform public.record_sellertray_c2_direct_payment_confirmation(r.tenant_id,v_term.installment_obligation_id,v_method,
     'withdrawn-pay-'||left(r.tenant_id::text,8),11000,now(),'Synthetic replacement settlement','{}',gen_random_uuid(),f.admin_id);
   set constraints public.c2_after_direct_confirmation immediate;
   if p_mode='prepaid' then
     v_pending:=v_pending and exists(select 1 from sellertray_private.prepaid_branch_renewals q
       join public.sellertray_branch_subscriptions s on s.id=q.successor_id
       where q.successor_id=v_term.id and q.due_at=r.deadline and s.lifecycle_status='pending');
     perform set_config('test.c2_recovery_at',v_start::text,true);
     create trigger c2_test_withdrawn_event_clock before insert on public.sellertray_branch_subscription_events
       for each row execute function pg_temp.c2_recovery_event_time();
     foreach v_fn in array array['sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure,
       'sellertray_private.process_due_branch_renewals_internal(uuid,integer)'::regprocedure] loop
       v_body:=pg_get_functiondef(v_fn);
       execute replace(v_body,'statement_timestamp()',format('%L::timestamptz',v_start));
     end loop;
     v_paid_result:=sellertray_private.process_due_branch_renewals_internal(r.tenant_id,10);
   else
     v_paid_result:=jsonb_build_object('activated',case when exists(select 1 from public.sellertray_branch_subscriptions s
       where s.id=v_term.id and s.lifecycle_status='active')
       and not exists(select 1 from sellertray_private.prepaid_branch_renewals q where q.successor_id=v_term.id) then 1 else 0 end);
   end if;
   select s.* into strict v_term from public.sellertray_branch_subscriptions s where s.id=v_term.id;
   v_proof:=jsonb_build_object(
     'cutoffGuard',v_guard_denied,'newOrderDenied',v_new_order_denied,'currentAccessPreserved',v_active_unchanged,
     'noUnapprovedOffer',v_no_unapproved_offer,'unapprovedDenied',v_unapproved_denied,'mfaDenied',v_mfa_denied,
     'oldPriceDenied',v_old_price_denied,'impactVisible',v_impact_visible,'reviewedOffer',v_reviewed,
     'pendingUnpaid',v_pending,'targetCutoffGuard',v_target_guard_denied,'replayAfterWithdrawal',v_replay,
     'receipt',exists(select 1 from sellertray_private.branch_renewal_price_receipts q
       where q.commercial_order_id=v_order and q.decision_id=v_decision and q.withdrawn_plan_replacement)
       and sellertray_private.branch_plan_migration_receipt_valid_internal(r.tenant_id,v_order,r.prior_id,r.branch_id,v_version),
     'newTerm',v_paid_result @> '{"activated":1}' and v_term.lifecycle_status='active'
       and v_term.plan_profile_version_id=v_version and v_term.supersedes_branch_subscription_id=r.prior_id
       and v_term.entitlement_period_start=v_start and v_term.entitlement_period_end=v_start+interval '1 year',
     'retiredTargetAccess',public.resolve_sellertray_branch_entitlement(r.tenant_id,r.branch_id,v_start)
       @>jsonb_build_object('effectiveStatus','active','planProfileVersionId',v_version),
     'priorExpired',public.sellertray_branch_subscription_effective_status(r.prior_id,r.deadline)='expired',
     'history',v_prior_before=(select to_jsonb(s) from expansion_terms s where s.id=r.prior_id)
       and v_sibling_before=(select to_jsonb(s) from expansion_terms s where s.branch_id<>r.branch_id),
     'settlementReplay',sellertray_private.reconcile_paid_branch_internal(r.tenant_id,v_term.installment_obligation_id)->>'outcome'='unchanged');
   raise exception 'Rollback withdrawn plan proof' using errcode='ZX925';
 exception when sqlstate 'ZX925' then return v_proof;
 end;
end;
$withdrawal_proof$;
create temp table withdrawn_plan_proof as
 select mode,pg_temp.prove_withdrawn_plan_replacement(mode) proof from (values ('prepaid'),('expired'),('late')) t(mode);
select extensions.ok(proof @>
 '{"cutoffGuard":true,"newOrderDenied":true,"currentAccessPreserved":true,"noUnapprovedOffer":true,"unapprovedDenied":true,"mfaDenied":true,"oldPriceDenied":true,"impactVisible":true,"reviewedOffer":true,"pendingUnpaid":true,"targetCutoffGuard":true,"replayAfterWithdrawal":true,"receipt":true,"newTerm":true,"retiredTargetAccess":true,"priorExpired":true,"history":true,"settlementReplay":true}',
 'Withdrawn plan replacement preserves purchased access and exact commitment: '||mode)
 from withdrawn_plan_proof;
select extensions.ok(not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.branch_plan_withdrawn_internal(uuid,timestamptz)','EXECUTE')
 or has_function_privilege(role_name,'sellertray_private.guard_plan_retirement_commitments_internal()','EXECUTE')),
 'Withdrawn-plan helpers remain private');

-- Drive the existing end-to-end prepaid renewal proof through the new
-- staged Owner command rather than the lower-level system creator.
alter table renewal add column reviewed_offer jsonb, add column command_id uuid default gen_random_uuid();
update renewal r set reviewed_offer=(
 select a from jsonb_array_elements(public.get_sellertray_branch_purchase_preview_service(
   r.tenant_id,r.branch_id,f.owner_id)->'options') a
 where a->>'planVersionId'=f.plan_version_id::text and a->>'currency'='NGN'
   and a->>'billingCycle'='yearly' and jsonb_array_length(a->'installments')=1
   and (a->>'totalAmount')::numeric=10000
 order by a->>'templateId' limit 1
) from c2_legal_proof_fixture f;
select extensions.ok((select reviewed_offer is not null and reviewed_offer->'setupPriceVersionId'='null'::jsonb from renewal),
 'Renewal review uses the eligible unchanged full-price offer without charging completed setup again');
select extensions.throws_ok(format(
 'select sellertray_private.create_merchant_branch_renewal_internal(%L,%L,%L,%L::jsonb,%L,%L)',
 r.tenant_id,r.branch_id,r.prior_id,r.reviewed_offer,gen_random_uuid(),f.outsider_id),
 '42501','Only the Business Owner can prepare this Branch purchase','Outsider cannot prepare renewal')
 from renewal r cross join c2_legal_proof_fixture f;
select extensions.throws_ok(format(
 'select sellertray_private.create_merchant_branch_renewal_internal(%L,%L,%L,%L::jsonb,%L,%L)',
 r.tenant_id,r.branch_id,r.prior_id,r.reviewed_offer||jsonb_build_object('subscriptionPriceVersionId',gen_random_uuid()),gen_random_uuid(),f.owner_id),
 '23514','Renewal requires governed subscriber treatment for changed terms or add-ons','Renewal cannot silently change the prior price identity')
 from renewal r cross join c2_legal_proof_fixture f;
select extensions.throws_ok(format(
 'select sellertray_private.create_merchant_branch_renewal_internal(%L,%L,%L,%L::jsonb,%L,%L)',
 r.tenant_id,r.branch_id,(select s.id from expansion_terms s where s.branch_id<>r.branch_id),
 r.reviewed_offer,gen_random_uuid(),f.owner_id),
 '23514','Renewal requires the exact active fully settled Branch subscription','Another Branch cannot serve as renewal predecessor')
 from renewal r cross join c2_legal_proof_fixture f;
update renewal r set purchase=(sellertray_private.create_merchant_branch_renewal_internal(
 r.tenant_id,r.branch_id,r.prior_id,r.reviewed_offer,r.command_id,f.owner_id)->>'commercialOrderId')::uuid
 from c2_legal_proof_fixture f;
select extensions.ok((select
  sellertray_private.create_merchant_branch_renewal_internal(
   r.tenant_id,r.branch_id,r.prior_id,r.reviewed_offer,r.command_id,f.owner_id)
   @> jsonb_build_object('commercialOrderId',r.purchase,'idempotentReplay',true)
  and (select count(*)=1 from public.sellertray_agreement_package_processing p
   where p.tenant_id=r.tenant_id and p.commercial_order_id=r.purchase)
  and not exists(select 1 from public.sellertray_branch_subscriptions s
   where s.tenant_id=r.tenant_id and s.commercial_order_id=r.purchase)
  from renewal r cross join c2_legal_proof_fixture f),
 'Exact Owner renewal replay preserves a single agreement queue and no premature term');
select extensions.throws_ok(format(
 'select sellertray_private.create_merchant_branch_renewal_internal(%L,%L,%L,%L::jsonb,%L,%L)',
 r.tenant_id,r.branch_id,r.prior_id,r.reviewed_offer,gen_random_uuid(),f.owner_id),
 '23514','This Branch already has a pending renewal or overlapping subscription','Different command cannot create a second pending renewal')
 from renewal r cross join c2_legal_proof_fixture f;
select extensions.ok(not exists(select 1 from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.create_merchant_branch_renewal_internal(uuid,uuid,uuid,jsonb,uuid,uuid)','EXECUTE')
 or has_function_privilege(role_name,'sellertray_private.prepare_merchant_branch_commitment_internal(uuid,uuid,jsonb,uuid,uuid,uuid)','EXECUTE')),
 'Staged merchant renewal and common preparation remain private until approved entry cutover');
update renewal x set form_id=public.issue_sellertray_commercial_order_form_admin(
 x.tenant_id,x.purchase,null,f.template_id,'renewal-form-'||left(x.tenant_id::text,8),null,
 'Expansion Branch purchase',f.admin_id) from c2_legal_proof_fixture f;
update renewal x set package_id=public.create_sellertray_agreement_package(x.tenant_id,x.form_id,f.later_master_id)
 from c2_legal_proof_fixture f;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',owner_id::text,true) from c2_legal_proof_fixture;
select public.confirm_sellertray_agreement_package_reviewed(x.tenant_id,x.form_id,x.package_id,
 (select package_fingerprint from public.sellertray_agreement_packages where id=x.package_id),
 'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id)
 from renewal x cross join c2_legal_proof_fixture f;
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claim.sub','',true);

create temp view renewal_term as select s.* from public.sellertray_branch_subscriptions s
 join renewal r on s.commercial_order_id=r.purchase and s.tenant_id=r.tenant_id;
select public.select_sellertray_commercial_payment_method(s.tenant_id,s.installment_obligation_id,e.method,gen_random_uuid(),e.admin_id)
 from renewal_term s cross join earned e;
select public.record_sellertray_c2_direct_payment_confirmation(s.tenant_id,s.installment_obligation_id,e.method,
 'renew-'||left(s.tenant_id::text,8),10000,now(),'Prepaid annual renewal proof','{}',gen_random_uuid(),e.admin_id)
 from renewal_term s cross join earned e;
set constraints public.c2_after_direct_confirmation immediate;
select extensions.ok((select s.lifecycle_status='pending' and s.activated_at is null and q.due_at=r.deadline
 and q.predecessor_id=r.prior_id and receipt.outcome='renewal_pending'
 from renewal_term s join renewal r on s.branch_id=r.branch_id
 join sellertray_private.prepaid_branch_renewals q on q.successor_id=s.id
 join sellertray_private.branch_settlement_receipts receipt on receipt.obligation_id=s.installment_obligation_id),
 'Prepaid same-plan successor waits for A expiry without granting overlapping access');
select extensions.ok((select sellertray_private.reconcile_paid_branch_internal(tenant_id,installment_obligation_id)->>'outcome'='renewal_pending'
 from renewal_term),'Repeated reconciliation preserves the queued renewal');
select extensions.ok((select sellertray_private.process_due_branch_renewals_internal(tenant_id,10)
 @> '{"processed":0,"activated":0}' from renewal),'A future renewal cannot be consumed early');
select extensions.ok((select count(*)=1 from sellertray_private.prepaid_branch_renewals q join renewal r
 on q.predecessor_id=r.prior_id),'Renewal replay creates no duplicate work');
select extensions.ok((select r.old_a=to_jsonb(sa) and r.old_b=to_jsonb(sb)
 from renewal r join expansion_terms sa on sa.id=r.prior_id join expansion_terms sb on sb.branch_id<>r.branch_id),
 'The renewal leaves A historical facts and B subscription unchanged');
select extensions.ok(not has_function_privilege('service_role','sellertray_private.process_due_branch_renewals_internal(uuid,integer)','EXECUTE')
 and not has_table_privilege('authenticated','sellertray_private.prepaid_branch_renewals','SELECT'),
 'Renewal worker and payment timing are private');

-- Advance the test clock only inside a rolled-back subtransaction. Keep
-- event chronology checks enabled and give the event writer the same clock.
-- No clock override, client timestamp or accelerated term ships in the worker.
create function pg_temp.c2_renewal_event_time() returns trigger language plpgsql as $event$
begin
 new.recorded_at:=(select deadline from renewal);
 return new;
end;
$event$;
create function pg_temp.c2_due_proof() returns jsonb language plpgsql as $due$
declare
 r renewal%rowtype;
 fn regprocedure;
 body text;
 run_result jsonb;
 proof jsonb;
begin
 select * into strict r from renewal;
 begin
   foreach fn in array array[
     'sellertray_private.process_due_branch_renewals_internal(uuid,integer)'::regprocedure,
     'sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure
   ] loop
     body:=pg_get_functiondef(fn);
     if strpos(body,'statement_timestamp()')=0 then raise exception 'Missing candidate clock'; end if;
     execute replace(body,'statement_timestamp()',format('%L::timestamptz',r.deadline));
   end loop;
   create trigger c2_test_event_clock before insert on public.sellertray_branch_subscription_events
     for each row execute function pg_temp.c2_renewal_event_time();
   run_result:=sellertray_private.process_due_branch_renewals_internal(r.tenant_id,10);
   if run_result->>'activated'<>'1' then
     perform sellertray_private.reconcile_paid_branch_internal(r.tenant_id,s.installment_obligation_id)
       from renewal_term s;
   end if;
   select jsonb_build_object('run',run_result,
     'continuous',s.lifecycle_status='active' and s.entitlement_period_start=r.deadline
       and s.entitlement_period_end=r.deadline+interval '1 year'
       and public.sellertray_branch_subscription_effective_status(r.prior_id,r.deadline)='expired'
       and public.sellertray_branch_subscription_effective_status(s.id,r.deadline)='active',
     'isolated',r.old_a=to_jsonb(sa) and r.old_b=to_jsonb(sb),
     'receipt',(select count(*)=1 from sellertray_private.branch_settlement_receipts
       where source_kind='renewal_due' and source_id=s.id and outcome='transitioned'))
    into strict proof from renewal_term s join expansion_terms sa on sa.id=r.prior_id
    join expansion_terms sb on sb.branch_id<>r.branch_id;
   proof:=proof||jsonb_build_object('replay',sellertray_private.process_due_branch_renewals_internal(r.tenant_id,10));
   raise exception 'Restore candidate clock' using errcode='ZX905';
 exception when sqlstate 'ZX905' then return proof;
 end;
end;
$due$;
create temp table c2_due_result as select pg_temp.c2_due_proof() proof;
select extensions.ok(proof @> '{"run":{"activated":1,"processed":1},"continuous":true}',
 'Simulated anniversary starts exactly one new annual term when the original expires') from c2_due_result;
select extensions.ok(proof @> '{"isolated":true,"receipt":true,"replay":{"activated":0,"processed":0}}',
 'Due processing records one receipt, preserves both prior terms and cannot replay') from c2_due_result;

-- A separately purchased monthly Branch added after both annual terms
-- have activated. Use different pricing and an independent Order Form.
create temp table later as select x.tenant_id,gen_random_uuid() branch_id,gen_random_uuid() profile,
 gen_random_uuid() version_id,null::uuid purchase,null::uuid form_id,null::uuid package_id,
 a.activated_at+interval '6 months' launch,to_jsonb(a.*) first_term,
 (select count(*) from public.sellertray_master_agreement_acceptances where tenant_id=x.tenant_id) acceptances
 from expansion x join expansion_terms a on a.branch_id=x.a;
insert into public.branches(id,tenant_id,code,name,is_default,is_active)
 select branch_id,tenant_id,'LATE','Later outlet',false,true from later;
insert into public.sellertray_plan_profiles(id,code,default_display_name,status,created_by_user_id)
 select profile,'c2_later_monthly','Monthly outlet','active',admin_id from later cross join c2_legal_proof_fixture;
insert into public.sellertray_plan_profile_versions(id,plan_profile_id,version,status,display_name,description,
 merchant_summary,allowed_billing_cycles,effective_from,change_reason,created_by_user_id,published_by_user_id,published_at)
 select version_id,profile,1,'published','Monthly outlet','Independent outlet plan','Monthly billing',
 array['monthly']::text[],now()-interval '1 day','Later outlet plan',admin_id,admin_id,now()
 from later cross join c2_legal_proof_fixture;
insert into public.sellertray_commercial_price_versions(price_kind,charge_type_code,plan_code,plan_profile_version_id,
 addon_version_id,billing_cycle,currency,gross_amount,effective_from,status,change_reason,
 created_by_user_id,approved_by_user_id,approved_at,price_scope)
 select 'subscription','branch_subscription',null,version_id,null,'monthly','NGN',1700,now()-interval '1 day',
 'published','Independent monthly outlet price',admin_id,admin_id,now(),'standard'
 from later cross join c2_legal_proof_fixture;
update later x set purchase=(public.create_sellertray_c2_branch_commercial_order(
 x.tenant_id,'NGN',jsonb_build_array(jsonb_build_object('branchId',x.branch_id,'planProfileVersionId',x.version_id,
 'billingCycle','monthly','setupRequired',true)),'later-'||left(x.tenant_id::text,8),
 gen_random_uuid(),'system',f.admin_id)->>'commercialOrderId')::uuid from c2_legal_proof_fixture f;
update later x set form_id=public.issue_sellertray_commercial_order_form_admin(
 x.tenant_id,x.purchase,null,f.template_id,'later-form-'||left(x.tenant_id::text,8),null,
 'Expansion Branch purchase',f.admin_id) from c2_legal_proof_fixture f;
update later x set package_id=public.create_sellertray_agreement_package(x.tenant_id,x.form_id,f.later_master_id)
 from c2_legal_proof_fixture f;
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',owner_id::text,true) from c2_legal_proof_fixture;
select public.confirm_sellertray_agreement_package_reviewed(x.tenant_id,x.form_id,x.package_id,
 (select package_fingerprint from public.sellertray_agreement_packages where id=x.package_id),
 'Business Owner','{"authority_confirmed":true}',gen_random_uuid(),f.owner_id)
 from later x cross join c2_legal_proof_fixture f;
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claim.sub','',true);


create temp view later_term as select s.* from public.sellertray_branch_subscriptions s join later x
 on s.tenant_id=x.tenant_id and s.branch_id=x.branch_id and s.commercial_order_id=x.purchase;
select extensions.ok((select s.lifecycle_status='pending' and s.setup_required and s.plan_profile_version_id=x.version_id
 and s.billing_cycle='monthly' and s.order_form_id=x.form_id and s.order_form_id<>a.order_form_id
 and x.acceptances=(select count(*) from public.sellertray_master_agreement_acceptances where tenant_id=x.tenant_id)
 and x.first_term=to_jsonb(a) from later_term s cross join later x join expansion_terms a on a.id=(x.first_term->>'id')::uuid),
 'Later monthly commitment has its own form and preserves the earlier annual term and Master acceptance');
select extensions.ok((select count(*)=2 and sum(gross_amount)=6700
 and sum(gross_amount) filter(where line_type='branch_setup')=5000
 and sum(gross_amount) filter(where line_type='branch_subscription')=1700
 from public.sellertray_commercial_order_price_snapshots p join later x on p.tenant_id=x.tenant_id
 and p.commercial_order_id=x.purchase and p.branch_id=x.branch_id),
 'Monthly subscription and setup charges remain separate and unprorated');
select public.select_sellertray_commercial_payment_method(s.tenant_id,s.installment_obligation_id,e.method,gen_random_uuid(),e.admin_id)
 from later_term s cross join earned e;
select public.record_sellertray_c2_direct_payment_confirmation(s.tenant_id,s.installment_obligation_id,e.method,
 'later-'||left(s.tenant_id::text,8),6700,now(),'Later outlet settlement proof','{}',gen_random_uuid(),e.admin_id)
 from later_term s cross join earned e;
set constraints public.c2_after_direct_confirmation immediate;
select extensions.ok((select s.lifecycle_status='pending' and a.lifecycle_status='active' and x.first_term=to_jsonb(a)
 from later_term s cross join later x join expansion_terms a on a.id=(x.first_term->>'id')::uuid),
 'Settled monthly purchase waits for its own handover without interrupting annual service');

-- Advance the activation and event clocks only within this rollback test.
create function pg_temp.later_event_clock() returns trigger language plpgsql as $clock$
begin
 new.recorded_at:=(select launch from later);
 return new;
end;
$clock$;
create function pg_temp.later_proof() returns jsonb language plpgsql as $proof$
declare
 f c2_legal_proof_fixture%rowtype;
 x later%rowtype;
 result jsonb;
 body text;
begin
 select * into strict f from c2_legal_proof_fixture;
 select * into strict x from later;
 f.branch_id:=x.branch_id;
 begin
   body:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
   execute replace(body,'statement_timestamp()',format('%L::timestamptz',x.launch));
   create trigger later_test_clock before insert on public.sellertray_branch_subscription_events
     for each row execute function pg_temp.later_event_clock();
   perform pg_temp.complete_c2_setup(f,x.purchase,gen_random_uuid(),'L');
   set constraints public.c2_after_branch_readiness immediate;
   select jsonb_build_object(
     'monthly',s.lifecycle_status='active' and s.activated_at=x.launch and s.entitlement_period_end=x.launch+interval '1 month',
     'before',public.sellertray_branch_subscription_effective_status(s.id,x.launch-interval '1 second'),
     'end',public.sellertray_branch_subscription_effective_status(s.id,x.launch+interval '1 month'),
     'annual',public.sellertray_branch_subscription_effective_status(a.id,x.launch+interval '1 month'),
     'untouched',x.first_term=to_jsonb(a) and f.legacy_before is not distinct from
       (select to_jsonb(t) from public.tenant_subscriptions t where t.tenant_id=x.tenant_id))
    into strict result from later_term s cross join expansion_terms a where a.id=(x.first_term->>'id')::uuid;
   raise exception 'Restore activation clock' using errcode='ZX907';
 exception when sqlstate 'ZX907' then return result;
 end;
end;
$proof$;
create temp table later_result as select pg_temp.later_proof() proof;
select extensions.ok(proof @> '{"monthly":true,"before":"pending"}','Monthly activation six months later keeps its own anniversary') from later_result;
select extensions.ok(proof @> '{"end":"expired","annual":"active","untouched":true}',
 'Monthly expiry preserves the annual Branch and legacy Business authority') from later_result;


-- Later policy versions must affect new purchases but never rewrite an
-- already signed, fully settled Branch. Synthetic template effective times
-- are backdated within this transaction, as in the earlier legal proof.
create temp table signed_schedule_before as
 select e.tenant_id,e.obligation,
  to_jsonb(c) contract,
  (select jsonb_agg(to_jsonb(l) order by l.sequence_no)
    from public.sellertray_commercial_installment_schedule l where l.installment_obligation_id=e.obligation) schedule,
  to_jsonb(s) term,
  (select to_jsonb(o) from public.sellertray_commercial_order_forms o where o.id=s.order_form_id) form,
  (select jsonb_agg(to_jsonb(p) order by p.id)
    from public.sellertray_commercial_direct_payment_confirmations p where p.installment_obligation_id=e.obligation) payments
 from earned e join public.sellertray_installment_contract_snapshots c on c.installment_obligation_id=e.obligation
 join public.sellertray_branch_subscriptions s on s.installment_obligation_id=e.obligation;

create temp table schedule_revision_orders (
 version integer primary key, branch_id uuid default gen_random_uuid(),
 template_id uuid, policy_id uuid, purchase jsonb
) on commit drop;
insert into schedule_revision_orders(version) values(2),(3);
insert into public.branches(id,tenant_id,code,name,is_default,is_active)
 select x.branch_id,f.tenant_id,'REV'||x.version,'Schedule revision '||x.version,false,true
 from schedule_revision_orders x cross join c2_legal_proof_fixture f;

-- Same 40/30/30 split; change only the qualifying sequence and duration.
insert into public.sellertray_installment_schedule_templates(
 template_code,version,display_name,provisional_entitlement_months,qualifying_settlement_sequence,
 effective_from,created_by_user_id,change_reason)
 select 'custom_c2_payment_proof',2,'Three flexible payments revised',5,1,now()-interval '20 seconds',
 admin_id,'Synthetic revision of access qualification' from c2_legal_proof_fixture;
insert into public.sellertray_installment_schedule_template_lines(template_id,sequence_no,percentage,due_offset_days)
 select t.id,l.seq,l.pct,l.due from public.sellertray_installment_schedule_templates t
 cross join (values(1,40,0),(2,30,14),(3,30,28)) l(seq,pct,due)
 where t.template_code='custom_c2_payment_proof' and t.version=2;
update schedule_revision_orders x set template_id=t.id
 from public.sellertray_installment_schedule_templates t where t.template_code='custom_c2_payment_proof' and t.version=x.version;
update schedule_revision_orders x set policy_id=public.publish_sellertray_installment_policy_v2_admin(
 'tenant',f.tenant_id,null,null,'yearly',true,x.template_id,'{}'::uuid[],
 now()-interval '10 seconds',null,'Synthetic new offer with revised qualification',f.admin_id,gen_random_uuid())
 from c2_legal_proof_fixture f where x.version=2;
update schedule_revision_orders x set purchase=public.create_sellertray_c2_branch_commercial_order(
 f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object('branchId',x.branch_id,'planProfileVersionId',f.plan_version_id,
 'billingCycle','yearly','setupRequired',true)),
 'schedule-revision-'||x.version||'-'||left(f.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id)
 from c2_legal_proof_fixture f where x.version=2;
select extensions.ok((select c.template_id=x.template_id and c.policy_version_id=x.policy_id and c.template_version=2
 and c.qualifying_settlement_sequence=1 and c.provisional_entitlement_months=5
 from schedule_revision_orders x join public.sellertray_installment_contract_snapshots c
 on c.installment_obligation_id=(x.purchase->'subjects'->0->>'installmentObligationId')::uuid where x.version=2),
 'New purchase snapshots revised qualification and duration independently of the split');
select extensions.is((select array_agg(l.amount_due order by l.sequence_no) from schedule_revision_orders x
 join public.sellertray_commercial_installment_schedule l on l.installment_obligation_id=(x.purchase->'subjects'->0->>'installmentObligationId')::uuid
 where x.version=2),array[6000,4500,4500]::numeric[],
 'Same percentages retain server-derived amounts in the new purchase');

-- Different installment count and split are equally configuration-driven.
insert into public.sellertray_installment_schedule_templates(
 template_code,version,display_name,provisional_entitlement_months,qualifying_settlement_sequence,
 effective_from,created_by_user_id,change_reason)
 select 'custom_c2_payment_proof',3,'Two flexible payments',2,1,now()-interval '8 seconds',
 admin_id,'Synthetic new payment structure' from c2_legal_proof_fixture;
insert into public.sellertray_installment_schedule_template_lines(template_id,sequence_no,percentage,due_offset_days)
 select t.id,l.seq,l.pct,l.due from public.sellertray_installment_schedule_templates t
 cross join (values(1,50,0),(2,50,30)) l(seq,pct,due)
 where t.template_code='custom_c2_payment_proof' and t.version=3;
update schedule_revision_orders x set template_id=t.id
 from public.sellertray_installment_schedule_templates t where t.template_code='custom_c2_payment_proof' and t.version=x.version;
update schedule_revision_orders x set policy_id=public.publish_sellertray_installment_policy_v2_admin(
 'tenant',f.tenant_id,null,null,'yearly',true,x.template_id,'{}'::uuid[],
 now()-interval '2 seconds',null,'Synthetic new offer with changed split',f.admin_id,gen_random_uuid())
 from c2_legal_proof_fixture f where x.version=3;
update schedule_revision_orders x set purchase=public.create_sellertray_c2_branch_commercial_order(
 f.tenant_id,'NGN',jsonb_build_array(jsonb_build_object('branchId',x.branch_id,'planProfileVersionId',f.plan_version_id,
 'billingCycle','yearly','setupRequired',true)),
 'schedule-revision-'||x.version||'-'||left(f.tenant_id::text,8),gen_random_uuid(),'system',f.admin_id)
 from c2_legal_proof_fixture f where x.version=3;
select extensions.ok((select c.template_id=x.template_id and c.policy_version_id=x.policy_id and c.template_version=3
 and c.qualifying_settlement_sequence=1 and c.provisional_entitlement_months=2
 from schedule_revision_orders x join public.sellertray_installment_contract_snapshots c
 on c.installment_obligation_id=(x.purchase->'subjects'->0->>'installmentObligationId')::uuid where x.version=3),
 'Subsequent purchase snapshots the newly selected two-payment policy');
select extensions.is((select array_agg(l.amount_due order by l.sequence_no) from schedule_revision_orders x
 join public.sellertray_commercial_installment_schedule l on l.installment_obligation_id=(x.purchase->'subjects'->0->>'installmentObligationId')::uuid
 where x.version=3),array[7500,7500]::numeric[],'Different split derives two exact payment amounts');
select extensions.ok((select b.contract=to_jsonb(c) and b.term=to_jsonb(s)
 and b.schedule=(select jsonb_agg(to_jsonb(l) order by l.sequence_no) from public.sellertray_commercial_installment_schedule l where l.installment_obligation_id=b.obligation)
 and b.form=(select to_jsonb(o) from public.sellertray_commercial_order_forms o where o.id=s.order_form_id)
 and b.payments=(select jsonb_agg(to_jsonb(p) order by p.id) from public.sellertray_commercial_direct_payment_confirmations p where p.installment_obligation_id=b.obligation)
 from signed_schedule_before b join public.sellertray_installment_contract_snapshots c on c.installment_obligation_id=b.obligation
 join public.sellertray_branch_subscriptions s on s.installment_obligation_id=b.obligation),
 'Earlier signed contract, installment lines, payments, activation and anniversary remain byte-for-byte unchanged');

select * from extensions.finish();
rollback;
