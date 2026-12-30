begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(10);

-- Rollback-only synthetic identities. Fixed UUID-shaped placeholders make
-- the accidental digit collisions reproducible, not dependent on randomness.
create temp table phone_guard_fixture (
 tenant_id uuid default gen_random_uuid(),
 other_tenant uuid default gen_random_uuid(),
 real_id uuid default gen_random_uuid(),
 collision_id uuid default gen_random_uuid(),
 unique_unlinked_id uuid default gen_random_uuid(),
 other_id uuid default gen_random_uuid(),
 restricted_real_id uuid default gen_random_uuid(),
 restricted_unlinked_id uuid default gen_random_uuid(),
 resolved_real uuid, resolved_new uuid, replay_new uuid, resolved_ambiguous uuid,
 restricted_real uuid, restricted_new uuid, restricted_replay uuid
) on commit drop;
insert into phone_guard_fixture default values;

insert into public.tenants(id,name,slug,merchant_code,subscription_status)
select tenant_id,'Phone identity guard','pg-a-'||left(tenant_id::text,8),'PGA','active' from phone_guard_fixture
union all
select other_tenant,'Other identity Business','pg-b-'||left(other_tenant::text,8),'PGB','active' from phone_guard_fixture;
update public.tenant_subscriptions s set status='active',trial_ends_at=null,grace_ends_at=null
from phone_guard_fixture f where s.tenant_id in (f.tenant_id,f.other_tenant);

insert into public.customers(id,tenant_id,wa_id,display_name,phone,updated_at)
select real_id,tenant_id,'manual:+2348012345678','Real POS phone','+2348012345678',now() from phone_guard_fixture
union all
select collision_id,tenant_id,'manual:unlinked:abcd2348-0123-4567-8abc-abcdefabcdef','Unlinked collision',null,now() from phone_guard_fixture
union all
select unique_unlinked_id,tenant_id,'manual:unlinked:abcd2348-0999-9999-9abc-abcdefabcdef','Unlinked only',null,now() from phone_guard_fixture
union all
select other_id,other_tenant,'manual:+2348012345678','Other Business phone','+2348012345678',now() from phone_guard_fixture
union all
select gen_random_uuid(),tenant_id,'manual:+2348022222222','Ambiguous record one','+2348022222222',now() from phone_guard_fixture
union all
select gen_random_uuid(),tenant_id,'manual:2348022222222','Ambiguous record two','2348022222222',now() from phone_guard_fixture
union all
select restricted_real_id,tenant_id,'manual:+2348033333338','Restricted original name','+2348033333338',now() from phone_guard_fixture
union all
select restricted_unlinked_id,tenant_id,'manual:unlinked:abcd2348-0444-4444-8abc-abcdefabcdef','Restricted unlinked',null,now() from phone_guard_fixture;

select extensions.ok(
 (select not prosecdef from pg_catalog.pg_proc where oid='public.resolve_sellertray_whatsapp_customer(uuid,text,text)'::regprocedure)
 and has_function_privilege('service_role','public.resolve_sellertray_whatsapp_customer(uuid,text,text)','EXECUTE')
 and not has_function_privilege('anon','public.resolve_sellertray_whatsapp_customer(uuid,text,text)','EXECUTE')
 and not has_function_privilege('authenticated','public.resolve_sellertray_whatsapp_customer(uuid,text,text)','EXECUTE')
 and not has_function_privilege('authenticated','public.resolve_sellertray_pos_customer(uuid,uuid,text,text)','EXECUTE'),
 'Identity resolvers retain their governed service-only boundary');

grant select,update on phone_guard_fixture to service_role;
set local request.jwt.claim.role='service_role';
set local role service_role;
update phone_guard_fixture f set resolved_real=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348012345678','WhatsApp upgrade');
update phone_guard_fixture f set resolved_new=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348099999999','New sender');
update phone_guard_fixture f set replay_new=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348099999999','New sender refresh');
update phone_guard_fixture f set resolved_ambiguous=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348022222222','Ambiguous sender');
reset role;

