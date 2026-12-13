begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(28);

create temp table sellertray_cash_lifecycle_fixture (
  tenant_id uuid not null,
  owner_user_id uuid not null,
  correction_user_id uuid not null,
  branch_id uuid,
  register_id uuid,
  shift_id uuid,
  movement_id uuid,
  direct_delete_rejected boolean not null default false
) on commit drop;

insert into sellertray_cash_lifecycle_fixture(tenant_id,owner_user_id,correction_user_id)
values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());

insert into auth.users(id,email,aud,role,created_at,updated_at)
select owner_user_id,'cash-lifecycle-'||substr(owner_user_id::text,1,8)||'@example.com',
  'authenticated','authenticated',now(),now()
from sellertray_cash_lifecycle_fixture
union all
select correction_user_id,'cash-lifecycle-corrector-'||substr(correction_user_id::text,1,8)||'@example.com',
  'authenticated','authenticated',now(),now()
from sellertray_cash_lifecycle_fixture;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'SellerTray Cash Lifecycle Test',
  'sellertray-cash-lifecycle-'||substr(tenant_id::text,1,8),'CLT','active'
from sellertray_cash_lifecycle_fixture;

update public.tenant_subscriptions
set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture);

insert into public.tenant_members(tenant_id,user_id,role)
select tenant_id,owner_user_id,'owner'
from sellertray_cash_lifecycle_fixture
union all
select tenant_id,correction_user_id,'staff' from sellertray_cash_lifecycle_fixture;

select public.set_sellertray_member_capability(tenant_id,correction_user_id,'can_correct_cash_movement',true,owner_user_id)
from sellertray_cash_lifecycle_fixture;

update sellertray_cash_lifecycle_fixture f
set branch_id=b.id
from public.branches b
where b.tenant_id=f.tenant_id and b.is_default=true;

insert into public.branch_user_access(tenant_id,branch_id,user_id,can_operate)
select tenant_id,branch_id,correction_user_id,true from sellertray_cash_lifecycle_fixture;

update sellertray_cash_lifecycle_fixture f
set register_id=r.id
from public.sellertray_registers r
where r.tenant_id=f.tenant_id and r.branch_id=f.branch_id and r.is_default=true;

update sellertray_cash_lifecycle_fixture
set shift_id=(public.open_sellertray_cash_shift(
  tenant_id,branch_id,register_id,100,owner_user_id
)->>'shiftId')::uuid;

select extensions.ok(
  (select shift_id is not null from sellertray_cash_lifecycle_fixture),
  'cashier shift exists before lifecycle cleanup'
);

update sellertray_cash_lifecycle_fixture
set movement_id=(public.record_sellertray_shift_cash_movement(
  tenant_id,shift_id,'cash_in',20,'LIFECYCLE-CASH-IN','Lifecycle cash evidence',null,owner_user_id
)->>'movementId')::uuid;

select extensions.ok(
  (select movement_id is not null from sellertray_cash_lifecycle_fixture),
  'cash movement evidence exists before lifecycle cleanup'
);

-- Tenant teardown must also work after governed correction history exists, not
-- only for a pristine cash ledger. Replacing 20 with 15 makes expected cash 115.
-- Transaction-local candidate rehearsal. Restore compatibility before the existing tests.
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
select extensions.throws_ok($q$select public.record_sellertray_shift_cash_movement(tenant_id,shift_id,'cash_in',5,
 'MISSING-TERM','No Branch coverage',null,owner_user_id) from sellertray_cash_lifecycle_fixture$q$,
 '42501',null,'New drawer movement requires a covered shift Branch');
select extensions.throws_ok($q$select public.correct_sellertray_shift_cash_movement(tenant_id,shift_id,movement_id,
 'replace','No Branch term','no-branch-0001','cash_in',15,'BLOCKED','Restricted correction',null::text,correction_user_id)
 from sellertray_cash_lifecycle_fixture$q$,'42501',null,'An open shift correction cannot bypass missing coverage');
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select false$$;

