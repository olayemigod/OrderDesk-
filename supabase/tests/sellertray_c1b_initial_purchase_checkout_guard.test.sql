begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(56);

create temp table c1b_checkout_fixture (
  admin_user_id uuid not null,
  owner_user_id uuid not null,
  tenant_id uuid not null,
  monthly_price_id uuid,
  yearly_price_id uuid,
  order_id uuid,
  obligation_id uuid,
  schedule_1_id uuid,
  schedule_2_id uuid,
  checkout_id uuid
) on commit drop;

insert into c1b_checkout_fixture(admin_user_id,owner_user_id,tenant_id)
values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());

insert into auth.users(id,email,aud,role,created_at,updated_at)
select admin_user_id,'checkout-admin-'||substr(admin_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from c1b_checkout_fixture
union all
select owner_user_id,'checkout-owner-'||substr(owner_user_id::text,1,8)||'@example.com','authenticated','authenticated',now(),now()
from c1b_checkout_fixture;
insert into public.platform_admins(user_id,role)
select admin_user_id,'admin' from c1b_checkout_fixture;
insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'Checkout Independence Tenant','checkout-independent-'||substr(tenant_id::text,1,8),'CIT','trial'
from c1b_checkout_fixture;
insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner' from c1b_checkout_fixture;

with inserted as (
  insert into public.sellertray_commercial_price_versions(
    price_kind,plan_code,billing_cycle,currency,gross_amount,effective_from,
    change_reason,created_by_user_id,approved_by_user_id,approved_at
  )
  select 'subscription','business','monthly','NGN',80,now()-interval '1 day',
         'Checkout independence monthly anchor',admin_user_id,admin_user_id,now()
  from c1b_checkout_fixture returning id
)
update c1b_checkout_fixture set monthly_price_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_price_versions(
    price_kind,plan_code,billing_cycle,currency,gross_amount,effective_from,
    change_reason,created_by_user_id,approved_by_user_id,approved_at
  )
  select 'subscription','business','yearly','NGN',800,now()-interval '1 day',
         'Checkout independence annual price',admin_user_id,admin_user_id,now()
  from c1b_checkout_fixture returning id
)
update c1b_checkout_fixture set yearly_price_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_orders(
    tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id
  )
  select tenant_id,'CHECKOUT-'||upper(substr(tenant_id::text,1,6)),'NGN',800,now(),admin_user_id
  from c1b_checkout_fixture returning id
)
update c1b_checkout_fixture set order_id=(select id from inserted);

insert into public.sellertray_commercial_order_price_snapshots(
  tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,description_snapshot
)
select tenant_id,order_id,1,'subscription',yearly_price_id,'Annual SellerTray subscription'
from c1b_checkout_fixture;
set constraints all immediate;
set constraints validate_sellertray_commercial_installment_obligation deferred;
set constraints validate_sellertray_commercial_installment_schedule_line deferred;

with inserted as (
  insert into public.sellertray_commercial_installment_obligations(
    tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id
  )
  select tenant_id,order_id,'two_installment_70_30','NGN',800,admin_user_id
  from c1b_checkout_fixture returning id
)
update c1b_checkout_fixture set obligation_id=(select id from inserted);

with inserted as (
  insert into public.sellertray_commercial_installment_schedule(
    tenant_id,installment_obligation_id,sequence_no,percentage,amount_due
  )
  select tenant_id,obligation_id,1,70,560 from c1b_checkout_fixture returning id
)
update c1b_checkout_fixture set schedule_1_id=(select id from inserted);
with inserted as (
  insert into public.sellertray_commercial_installment_schedule(
    tenant_id,installment_obligation_id,sequence_no,percentage,amount_due
  )
  select tenant_id,obligation_id,2,30,240 from c1b_checkout_fixture returning id
)
update c1b_checkout_fixture set schedule_2_id=(select id from inserted);
set constraints all immediate;

select extensions.ok(
  to_regprocedure('public.guard_sellertray_initial_purchase_installment_checkout()') is not null
  and exists(
    select 1 from pg_trigger
    where tgrelid='public.billing_checkout_sessions'::regclass
      and tgname='guard_sellertray_initial_purchase_installment_checkout'
      and not tgisinternal
  ),
  'installment checkout persistence guard remains installed'
);

