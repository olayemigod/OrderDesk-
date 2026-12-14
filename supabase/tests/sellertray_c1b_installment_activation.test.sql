begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(28);

create temp table sellertray_c1b_fixture (
  admin_user_id uuid not null,
  owner_user_id uuid not null,
  tenant_id uuid not null,
  branch_id uuid not null,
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
  select tenant_id,'C1B-'||upper(substr(tenant_id::text,1,8)),'NGN',1000,now(),admin_user_id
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
from sellertray_c1b_fixture;
set constraints all immediate;

set constraints validate_sellertray_commercial_installment_obligation deferred;
set constraints validate_sellertray_commercial_installment_schedule_line deferred;

with inserted as (
  insert into public.sellertray_commercial_installment_obligations(
    tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id
  )
  select tenant_id,commercial_order_id,'two_installment_70_30','NGN',1000,admin_user_id
  from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set installment_obligation_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_installment_schedule(
    tenant_id,installment_obligation_id,sequence_no,percentage,amount_due
  )
  select tenant_id,installment_obligation_id,1,70,700 from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set schedule_1_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_installment_schedule(
    tenant_id,installment_obligation_id,sequence_no,percentage,amount_due
  )
  select tenant_id,installment_obligation_id,2,30,300 from sellertray_c1b_fixture returning id
)
update sellertray_c1b_fixture set schedule_2_id=(select id from inserted);
set constraints all immediate;

update sellertray_c1b_fixture f
set agreement_id=public.publish_sellertray_master_agreement_admin(
  'test-'||substr(f.tenant_id::text,1,8),
  'SellerTray Master Agreement',
  'Universal C1B installment activation agreement content',
  now()-interval '1 minute',
  'C1B activation test publication',
  f.admin_user_id
);

select extensions.ok(
  to_regclass('public.sellertray_commercial_branch_setup_readiness') is not null
  and to_regclass('public.sellertray_commercial_installment_payment_confirmations') is not null
  and to_regprocedure('public.reconcile_sellertray_installment_entitlement(uuid,uuid)') is not null
  and not has_function_privilege('authenticated','public.reconcile_sellertray_installment_entitlement(uuid,uuid)','EXECUTE'),
  'C1B persistence and reconciliation exist behind service authority'
);

select extensions.ok(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'entitlementState'='pending_agreement'
  and (public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'setupRequiredCount')::integer=1,
  'C1B starts pending Master Agreement and derives Branch setup from the commercial order'
);

do $$
begin
  begin
    perform public.reserve_sellertray_installment_checkout(
      f.tenant_id,f.schedule_2_id,f.checkout_2_command,f.owner_user_id,'owner@example.com'
    ) from sellertray_c1b_fixture f;
  exception when sqlstate '23514' then
    update sellertray_c1b_fixture set second_before_first_rejected=true;
  end;
end
$$;
select extensions.ok(
  (select second_before_first_rejected from sellertray_c1b_fixture),
  'later installment cannot bypass an unpaid earlier installment'
);

select public.accept_sellertray_master_agreement(
  f.tenant_id,f.agreement_id,'C1B Test Owner',
  jsonb_build_object('channel','merchant_web','authority_confirmed',true),
  gen_random_uuid(),f.owner_user_id
) from sellertray_c1b_fixture f;

select extensions.is(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'entitlementState','pending_setup'::text,
  'Master Agreement acceptance alone does not activate entitlement'
);


-- Master Agreement acceptance is Business-wide, not purchase-specific consent.
select extensions.ok((select r->>'reviewCode'='review_unpaid_purchase'
  and r->>'hasConfirmedContractEvidence'='false'
  and r->>'hasSetupEvidence'='false'
  and r->>'cancellationAuthorized'='false'
  from sellertray_c1b_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,f.commercial_order_id) r) q),
  'Accepted Master Agreement alone is not purchase-specific recovery evidence');

-- OA5: preceding setup proof is a real canonical native test-job fixture,
-- not a claim in the old C1/OA2 readiness JSON. Historical authority is unchanged.
insert into public.sellertray_registers(
  tenant_id,branch_id,code,name,is_default,is_active)
select f.tenant_id,f.branch_id,'OA5NATIVE','OA5 proof register',false,true
from sellertray_c1b_fixture f;
insert into public.sellertray_printers(
  tenant_id,branch_id,register_id,display_name,transport,hardware_identifier,
  paper_width_mm,is_default,is_active,created_by_user_id)
