begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create temp table sellertray_c1b_fixture (
  admin_user_id uuid not null,
  owner_user_id uuid not null,
  tenant_id uuid not null,
  branch_id uuid not null,
  branch_2_id uuid,
  area_id uuid,
  worker_id uuid,
  appointment_1_id uuid,
  appointment_2_id uuid,
  completion_command uuid default gen_random_uuid(),
  monthly_price_id uuid,
  subscription_price_id uuid,
  setup_price_id uuid,
  commercial_order_id uuid,
  installment_obligation_id uuid,
  schedule_1_id uuid,
  schedule_2_id uuid,
  agreement_id uuid,
  checkout_1_command uuid not null,
  checkout_2_command uuid not null,
  checkout_1_id uuid,
  checkout_2_id uuid,
  payment_1_id uuid,
  payment_2_id uuid,
  first_paid_at timestamptz,
  second_paid_at timestamptz,
  second_before_first_rejected boolean not null default false
) on commit drop;

insert into sellertray_c1b_fixture(
  admin_user_id,owner_user_id,tenant_id,branch_id,checkout_1_command,checkout_2_command
) values (
  gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()
);

insert into auth.users(id,email,aud,role,created_at,updated_at)
select admin_user_id,'c1b-admin-'||substr(admin_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from sellertray_c1b_fixture
union all
select owner_user_id,'c1b-owner-'||substr(owner_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from sellertray_c1b_fixture;

insert into public.platform_admins(user_id,role)
select admin_user_id,'admin' from sellertray_c1b_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'C1B Installment Tenant','c1b-'||substr(tenant_id::text,1,8),'C1B','trial'
from sellertray_c1b_fixture;

insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner' from sellertray_c1b_fixture;

update sellertray_c1b_fixture f
set branch_id=b.id
from public.branches b
where b.tenant_id=f.tenant_id and b.is_default=true;

with branch as (
  insert into public.branches(tenant_id,code,name,is_default,is_active)
  select tenant_id,'LEKKI','Lekki',false,false from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set branch_2_id=(select id from branch);

with inserted as (
  insert into public.sellertray_commercial_price_versions(
    price_kind,plan_code,billing_cycle,currency,gross_amount,effective_from,
    change_reason,created_by_user_id,approved_by_user_id,approved_at
  )
  select 'subscription','business','monthly','NGN',80,now()-interval '1 day',
         'C1B governed monthly anchor',admin_user_id,admin_user_id,now()
  from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set monthly_price_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_price_versions(
    price_kind,plan_code,billing_cycle,currency,gross_amount,effective_from,
    change_reason,created_by_user_id,approved_by_user_id,approved_at
  )
  select 'subscription','business','yearly','NGN',800,now()-interval '1 day',
         'C1B annual subscription',admin_user_id,admin_user_id,now()
  from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set subscription_price_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_price_versions(
    price_kind,currency,gross_amount,effective_from,change_reason,
    created_by_user_id,approved_by_user_id,approved_at
  )
  select 'branch_setup','NGN',200,now()-interval '1 day','C1B Branch setup',
         admin_user_id,admin_user_id,now()
  from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set setup_price_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_orders(
    tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id
  )
  select tenant_id,'C1B-'||upper(substr(tenant_id::text,1,8)),'NGN',1200,now(),admin_user_id
  from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set commercial_order_id=(select id from inserted);

insert into public.sellertray_commercial_order_price_snapshots(
  tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,description_snapshot
)
select tenant_id,commercial_order_id,1,'subscription',subscription_price_id,null,'Annual SellerTray subscription'
from sellertray_c1b_fixture
union all
select tenant_id,commercial_order_id,2,'branch_setup',setup_price_id,branch_id,'SellerTray Branch setup'
from sellertray_c1b_fixture
union all
select tenant_id,commercial_order_id,3,'branch_setup',setup_price_id,branch_2_id,'Second Branch setup'
from sellertray_c1b_fixture;
set constraints all immediate;

set constraints validate_sellertray_commercial_installment_obligation deferred;
set constraints validate_sellertray_commercial_installment_schedule_line deferred;

with inserted as (
  insert into public.sellertray_commercial_installment_obligations(
    tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id
  )
  select tenant_id,commercial_order_id,'two_installment_70_30','NGN',1200,admin_user_id
  from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set installment_obligation_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_installment_schedule(
    tenant_id,installment_obligation_id,sequence_no,percentage,amount_due
  )
  select tenant_id,installment_obligation_id,1,70,840 from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set schedule_1_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_installment_schedule(
    tenant_id,installment_obligation_id,sequence_no,percentage,amount_due
  )
  select tenant_id,installment_obligation_id,2,30,360 from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set schedule_2_id=(select id from inserted);
set constraints all immediate;

update sellertray_c1b_fixture f
set agreement_id=public.publish_sellertray_master_agreement_admin(
  'test-'||substr(f.tenant_id::text,1,8),
  'SellerTray Master Agreement',
  'Universal OA4 setup and activation agreement content',
  now()-interval '1 minute',
  'OA4 universal agreement publication',
  f.admin_user_id
);

create temp table oa4_evidence(e jsonb);
insert into oa4_evidence values ('{"schemaVersion":1,"checklist":{"branchConfigured":true,"merchantWalkthrough":true},"equipment":[{"kind":"bluetooth_printer","provisioning":"supplied","identifier":"BT-123456","pairingTestResult":"passed","testReceiptPrinted":true,"handoverCondition":"New and undamaged"}],"receivedBy":"Merchant Owner","acknowledgement":"Signed handover receipt H123"}');
select extensions.lives_ok('select public.assert_sellertray_setup_completion_evidence(e) from oa4_evidence','complete structured evidence is accepted');
select extensions.throws_ok($test$select public.assert_sellertray_setup_completion_evidence('{}')$test$,'22023',null,'generic evidence fails closed');
select extensions.throws_ok($test$select public.assert_sellertray_setup_completion_evidence(jsonb_set(e,'{checklist,branchConfigured}','false')) from oa4_evidence$test$,'22023',null,'incomplete checklist fails closed');
select extensions.throws_ok($test$select public.assert_sellertray_setup_completion_evidence(jsonb_set(e,'{equipment,0,pairingTestResult}','"failed"')) from oa4_evidence$test$,'22023',null,'failed pairing fails closed');
select extensions.throws_ok($test$select public.assert_sellertray_setup_completion_evidence(jsonb_set(e,'{equipment,0,identifier}','null')) from oa4_evidence$test$,'22023',null,'missing device identity fails closed');
select extensions.throws_ok($test$select public.assert_sellertray_setup_completion_evidence(e-'receivedBy') from oa4_evidence$test$,'22023',null,'missing receiving representative fails closed');
select extensions.throws_ok($test$select public.assert_sellertray_setup_completion_evidence(e-'acknowledgement') from oa4_evidence$test$,'22023',null,'missing acknowledgement fails closed');

select extensions.is(public.get_orderdesk_subscription_access(tenant_id)->>'effectiveStatus','pending_setup','new Business receives preparation access') from sellertray_c1b_fixture;
select extensions.ok(not public.orderdesk_subscription_can_write(tenant_id),'new Business cannot sell before activation') from sellertray_c1b_fixture;
select set_config('request.jwt.claim.sub',owner_user_id::text,true) from sellertray_c1b_fixture;
select extensions.lives_ok($test$select public.save_sellertray_branch(tenant_id,null,'PREP','Prepared Branch',false,true) from sellertray_c1b_fixture$test$,'Owner can prepare an additional Branch without selling entitlement');
select extensions.lives_ok($test$select public.save_sellertray_business_profile(tenant_id,'Prepared Business',null,null,null,null,'NGN','Africa/Lagos') from sellertray_c1b_fixture$test$,'Owner can finish Business profile in preparation mode');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok((select x->>'unresolvedPurchaseCount'='1' and x->>'prerequisitesSatisfied'='false'
 from (select sellertray_private.assess_sellertray_complimentary_prerequisites_internal(tenant_id,branch_id) x from sellertray_c1b_fixture) q),
 'Outstanding subscription/setup purchase must not be bypassed by complimentary access');
select public.platform_admin_record_commercial_adjustment(f.admin_user_id,f.tenant_id,f.commercial_order_id,gen_random_uuid(),1200,'Approved full discount','{}') from sellertray_c1b_fixture f;
select public.accept_sellertray_master_agreement(f.tenant_id,f.agreement_id,'OA4 Owner','{}',f.checkout_1_command,f.owner_user_id) from sellertray_c1b_fixture f;

select extensions.ok((select x->>'masterAgreementAccepted'='true' and x->>'unresolvedPurchaseCount'='0'
 and x->>'settledSetupEvidenceFound'='false' and x->>'prerequisitesSatisfied'='false'
 from (select sellertray_private.assess_sellertray_complimentary_prerequisites_internal(tenant_id,branch_id) x from sellertray_c1b_fixture) q),
 'Agreement acceptance and governed zero balance do not substitute for actual setup evidence');

update sellertray_c1b_fixture set area_id=public.platform_admin_upsert_setup_service_area(admin_user_id,tenant_id,null,'OA4','Lagos',true,'Test coverage');
update sellertray_c1b_fixture set worker_id=public.platform_admin_upsert_setup_worker(admin_user_id,tenant_id,null,'OA4-W','Installer One',true,1,0,array[area_id],'Test installer');
select public.platform_admin_assign_branch_setup_service_area(admin_user_id,tenant_id,branch_id,area_id,'Assign coverage') from sellertray_c1b_fixture;
select public.platform_admin_assign_branch_setup_service_area(admin_user_id,tenant_id,branch_2_id,area_id,'Assign coverage') from sellertray_c1b_fixture;
update sellertray_c1b_fixture set appointment_1_id=public.platform_admin_schedule_branch_setup(admin_user_id,tenant_id,commercial_order_id,branch_id,worker_id,area_id,now()+interval '1 day',now()+interval '1 day 1 hour',null,null,gen_random_uuid(),'Schedule first Branch');
update sellertray_c1b_fixture set appointment_2_id=public.platform_admin_schedule_branch_setup(admin_user_id,tenant_id,commercial_order_id,branch_2_id,worker_id,area_id,now()+interval '2 days',now()+interval '2 days 1 hour',null,null,gen_random_uuid(),'Schedule Lekki Branch');

-- New setup readiness can no longer accept a human-claimed test receipt.
-- Set up real same-Branch register/printer rows and native print-job evidence.
-- The second Branch deliberately starts commercially/infrastructurally
-- inactive: the proof itself is Branch-scoped and does not activate it.
insert into public.sellertray_registers(tenant_id,branch_id,code,name,is_default,is_active)
select tenant_id,branch_id,'OA4MAIN','OA4 main register',false,true from sellertray_c1b_fixture
union all
select tenant_id,branch_2_id,'OA4LEKKI','OA4 Lekki register',false,true from sellertray_c1b_fixture;

-- An inactive Branch already purchased for setup is eligible for hardware
-- preparation by the merchant Owner; it remains ineligible to sell.
select set_config('request.jwt.claim.sub',owner_user_id::text,true)
from sellertray_c1b_fixture;
select extensions.ok(
  public.sellertray_can_prepare_purchased_branch_devices(tenant_id,branch_2_id,owner_user_id)
  and not public.sellertray_user_can_operate_branch(tenant_id,branch_2_id,owner_user_id)
  and not public.orderdesk_subscription_can_write(tenant_id),
  'Purchased inactive Branch allows bounded setup but not general operations'
) from sellertray_c1b_fixture;
select extensions.lives_ok(
  $test$select public.save_sellertray_register(
    tenant_id,null,branch_2_id,'OA4PREP','Preactivation register',false,true
  ) from sellertray_c1b_fixture$test$,
  'Owner can create a register in a purchased, inactive Branch before activation'
);
select extensions.ok(
  (public.get_sellertray_device_management_overview(tenant_id,branch_2_id)
     ->'registers') @> '[{"code":"OA4PREP"}]'::jsonb,
  'Merchant Web device overview exposes prepared register before Branch activation'
) from sellertray_c1b_fixture;
select extensions.lives_ok(
  $test$select public.save_sellertray_printer(
    f.tenant_id,null,f.branch_2_id,r.id,'Prepared Printer','BT-PREP-LEKKI',
    58,false,true,f.owner_user_id
  ) from sellertray_c1b_fixture f join public.sellertray_registers r
  on r.tenant_id=f.tenant_id and r.branch_id=f.branch_2_id and r.code='OA4PREP'$test$,
  'Owner can configure a receipt printer in purchased inactive Branch'
);
select extensions.ok(
  (select count(*)>0 from public.get_sellertray_accessible_registers(
    f.tenant_id,f.branch_2_id
  )) and
  (select count(*)>0 from public.get_sellertray_printers(
    f.tenant_id,f.branch_2_id,null
  )) and
  (select can_manage_devices and can_print_receipt
   from public.get_sellertray_printing_capabilities(f.tenant_id,f.branch_2_id)),
  'Mobile register, printer and setup-printing capabilities work before Branch activation'
) from sellertray_c1b_fixture f;
create temp table oa4_preparation_print_job(job_id uuid);
insert into oa4_preparation_print_job
select (public.request_sellertray_print_job(
  p.tenant_id,p.id,'test',null,'oa4-prep-native-'||p.id::text,f.owner_user_id
)->>'jobId')::uuid
from public.sellertray_printers p
join sellertray_c1b_fixture f on f.tenant_id=p.tenant_id
where p.branch_id=f.branch_2_id and p.hardware_identifier='BT-PREP-LEKKI';
select public.transition_sellertray_print_job(
  f.tenant_id,j.job_id,'printing',null,null,f.owner_user_id
) from sellertray_c1b_fixture f,oa4_preparation_print_job j;
select public.transition_sellertray_print_job(
  f.tenant_id,j.job_id,'printed',null,null,f.owner_user_id
) from sellertray_c1b_fixture f,oa4_preparation_print_job j;
select extensions.ok(
  exists(select 1 from public.sellertray_print_jobs j,oa4_preparation_print_job t
    where j.id=t.job_id and j.status='printed' and j.job_type='test'),
  'Inactive purchased Branch completes a governed native print test without selling'
);

select extensions.ok(
  (select public.get_sellertray_print_job(f.tenant_id,t.job_id)->>'status'
   from sellertray_c1b_fixture f,oa4_preparation_print_job t)='printed'
  and (select public.get_sellertray_printer_receipt_settings(f.tenant_id,p.id)
       ->>'printerId'=p.id::text
       from public.sellertray_printers p,sellertray_c1b_fixture f
       where p.tenant_id=f.tenant_id and p.branch_id=f.branch_2_id
         and p.hardware_identifier='BT-PREP-LEKKI'),
  'Setup-only Branch authorisation includes native test job and receipt profile reads'
);


-- An arbitrary inactive Branch without a purchased setup line is not eligible.
with b as (
  insert into public.branches(tenant_id,code,name,is_default,is_active)
  select tenant_id,'OA4UNBOUGHT','Unpurchased test Branch',false,false
  from sellertray_c1b_fixture returning id
)
select extensions.ok(
  not public.sellertray_can_prepare_purchased_branch_devices(f.tenant_id,b.id,f.owner_user_id),
  'Unpurchased inactive Branch does not inherit preparation access'
) from b,sellertray_c1b_fixture f;


select extensions.throws_ok(
  $test$select public.platform_admin_transition_branch_setup(
    admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,
    'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence$test$,
  '23514',null::text,'A claimed test print without registered printer cannot complete setup'
);
select extensions.is(
  (select count(*)::integer from public.sellertray_commercial_branch_setup_readiness r
   join sellertray_c1b_fixture f on r.tenant_id=f.tenant_id),0,
  'Rejected hardware claim leaves no readiness fact'
);

insert into public.sellertray_printers(
  tenant_id,branch_id,register_id,display_name,transport,hardware_identifier,
  paper_width_mm,is_default,is_active,created_by_user_id
)
select f.tenant_id,r.branch_id,r.id,
  case when r.branch_id=f.branch_id then 'OA4 Main Printer' else 'OA4 Lekki Printer' end,
  'bluetooth',
  case when r.branch_id=f.branch_id then 'BT-123456' else 'BT-123456-LEKKI' end,
  58,true,true,f.owner_user_id
from sellertray_c1b_fixture f
join public.sellertray_registers r on r.tenant_id=f.tenant_id
  and r.branch_id in (f.branch_id,f.branch_2_id)
  and r.code in ('OA4MAIN','OA4LEKKI');

select extensions.throws_ok(
  $test$select public.platform_admin_transition_branch_setup(
    admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,
    'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence$test$,
  '23514',null::text,'A registered printer without a successful native test cannot complete setup'
);
select extensions.throws_ok(
  $test$select public.assert_sellertray_setup_printer_proof(
    f.tenant_id,f.branch_2_id,e,now()
  ) from sellertray_c1b_fixture f,oa4_evidence$test$,
  '23514',null::text,'A printer registered in another Branch is not acceptable setup evidence'
);

insert into public.sellertray_print_jobs(
  tenant_id,branch_id,register_id,printer_id,job_type,
  request_key,status,transport,printer_name,hardware_identifier,paper_width_mm,
  content_snapshot,requested_by_user_id,requested_at,started_at,completed_at
)
select p.tenant_id,p.branch_id,p.register_id,p.id,'test',
  'oa4-proof-'||p.id::text,'printed','bluetooth',p.display_name,p.hardware_identifier,
  p.paper_width_mm,
  jsonb_build_object('formatVersion',1,'documentType','test','title','OA4 receipt test'),
  f.owner_user_id,now(),now(),now()
from public.sellertray_printers p join sellertray_c1b_fixture f
  on f.tenant_id=p.tenant_id and p.branch_id in (f.branch_id,f.branch_2_id)
where p.hardware_identifier in ('BT-123456','BT-123456-LEKKI');

-- A native success recorded after the claimed readiness time never qualifies.
select extensions.throws_ok(
  $test$select public.assert_sellertray_setup_printer_proof(
    f.tenant_id,f.branch_id,e,now()-interval '1 hour'
  ) from sellertray_c1b_fixture f,oa4_evidence$test$,
  '23514',null::text,'A post-readiness printer/test record cannot be backdated into setup proof'
);

-- A merely requested (or failed) test cannot be mistaken for printed.
insert into public.sellertray_printers(
  tenant_id,branch_id,register_id,display_name,transport,hardware_identifier,
  paper_width_mm,is_default,is_active,created_by_user_id
)
select f.tenant_id,f.branch_id,r.id,'Pending Test Printer','bluetooth',
       'BT-TEST-PENDING',58,false,true,f.owner_user_id
from sellertray_c1b_fixture f join public.sellertray_registers r
  on r.tenant_id=f.tenant_id and r.branch_id=f.branch_id and r.code='OA4MAIN';
insert into public.sellertray_print_jobs(
  tenant_id,branch_id,register_id,printer_id,job_type,request_key,status,
  transport,printer_name,hardware_identifier,paper_width_mm,
  content_snapshot,requested_by_user_id
)
select p.tenant_id,p.branch_id,p.register_id,p.id,'test',
       'oa4-pending-'||p.id::text,'requested','bluetooth',
       p.display_name,p.hardware_identifier,p.paper_width_mm,
       jsonb_build_object('documentType','test'),f.owner_user_id
from public.sellertray_printers p join sellertray_c1b_fixture f
  on f.tenant_id=p.tenant_id and f.branch_id=p.branch_id
where p.hardware_identifier='BT-TEST-PENDING';
select extensions.throws_ok(
  $test$select public.assert_sellertray_setup_printer_proof(
    f.tenant_id,f.branch_id,
    jsonb_set(e,'{equipment,0,identifier}','"BT-TEST-PENDING"'::jsonb),now()
  ) from sellertray_c1b_fixture f,oa4_evidence$test$,
  '23514',null::text,'A requested printer test cannot satisfy setup readiness'
);


select extensions.throws_ok(
  $test$select public.platform_admin_transition_branch_setup(
    admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,
    'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence$test$,
  '23514',null::text,'Early completion cannot bypass the scheduled appointment without approval'
);
update oa4_evidence
set e=jsonb_set(e,'{earlyCompletionApproval}',
  '{"reason":"Merchant requested and approved early same-day setup handover"}'::jsonb);


select extensions.throws_ok($test$select public.platform_admin_transition_branch_setup(owner_user_id,tenant_id,appointment_1_id,'completed',completion_command,'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence$test$,'42501',null,'merchant cannot complete setup');
select extensions.throws_ok($test$select public.platform_admin_transition_branch_setup(admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,'Setup complete','{}') from sellertray_c1b_fixture$test$,'22023',null,'generic completion cannot change state');
select extensions.is((select a.status from public.sellertray_commercial_setup_appointments a join sellertray_c1b_fixture f on f.appointment_1_id=a.id),'scheduled','invalid evidence leaves appointment scheduled');
select extensions.is((select count(*)::integer from public.sellertray_commercial_branch_setup_readiness r join sellertray_c1b_fixture f on f.tenant_id=r.tenant_id),0,'invalid evidence writes no readiness');
select public.platform_admin_transition_branch_setup(admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence;
select extensions.throws_ok($test$update public.sellertray_commercial_setup_appointment_events set reason='Rewrite evidence' where command_id=(select completion_command from sellertray_c1b_fixture)$test$,'55000',null,'completion history cannot be edited');
select extensions.throws_ok($test$delete from public.sellertray_commercial_branch_setup_readiness where tenant_id=(select tenant_id from sellertray_c1b_fixture)$test$,'55000',null,'readiness history cannot be deleted');
select extensions.throws_ok($test$select public.platform_admin_transition_branch_setup(admin_user_id,gen_random_uuid(),appointment_1_id,'completed',completion_command,'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence$test$,'23505',null,'completion retry cannot cross Business scope');
select extensions.lives_ok($test$select public.platform_admin_transition_branch_setup(admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,'Setup complete',e) from sellertray_c1b_fixture,oa4_evidence$test$,'exact completion replay succeeds');
select extensions.throws_ok($test$select public.platform_admin_transition_branch_setup(admin_user_id,tenant_id,appointment_1_id,'completed',completion_command,'Changed reason',e) from sellertray_c1b_fixture,oa4_evidence$test$,'23505',null,'changed replay facts are rejected');
select extensions.is(public.get_sellertray_onboarding_state_core(tenant_id)#>>'{branchSetup,readyCount}','1','only exact completed Branch becomes ready') from sellertray_c1b_fixture;
select extensions.ok((select x->>'settledSetupEvidenceFound'='true' and x->>'prerequisitesSatisfied'='true'
 and x->>'grantAuthorized'='false' from (select sellertray_private.assess_sellertray_complimentary_prerequisites_internal(tenant_id,branch_id) x from sellertray_c1b_fixture) q),
 'Completed same-Branch setup with governed settlement and accepted agreement satisfies preliminary evidence only');

select extensions.ok(exists(select 1 from jsonb_array_elements(public.get_sellertray_onboarding_state_core(tenant_id)->'blockers') b where b->>'branchId'=branch_2_id::text and b->>'message' like 'Lekki%Setup scheduled%'),'blocking Branch is named with appointment status') from sellertray_c1b_fixture;
select extensions.is(public.get_sellertray_onboarding_state_core(tenant_id)#>>'{activation,entitlementState}','not_active','one ready Branch cannot activate a multi-Branch purchase') from sellertray_c1b_fixture;
select extensions.ok(exists(select 1 from public.sellertray_commercial_setup_appointment_events a where a.command_id=completion_command and a.details->>'workerId'=worker_id::text and a.details->>'actorUserId'=admin_user_id::text and a.details->>'completedAt' is not null),'installer actor and server completion time are immutable evidence') from sellertray_c1b_fixture;

update public.tenant_subscriptions s set status='active',current_period_start=now()-interval '1 month',current_period_end=now()+interval '1 month' from sellertray_c1b_fixture f where f.tenant_id=s.tenant_id;
select public.platform_admin_transition_branch_setup(
  admin_user_id,tenant_id,appointment_2_id,'completed',gen_random_uuid(),
  'Lekki setup complete',
  jsonb_set(e,'{equipment,0,identifier}','"BT-123456-LEKKI"'::jsonb)
) from sellertray_c1b_fixture,oa4_evidence;
select extensions.is(public.get_sellertray_onboarding_state_core(tenant_id)#>>'{branchSetup,readyCount}','2','readiness persists even when entitlement reconciliation fails') from sellertray_c1b_fixture;
select extensions.is((select count(*)::integer from public.sellertray_commercial_entitlement_events e join sellertray_c1b_fixture f on f.commercial_order_id=e.commercial_order_id),0,'runtime conflict cannot create entitlement');
select extensions.ok(exists(select 1 from public.platform_admin_audit a where a.tenant_id=tenant_id and a.action='setup_activation_reconciliation_failed'),'reconciliation failure is audited') from sellertray_c1b_fixture;
select extensions.is(public.platform_admin_retry_setup_activation(admin_user_id,tenant_id,installment_obligation_id,'Retry conflicting runtime')->>'retryRequired','true','unresolved recovery reports failure') from sellertray_c1b_fixture;
update public.tenant_subscriptions s set status='trial',current_period_start=null,current_period_end=null from sellertray_c1b_fixture f where f.tenant_id=s.tenant_id;
select extensions.throws_ok($test$select public.platform_admin_retry_setup_activation(owner_user_id,tenant_id,installment_obligation_id,'Unauthorized recovery') from sellertray_c1b_fixture$test$,'42501',null,'merchant cannot invoke Admin recovery');
select public.platform_admin_retry_setup_activation(admin_user_id,tenant_id,installment_obligation_id,'Retry after prerequisite repair') from sellertray_c1b_fixture;
select extensions.is(public.get_sellertray_onboarding_state_core(tenant_id)#>>'{activation,entitlementState}','full','recovery invokes existing full entitlement authority') from sellertray_c1b_fixture;
select extensions.ok(public.orderdesk_subscription_can_write(tenant_id),'authoritative activation enables operational writes') from sellertray_c1b_fixture;
create temp table oa4_activation as select public.get_sellertray_onboarding_state_core(tenant_id)->'activation' a from sellertray_c1b_fixture;
select public.platform_admin_retry_setup_activation(admin_user_id,tenant_id,installment_obligation_id,'Repeat recovery check') from sellertray_c1b_fixture;
select extensions.is(public.get_sellertray_onboarding_state_core(tenant_id)->'activation',(select a from oa4_activation),'recovery replay preserves activation entitlement and guarantee boundaries') from sellertray_c1b_fixture;
select extensions.is((public.get_sellertray_onboarding_state_core(tenant_id)#>>'{activation,guaranteeEnd}')::timestamptz,(public.get_sellertray_onboarding_state_core(tenant_id)#>>'{activation,effectiveFrom}')::timestamptz+interval '1 month','guarantee begins at original activation and lasts one month') from sellertray_c1b_fixture;
select extensions.ok(not has_function_privilege('authenticated','public.platform_admin_retry_setup_activation(uuid,uuid,uuid,text)','execute'),'recovery has no direct client grant');
select extensions.is((select count(*)::integer from public.sellertray_commercial_branch_setup_readiness r join sellertray_c1b_fixture f on f.tenant_id=r.tenant_id),2,'replay never duplicates Branch readiness');

select extensions.ok((select x->>'prerequisitesSatisfied'='true'
 and x->>'setupReadinessId'=(select r.id::text from public.sellertray_commercial_branch_setup_readiness r
 where r.tenant_id=f.tenant_id and r.branch_id=f.branch_id)
 and x->>'grantAuthorized'='false'
 from sellertray_c1b_fixture f cross join lateral (select sellertray_private.assess_sellertray_complimentary_prerequisites_internal(f.tenant_id,f.branch_id) x) q),
 'Previously prepared Branch keeps exact readiness identity and no grant authorization');

-- Synthetic complimentary lifecycle uses the real OA4 evidence above, not
-- fabricated subscription payment or readiness. No runtime cutover.
alter table sellertray_c1b_fixture add column comp_plan_id uuid default gen_random_uuid(), add column comp_version_id uuid default gen_random_uuid(),
 add column comp_command uuid default gen_random_uuid(), add column comp_id uuid, add column comp_revoke uuid default gen_random_uuid();
insert into public.sellertray_plan_profiles(id,code,default_display_name,status,sort_order,created_by_user_id)
select comp_plan_id,'oa4_complimentary_fixture','OA4 Complimentary Fixture','active',918,admin_user_id from sellertray_c1b_fixture;
insert into public.sellertray_plan_profile_versions(id,plan_profile_id,version,status,display_name,description,merchant_summary,allowed_billing_cycles,change_reason,created_by_user_id)
select comp_version_id,comp_plan_id,1,'draft','OA4 Complimentary','Synthetic lifecycle plan','Synthetic lifecycle plan',array['monthly','yearly']::text[],'Prepare synthetic plan',admin_user_id from sellertray_c1b_fixture;
update public.sellertray_plan_profile_versions v set status='published',effective_from=now(),published_at=now(),
 published_by_user_id=f.admin_user_id,change_reason='Publish synthetic lifecycle plan'
 from sellertray_c1b_fixture f where v.id=f.comp_version_id;
insert into public.platform_admin_capability_grant_versions(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,created_by_user_id,reason)
select admin_user_id,c,'tenant',tenant_id,true,admin_user_id,'Synthetic complimentary lifecycle capability'
from sellertray_c1b_fixture cross join (values ('admin.complimentary.grant'),('admin.complimentary.revoke')) a(c);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub',admin_user_id::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',admin_user_id,'role','authenticated','aal','aal2')::text,true) from sellertray_c1b_fixture;
select extensions.ok(not has_function_privilege('authenticated','sellertray_private.grant_sellertray_complimentary_internal(uuid,uuid,uuid,text,text,text,uuid,integer)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.grant_sellertray_complimentary_internal(uuid,uuid,uuid,text,text,text,uuid,integer)','EXECUTE'),
 'Private grant implementation is inaccessible through client roles');
select extensions.throws_ok($test$select sellertray_private.grant_sellertray_complimentary_internal(tenant_id,branch_id,comp_version_id,'monthly','testing','Synthetic approved grant',comp_command,30) from sellertray_c1b_fixture$test$,
 '23514','Existing or suspended legacy Business access requires resolution','Existing legacy paid access cannot be superseded');
select extensions.ok((select x->>'blockerCode'='legacy_access_review' and x->>'grantAuthorized'='false' and x->>'termValidationRequired'='true'
 from sellertray_c1b_fixture f cross join lateral (select public.assess_sellertray_admin_complimentary_readiness_internal(f.admin_user_id,f.tenant_id,f.branch_id) x) q),
 'Admin assessment reports legacy access blocker, not authorization');
select extensions.throws_ok($test$select public.assess_sellertray_admin_complimentary_readiness_internal(owner_user_id,tenant_id,branch_id) from sellertray_c1b_fixture$test$,
 '42501','Scoped complimentary assessment capability required','Merchant cannot use Admin complimentary readiness');
select extensions.throws_ok($test$select public.assess_sellertray_admin_complimentary_readiness_internal(admin_user_id,tenant_id,gen_random_uuid()) from sellertray_c1b_fixture$test$,
 '42501','Scoped complimentary assessment capability required','Unrelated Branch cannot be inspected');
select extensions.ok(not has_function_privilege('authenticated','public.assess_sellertray_admin_complimentary_readiness_internal(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.assess_sellertray_admin_complimentary_readiness_internal(uuid,uuid,uuid)','EXECUTE')
 and has_function_privilege('service_role','public.assess_sellertray_admin_complimentary_readiness_internal(uuid,uuid,uuid)','EXECUTE'),
 'Readiness RPC is exposed solely to verified service transport');
update public.tenant_subscriptions s set status='suspended' from sellertray_c1b_fixture f where s.tenant_id=f.tenant_id;
select extensions.throws_ok($test$select sellertray_private.grant_sellertray_complimentary_internal(tenant_id,branch_id,comp_version_id,'monthly','testing','Synthetic approved grant',comp_command,30) from sellertray_c1b_fixture$test$,
 '23514','Existing or suspended legacy Business access requires resolution','Ambiguous suspended legacy access cannot be bypassed');
update public.tenant_subscriptions s set status='past_due' from sellertray_c1b_fixture f where s.tenant_id=f.tenant_id;
select extensions.ok((select x->>'serviceDeliveryReady'='true' and x->>'grantAuthorized'='false'
 and x->>'runtimeCutoverActive'='false' and x->>'termValidationRequired'='true'
 from sellertray_c1b_fixture f cross join lateral (select public.assess_sellertray_admin_complimentary_readiness_internal(f.admin_user_id,f.tenant_id,f.branch_id) x) q),
 'Prepared Branch readiness is advisory only');
select extensions.ok(not exists(select from (values ('anon'),('service_role')) a(role_name)
 where has_function_privilege(role_name,'public.sellertray_admin_complimentary(uuid,uuid,text,uuid,text,uuid,text,text,integer,uuid)','EXECUTE')),
 'Complimentary commands require an authenticated end-user token');
select set_config('request.jwt.claims',jsonb_build_object('sub',admin_user_id,'role','authenticated','aal','aal1')::text,true) from sellertray_c1b_fixture;
select extensions.throws_ok($q$select public.sellertray_admin_complimentary(tenant_id,branch_id,'grant',comp_command,'Synthetic approved grant',comp_version_id,'monthly','testing',30) from sellertray_c1b_fixture$q$,
 '42501','Verified administrator MFA is required','An otherwise authorised administrator needs MFA');
select set_config('request.jwt.claim.sub',owner_user_id::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',owner_user_id,'role','authenticated','aal','aal2')::text,true) from sellertray_c1b_fixture;
select extensions.throws_ok($q$select public.sellertray_admin_complimentary(tenant_id,branch_id,'grant',comp_command,'Synthetic approved grant',comp_version_id,'monthly','testing',30) from sellertray_c1b_fixture$q$,
 '42501',null,'Merchant ownership with MFA is insufficient');
select set_config('request.jwt.claim.sub',admin_user_id::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',admin_user_id,'role','authenticated','aal','aal2')::text,true) from sellertray_c1b_fixture;
grant select,update(comp_id) on sellertray_c1b_fixture to authenticated;
set local role authenticated;
select extensions.throws_ok($q$select public.sellertray_admin_complimentary(gen_random_uuid(),branch_id,'prepare_grant') from sellertray_c1b_fixture$q$,
 '42501',null,'A Branch cannot be reviewed under a different Business');
select extensions.ok((select public.sellertray_admin_complimentary(tenant_id,branch_id,'prepare_grant')->'plans'
 @> jsonb_build_array(jsonb_build_object('id',comp_version_id,'cycles',array['monthly','yearly']))
 from sellertray_c1b_fixture),'Review returns the current published version and eligible billing cycles');
select extensions.throws_ok($q$select public.sellertray_admin_complimentary(tenant_id,branch_id,'grant',comp_command,'Synthetic approved grant',comp_version_id,'monthly','testing',91) from sellertray_c1b_fixture$q$,
 '22023',null,'An overlong term cannot be submitted');
update sellertray_c1b_fixture set comp_id=(public.sellertray_admin_complimentary(tenant_id,branch_id,'grant',comp_command,'Synthetic approved grant',comp_version_id,'monthly','testing',30)->>'branchSubscriptionId')::uuid;
select extensions.ok((select public.sellertray_admin_complimentary(tenant_id,branch_id,'grant',comp_command,'Synthetic approved grant',comp_version_id,'monthly','testing',30)->>'alreadyApplied'='true' from sellertray_c1b_fixture),
 'Repeated Admin submission retains the original term');
select extensions.ok((select public.sellertray_admin_complimentary(tenant_id,branch_id,'prepare_revoke')#>>'{term,id}'=comp_id::text
 from sellertray_c1b_fixture),'Review binds cancellation to the current complimentary term');
select extensions.throws_ok($q$select public.sellertray_admin_complimentary(tenant_id,branch_2_id,'revoke',comp_revoke,'Synthetic active revocation',p_subscription_id=>comp_id) from sellertray_c1b_fixture$q$,
 '23514',null,'A different Branch cannot revoke this term');
reset role;
select extensions.ok((select s.lifecycle_status='active' and s.entitlement_period_end-s.entitlement_period_start=interval '720 hours'
 and s.settlement_qualified_at is null and s.fully_settled_at is null and s.commercial_order_id is null
 and s.master_agreement_acceptance_id is not null and s.setup_readiness_id is not null
 from public.sellertray_branch_subscriptions s join sellertray_c1b_fixture f on s.id=f.comp_id),
 'Atomic complimentary grant activates exact bounded term with genuine legal and setup evidence and no payment');
select extensions.ok((select sellertray_private.grant_sellertray_complimentary_internal(tenant_id,branch_id,comp_version_id,'monthly','testing','Synthetic approved grant',comp_command,30)->>'alreadyApplied'='true' from sellertray_c1b_fixture),
 'Exact grant replay creates no second term');
select extensions.throws_ok($test$select sellertray_private.grant_sellertray_complimentary_internal(tenant_id,branch_id,comp_version_id,'monthly','testing','Synthetic approved grant',comp_command,31) from sellertray_c1b_fixture$test$,
 '23505','Complimentary grant command is already used for different facts','Changed duration cannot reuse grant command');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a join sellertray_c1b_fixture f on a.tenant_id=f.tenant_id
 where a.action='complimentary_access_activated' and a.detail->>'branchSubscriptionId'=f.comp_id::text),
 'Grant replay preserves single immutable activation audit');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok((select x->>'accessMode'='full' and x->>'complimentary'='true' and x->>'runtimeCutoverActive'='false'
 and x->'nextRenewalAt'='null'::jsonb and not public.orderdesk_subscription_can_write(f.tenant_id)
 from sellertray_c1b_fixture f cross join lateral (select public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_id,now()) x) q),
 'Canonical target resolves complimentary entitlement without changing current Business access');

select extensions.ok((select x->>'complimentaryEntitledBranchCount'='1'
 and x->>'nonComplimentaryEntitledBranchCount'='0' and x->>'entitledBranchCount'='1'
 and x->'nearestRenewalAt'='null'::jsonb
 from sellertray_c1b_fixture f cross join lateral
 (select public.get_sellertray_business_branch_subscription_summary(f.tenant_id,now()) x) q),
 'Business summary counts complimentary coverage separately without inventing a paid renewal');
select extensions.ok((select exists(select 1 from jsonb_array_elements(x->'items') b
 where b->>'branchId'=f.branch_id::text and b->>'complimentary'='true'
 and b->>'provenanceKind'='complimentary' and b->>'settlementQualified'='false'
 and b->>'currentAvailable'='false' and b->>'accessMode'='full')
 from sellertray_c1b_fixture f cross join lateral
 (select public.list_sellertray_admin_branch_access_internal(f.admin_user_id,f.tenant_id,null,50) x) q),
 'Scoped Admin inspection distinguishes complimentary target from paid settlement and current availability');

select extensions.ok((select public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_id,s.entitlement_period_end)->>'effectiveStatus'='expired'
 and public.resolve_sellertray_branch_entitlement(f.tenant_id,f.branch_id,s.entitlement_period_end)->>'accessMode'='read_only'
 from sellertray_c1b_fixture f join public.sellertray_branch_subscriptions s on s.id=f.comp_id),
 'Access expires automatically at exact term end without scheduler reliance');
-- Rollback-only historical snapshots. The grant API intentionally cannot
-- backdate a term. Keep all constraints and audit triggers enabled.
select extensions.ok(not exists(
 select 1 from (values ('anon'),('authenticated'),('service_role')) roles(name)
 where has_function_privilege(name,'sellertray_private.expire_due_sellertray_complimentary_internal(uuid,integer)','EXECUTE')),
 'No client or service role can run the private expiry worker');
select extensions.throws_ok($test$select sellertray_private.expire_due_sellertray_complimentary_internal(null,1)$test$,
 '22023',null,'Expiry cannot run across all Businesses');
select extensions.throws_ok($test$select sellertray_private.expire_due_sellertray_complimentary_internal(gen_random_uuid(),101)$test$,
 '22023',null,'Expiry batch is bounded');

create temp table comp_history as
 select gen_random_uuid() as id, s.tenant_id, s.id as source_id,
   now()-n*interval '24 hours' as starts_at, now()-(n-1)*interval '24 hours' as ends_at
 from public.sellertray_branch_subscriptions s join sellertray_c1b_fixture f on f.comp_id=s.id
 cross join generate_series(1,2) g(n);

insert into public.sellertray_branch_subscriptions(
 id,tenant_id,branch_id,plan_profile_version_id,billing_cycle,committed_at,
 setup_required,setup_readiness_id,required_master_agreement_version_id,master_agreement_acceptance_id,
 provenance_kind,provenance,creation_command_id,created_actor_kind,created_by_user_id,
 complimentary_requested_start,complimentary_requested_end)
select h.id,s.tenant_id,s.branch_id,s.plan_profile_version_id,s.billing_cycle,h.starts_at,
 s.setup_required,s.setup_readiness_id,s.required_master_agreement_version_id,s.master_agreement_acceptance_id,
 s.provenance_kind,s.provenance,gen_random_uuid(),s.created_actor_kind,s.created_by_user_id,h.starts_at,h.ends_at
from comp_history h join public.sellertray_branch_subscriptions s on s.id=h.source_id;

insert into public.sellertray_branch_subscription_events(
 tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,actor_kind,actor_user_id,reason)
select s.tenant_id,s.id,s.branch_id,s.creation_command_id,'created',h.starts_at,'platform_admin',
 s.created_by_user_id,'Historical synthetic commitment'
from comp_history h join public.sellertray_branch_subscriptions s on s.id=h.id;

update public.sellertray_branch_subscriptions s set lifecycle_status='active',
 activated_at=h.starts_at,entitlement_period_start=h.starts_at,
 entitlement_period_end=h.ends_at,expected_full_term_end=h.ends_at
from comp_history h where s.id=h.id;
insert into public.sellertray_branch_subscription_events(
 tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,actor_kind,actor_user_id,reason,details)
select s.tenant_id,s.id,s.branch_id,gen_random_uuid(),'activated',h.starts_at,'platform_admin',
 s.created_by_user_id,'Historical synthetic activation',
 jsonb_build_object('targetStatus','active','entitlementPeriodEnd',h.ends_at)
from comp_history h join public.sellertray_branch_subscriptions s on s.id=h.id;

select extensions.ok((select bool_and(public.sellertray_branch_subscription_effective_status(id,ends_at)='expired')
 from comp_history),'Both deadlines restrict access before any expiry event is posted');
select extensions.ok((select bool_and(public.sellertray_branch_subscription_effective_status(id,ends_at-interval '1 microsecond')='active')
 from comp_history),'Complimentary coverage includes the final instant before each deadline');
select extensions.ok((select bool_and(public.sellertray_branch_subscription_effective_status(id,starts_at)='active')
 from comp_history),'Complimentary coverage includes the exact start instant');
select extensions.ok(sellertray_private.expire_due_sellertray_complimentary_internal(gen_random_uuid())->>'expiredCount'='0',
 'Unrelated Business cannot consume pending expiry work');
select extensions.ok(not exists(select from (values ('anon'),('authenticated'),('service_role')) r(role_name)
 where has_function_privilege(role_name,'sellertray_private.dispatch_due_complimentary_expiry(integer)','EXECUTE')),
 'Only internal scheduling authority may dispatch due terms');
select extensions.throws_ok('select sellertray_private.dispatch_due_complimentary_expiry(101)','22023',null,'Reject an oversized global quota');
select extensions.throws_ok('select sellertray_private.dispatch_due_complimentary_expiry(null)','22023',null,'NULL cannot disable the global quota');
-- CI expiry concurrency fixture boundary
-- Rehearse on the synthetic history only, then undo to retain the
-- independent single-Business worker assertions and event audit below.
create function pg_temp.dispatch_proof() returns jsonb language plpgsql as $proof$
declare
 result jsonb;
begin
 if exists(select from public.sellertray_branch_subscriptions s
    where s.provenance_kind='complimentary' and s.lifecycle_status='active' and s.entitlement_period_end<=now()
      and not exists(select from comp_history h where h.id=s.id)) then
    raise exception 'Unexpected due term outside disposable fixtures';
 end if;
 begin
   result:=jsonb_build_object('first',sellertray_private.dispatch_due_complimentary_expiry(1));
   result:=result||jsonb_build_object('oldest',(select bool_and(s.lifecycle_status=case when h.ends_at<now() then 'expired' else 'active' end)
      from comp_history h join public.sellertray_branch_subscriptions s on s.id=h.id));
   result:=result||jsonb_build_object('second',sellertray_private.dispatch_due_complimentary_expiry());
   result:=result||jsonb_build_object('retry',sellertray_private.dispatch_due_complimentary_expiry());
   result:=result||jsonb_build_object('events',(select count(*) from comp_history h
     join public.sellertray_branch_subscription_events e on e.branch_subscription_id=h.id
       and e.tenant_id=h.tenant_id and e.event_type='expired' and e.effective_at=h.ends_at));
   raise exception 'Restore pending terms' using errcode='ZX920';
 exception when sqlstate 'ZX920' then return result;
 end;
end
$proof$;
create temp table expiry_dispatch_result as select pg_temp.dispatch_proof() proof;
select extensions.ok(proof @> '{"first":{"businessCount":1,"expiredCount":1,"skippedCount":0},"oldest":true}',
 'One global slot processes the oldest deadline only') from expiry_dispatch_result;
select extensions.ok(proof @> '{"second":{"businessCount":1,"expiredCount":1},"events":2}',
 'Dispatch drains the remaining term with the original Business and event time') from expiry_dispatch_result;
select extensions.ok(proof @> '{"retry":{"businessCount":0,"expiredCount":0,"skippedCount":0}}',
 'An empty retry performs no Business work') from expiry_dispatch_result;
-- Add a second disposable Business between the two existing deadlines.
-- Keep setup and agreement evidence tenant-local. No scheduler or external calls.
create function pg_temp.multi_business_expiry() returns jsonb language plpgsql as $proof$
declare
 f sellertray_c1b_fixture%rowtype;
 t uuid:=gen_random_uuid();
 b uuid;
 purchase uuid;
 area uuid;
 worker uuid;
 appointment uuid;
 evidence jsonb;
 term uuid:=gen_random_uuid();
 starts timestamptz:=now()-interval '36 hours';
 deadline timestamptz:=now()-interval '12 hours';
 result jsonb;
begin
 select * into strict f from sellertray_c1b_fixture;
 if (select count(*) from comp_history)<>2 or exists(
   select from public.sellertray_branch_subscriptions s
   where s.provenance_kind='complimentary' and s.lifecycle_status='active'
     and s.entitlement_period_end<=now() and not exists(select from comp_history h where h.id=s.id)
 ) then raise exception 'Expected only the two synthetic deadlines'; end if;
 begin
   insert into public.tenants(id,name,slug,merchant_code,subscription_status)
   values(t,'Second expiry fixture','expiry-'||t::text,'X2B','trial');
   insert into public.tenant_members(tenant_id,user_id,role) values(t,f.owner_user_id,'owner');
   select id into strict b from public.branches where tenant_id=t and is_default;
   set constraints all deferred;
   insert into public.sellertray_commercial_orders(
     tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id)
   values(t,'EXP-'||upper(substr(t::text,1,8)),'NGN',1000,now(),f.admin_user_id) returning id into purchase;
   insert into public.sellertray_commercial_order_price_snapshots(
     tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,description_snapshot)
   values(t,purchase,1,'subscription',f.subscription_price_id,null,'Annual SellerTray subscription'),
         (t,purchase,2,'branch_setup',f.setup_price_id,b,'SellerTray Branch setup');
   set constraints all immediate;
   perform public.platform_admin_record_commercial_adjustment(
     f.admin_user_id,t,purchase,gen_random_uuid(),1000,'Synthetic setup discount','{}');
   perform public.accept_sellertray_master_agreement(t,f.agreement_id,'Fixture Owner','{}',gen_random_uuid(),f.owner_user_id);
   area:=public.platform_admin_upsert_setup_service_area(f.admin_user_id,t,null,'EXP','Lagos',true,'Fixture area');
   worker:=public.platform_admin_upsert_setup_worker(f.admin_user_id,t,null,'EXP-W','Fixture installer',true,1,0,array[area],'Fixture worker');
   perform public.platform_admin_assign_branch_setup_service_area(f.admin_user_id,t,b,area,'Fixture coverage');
   appointment:=public.platform_admin_schedule_branch_setup(f.admin_user_id,t,purchase,b,worker,area,
     now()+interval '3 days',now()+interval '3 days 1 hour',null,null,gen_random_uuid(),'Fixture schedule');
   -- A claimed test receipt is insufficient. Supply independent synthetic
   -- register, printer and completed job rows for this exact Branch.
   insert into public.sellertray_registers(tenant_id,branch_id,code,name,is_default,is_active)
   values(t,b,'EXPM','Expiry register',false,true);
   insert into public.sellertray_printers(tenant_id,branch_id,register_id,display_name,transport,
     hardware_identifier,paper_width_mm,is_default,is_active,created_by_user_id)
   select t,b,r.id,'Expiry printer','bluetooth','EXP-BT-2',58,true,true,f.owner_user_id
   from public.sellertray_registers r where r.tenant_id=t and r.branch_id=b and r.code='EXPM';
   insert into public.sellertray_print_jobs(tenant_id,branch_id,register_id,printer_id,job_type,
     request_key,status,transport,printer_name,hardware_identifier,paper_width_mm,
     content_snapshot,requested_by_user_id,requested_at,started_at,completed_at)
   select t,b,p.register_id,p.id,'test','expiry-proof-'||p.id::text,'printed','bluetooth',
     p.display_name,p.hardware_identifier,p.paper_width_mm,
     jsonb_build_object('formatVersion',1,'documentType','test','title','Expiry receipt test'),
     f.owner_user_id,now(),now(),now()
   from public.sellertray_printers p where p.tenant_id=t and p.branch_id=b and p.hardware_identifier='EXP-BT-2';
   perform public.platform_admin_transition_branch_setup(f.admin_user_id,t,appointment,'completed',gen_random_uuid(),
     'Fixture completed',jsonb_set(e,'{equipment,0,identifier}','"EXP-BT-2"')) from oa4_evidence;
   evidence:=sellertray_private.assess_sellertray_complimentary_prerequisites_internal(t,b);
   if evidence->>'prerequisitesSatisfied' is distinct from 'true' then
     raise exception 'Second fixture requires independent evidence';
   end if;

   -- Use the same historical snapshot pattern as comp_history. The public
   -- grant command deliberately cannot backdate a complimentary term.
   insert into public.sellertray_branch_subscriptions(
     id,tenant_id,branch_id,plan_profile_version_id,billing_cycle,committed_at,
     setup_required,setup_readiness_id,required_master_agreement_version_id,master_agreement_acceptance_id,
     provenance_kind,provenance,creation_command_id,created_actor_kind,created_by_user_id,
     complimentary_requested_start,complimentary_requested_end)
   values(term,t,b,f.comp_version_id,'monthly',starts,true,(evidence->>'setupReadinessId')::uuid,
     (evidence->>'requiredMasterAgreementVersionId')::uuid,(evidence->>'masterAgreementAcceptanceId')::uuid,
     'complimentary','{"purpose":"testing","reason":"Synthetic expiry rehearsal"}',gen_random_uuid(),
     'platform_admin',f.admin_user_id,starts,deadline);
   insert into public.sellertray_branch_subscription_events(
     tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,actor_kind,actor_user_id,reason)
   select t,term,b,creation_command_id,'created',starts,'platform_admin',f.admin_user_id,'Second synthetic commitment'
   from public.sellertray_branch_subscriptions where id=term;
   update public.sellertray_branch_subscriptions set lifecycle_status='active',
     activated_at=starts,entitlement_period_start=starts,entitlement_period_end=deadline,expected_full_term_end=deadline
   where id=term and tenant_id=t;
   insert into public.sellertray_branch_subscription_events(
     tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,actor_kind,actor_user_id,reason,details)
   values(t,term,b,gen_random_uuid(),'activated',starts,'platform_admin',f.admin_user_id,'Second synthetic activation',
     jsonb_build_object('targetStatus','active','entitlementPeriodEnd',deadline));

   result:=jsonb_build_object('first',sellertray_private.dispatch_due_complimentary_expiry(2));
   result:=result||jsonb_build_object('ordered',
     (select lifecycle_status='expired' from public.sellertray_branch_subscriptions where id=term and tenant_id=t)
     and (select count(*)=2 and bool_and(s.lifecycle_status=case when h.ends_at<deadline then 'expired' else 'active' end)
       from comp_history h join public.sellertray_branch_subscriptions s on s.id=h.id and s.tenant_id=h.tenant_id));
   result:=result||jsonb_build_object('drain',sellertray_private.dispatch_due_complimentary_expiry(2));
   result:=result||jsonb_build_object('retry',sellertray_private.dispatch_due_complimentary_expiry(2));
   result:=result||jsonb_build_object('audit',(
     select count(*)=3 and count(distinct e.branch_subscription_id)=3 and bool_and(
       e.tenant_id=h.tenant_id and e.branch_id=h.branch_id and e.effective_at=h.ends_at
       and e.actor_kind='system' and e.actor_user_id is null
       and e.command_id=md5('sellertray-complimentary-expire|'||h.tenant_id::text||'|'||h.id::text)::uuid)
     from (select id,tenant_id,f.branch_id as branch_id,ends_at from comp_history
           union all select term,t,b,deadline) h
     join public.sellertray_branch_subscription_events e on e.branch_subscription_id=h.id
     where e.event_type='expired'));
   raise exception 'Restore original history' using errcode='ZX921';
 exception when sqlstate 'ZX921' then return result;
 end;
end;
$proof$;
create temp table multi_expiry_result as select pg_temp.multi_business_expiry() proof;
select extensions.ok(proof @> '{"first":{"businessCount":2,"expiredCount":2,"skippedCount":0},"ordered":true}',
 'Two global slots expire the earliest two terms across Businesses and preserve the third') from multi_expiry_result;
select extensions.ok(proof @> '{"drain":{"businessCount":1,"expiredCount":1,"skippedCount":0}}',
 'The next batch drains only the remaining Business') from multi_expiry_result;
select extensions.ok(proof @> '{"retry":{"businessCount":0,"expiredCount":0,"skippedCount":0},"audit":true}',
 'Retry leaves exactly one scoped system event at each original deadline') from multi_expiry_result;

select extensions.ok((select sellertray_private.expire_due_sellertray_complimentary_internal(tenant_id,1)
 = '{"expiredCount":1,"skippedCount":0,"runtimeCutoverActive":false}'::jsonb from sellertray_c1b_fixture),
 'Batch of one posts only one overdue event without cutover');
select extensions.ok((select bool_and(s.lifecycle_status=case when h.ends_at<now() then 'expired' else 'active' end)
 from comp_history h join public.sellertray_branch_subscriptions s on s.id=h.id),
 'Oldest deadline is processed first');
select extensions.ok((select sellertray_private.expire_due_sellertray_complimentary_internal(tenant_id)->>'expiredCount'='1'
 from sellertray_c1b_fixture),'Term ending exactly at transaction time is due');
select extensions.ok((select sellertray_private.expire_due_sellertray_complimentary_internal(tenant_id)->>'expiredCount'='0'
 from sellertray_c1b_fixture),'Repeated scan is a no-op');
select extensions.ok((select count(*)=2 and count(distinct e.branch_subscription_id)=2
 and bool_and(e.actor_kind='system' and e.actor_user_id is null and e.effective_at=h.ends_at
 and e.details->>'previousStatus'='active' and e.details->>'targetStatus'='expired'
 and e.command_id=md5('sellertray-complimentary-expire|'||h.tenant_id::text||'|'||h.id::text)::uuid)
 from comp_history h join public.sellertray_branch_subscription_events e on e.branch_subscription_id=h.id
 where e.event_type='expired'),'Exactly one system event per term retains its original deadline and command');
select extensions.ok((select bool_and(public.sellertray_branch_subscription_effective_status(id,ends_at-interval '1 microsecond')='active'
 and public.sellertray_branch_subscription_effective_status(id,ends_at)='expired') from comp_history),
 'Delayed posting preserves historical entitlement up to the exclusive boundary');
select extensions.ok((select s.lifecycle_status='active' from sellertray_c1b_fixture f
 join public.sellertray_branch_subscriptions s on s.id=f.comp_id),'Current complimentary term remains active');

select extensions.throws_ok($test$select public.transition_sellertray_branch_subscription(tenant_id,comp_id,'expired',now(),null,null,gen_random_uuid(),'Synthetic premature expiry','system',null) from sellertray_c1b_fixture$test$,
 '23514','Complimentary expiry must occur at its governed boundary','System cannot expire complimentary term early');
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.ok((select public.sellertray_admin_complimentary(tenant_id,branch_id,'revoke',comp_revoke,'Synthetic active revocation',p_subscription_id=>comp_id)->>'status'='cancelled' from sellertray_c1b_fixture),
 'Scoped MFA revocation uses the canonical cancellation transition for active terms');
select extensions.ok((select public.sellertray_admin_complimentary(tenant_id,branch_id,'revoke',comp_revoke,'Synthetic active revocation',p_subscription_id=>comp_id)->>'alreadyApplied'='true' from sellertray_c1b_fixture),
 'Retry uses the original cancellation timestamp and creates no new audit entry');
select extensions.throws_ok($q$select public.sellertray_admin_complimentary(tenant_id,branch_id,'revoke',comp_revoke,'Different reason',p_subscription_id=>comp_id) from sellertray_c1b_fixture$q$,
 '23514',null,'Changed cancellation reason cannot reuse a command');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok((select public.resolve_sellertray_branch_entitlement(tenant_id,branch_id,statement_timestamp())->>'accessMode'='read_only' from sellertray_c1b_fixture),
 'Revoked complimentary access immediately resolves read-only');

select extensions.ok((select x->>'complimentaryEntitledBranchCount'='0' and x->>'entitledBranchCount'='0'
 from sellertray_c1b_fixture f cross join lateral
 (select public.get_sellertray_business_branch_subscription_summary(f.tenant_id,statement_timestamp()) x) q),
 'Revoked complimentary term no longer counts as entitled');
select extensions.ok((select count(*)=1 from public.sellertray_branch_subscription_events e
 join sellertray_c1b_fixture f on e.branch_subscription_id=f.comp_id
 where e.event_type='cancelled' and e.effective_at>(select s.activated_at from public.sellertray_branch_subscriptions s where s.id=f.comp_id)),
 'Revocation is strictly later than activation without weakening chronological guard');

select extensions.ok((select count(*)=3 from public.sellertray_branch_subscription_events e join sellertray_c1b_fixture f on e.branch_subscription_id=f.comp_id),
 'Grant and revoke preserve exact created activated and cancelled history');
select extensions.ok((select sellertray_private.expire_due_sellertray_complimentary_internal(tenant_id)->>'expiredCount'='0'
 from sellertray_c1b_fixture),'Revoked term is not processed by expiry');
-- Test classifier inputs in memory only. Never insert a paid subscription,
-- payment, order or settlement to simulate the separately staged authority.
create temp table conversion_cases as
with inputs as (
 select c as old_term, jsonb_populate_record(null::public.sellertray_branch_subscriptions,
   jsonb_build_object('tenant_id',c.tenant_id,'branch_id',c.branch_id,'supersedes_branch_subscription_id',c.id,
     'provenance_kind','commercial_order','committed_at',h.ends_at,'activated_at',h.ends_at,
     'settlement_qualified_at',h.ends_at,'fully_settled_at',now(),
     'commercial_order_id',gen_random_uuid(),'commercial_order_line_id',gen_random_uuid(),
     'installment_obligation_id',gen_random_uuid(),'billing_cycle',c.billing_cycle,
     'plan_profile_version_id',c.plan_profile_version_id)) as paid
 from comp_history h join public.sellertray_branch_subscriptions c on c.id=h.id where h.ends_at<now()
)
select old_term,paid,jsonb_build_object('tenantId',(paid).tenant_id,'branchId',(paid).branch_id,
 'commercialOrderId',(paid).commercial_order_id,'commercialOrderLineId',(paid).commercial_order_line_id,
 'installmentObligationId',(paid).installment_obligation_id,'planProfileVersionId',(paid).plan_profile_version_id,
 'billingCycle',(paid).billing_cycle,'obligationScope','branch_subscription','currency','NGN',
 'grossAmount',1200,'netAmountDue',1200,'totalConfirmedPaymentAmount',1200,
 'settlementStatus','settled','outstandingAmount',0) as evidence from inputs;

select extensions.ok((select sellertray_private.complimentary_conversion_at(old_term,paid,1000,'NGN',evidence,now())=now()
 from conversion_cases),'Conversion dates from the later of full settlement and activation');
select extensions.ok((select bool_and(sellertray_private.complimentary_conversion_at(
 old_term,paid,1000,'NGN',evidence||patch,now()) is null)
 from conversion_cases cross join (values
 ('{"totalConfirmedPaymentAmount":0,"netAmountDue":0}'::jsonb),
 ('{"totalConfirmedPaymentAmount":200,"netAmountDue":200}'::jsonb),
 ('{"outstandingAmount":1}'::jsonb),('{"settlementStatus":"partially_settled"}'::jsonb),
 ('{"currency":"USD"}'::jsonb),('{"obligationScope":"business"}'::jsonb),
 (jsonb_build_object('branchId',gen_random_uuid())),(jsonb_build_object('tenantId',gen_random_uuid())),
 (jsonb_build_object('installmentObligationId',gen_random_uuid())),
 (jsonb_build_object('commercialOrderLineId',gen_random_uuid()))) changes(patch)),
 'Setup-only, discounted-to-zero, partial and unrelated payments cannot establish conversion');
select extensions.ok((select bool_and(sellertray_private.complimentary_conversion_at(
 old_term,jsonb_populate_record(paid,patch),1000,'NGN',evidence,now()) is null)
 from conversion_cases cross join (values
 ('{"provenance_kind":"legacy_compatibility"}'::jsonb),
 ('{"supersedes_branch_subscription_id":null}'::jsonb),
 ('{"activated_at":null}'::jsonb),('{"fully_settled_at":null}'::jsonb),
 (jsonb_build_object('fully_settled_at',now()+interval '1 day'))) changes(patch)),
 'Legacy coverage, unlinked terms, pending activation and future settlement are excluded');
select extensions.ok((select exists(select 1 from jsonb_array_elements(
 public.list_sellertray_admin_branch_access_internal(f.admin_user_id,f.tenant_id,null,50)->'items') b
 where b->>'branchId'=f.branch_id::text and b#>>'{firstPaidConversion,status}'=
 case when to_regprocedure('public.get_sellertray_commercial_obligation_settlement_state(uuid,uuid)') is null
 then 'unavailable' else 'unverified' end and b#>'{firstPaidConversion,convertedAt}'='null'::jsonb)
 from sellertray_c1b_fixture f),'Admin never sees the existing Business setup payment as a paid Branch conversion');
select extensions.ok(not exists(select 1 from (values ('authenticated'),('anon'),('service_role')) roles(name)
 where has_function_privilege(name,'sellertray_private.first_complimentary_conversion(uuid,uuid)','execute')),
 'Direct conversion inspection is unavailable outside the governed Admin projection');

-- Restore only the disposable fixture's legacy state for prior OA4 support tests.
update public.tenant_subscriptions s set status='active' from sellertray_c1b_fixture f where s.tenant_id=f.tenant_id;
select set_config('request.jwt.claim.sub',owner_user_id::text,true) from sellertray_c1b_fixture;
select set_config('request.jwt.claims','{}',true);

create temp table oa4_support(id uuid default gen_random_uuid()); insert into oa4_support default values;
insert into auth.users(id,email) select id,'oa4-support@example.com' from oa4_support;
insert into public.platform_admins(user_id,role) select id,'support' from oa4_support;
select extensions.throws_ok($test$select public.platform_admin_retry_setup_activation(s.id,f.tenant_id,f.installment_obligation_id,'Support without capability') from sellertray_c1b_fixture f,oa4_support s$test$,'42501',null,'read-only Support cannot recover activation');
insert into public.platform_admin_capability_grant_versions(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,created_by_user_id,reason)
select s.id,'admin.branch_setup.manage','tenant',f.tenant_id,true,f.admin_user_id,'Scoped setup recovery delegation' from sellertray_c1b_fixture f,oa4_support s;
select extensions.lives_ok($test$select public.platform_admin_retry_setup_activation(s.id,f.tenant_id,f.installment_obligation_id,'Scoped support recovery') from sellertray_c1b_fixture f,oa4_support s$test$,'Support with explicit scoped setup capability can recover');
select extensions.throws_ok($test$select public.platform_admin_retry_setup_activation(s.id,gen_random_uuid(),f.installment_obligation_id,'Wrong Business recovery') from sellertray_c1b_fixture f,oa4_support s$test$,'42501',null,'scoped setup capability cannot recover a different Business');

select extensions.ok((select public.sellertray_branch_requires_commercial_setup(
 tenant_id,branch_id,null) from sellertray_c1b_fixture),
 'A full discount without a confirmed payment does not establish paid setup history');
select * from extensions.finish(); rollback;
