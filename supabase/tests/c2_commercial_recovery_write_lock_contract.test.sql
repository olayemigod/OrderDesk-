begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(7);

create temp table c2_lock_contract as
select
  name, lower(pg_get_functiondef(signature::regprocedure)) as body
from (values
  ('confirm','public.confirm_sellertray_agreement_package(uuid,uuid,text,jsonb,uuid,uuid)'),
  ('orchestrate','public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid)'),
  ('readiness','public.mark_sellertray_commercial_branch_setup_ready(uuid,uuid,uuid,uuid,jsonb,text,timestamptz,uuid)'),
  ('schedule','public.platform_admin_schedule_branch_setup(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text,uuid,text)'),
  ('reschedule','public.platform_admin_reschedule_branch_setup(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text,uuid,uuid,text)')
) f(name,signature);

select extensions.ok((select strpos(body,'perform public.lock_sellertray_commercial_order')>0
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'perform pg_advisory_xact_lock')
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'for share;')
  from c2_lock_contract where name='confirm'),
  'Purchase confirmation locks parent before command and child locks');
select extensions.ok((select strpos(body,'perform public.lock_sellertray_commercial_order')>0
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'perform pg_advisory_xact_lock')
  from c2_lock_contract where name='orchestrate'),
  'Agreement orchestration locks parent before orchestration lock');
select extensions.ok((select strpos(body,'perform public.lock_sellertray_commercial_order')>0
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'perform public.assert_sellertray_setup_subject')
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'insert into public.sellertray_commercial_branch_setup_readiness')
  from c2_lock_contract where name='readiness'),
  'Readiness uses parent lock before validating and inserting setup facts');
select extensions.ok((select strpos(body,'for update;')>0
  and strpos(body,'for update;')<strpos(body,'perform public.lock_sellertray_commercial_order')
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'perform public.assert_sellertray_setup_capacity')
  from c2_lock_contract where name='schedule'),
  'Scheduling preserves tenant-before-order-before-worker lock ordering');
select extensions.ok((select strpos(body,'perform public.lock_sellertray_commercial_order')>0
  and strpos(body,'perform public.lock_sellertray_commercial_order')<strpos(body,'for update;')
  from c2_lock_contract where name='reschedule'),
  'Rescheduling locks order before appointment row');
select extensions.ok(not exists (
  select 1 from (values
    ('public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid)'),
    ('public.mark_sellertray_commercial_branch_setup_ready(uuid,uuid,uuid,uuid,jsonb,text,timestamptz,uuid)'),
    ('public.platform_admin_schedule_branch_setup(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text,uuid,text)'),
    ('public.platform_admin_reschedule_branch_setup(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text,uuid,uuid,text)')
  ) f(signature)
  where has_function_privilege('anon',signature,'EXECUTE')
     or has_function_privilege('authenticated',signature,'EXECUTE')
     or not has_function_privilege('service_role',signature,'EXECUTE')
), 'Setup and orchestration preserve service-only execution boundary');
select extensions.ok((select count(*)=5 from c2_lock_contract),
  'All five final reconstructed legal/setup definitions are checked');
select * from extensions.finish();
rollback;