select extensions.ok(resolved_real=real_id and exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.real_id
 and c.wa_id='2348012345678' and c.phone='2348012345678' and c.display_name='WhatsApp upgrade'
 ), 'Genuine POS phone is reused even when an unlinked UUID has the same digits') from phone_guard_fixture f;
select extensions.ok(exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.collision_id
 and c.wa_id='manual:unlinked:abcd2348-0123-4567-8abc-abcdefabcdef' and c.phone is null
 and c.display_name='Unlinked collision'
 ), 'Unlinked UUID is not included in match count or selected for phone upgrade') from phone_guard_fixture f;
select extensions.ok(resolved_new is distinct from unique_unlinked_id and exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.resolved_new
 and c.wa_id='2348099999999' and c.phone='2348099999999'
 ) and exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.unique_unlinked_id
 and c.wa_id='manual:unlinked:abcd2348-0999-9999-9abc-abcdefabcdef' and c.phone is null and c.display_name='Unlinked only'
 ), 'A new sender cannot claim a phone-less customer even when its technical ID is the sole digit match') from phone_guard_fixture f;
select extensions.ok(replay_new=resolved_new and (select count(*)=1 from public.customers c
 where c.tenant_id=f.tenant_id and c.wa_id='2348099999999' and c.display_name='New sender refresh'),
 'Exact sender replay reuses the newly established canonical identity') from phone_guard_fixture f;
select extensions.ok(exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.resolved_ambiguous
 and c.wa_id='2348022222222'
 ) and (select count(*)=2 from public.customers c where c.tenant_id=f.tenant_id
 and c.wa_id in ('manual:+2348022222222','manual:2348022222222')
 and c.display_name in ('Ambiguous record one','Ambiguous record two')),
 'Ambiguous real phone matches remain separate for explicit reconciliation') from phone_guard_fixture f;
select extensions.ok(exists(
 select from public.customers c where c.tenant_id=f.other_tenant and c.id=f.other_id
 and c.wa_id='manual:+2348012345678' and c.display_name='Other Business phone'
 ), 'Same numeric phone in another Business remains unchanged') from phone_guard_fixture f;

-- Rehearse the current C2 restriction in this transaction alone. Inbound
-- identity reconciliation stays available, but profile refresh is not a
-- surrogate commercial management write for an uncovered Business.
create or replace function sellertray_private.management_candidate_enforced()
 returns boolean language sql immutable security invoker set search_path='' as $$select true$$;
set local role service_role;
update phone_guard_fixture f set restricted_real=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348033333338','Unapproved name refresh');
update phone_guard_fixture f set restricted_new=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348044444448','Restricted new sender');
update phone_guard_fixture f set restricted_replay=public.resolve_sellertray_whatsapp_customer(f.tenant_id,'2348044444448','Unapproved replacement');
reset role;
select extensions.ok(restricted_real=restricted_real_id and exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.restricted_real_id
 and c.wa_id='2348033333338' and c.phone='2348033333338' and c.display_name='Restricted original name'
 ), 'C2 uncovered Business can reconcile a genuine inbound phone but cannot refresh its stored name') from phone_guard_fixture f;
select extensions.ok(restricted_new is distinct from restricted_unlinked_id and exists(
 select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.restricted_unlinked_id
 and c.wa_id='manual:unlinked:abcd2348-0444-4444-8abc-abcdefabcdef' and c.phone is null
 and c.display_name='Restricted unlinked'
 ) and exists(select from public.customers c where c.tenant_id=f.tenant_id and c.id=f.restricted_new
 and c.wa_id='2348044444448' and c.phone='2348044444448'),
 'C2 restricted inbound path also excludes the technical UUID from matching') from phone_guard_fixture f;
select extensions.ok(restricted_new=restricted_replay and (select count(*)=1 from public.customers c
 where c.tenant_id=f.tenant_id and c.wa_id='2348044444448' and c.display_name='Restricted new sender'),
 'Restricted exact replay keeps the first name and does not create another customer') from phone_guard_fixture f;

select * from extensions.finish();
rollback;