select public.correct_sellertray_shift_cash_movement(
  tenant_id,
  shift_id,
  movement_id,
  'replace',
  'Lifecycle correction evidence',
  'lifecycle-correct-001',
  'cash_in',
  15,
  'LIFECYCLE-CASH-IN-CORRECTED',
  'Corrected lifecycle cash evidence',
  null,
  correction_user_id
)
from sellertray_cash_lifecycle_fixture;

-- Exercise the exact grace boundary in a nested rollback, preserving the
-- original open shift for the separate suspension and retirement regressions.
-- Exercise the persisted commercial event, including an active legacy row.
-- Each rehearsal restores the original open shift and subscription.
create function pg_temp.term_close_proof(kind text,cutoff timestamptz) returns text
language plpgsql as $test$
declare
 f sellertray_cash_lifecycle_fixture%rowtype;
 outcome text;
begin
 select * into strict f from sellertray_cash_lifecycle_fixture;
 begin
   perform set_config('request.jwt.claim.role','service_role',true);
   update public.tenant_subscriptions set plan_code='business',status='active',
     current_period_start=cutoff-interval '1 month',current_period_end=cutoff,
     trial_ends_at=null,grace_ends_at=null where tenant_id=f.tenant_id;
   insert into public.sellertray_commercial_entitlement_events(
     tenant_id,plan_code,event_type,idempotency_key,effective_from,effective_until,payload,reason)
   values(f.tenant_id,'business',kind,'shift-cutoff:'||f.tenant_id::text,
     cutoff-interval '1 month',cutoff,'{"test":"shift_cutoff"}','Shift cutoff contract');
   if public.orderdesk_subscription_can_write(f.tenant_id) is not false then
     raise exception 'Fixture must be commercially expired';
   end if;
   begin
     outcome:=public.close_sellertray_cash_shift(f.tenant_id,f.shift_id,115,null,f.owner_user_id)->>'status';
   exception when insufficient_privilege then outcome:=sqlerrm;
   end;
   raise exception 'Restore shift and entitlement' using errcode='ZX905';
 exception when sqlstate 'ZX905' then return outcome;
 end;
end;
$test$;
select extensions.is(pg_temp.term_close_proof('installment.provisional_activated',now()-interval '1 day'),
 'SellerTray subscription is read-only','An expired installment cannot cover a shift opened after its cutoff');
select extensions.is(pg_temp.term_close_proof('installment.full_entitlement_released',now()),
 'closed','An expired full term permits closure of an existing shift at the cutoff');

create function pg_temp.expired_close_proof() returns jsonb language plpgsql as $proof$
declare
 f sellertray_cash_lifecycle_fixture%rowtype;
 first_close jsonb;
 replay jsonb;
 proof jsonb;
 denied boolean:=false;
 movement_denied boolean:=false;
 opening_denied boolean:=false;
begin
 select * into strict f from sellertray_cash_lifecycle_fixture;
 begin
   update public.tenant_subscriptions set status='grace',grace_ends_at=now() where tenant_id=f.tenant_id;
   begin
     perform public.close_sellertray_cash_shift(f.tenant_id,f.shift_id,115,null,f.correction_user_id);
   exception when insufficient_privilege then denied:=true;
   end;
   begin
     perform public.record_sellertray_shift_cash_movement(f.tenant_id,f.shift_id,'cash_in',20,
        'EXPIRY-DENIED','New drawer mutation',null,f.owner_user_id);
   exception when insufficient_privilege then movement_denied:=true;
   end;
   first_close:=public.close_sellertray_cash_shift(f.tenant_id,f.shift_id,115,null,f.owner_user_id);
   replay:=public.close_sellertray_cash_shift(f.tenant_id,f.shift_id,115,null,f.owner_user_id);
   begin
     perform public.open_sellertray_cash_shift(f.tenant_id,f.branch_id,f.register_id,0,f.owner_user_id);
   exception when insufficient_privilege then opening_denied:=true;
   end;
   proof:=jsonb_build_object('first',first_close,'retry',replay,'staffDenied',denied,
     'drawerDenied',movement_denied,'openDenied',opening_denied);
   raise exception 'Restore open shift' using errcode='ZX906';
 exception when sqlstate 'ZX906' then return proof;
 end;
