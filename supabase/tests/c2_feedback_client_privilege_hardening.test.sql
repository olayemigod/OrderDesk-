begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(6);

select extensions.ok(
  not has_table_privilege('anon','public.sellertray_feedback','TRUNCATE')
  and not has_table_privilege('authenticated','public.sellertray_feedback','TRUNCATE'),
  'Feedback cannot be truncated by a client role'
);
select extensions.ok(not exists (
  select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname in ('public','sellertray_private') and c.relkind in ('r','p')
    and (has_table_privilege('anon',c.oid,'TRUNCATE') or has_table_privilege('authenticated',c.oid,'TRUNCATE'))
), 'No client role may truncate an application table');
select extensions.ok(
  not has_any_column_privilege('anon','public.sellertray_feedback','INSERT')
  and not has_table_privilege('authenticated','public.sellertray_feedback','INSERT')
  and not exists (
    select 1 from unnest(array['tenant_id','branch_id','user_id','feedback_type','rating','message','app_version','platform','context']) c(name)
    where not has_column_privilege('authenticated','public.sellertray_feedback',c.name,'INSERT')
  ), 'Authenticated feedback insertion is restricted to submission fields');
select extensions.ok(
  not exists (
    select 1 from unnest(array['id','status','admin_note','reviewed_at','resolved_at','created_at','updated_at']) c(name)
    where has_column_privilege('authenticated','public.sellertray_feedback',c.name,'INSERT')
  ), 'Client cannot insert fabricated management status or audit timestamps');
select extensions.ok(
  not has_any_column_privilege('authenticated','public.sellertray_feedback','UPDATE')
  and not has_table_privilege('authenticated','public.sellertray_feedback','DELETE')
  and not has_table_privilege('authenticated','public.sellertray_feedback','TRIGGER')
  and not has_any_column_privilege('authenticated','public.sellertray_feedback','REFERENCES'),
  'Client cannot modify submitted feedback or install table triggers or references');
select extensions.ok(
  has_function_privilege('authenticated','public.submit_sellertray_feedback(uuid,uuid,text,smallint,text,text,text,jsonb)','EXECUTE')
  and has_function_privilege('authenticated','public.manage_sellertray_feedback(uuid,uuid,text,text)','EXECUTE')
  and has_table_privilege('service_role','public.sellertray_feedback','INSERT')
  and has_table_privilege('service_role','public.sellertray_feedback','UPDATE'),
  'Existing governed feedback and server management paths remain available');
select * from extensions.finish();
rollback;