select f.tenant_id,f.branch_id,r.id,'OA5 proof printer','bluetooth',
  'OA5-NATIVE-PROOF',58,false,true,f.admin_user_id
from sellertray_c1b_fixture f join public.sellertray_registers r
  on r.tenant_id=f.tenant_id and r.branch_id=f.branch_id and r.code='OA5NATIVE';
insert into public.sellertray_print_jobs(
  tenant_id,branch_id,register_id,printer_id,job_type,request_key,status,
  transport,printer_name,hardware_identifier,paper_width_mm,content_snapshot,
  requested_by_user_id,requested_at,started_at,completed_at)
select p.tenant_id,p.branch_id,p.register_id,p.id,'test',
  'oa5-c1b-proof-'||p.id::text,'printed','bluetooth',p.display_name,
  p.hardware_identifier,p.paper_width_mm,
  jsonb_build_object('formatVersion',1,'documentType','test'),
  f.admin_user_id,now(),now(),now()
from sellertray_c1b_fixture f join public.sellertray_printers p
  on p.tenant_id=f.tenant_id and p.branch_id=f.branch_id
  and p.hardware_identifier='OA5-NATIVE-PROOF';

select public.mark_sellertray_commercial_branch_setup_ready(
  f.tenant_id,f.commercial_order_id,f.branch_id,gen_random_uuid(),
  jsonb_build_object('source','c1b_test','equipment',jsonb_build_array(jsonb_build_object('kind','bluetooth_printer','identifier','OA5-NATIVE-PROOF'))),'C1B setup completed',now(),f.admin_user_id
) from sellertray_c1b_fixture f;

select extensions.is(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'entitlementState','awaiting_qualifying_settlement'::text,
  'Master Agreement plus setup readiness still waits for confirmed payment'
);

select extensions.ok((select r->>'reviewCode'='review_contract_or_setup_history'
  and r->>'hasSetupEvidence'='true'
  and r->>'cancellationAuthorized'='false'
  and r->>'replacementAuthorized'='false'
  from sellertray_c1b_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,f.commercial_order_id) r) q),
  'Actual setup readiness requires recovery review even before any checkout or payment');

with reserved as (
  select f.*,public.reserve_sellertray_installment_checkout(
    f.tenant_id,f.schedule_1_id,f.checkout_1_command,f.owner_user_id,'owner@example.com'
  ) as result from sellertray_c1b_fixture f
)
update sellertray_c1b_fixture set checkout_1_id=(reserved.result->>'sessionId')::uuid from reserved;

select extensions.ok(
  exists(
    select 1 from public.billing_checkout_sessions s
    join sellertray_c1b_fixture f on s.id=f.checkout_1_id
    where s.checkout_kind='installment' and s.status='preparing'
      and s.amount=700 and s.currency='NGN' and s.installment_schedule_id=f.schedule_1_id
  )
  and (select (public.reserve_sellertray_installment_checkout(
    tenant_id,schedule_1_id,checkout_1_command,owner_user_id,'owner@example.com'
  )->>'sessionId')::uuid=checkout_1_id from sellertray_c1b_fixture),
  'first checkout snapshots schedule money and replays by command identity'
);

select public.begin_sellertray_installment_checkout_initialization(f.checkout_1_id)
from sellertray_c1b_fixture f;
select public.complete_sellertray_installment_checkout_initialization(
  f.checkout_1_id,s.reference,'https://checkout.example/c1b-first'
)
from sellertray_c1b_fixture f
join public.billing_checkout_sessions s on s.id=f.checkout_1_id;

update sellertray_c1b_fixture set first_paid_at=now();
update sellertray_c1b_fixture f
set payment_1_id=public.confirm_sellertray_installment_payment_from_checkout(
  f.checkout_1_id,s.reference,'paystack-c1b-first',700,'NGN',f.first_paid_at,
  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
)
from public.billing_checkout_sessions s where s.id=f.checkout_1_id;

select extensions.is(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'entitlementState','ready_for_activation'::text,
  'provider payment confirmation remains separate until entitlement reconciliation'
);

select public.reconcile_sellertray_installment_entitlement(tenant_id,installment_obligation_id)
from sellertray_c1b_fixture;

select extensions.ok(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'entitlementState'='provisional'
  and exists(
    select 1 from public.sellertray_commercial_entitlement_events e
    join sellertray_c1b_fixture f on e.installment_obligation_id=f.installment_obligation_id
    where e.event_type='installment.provisional_activated'
      and e.effective_until=e.effective_from+interval '2 months'
  ),
  '70:30 first payment releases exactly two months of provisional entitlement'
);