select extensions.ok(
  position('agreementaccepted' in lower(pg_get_functiondef('public.reserve_sellertray_installment_checkout(uuid,uuid,uuid,uuid,text)'::regprocedure)))=0
  and position('master_agreement' in lower(pg_get_functiondef('public.reserve_sellertray_installment_checkout(uuid,uuid,uuid,uuid,text)'::regprocedure)))=0,
  'checkout reservation has no Master Agreement dependency'
);

select extensions.ok(
  position('agreementaccepted' in lower(pg_get_functiondef('public.guard_sellertray_initial_purchase_installment_checkout()'::regprocedure)))=0
  and position('master_agreement' in lower(pg_get_functiondef('public.guard_sellertray_initial_purchase_installment_checkout()'::regprocedure)))=0,
  'checkout persistence guard has no Master Agreement dependency'
);

select extensions.ok(
  (public.get_sellertray_installment_contract_checkout_policy(tenant_id,obligation_id)->>'checkoutEligible')::boolean
  and not (public.get_sellertray_installment_contract_checkout_policy(tenant_id,obligation_id)->>'masterAgreementPublished')::boolean
  and not (public.get_sellertray_installment_contract_checkout_policy(tenant_id,obligation_id)->>'masterAgreementAccepted')::boolean,
  'commercial checkout stays eligible while Master Agreement service-delivery acceptance is still absent'
) from c1b_checkout_fixture;

with reserved as (
  select f.*,public.reserve_sellertray_installment_checkout(
    f.tenant_id,f.schedule_1_id,gen_random_uuid(),f.owner_user_id,'owner@example.com'
  ) as result from c1b_checkout_fixture f
)
update c1b_checkout_fixture set checkout_id=(reserved.result->>'sessionId')::uuid from reserved;

select extensions.ok(
  exists(
    select 1 from public.billing_checkout_sessions s
    join c1b_checkout_fixture f on s.id=f.checkout_id
    where s.status='preparing' and s.checkout_kind='installment' and s.amount=560
  ),
  'Owner may reserve the authoritative installment payment before Master Agreement acceptance'
);

select public.reconcile_sellertray_installment_entitlement(tenant_id,obligation_id)
from c1b_checkout_fixture;
select extensions.ok(
  public.get_sellertray_installment_billing_state(tenant_id,obligation_id)->>'entitlementState'='pending_agreement'
  and not exists(
    select 1 from public.sellertray_commercial_entitlement_events e
    join c1b_checkout_fixture f on e.installment_obligation_id=f.obligation_id
  ),
  'missing Master Agreement acceptance blocks service delivery/activation without blocking payment'
) from c1b_checkout_fixture;

select extensions.ok((select r->>'reviewCode'='verify_provider_payment_history'
  and (r->>'linkedCheckoutCount')::integer=1
  and (r->>'unlinkedCheckoutCount')::integer=0
  and (r->>'providerVerificationRequired')::boolean
  and not (r->>'cancellationAuthorized')::boolean
  from c1b_checkout_fixture f
  cross join lateral (select public.assess_sellertray_commercial_purchase_recovery_internal(f.tenant_id,f.order_id) r) q),
  'Actual governed checkout reservation blocks unpaid-only recovery classification');

-- Capture a linked pending callback and two unassigned observations.
select public.record_sellertray_provider_charge_observation_internal(
  repeat('1',64),s.reference,'qa-linked-charge',56000,'NGN',now())
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
select public.record_sellertray_provider_charge_observation_internal(
  repeat('2',64),'qa-unassigned-first','qa-orphan-1',10000,'NGN',now());
select public.record_sellertray_provider_charge_observation_internal(
  repeat('3',64),'qa-unassigned-second','qa-orphan-2',20000,'NGN',now());
