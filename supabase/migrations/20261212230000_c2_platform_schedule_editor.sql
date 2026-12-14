begin;

-- The canonical policy and its audit event are written by the V2 publisher.
-- Keep the editor request separately so retries reuse server-generated IDs and times.
create table public.sellertray_c2_schedule_commands (
  command_id uuid primary key,
  actor_id uuid not null references auth.users(id),
  request jsonb not null,
  policy_id uuid not null unique references public.sellertray_installment_policy_versions(id)
);
alter table public.sellertray_c2_schedule_commands enable row level security;
revoke all on public.sellertray_c2_schedule_commands from public,anon,authenticated,service_role;
create trigger freeze_c2_schedule_commands before update or delete on public.sellertray_c2_schedule_commands
for each row execute function public.prevent_sellertray_commercial_history_mutation();

create function public.sellertray_c2_schedule_editor_admin(
  p_actor uuid, p_cycle text, p_command uuid, p_change jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  prior public.sellertray_c2_schedule_commands%rowtype;
  policy jsonb;
  stamp timestamptz;
  draft jsonb:=p_change->'draft';
  line jsonb;
  total numeric:=0;
  last_day integer:=-1;
  seq integer:=0;
  code text;
  revision integer;
  chosen uuid;
  alternatives uuid[];
  published uuid;
  enabled boolean;
begin
  if not exists(select from public.platform_admins where user_id=p_actor and role='admin')
    or public.platform_admin_has_capability(p_actor,'admin.installments.manage',null,now()) is not true then
    raise exception 'Platform instalment management permission required' using errcode='42501';
  end if;
  if p_cycle is null or p_cycle not in ('monthly','yearly') or (p_command is null)<>(p_change is null) then
    raise exception 'Invalid cycle or command' using errcode='22023';
  end if;
  if p_command is not null then
    perform pg_advisory_xact_lock(hashtextextended('c2-schedule|'||p_command,0));
    select * into prior from public.sellertray_c2_schedule_commands where command_id=p_command;
    if found then
      if prior.actor_id<>p_actor or prior.request<>jsonb_build_array(p_cycle,p_change) then
        raise exception 'Command already used for another change' using errcode='22023';
      end if;
      return jsonb_build_object('published',prior.policy_id);
    end if;
    perform pg_advisory_xact_lock(hashtextextended('c2-platform-policy|'||p_cycle,0));
  end if;
  stamp:=clock_timestamp();
  policy:=public.resolve_sellertray_installment_policy_v2(null,null,null,p_cycle,stamp);
  if p_change is null then
    return jsonb_build_object('policy',policy,'templates',(
      select jsonb_agg(jsonb_build_object(
        'id',t.id,'name',t.display_name,'version',t.version,'custom',t.template_code like 'custom\_%',
        'months',t.provisional_entitlement_months,'qualifies',t.qualifying_settlement_sequence,
        'lines',(select jsonb_agg(jsonb_build_object('percent',l.percentage,'day',l.due_offset_days)
          order by l.sequence_no) from public.sellertray_installment_schedule_template_lines l where l.template_id=t.id)
      ) order by t.created_at desc,t.id)
      from public.sellertray_installment_schedule_templates t
      where t.status='published' and t.effective_from<=stamp and (t.effective_until is null or t.effective_until>stamp)
      and not exists(select from public.sellertray_installment_schedule_template_lines l
        where l.template_id=t.id and l.fixed_amount is not null)
    ));
  end if;
  if policy is null or policy->>'policyVersionId' is distinct from p_change->>'expected' then
    raise exception 'Policy changed. Reload before publishing.' using errcode='40001';
  end if;
  if jsonb_typeof(p_change->'enabled') is distinct from 'boolean'
    or jsonb_typeof(p_change->'alternatives') is distinct from 'array' then
    raise exception 'Specify availability and allowed schedules' using errcode='22023';
  end if;
  enabled:=(p_change->>'enabled')::boolean;
  alternatives:=array(select value::uuid from jsonb_array_elements_text(p_change->'alternatives'));
  chosen:=(p_change->>'defaultId')::uuid;
  if draft is not null then
    if not enabled or jsonb_typeof(draft->'lines') is distinct from 'array'
      or jsonb_array_length(draft->'lines')<2
      or (draft->>'qualifies')::integer not between 1 and jsonb_array_length(draft->'lines') then
      raise exception 'Check schedule length and qualifying payment' using errcode='23514';
    end if;
    if draft->>'source' is null then
      code:='custom_'||replace(p_command::text,'-','');
    else
      select template_code into strict code from public.sellertray_installment_schedule_templates
        where id=(draft->>'source')::uuid and template_code like 'custom\_%' and status='published' for update;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('schedule-version|'||code,0));
    select coalesce(max(version),0)+1 into revision from public.sellertray_installment_schedule_templates where template_code=code;
    insert into public.sellertray_installment_schedule_templates(template_code,version,display_name,
      provisional_entitlement_months,qualifying_settlement_sequence,effective_from,created_by_user_id,change_reason)
    values(code,revision,btrim(draft->>'name'),(draft->>'months')::integer,(draft->>'qualifies')::integer,
      stamp,p_actor,btrim(p_change->>'reason')) returning id into chosen;
    for line in select value from jsonb_array_elements(draft->'lines') loop
      seq:=seq+1;
      if (line->>'percent')::numeric is null or (line->>'percent')::numeric<>round((line->>'percent')::numeric,6)
         or (line->>'day') is null or (line->>'day')::integer<last_day then
        raise exception 'Check percentages and chronological due days' using errcode='23514';
      end if;
      last_day:=(line->>'day')::integer;
      total:=total+(line->>'percent')::numeric;
      insert into public.sellertray_installment_schedule_template_lines(template_id,sequence_no,percentage,due_offset_days)
        values(chosen,seq,(line->>'percent')::numeric,last_day);
    end loop;
    if total<>100 then raise exception 'Percentages must total 100' using errcode='23514'; end if;
  end if;
  if not enabled and not exists(select from public.sellertray_installment_schedule_template_lines
     where template_id=chosen and percentage=100 and coalesce(due_offset_days,0)=0) then
    raise exception 'Choose full payment upfront when disabling instalments' using errcode='23514';
  end if;
  published:=public.publish_sellertray_installment_policy_v2_admin('platform',null,null,null,p_cycle,
    enabled,chosen,alternatives,stamp,null,p_change->>'reason',p_actor,p_command);
  insert into public.sellertray_c2_schedule_commands values(p_command,p_actor,jsonb_build_array(p_cycle,p_change),published);
  return jsonb_build_object('published',published);
end;
$$;
revoke all on function public.sellertray_c2_schedule_editor_admin(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.sellertray_c2_schedule_editor_admin(uuid,text,uuid,jsonb) to service_role;
commit;