with reserved as (
  select f.*,public.reserve_sellertray_installment_checkout(
    f.tenant_id,f.schedule_2_id,f.checkout_2_command,f.owner_user_id,'owner@example.com'
  ) as result from sellertray_c1b_fixture f
)
update sellertray_c1b_fixture set checkout_2_id=(reserved.result->>'sessionId')::uuid from reserved;

select extensions.ok((select checkout_2_id is not null from sellertray_c1b_fixture),
  'second installment becomes payable only after the first is confirmed');

select public.begin_sellertray_installment_checkout_initialization(f.checkout_2_id)
from sellertray_c1b_fixture f;
update sellertray_c1b_fixture set second_paid_at=now();
update sellertray_c1b_fixture f
set payment_2_id=public.confirm_sellertray_installment_payment_from_checkout(
  f.checkout_2_id,s.reference,'paystack-c1b-second',300,'NGN',f.second_paid_at,
  'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
)
from public.billing_checkout_sessions s where s.id=f.checkout_2_id;

select extensions.is(
  public.confirm_sellertray_installment_payment_from_checkout(
    f.checkout_2_id,s.reference,'paystack-c1b-second',300,'NGN',f.second_paid_at,
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  ),f.payment_2_id,
  'provider-confirmed payment retry is idempotent'
)
from sellertray_c1b_fixture f
join public.billing_checkout_sessions s on s.id=f.checkout_2_id;

select public.reconcile_sellertray_installment_entitlement(tenant_id,installment_obligation_id)
from sellertray_c1b_fixture;

select extensions.ok(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'entitlementState'='full'
  and exists(
    select 1 from public.sellertray_commercial_entitlement_events provisional
    join public.sellertray_commercial_entitlement_events full_event
      on full_event.tenant_id=provisional.tenant_id
     and full_event.installment_obligation_id=provisional.installment_obligation_id
    join sellertray_c1b_fixture f on f.installment_obligation_id=provisional.installment_obligation_id
    where provisional.event_type='installment.provisional_activated'
      and full_event.event_type='installment.full_entitlement_released'
      and full_event.effective_from=provisional.effective_from
      and full_event.effective_until=provisional.effective_from+interval '12 months'
  ),
  'full settlement keeps original activation and releases one fixed twelve-month term'
);

select public.reconcile_sellertray_installment_entitlement(tenant_id,installment_obligation_id)
from sellertray_c1b_fixture;
select extensions.is(
  (select count(*)::integer from public.sellertray_commercial_entitlement_events e
   join sellertray_c1b_fixture f on e.installment_obligation_id=f.installment_obligation_id
   where e.event_type in ('installment.provisional_activated','installment.full_entitlement_released')),
  2,'reconciliation retry does not duplicate entitlement effects'
);

select extensions.ok(
  public.get_sellertray_installment_billing_state(
    (select tenant_id from sellertray_c1b_fixture),
    (select installment_obligation_id from sellertray_c1b_fixture)
  )->>'dueEnforcementMode'='informational_only'
  and not exists(
    select 1 from public.sellertray_commercial_installment_schedule s
    join sellertray_c1b_fixture f on s.installment_obligation_id=f.installment_obligation_id
    where s.due_at is not null
  ),
  'C1B keeps due timing informational and invents no installment dates'
);

select extensions.ok(
  position('tenant_subscriptions' in pg_get_functiondef(
    'public.confirm_sellertray_installment_payment_from_checkout(uuid,text,text,numeric,text,timestamptz,text)'::regprocedure
  ))=0
  and position('sellertray_c1b_runtime_period_state' in pg_get_functiondef(
    'public.orderdesk_subscription_can_write(uuid)'::regprocedure
  ))>0,
  'payment confirmation has no hidden entitlement mutation and runtime access enforces C1B periods separately'
);

select extensions.ok(
  not has_function_privilege('authenticated',
    'public.mark_sellertray_commercial_branch_setup_ready(uuid,uuid,uuid,uuid,jsonb,text,timestamptz,uuid)','EXECUTE')
  and not has_table_privilege('authenticated','public.sellertray_commercial_branch_setup_readiness','SELECT'),
  'Branch setup readiness stays behind service authority'
);

select extensions.ok((select r->>'reviewCode'='review_entitlement_history'
  and r->>'hasEntitlementEvidence'='true'
  and r->>'hasSetupEvidence'='true'
  and r->>'replacementAuthorized'='false'
  and (r#>>'{settlement,outstandingAmount}')::numeric=0
  from sellertray_c1b_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,f.commercial_order_id) r) q),
  'Real provisional and full entitlement events remain recovery evidence after settlement and replay');


