begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(13);
select extensions.ok(not has_function_privilege('authenticated','public.sellertray_c2_schedule_editor_admin(uuid,text,uuid,jsonb)','EXECUTE'),'No merchant RPC');
create temp table editor as select gen_random_uuid() actor,gen_random_uuid() cmd;
insert into auth.users(id,email,aud,role) select actor,actor||'@example.com','authenticated','authenticated' from editor;
insert into public.platform_admins(user_id,role) select actor,'support' from editor;
select extensions.throws_ok($q$select public.sellertray_c2_schedule_editor_admin(actor,'yearly',null,null) from editor$q$,
  '42501',null,'Support cannot manage global schedules');
update public.platform_admins set role='admin' where user_id=(select actor from editor);
create function pg_temp.current_schedule() returns jsonb language sql volatile as $$
 select public.sellertray_c2_schedule_editor_admin(actor,'yearly',null,null)->'policy' from editor
$$;
create temp table request as select jsonb_build_object('expected',pg_temp.current_schedule()->>'policyVersionId',
  'reason','Change commercial terms','enabled',true,'alternatives','[]'::jsonb,
  'draft','{"name":"Custom","months":2,"qualifies":2,"lines":[{"percent":60,"day":0},{"percent":20,"day":14},{"percent":20,"day":30}]}'::jsonb) body;
select extensions.throws_ok($q$select public.sellertray_c2_schedule_editor_admin(actor,'yearly',cmd,
 jsonb_set(body,'{draft,lines,0,percent}','55')) from editor,request$q$,'23514',null,'Reject bad total atomically');
create temp table first_policy as select public.sellertray_c2_schedule_editor_admin(actor,'yearly',cmd,body) result from editor,request;
select extensions.is(public.sellertray_c2_schedule_editor_admin(actor,'yearly',cmd,body),result,'Exact retry reuses policy') from editor,request,first_policy;
select extensions.throws_ok($q$select public.sellertray_c2_schedule_editor_admin(actor,'yearly',gen_random_uuid(),body) from editor,request$q$,
 '40001',null,'Reject stale revision');
create temp table original as select (pg_temp.current_schedule()->>'defaultTemplateId')::uuid id;
select extensions.ok(qualifying_settlement_sequence=2 and provisional_entitlement_months=2,'Lifecycle follows authored data')
 from public.sellertray_installment_schedule_templates join original using(id);
update request set body=jsonb_set(jsonb_set(jsonb_set(jsonb_set(body,'{expected}',pg_temp.current_schedule()->'policyVersionId'),
 '{draft,source}',to_jsonb((select id from original))),'{draft,lines,0,percent}','50'),'{draft,lines,1,percent}','30');
select extensions.lives_ok($q$select public.sellertray_c2_schedule_editor_admin(actor,'yearly',gen_random_uuid(),body) from editor,request$q$,'Replace schedule');
select extensions.is((select version from public.sellertray_installment_schedule_templates where id=(pg_temp.current_schedule()->>'defaultTemplateId')::uuid),2,'New offers resolve revision two');
select extensions.is((select percentage from public.sellertray_installment_schedule_template_lines where template_id=(select id from original) and sequence_no=1),60::numeric,'Original schedule preserved');
-- Policy direction may change the count, percentages, timing and qualifying payment together.
update request set body=jsonb_set(jsonb_set(jsonb_set(body,'{expected}',pg_temp.current_schedule()->'policyVersionId'),
 '{draft,qualifies}','3'),'{draft,lines}',
 '[{"percent":40,"day":0},{"percent":25,"day":10},{"percent":20,"day":20},{"percent":15,"day":30}]');
select extensions.lives_ok($q$select public.sellertray_c2_schedule_editor_admin(actor,'yearly',gen_random_uuid(),body)
 from editor,request$q$,'Publish a four-payment replacement without changing application code');
select extensions.ok((select t.qualifying_settlement_sequence=3 and t.version=3
 and array_agg(l.percentage order by l.sequence_no)=array[40,25,20,15]::numeric[]
 and array_agg(l.due_offset_days::integer order by l.sequence_no)=array[0,10,20,30]
 from public.sellertray_installment_schedule_templates t
 join public.sellertray_installment_schedule_template_lines l on l.template_id=t.id
 where t.id=(pg_temp.current_schedule()->>'defaultTemplateId')::uuid group by t.id),
 'New offers use the authored schedule and qualification point');
select extensions.is((select array_agg(percentage order by sequence_no)
 from public.sellertray_installment_schedule_template_lines where template_id=(select id from original)),
 array[60,20,20]::numeric[],'Prior policy keeps every original percentage');
select extensions.lives_ok($q$select public.sellertray_c2_schedule_editor_admin(actor,'yearly',gen_random_uuid(),
 jsonb_build_object('expected',pg_temp.current_schedule()->>'policyVersionId','defaultId',t.id,'alternatives','[]'::jsonb,
 'enabled',false,'reason','Upfront payment only')) from editor,public.sellertray_installment_schedule_templates t
 where template_code='full_payment_100' and version=1$q$,'Disable instalments');
set constraints all immediate;
select * from extensions.finish();
rollback;