end;
$proof$;
create temp table expiry_result as select pg_temp.expired_close_proof() proof;
select extensions.ok(proof @> '{"first":{"status":"closed","expectedCash":115,"variance":0,"idempotentReplay":false}}',
 'Expiry permits authorised closure at the corrected ledger balance') from expiry_result;
select extensions.ok(proof @> '{"retry":{"status":"closed","idempotentReplay":true}}',
 'Closure replay returns the existing result') from expiry_result;
select extensions.ok(proof @> '{"staffDenied":true}','Expiry cannot grant another operator closure rights') from expiry_result;
select extensions.ok(proof @> '{"drawerDenied":true}','New drawer activity remains blocked') from expiry_result;
select extensions.ok(proof @> '{"openDenied":true}','Opening a new shift remains blocked') from expiry_result;

-- Suspension is distinct from verified commercial expiry.
update public.tenant_subscriptions set status='suspended'
where tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture);
select extensions.is(
  (select public.correct_sellertray_shift_cash_movement(tenant_id,shift_id,movement_id,'replace','Lifecycle correction evidence','lifecycle-correct-001','cash_in',15,'LIFECYCLE-CASH-IN-CORRECTED','Corrected lifecycle cash evidence',null::text,correction_user_id)->>'idempotentReplay' from sellertray_cash_lifecycle_fixture),
  'true','Authorised exact correction retry remains available during commercial suspension'
);
select extensions.throws_ok(
  (select format('select public.close_sellertray_cash_shift(%L,%L,115,null,%L)',tenant_id,shift_id,owner_user_id) from sellertray_cash_lifecycle_fixture),
  '42501','SellerTray subscription is read-only','Current compatibility gate denies shift closure while suspended'
);
select extensions.is(
  (select s.status from public.sellertray_cash_shifts s join sellertray_cash_lifecycle_fixture f on f.tenant_id=s.tenant_id and f.shift_id=s.id),
  'open','Denied closure preserves open shift'
);
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture);

select extensions.is(
  (
    select public.close_sellertray_cash_shift(
      tenant_id,shift_id,115,null,owner_user_id
    )->>'status'
    from sellertray_cash_lifecycle_fixture
  ),
  'closed','cashier shift closes before lifecycle cleanup'
);

update public.tenant_subscriptions set status='suspended'
where tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture);

select extensions.is(
  (
    select public.review_sellertray_cash_shift(
      tenant_id,shift_id,'accepted','Lifecycle review',owner_user_id
    )->>'status'
    from sellertray_cash_lifecycle_fixture
  ),
  'reviewed','Current policy permits authorised review of closed shift while suspended'
);

select extensions.is(
  (select public.review_sellertray_cash_shift(tenant_id,shift_id,'accepted','Lifecycle review',owner_user_id)->>'idempotentReplay' from sellertray_cash_lifecycle_fixture),
  'true','Matching closed-shift review replay remains acknowledgement-only during suspension'
);
select extensions.ok(
  exists(select 1 from public.sellertray_cash_shifts s join sellertray_cash_lifecycle_fixture f on f.tenant_id=s.tenant_id and f.shift_id=s.id
    where s.status='reviewed' and s.expected_cash=115 and s.declared_cash=115 and s.variance=0),
  'Review and retry preserve closed drawer totals'
);
update public.tenant_subscriptions set status='active',trial_ends_at=null,grace_ends_at=null
where tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture);

