begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(19);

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

-- Pin current policy; this does not authorize future wind-down access.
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