-- Reuse actual synthetic canonical confirmation, not a second payment.
select public.record_sellertray_provider_charge_observation_internal(
  repeat('c',64),s.reference,'paystack-c1b-first',70000,'NGN',f.first_paid_at)
from sellertray_c1b_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_1_id;
select public.record_sellertray_provider_charge_observation_internal(
  repeat('d',64),s.reference,'paystack-c1b-first',70001,'NGN',f.first_paid_at)
from sellertray_c1b_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_1_id;
create temp table c2_match_fixture as select gen_random_uuid() command_id,null::jsonb result;
update c2_match_fixture m set result=public.match_sellertray_provider_charge_existing_payment_internal(
  f.admin_user_id,f.tenant_id,repeat('c',64),m.command_id,'Reviewed existing confirmed payment')
from sellertray_c1b_fixture f;
select extensions.ok((select result->>'existingPaymentMatched'='true' and result->>'financialMutation'='false'
  and result->>'providerProcessingCompleted'='false' from c2_match_fixture),'Exact canonical match records review only');
select extensions.ok((select r->>'idempotentReplay'='true' and r->>'matchId'=m.result->>'matchId'
  from sellertray_c1b_fixture f cross join c2_match_fixture m
  cross join lateral (select public.match_sellertray_provider_charge_existing_payment_internal(
  f.admin_user_id,f.tenant_id,repeat('c',64),m.command_id,'Reviewed existing confirmed payment') r) q),
  'Match retries return the same review');
select extensions.throws_ok((select format('select public.match_sellertray_provider_charge_existing_payment_internal(%L,%L,%L,%L,%L)',
  f.admin_user_id,f.tenant_id,repeat('c',64),m.command_id,'Changed review reason') from sellertray_c1b_fixture f cross join c2_match_fixture m),
  '23505','Payment match command already belongs to different facts','Changed retry is rejected');
select extensions.throws_ok((select format('select public.match_sellertray_provider_charge_existing_payment_internal(%L,%L,%L,%L,%L)',
  admin_user_id,tenant_id,repeat('d',64),gen_random_uuid(),'Incorrect observed amount') from sellertray_c1b_fixture),
  '23514','No authorized exact confirmed payment match; further reconciliation required','One minor unit mismatch remains unresolved');
select extensions.throws_ok((select format('select public.match_sellertray_provider_charge_existing_payment_internal(%L,%L,%L,%L,%L)',
  owner_user_id,tenant_id,repeat('c',64),gen_random_uuid(),'Merchant attempted review') from sellertray_c1b_fixture),
  '42501','Payment reconciliation capability required','Merchant cannot record match');
select extensions.throws_ok((select format('select public.match_sellertray_provider_charge_existing_payment_internal(%L,null,%L,%L,%L)',
  admin_user_id,repeat('c',64),gen_random_uuid(),'Wrong Business scope') from sellertray_c1b_fixture),
  '22023','Payment observation not found in this scope','Business observation cannot be accessed via unassigned scope');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a join sellertray_c1b_fixture f on a.tenant_id=f.tenant_id
  where a.action='sellertray_provider_charge_existing_payment_matched'),'One audit fact after exact replay');
select extensions.ok((select count(*)=2 from public.sellertray_commercial_installment_payment_confirmations p join sellertray_c1b_fixture f on p.tenant_id=f.tenant_id)
  and (select count(*)=2 from public.sellertray_commercial_entitlement_events e join sellertray_c1b_fixture f on e.installment_obligation_id=f.installment_obligation_id
    where e.event_type in ('installment.provisional_activated','installment.full_entitlement_released')),
  'Review creates neither duplicate payment nor entitlement');
select extensions.ok((select exists(select 1 from jsonb_array_elements(public.list_sellertray_provider_charge_exceptions_internal(
  f.admin_user_id,f.tenant_id,null,null,20)->'items') j where j->>'eventFingerprint'=repeat('c',64) and j->>'existingPaymentMatched'='true')
  from sellertray_c1b_fixture f),'Matched observation remains visible until processing resolves');
select extensions.ok(not has_function_privilege('authenticated','public.match_sellertray_provider_charge_existing_payment_internal(uuid,uuid,text,uuid,text)','EXECUTE')
  and not has_table_privilege('service_role','public.sellertray_provider_charge_existing_payment_matches','INSERT'),
  'Only governed server command can write match evidence');

select * from extensions.finish();
rollback;