select extensions.ok(
  (select not public.set_sellertray_member_capability(tenant_id,correction_user_id,'can_correct_cash_movement',false,owner_user_id) from sellertray_cash_lifecycle_fixture),
  'Owner revokes original correction actor capability'
);
select extensions.throws_ok((select format('select public.correct_sellertray_shift_cash_movement(%L,%L,%L,%L,%L,%L,%L,15,%L,%L,null::text,%L)',tenant_id,shift_id,movement_id,'replace','Lifecycle correction evidence','lifecycle-correct-001','cash_in','LIFECYCLE-CASH-IN-CORRECTED','Corrected lifecycle cash evidence',correction_user_id) from sellertray_cash_lifecycle_fixture),'42501','You do not have permission to review this cash correction','Revoked cash correction capability cannot retrieve replay totals');
select public.set_sellertray_member_capability(tenant_id,correction_user_id,'can_correct_cash_movement',true,owner_user_id)
from sellertray_cash_lifecycle_fixture;
update public.branch_user_access a set can_operate=false
from sellertray_cash_lifecycle_fixture f where a.tenant_id=f.tenant_id and a.branch_id=f.branch_id and a.user_id=f.correction_user_id;
select extensions.throws_ok((select format('select public.correct_sellertray_shift_cash_movement(%L,%L,%L,%L,%L,%L,%L,15,%L,%L,null::text,%L)',tenant_id,shift_id,movement_id,'replace','Lifecycle correction evidence','lifecycle-correct-001','cash_in','LIFECYCLE-CASH-IN-CORRECTED','Corrected lifecycle cash evidence',correction_user_id) from sellertray_cash_lifecycle_fixture),'42501','You do not have permission to review this cash correction','Revoked Branch assignment cannot retrieve cash correction replay totals');
update public.branch_user_access a set can_operate=true
from sellertray_cash_lifecycle_fixture f where a.tenant_id=f.tenant_id and a.branch_id=f.branch_id and a.user_id=f.correction_user_id;
select extensions.is(
  (select public.correct_sellertray_shift_cash_movement(tenant_id,shift_id,movement_id,'replace','Lifecycle correction evidence','lifecycle-correct-001','cash_in',15,'LIFECYCLE-CASH-IN-CORRECTED','Corrected lifecycle cash evidence',null::text,correction_user_id)->>'idempotentReplay' from sellertray_cash_lifecycle_fixture),
  'true','Restored permission acknowledges the same correction without a new write'
);
select extensions.is(
  (select count(*)::integer from public.sellertray_shift_cash_movement_corrections c join sellertray_cash_lifecycle_fixture f on f.tenant_id=c.tenant_id and f.shift_id=c.shift_id),
  1,'Correction replays and denials preserve one immutable correction record'
);

do $$
begin
  begin
    delete from public.sellertray_cash_shifts
    where id=(select shift_id from sellertray_cash_lifecycle_fixture);
  exception when sqlstate '55000' then
    update sellertray_cash_lifecycle_fixture set direct_delete_rejected=true;
  end;
end
$$;

select extensions.ok(
  (select direct_delete_rejected from sellertray_cash_lifecycle_fixture),
  'cashier history cannot be deleted directly while the business exists'
);

delete from public.tenants
where id=(select tenant_id from sellertray_cash_lifecycle_fixture);

select extensions.ok(
  not exists(
    select 1 from public.tenants t
    where t.id=(select tenant_id from sellertray_cash_lifecycle_fixture)
  ),
  'governed parent business deletion is not blocked by corrected cashier history'
);

select extensions.is(
  (
    select count(*)::integer from public.sellertray_cash_shifts s
    where s.tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture)
  ),
  0,'cashier shifts follow parent business deletion'
);

select extensions.is(
  (
    select count(*)::integer from public.sellertray_shift_cash_movements m
    where m.tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture)
  ),
  0,'corrected cash movement history follows parent business deletion'
);

select extensions.is(
  (
    select count(*)::integer from public.sellertray_registers r
    where r.tenant_id=(select tenant_id from sellertray_cash_lifecycle_fixture)
  ),
  0,'register records follow parent business deletion'
);

select * from extensions.finish();
rollback;