select extensions.ok((select r->>'readOnly'='true' and jsonb_array_length(r->'items')=1
  and r#>>'{items,0,eventFingerprint}'=repeat('1',64)
  and r#>>'{items,0,exceptionCode}'='receipt_missing'
  from c1b_checkout_fixture f cross join lateral
  (select public.list_sellertray_provider_charge_exceptions_internal(f.admin_user_id,f.tenant_id,null,null,20) r) q),
  'Business queue exposes only linked unresolved evidence');
select extensions.ok((select r#>>'{items,0,exceptionCode}'='unattributed' and r->>'hasMore'='true'
  and r#>>'{items,0,commercialOrderId}' is null
  from c1b_checkout_fixture f cross join lateral
  (select public.list_sellertray_provider_charge_exceptions_internal(f.admin_user_id,null,null,null,1) r) q),
  'Unattributed queue is separate and bounded');
select extensions.ok((select r#>>'{items,0,eventFingerprint}'<>p#>>'{items,0,eventFingerprint}'
  from c1b_checkout_fixture f
  cross join lateral (select public.list_sellertray_provider_charge_exceptions_internal(f.admin_user_id,null,null,null,1) p) q
  cross join lateral (select public.list_sellertray_provider_charge_exceptions_internal(f.admin_user_id,null,
    (p#>>'{nextCursor,beforeRecordedAt}')::timestamptz,p#>>'{nextCursor,beforeFingerprint}',1) r) n),
  'Cursor advances without duplicating the first exception');
select extensions.throws_ok(
  (select format('select public.list_sellertray_provider_charge_exceptions_internal(%L,%L,null,null,20)',owner_user_id,tenant_id) from c1b_checkout_fixture),
  '42501','Payment reconciliation capability required','Merchant cannot inspect internal payment exception evidence');
insert into public.billing_provider_events(provider,event_fingerprint,event_type,tenant_id,provider_reference,processed_at)
select 'paystack',repeat('1',64),'charge.success',f.tenant_id,s.reference,now()
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
select extensions.ok((select jsonb_array_length(public.list_sellertray_provider_charge_exceptions_internal(
  f.admin_user_id,f.tenant_id,null,null,20)->'items')=0 from c1b_checkout_fixture f),
  'Normally processed receipt is excluded from exceptions without asserting payment confirmation');
select extensions.ok(not has_function_privilege('authenticated','public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)','EXECUTE')
  and not has_function_privilege('anon','public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)','EXECUTE')
  and has_function_privilege('service_role','public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)','EXECUTE'),
  'Queue requires trusted server transport');
create temp table qa_payment_support as select gen_random_uuid() actor_id;
insert into auth.users(id,email,aud,role,created_at,updated_at)
select actor_id,'payment-support-'||left(actor_id::text,8)||'@example.com','authenticated','authenticated',now(),now() from qa_payment_support;
insert into public.platform_admins(user_id,role) select actor_id,'support' from qa_payment_support;
insert into public.platform_admin_capability_grant_versions(grantee_user_id,capability_code,scope_kind,tenant_id,enabled,created_by_user_id,reason)
select a.actor_id,'admin.payments.reconcile','tenant',f.tenant_id,true,f.admin_user_id,'Synthetic scoped reconciliation test'
from qa_payment_support a cross join c1b_checkout_fixture f;
select extensions.ok((select public.list_sellertray_provider_charge_exceptions_internal(a.actor_id,f.tenant_id,null,null,20)->>'readOnly'='true'
  from qa_payment_support a cross join c1b_checkout_fixture f),
  'Tenant-scoped support reconciliation grant can read its own Business queue');
select extensions.throws_ok(
  (select format('select public.list_sellertray_provider_charge_exceptions_internal(%L,null,null,null,20)',actor_id) from qa_payment_support),
  '42501','Payment reconciliation capability required','Tenant-scoped support cannot inspect unattributed queue');
select extensions.throws_ok(
  (select format('select public.list_sellertray_provider_charge_exceptions_internal(%L,%L,null,null,20)',actor_id,gen_random_uuid()) from qa_payment_support),
  '42501','Payment reconciliation capability required','Tenant-scoped support cannot inspect another Business queue');
select extensions.throws_ok(
  (select format('select public.list_sellertray_provider_charge_exceptions_internal(%L,null,null,null,51)',admin_user_id) from c1b_checkout_fixture),
  '22023','Invalid payment exception page','Unbounded reads are denied');


-- Synthetic normalized provider evidence; no gateway requests.
-- Synthetic test provider response: reserve then complete with exact request.
create function pg_temp.qa_verify(a uuid,t uuid,f text,c uuid,p jsonb) returns jsonb language plpgsql as $qa$
declare b jsonb; rid uuid;
begin
 if p is not null then
  select id into rid from public.sellertray_provider_verification_requests where command_id=c;
  if rid is not null then return public.complete_sellertray_provider_verification_internal(a,t,f,c,rid,p); end if;
 end if;
 b:=public.begin_sellertray_provider_verification_internal(a,t,f,c);
 if b->>'state'='completed' then return b->'verification'; end if;
 if p is null then return null; end if;
 return public.complete_sellertray_provider_verification_internal(a,t,f,c,(b->>'requestId')::uuid,p);
end;
$qa$;

create temp table qa_verification as select gen_random_uuid() command_id,null::jsonb result;
select extensions.ok((select pg_temp.qa_verify(
  f.admin_user_id,null,repeat('2',64),v.command_id,null) is null from c1b_checkout_fixture f cross join qa_verification v),
  'Replay lookup before provider request does not invent verification');
update qa_verification v set result=pg_temp.qa_verify(
  f.admin_user_id,null,repeat('2',64),v.command_id,jsonb_build_object('reference','qa-unassigned-first',
  'providerStatus','success','transactionId','123','amountSubunit',10000,'currency','NGN','paidAt',now(),'outcome','exact_evidence_match','secret','discard'))
from c1b_checkout_fixture f;
select extensions.ok((select result->>'outcome'='evidence_differs' and result->>'financialMutation'='false'
  and not (result ? 'secret') and result->'differences' ? 'transaction' from qa_verification),
  'Server recomputes discrepancy and drops unapproved provider fields');
select extensions.ok((select r->>'idempotentReplay'='true' and r->>'verificationId'=v.result->>'verificationId'
  from c1b_checkout_fixture f cross join qa_verification v cross join lateral
  (select pg_temp.qa_verify(f.admin_user_id,null,repeat('2',64),v.command_id,null) r) q),
  'Retry reads original immutable verification without another provider result');
select extensions.throws_ok((select format('select pg_temp.qa_verify(%L,null,%L,%L,null)',f.admin_user_id,repeat('3',64),v.command_id)
  from c1b_checkout_fixture f cross join qa_verification v),'23505','Verification command already belongs to different facts','Command cannot be reassigned');
select extensions.throws_ok((select format('select pg_temp.qa_verify(%L,null,%L,%L,null)',actor_id,repeat('2',64),gen_random_uuid())
  from qa_payment_support),'42501','Payment reconciliation capability required','Scoped support cannot verify unattributed payment');
select extensions.throws_ok((select format('select pg_temp.qa_verify(%L,%L,%L,%L,null)',admin_user_id,tenant_id,repeat('2',64),gen_random_uuid())
  from c1b_checkout_fixture),'22023','Payment observation not found in this scope','Unattributed evidence cannot be retrieved under a Business');
select extensions.throws_ok((select format('select pg_temp.qa_verify(%L,null,%L,%L,%L)',admin_user_id,repeat('2',64),gen_random_uuid(),
  '{"reference":"wrong","providerStatus":"success"}') from c1b_checkout_fixture),'22023','Invalid provider verification evidence','Wrong provider reference is rejected');
select pg_temp.qa_verify(admin_user_id,null,repeat('2',64),gen_random_uuid(),
  '{"reference":"qa-unassigned-first","providerStatus":"reversed"}'::jsonb) from c1b_checkout_fixture;
select extensions.ok((select exists(select 1 from jsonb_array_elements(public.list_sellertray_provider_charge_exceptions_internal(
  f.admin_user_id,null,null,null,20)->'items') j where j->>'eventFingerprint'=repeat('2',64)
  and j#>>'{latestVerification,providerStatus}'='reversed' and j#>>'{latestVerification,outcome}'='not_verified_success') from c1b_checkout_fixture f),
  'Later reversal is retained and projected instead of stale successful verification');
select extensions.ok((select count(*)=2 from public.sellertray_provider_charge_verifications where event_fingerprint=repeat('2',64))
  and (select count(*)=2 from public.platform_admin_audit a join c1b_checkout_fixture f on a.actor_user_id=f.admin_user_id where a.action='sellertray_provider_charge_verified'),
  'Distinct verification attempts retain history and exact replay adds no audit');
select extensions.throws_ok($qa$update public.sellertray_provider_charge_verifications set evidence='{}' where event_fingerprint=repeat('2',64)$qa$,
  '55000','SellerTray commercial history is immutable','Verification evidence cannot be rewritten');
select extensions.ok(not has_table_privilege('service_role','public.sellertray_provider_charge_verifications','INSERT')
  and not has_function_privilege('authenticated','public.record_sellertray_provider_charge_verification_internal(uuid,uuid,text,uuid,jsonb)','EXECUTE')
  and not exists(select 1 from public.sellertray_commercial_installment_payment_confirmations p join c1b_checkout_fixture f on f.tenant_id=p.tenant_id),
  'Verification does not create payment and only trusted command writes evidence');


-- A real reserved synthetic installment; no hosted provider requests.
select public.begin_sellertray_installment_checkout_initialization(checkout_id) from c1b_checkout_fixture;
select public.record_sellertray_provider_charge_observation_internal(
  repeat('4',64),s.reference,'4321',56000,'NGN',date_trunc('milliseconds',now()))
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
create temp table qa_allocate as select gen_random_uuid() command_id,null::uuid verification_id,null::jsonb result;
update qa_allocate a set verification_id=(pg_temp.qa_verify(
  f.admin_user_id,f.tenant_id,repeat('4',64),gen_random_uuid(),jsonb_build_object('reference',s.reference,
    'providerStatus','success','transactionId','4321','amountSubunit',56000,'currency','NGN','paidAt',date_trunc('milliseconds',now())))->>'verificationId')::uuid
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
select extensions.throws_ok((select format('select public.allocate_sellertray_verified_provider_charge_internal(%L,%L,%L,%L,%L,%L)',
  f.owner_user_id,f.tenant_id,repeat('4',64),a.verification_id,a.command_id,'Merchant cannot allocate')
  from c1b_checkout_fixture f cross join qa_allocate a),'42501','Business payment reconciliation capability required','Merchant cannot allocate provider money');
select extensions.throws_ok((select format('select public.allocate_sellertray_verified_provider_charge_internal(%L,%L,%L,%L,%L,%L)',
  f.admin_user_id,f.tenant_id,repeat('2',64),a.verification_id,a.command_id,'Unassigned observation')
  from c1b_checkout_fixture f cross join qa_allocate a),'23514','Payment must have an exact linked Business installment checkout','Unassigned payment cannot be allocated by selecting a Business');
select pg_temp.qa_verify(
  f.admin_user_id,f.tenant_id,repeat('4',64),gen_random_uuid(),jsonb_build_object('reference',s.reference,'providerStatus','reversed'))
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
select extensions.throws_ok((select format('select public.allocate_sellertray_verified_provider_charge_internal(%L,%L,%L,%L,%L,%L)',
  f.admin_user_id,f.tenant_id,repeat('4',64),a.verification_id,a.command_id,'Previously successful provider result')
  from c1b_checkout_fixture f cross join qa_allocate a),'23514','Fresh latest exact provider verification required','Later reversal blocks an old success');
update qa_allocate a set verification_id=(pg_temp.qa_verify(
  f.admin_user_id,f.tenant_id,repeat('4',64),gen_random_uuid(),jsonb_build_object('reference',s.reference,
    'providerStatus','success','transactionId','4321','amountSubunit',56000,'currency','NGN','paidAt',date_trunc('milliseconds',now())))->>'verificationId')::uuid
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
update qa_allocate a set result=public.allocate_sellertray_verified_provider_charge_internal(
  f.admin_user_id,f.tenant_id,repeat('4',64),a.verification_id,a.command_id,'Verified exact original installment')
from c1b_checkout_fixture f;
select extensions.ok((select result->>'paymentConfirmed'='true' and result->>'reconciliationRequired'='true'
  and result->>'providerProcessingCompleted'='false' from qa_allocate),'Allocation confirms through existing authority without completing processing');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_installment_payment_confirmations p join c1b_checkout_fixture f
  on p.tenant_id=f.tenant_id and p.billing_checkout_session_id=f.checkout_id where p.amount=560 and p.provider_transaction_ref='4321'
  and p.provider_event_fingerprint=repeat('4',64)),'Exactly one canonical payment with original callback identity');
select extensions.ok((select (public.get_sellertray_commercial_settlement_state(f.tenant_id,f.order_id)->>'outstandingAmount')::numeric=240
  and not exists(select 1 from public.sellertray_commercial_entitlement_events e where e.tenant_id=f.tenant_id)
  from c1b_checkout_fixture f),'Settlement reflects confirmed money but allocation does not activate entitlement');
select extensions.ok((select r->>'idempotentReplay'='true' and r->>'allocationId'=a.result->>'allocationId'
  from c1b_checkout_fixture f cross join qa_allocate a cross join lateral
  (select public.allocate_sellertray_verified_provider_charge_internal(f.admin_user_id,f.tenant_id,repeat('4',64),a.verification_id,a.command_id,'Verified exact original installment') r) q),
  'Exact allocation retry is idempotent');
select extensions.throws_ok((select format('select public.allocate_sellertray_verified_provider_charge_internal(%L,%L,%L,%L,%L,%L)',
  f.admin_user_id,f.tenant_id,repeat('4',64),a.verification_id,a.command_id,'Changed reason on retry')
  from c1b_checkout_fixture f cross join qa_allocate a),'23505','Allocation command already belongs to different facts','Altered replay rejected');
select extensions.throws_ok((select format('select public.allocate_sellertray_verified_provider_charge_internal(%L,%L,%L,%L,%L,%L)',
  f.admin_user_id,f.tenant_id,repeat('4',64),a.verification_id,gen_random_uuid(),'Duplicate new command')
  from c1b_checkout_fixture f cross join qa_allocate a),'23505','Existing confirmed payment requires matching, not allocation','New command cannot duplicate confirmed payment');
select extensions.ok((select count(*)=1 from public.platform_admin_audit a join c1b_checkout_fixture f on a.tenant_id=f.tenant_id
  where a.action='sellertray_verified_provider_charge_allocated') and not exists(
  select 1 from public.billing_provider_events where event_fingerprint=repeat('4',64) and processed_at is not null),
  'Audit recorded once and provider processing not falsely completed');
select extensions.ok(not has_table_privilege('service_role','public.sellertray_provider_charge_allocations','INSERT')
  and not has_function_privilege('authenticated','public.allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('anon','public.allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)','EXECUTE'),
  'Allocation evidence writes remain behind trusted service command');


-- Allocation and reconciliation are distinct commands. No agreement exists.
create temp table qa_reconcile as select gen_random_uuid() command_id,null::jsonb result;
select extensions.throws_ok((select format('select public.reconcile_sellertray_allocated_provider_charge_internal(%L,%L,%L,%L)',
 f.owner_user_id,f.tenant_id,a.result->>'allocationId',r.command_id) from c1b_checkout_fixture f cross join qa_allocate a cross join qa_reconcile r),
 '42501','Business payment reconciliation capability required','Merchant cannot execute reconciliation');
update qa_reconcile r set result=public.reconcile_sellertray_allocated_provider_charge_internal(
 f.admin_user_id,f.tenant_id,(a.result->>'allocationId')::uuid,r.command_id)
from c1b_checkout_fixture f cross join qa_allocate a;
select extensions.ok((select result->>'outcome'='evaluated' and result->>'entitlementState'='pending_agreement'
 and result->>'paymentConfirmed'='true' and result->>'providerProcessingCompleted'='false' from qa_reconcile),
 'Reconciliation evaluates agreement prerequisite without claiming activation or webhook completion');
select extensions.ok((select x->>'idempotentReplay'='true' and x->>'attemptId'=r.result->>'attemptId'
 from c1b_checkout_fixture f cross join qa_allocate a cross join qa_reconcile r cross join lateral
 (select public.reconcile_sellertray_allocated_provider_charge_internal(f.admin_user_id,f.tenant_id,(a.result->>'allocationId')::uuid,r.command_id) x) q),
 'Reconciliation command replays immutable result');
select extensions.ok((select exists(select 1 from jsonb_array_elements(public.list_sellertray_provider_charge_exceptions_internal(
 f.admin_user_id,f.tenant_id,null,null,20)->'items') j where j->>'eventFingerprint'=repeat('4',64)
 and j->>'allocationId'=a.result->>'allocationId' and j->>'reconciliationOutcome'='evaluated' and j->>'entitlementState'='pending_agreement'
 and j->>'checkoutPaymentConfirmed'='true') from c1b_checkout_fixture f cross join qa_allocate a),
 'Exception queue shows allocation and reconciliation separately');
select pg_temp.qa_verify(f.admin_user_id,f.tenant_id,repeat('4',64),gen_random_uuid(),
 jsonb_build_object('reference',s.reference,'providerStatus','reversed')) from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
select extensions.ok((select x->>'outcome'='retry_required' and x->>'failureCode'='provider_evidence_requires_review'
 from c1b_checkout_fixture f cross join qa_allocate a cross join lateral
 (select public.reconcile_sellertray_allocated_provider_charge_internal(f.admin_user_id,f.tenant_id,(a.result->>'allocationId')::uuid,gen_random_uuid()) x) q),
 'Later reversal stops a new Admin reconciliation attempt');
select extensions.ok((select count(*)=1 from public.sellertray_commercial_installment_payment_confirmations p join c1b_checkout_fixture f on f.tenant_id=p.tenant_id)
 and not exists(select 1 from public.sellertray_commercial_entitlement_events e join c1b_checkout_fixture f on f.tenant_id=e.tenant_id)
 and not exists(select 1 from public.billing_provider_events where event_fingerprint=repeat('4',64) and processed_at is not null),
 'Reconciliation retries never erase payment, grant unearned access, or falsely complete provider processing');
select extensions.ok((select count(*)=2 from public.sellertray_provider_charge_reconciliation_attempts)
 and not has_table_privilege('service_role','public.sellertray_provider_charge_reconciliation_attempts','INSERT')
 and not has_function_privilege('authenticated','public.reconcile_sellertray_allocated_provider_charge_internal(uuid,uuid,uuid,uuid)','EXECUTE'),
 'Only two deliberate attempts are retained and direct client writes forbidden');


select extensions.throws_ok((select format('select public.reconcile_sellertray_installment_entitlement(%L,%L)',tenant_id,obligation_id)
  from c1b_checkout_fixture),'23514','Allocated provider payment evidence requires review','Canonical reconciliation cannot bypass known allocated provider conflict');
select extensions.ok((select public.is_sellertray_allocated_installment_callback_internal(f.tenant_id,f.checkout_id,repeat('4',64),s.reference)
  and not public.is_sellertray_allocated_installment_callback_internal(f.tenant_id,f.checkout_id,repeat('1',64),s.reference)
  and not public.is_sellertray_allocated_installment_callback_internal(gen_random_uuid(),f.checkout_id,repeat('4',64),s.reference)
  from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id),
  'Signed callback recovery requires identical allocated fingerprint and Business');
select extensions.ok(not has_function_privilege('authenticated','public.is_sellertray_allocated_installment_callback_internal(uuid,uuid,text,text)','EXECUTE')
  and not has_function_privilege('anon','public.assert_sellertray_allocated_provider_evidence_current_internal(uuid,uuid)','EXECUTE'),
  'Recovery helpers remain server-only');
-- Simulate successful processing receipt for this already-confirmed synthetic
-- payment: a later reversal must still remain visible to authorized reviewers.
insert into public.billing_provider_events(provider,event_fingerprint,event_type,tenant_id,provider_reference,processed_at)
select 'paystack',repeat('4',64),'charge.success',f.tenant_id,s.reference,now()
from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id;
select extensions.ok((select exists(select 1 from jsonb_array_elements(public.list_sellertray_provider_charge_exceptions_internal(
  f.admin_user_id,f.tenant_id,null,null,20)->'items') j where j->>'eventFingerprint'=repeat('4',64)
  and j->>'exceptionCode'='provider_evidence_conflict' and j->>'callbackProcessedAt' is not null)
  from c1b_checkout_fixture f),'Known reversal remains visible even after original callback acknowledgement');


-- Reserve two requests on the same provider reference before either result.
-- Newer request invalidates earlier evidence immediately, not on completion.
create temp table qa_overlap as select gen_random_uuid() old_command,gen_random_uuid() new_command,null::jsonb old_request,null::jsonb new_request;
update qa_overlap q set old_request=public.begin_sellertray_provider_verification_internal(
 f.admin_user_id,f.tenant_id,repeat('4',64),q.old_command) from c1b_checkout_fixture f;
select extensions.throws_ok((select format('select public.begin_sellertray_provider_verification_internal(%L,%L,%L,%L)',
 f.admin_user_id,f.tenant_id,repeat('4',64),q.old_command) from c1b_checkout_fixture f cross join qa_overlap q),
 '23514','Verification already in progress; retry the same command','Same in-flight command cannot issue a second provider request');
select extensions.ok((select not public.is_sellertray_provider_verification_current_internal('paystack',s.reference,a.verification_id,true)
 from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id cross join qa_allocate a),
 'Pending request immediately invalidates older allocation evidence');
update qa_overlap q set new_request=public.begin_sellertray_provider_verification_internal(
 f.admin_user_id,f.tenant_id,repeat('4',64),q.new_command) from c1b_checkout_fixture f;
select public.complete_sellertray_provider_verification_internal(f.admin_user_id,f.tenant_id,repeat('4',64),q.new_command,
 (q.new_request->>'requestId')::uuid,jsonb_build_object('reference',s.reference,'providerStatus','reversed'))
 from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id cross join qa_overlap q;
select extensions.throws_ok((select format('select public.complete_sellertray_provider_verification_internal(%L,%L,%L,%L,%L,%L::jsonb)',
 f.admin_user_id,f.tenant_id,repeat('4',64),q.old_command,q.old_request->>'requestId',
 jsonb_build_object('reference',s.reference,'providerStatus','success','transactionId','4321','amountSubunit',56000,'currency','NGN','paidAt',date_trunc('milliseconds',now())))
 from c1b_checkout_fixture f join public.billing_checkout_sessions s on s.id=f.checkout_id cross join qa_overlap q),
 '23514','Verification request expired or superseded; start a new check','Slow older success cannot replace newer reversal');
select extensions.ok((select not exists(select 1 from public.sellertray_provider_charge_verifications v where v.command_id=q.old_command)
 and exists(select 1 from public.sellertray_provider_charge_verifications v where v.command_id=q.new_command and v.evidence->>'providerStatus'='reversed')
 from qa_overlap q),'Only the newer completed response is persisted');
select extensions.ok(not has_function_privilege('service_role','public.record_sellertray_provider_charge_verification_internal(uuid,uuid,text,uuid,jsonb)','EXECUTE')
 and not has_function_privilege('authenticated','public.begin_sellertray_provider_verification_internal(uuid,uuid,text,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.complete_sellertray_provider_verification_internal(uuid,uuid,text,uuid,uuid,jsonb)','EXECUTE'),
 'No standalone service write or browser request reservation bypass');
select extensions.ok((select x->>'state'='completed' and x#>>'{verification,providerStatus}'='reversed'
 from c1b_checkout_fixture f cross join qa_overlap q cross join lateral
 (select public.begin_sellertray_provider_verification_internal(f.admin_user_id,f.tenant_id,repeat('4',64),q.new_command) x) z),
 'Completed command replays without another request');

select * from extensions.finish();
rollback;
