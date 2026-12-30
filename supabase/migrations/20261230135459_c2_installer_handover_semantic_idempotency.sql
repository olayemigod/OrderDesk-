-- C2 hardware QA: exact-repeat handover submission must not duplicate
-- evidence even when a new command key is supplied after confirmed success.
-- Existing submissions, including historical duplicates, are never rewritten.
begin;

create table sellertray_private.installer_handover_command_aliases (
  command_key text primary key check(char_length(command_key) between 12 and 128),
  submission_id uuid not null references public.sellertray_installer_handover_submissions(id) on delete restrict,
  -- Only original newly-created evidence claims this digest. Replay aliases
  -- omit it. Unique claim is the hard backstop even under a stale snapshot;
  -- a conflicting insert rolls back the new submission rather than duplicate.
  canonical_facts_hash text unique check(canonical_facts_hash is null or canonical_facts_hash ~ '^[a-f0-9]{64}$'),
  created_at timestamptz not null default now()
);
alter table sellertray_private.installer_handover_command_aliases enable row level security;
revoke all on sellertray_private.installer_handover_command_aliases from public,anon,authenticated,service_role;
create trigger prevent_installer_handover_command_alias_mutation
  before update or delete on sellertray_private.installer_handover_command_aliases
  for each row execute function public.prevent_sellertray_commercial_history_mutation();

create or replace function public.platform_installer_submit_handover(
  p_actor_user_id uuid,p_tenant_id uuid,p_branch_id uuid,p_appointment_id uuid,
  p_printer_id uuid,p_test_job_id uuid,p_handover_condition text,
  p_received_by text,p_acknowledgement text,p_reason text,p_command_key text
) returns jsonb language plpgsql security definer set search_path='' as $handover$
declare
  v_condition text := btrim(coalesce(p_handover_condition,''));
  v_received_by text := btrim(coalesce(p_received_by,''));
  v_acknowledgement text := btrim(coalesce(p_acknowledgement,''));
  v_reason text := btrim(coalesce(p_reason,''));
  v_key text := btrim(coalesce(p_command_key,''));
  v_printer public.sellertray_printers%rowtype;
  v_test public.sellertray_print_jobs%rowtype;
  v_evidence jsonb;
  v_facts jsonb;
  v_previous public.sellertray_installer_handover_submissions%rowtype;
  v_id uuid;
begin
  if p_actor_user_id is null or p_tenant_id is null or p_branch_id is null
    or p_appointment_id is null or p_printer_id is null or p_test_job_id is null
    or char_length(v_condition) not between 2 and 500
    or char_length(v_received_by) not between 2 and 200
    or char_length(v_acknowledgement) not between 2 and 1000
    or char_length(v_reason) not between 6 and 1000
    or char_length(v_key) not between 12 and 128 then
    raise exception 'Installation, real printer test and merchant handover details are required'
      using errcode='22023';
  end if;
  -- Never accept a self-claimed installer or another Branch's appointment.
  if not public.sellertray_setup_installer_has_assignment(
      p_actor_user_id,p_tenant_id,p_branch_id,p_appointment_id,now()
    ) then
    raise exception 'Current assigned ProcessEdge installation required'
      using errcode='42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('installer-handover:'||v_key,0));
  v_facts:=jsonb_build_object(
    'actorUserId',p_actor_user_id,'tenantId',p_tenant_id,'branchId',p_branch_id,
    'appointmentId',p_appointment_id,'printerId',p_printer_id,
    'testJobId',p_test_job_id,'condition',v_condition,
    'receivedBy',v_received_by,'acknowledgement',v_acknowledgement,
    'reason',v_reason
  );
  select * into v_previous from public.sellertray_installer_handover_submissions h
  where h.command_key=v_key;
  if not found then
    select h.* into v_previous
    from sellertray_private.installer_handover_command_aliases k
    join public.sellertray_installer_handover_submissions h on h.id=k.submission_id
    where k.command_key=v_key;
  end if;
  if found then
    if v_previous.request_facts is distinct from v_facts then
      raise exception 'Handover command has different facts' using errcode='23505';
    end if;
    return jsonb_build_object(
      'submissionId',v_previous.id,'appointmentId',v_previous.appointment_id,
      'submittedAt',v_previous.submitted_at,'idempotentReplay',true,
      'requiresAdminCompletion',true
    );
  end if;

  -- A confirmed response can be submitted again with a new client command
  -- key (old APKs discard the local key on success). Serialize all commands
  -- for the same appointment-bound print before checking semantic equality.
  -- The command-key lock above always precedes this scope lock.
  perform pg_advisory_xact_lock(hashtextextended(
    'installer-handover-evidence:'||p_appointment_id::text||':'||p_test_job_id::text,0));
  select h.* into v_previous
  from public.sellertray_installer_handover_submissions h
  where h.actor_user_id=p_actor_user_id and h.tenant_id=p_tenant_id
    and h.branch_id=p_branch_id and h.appointment_id=p_appointment_id
    and h.printer_id=p_printer_id and h.test_job_id=p_test_job_id
    and h.request_facts=v_facts
  order by h.submitted_at,h.id
  limit 1;
  if found then
    -- Remember the new command key immutably. A later retry with this key
    -- must still reject changed facts, just like an original submission key.
    insert into sellertray_private.installer_handover_command_aliases(command_key,submission_id)
    values(v_key,v_previous.id);
    return jsonb_build_object(
      'submissionId',v_previous.id,'appointmentId',v_previous.appointment_id,
      'submittedAt',v_previous.submitted_at,'idempotentReplay',true,
      'requiresAdminCompletion',true
    );
  end if;

  select p.* into v_printer from public.sellertray_printers p
  join public.sellertray_registers r on r.tenant_id=p.tenant_id
    and r.id=p.register_id and r.branch_id=p.branch_id and r.is_active
  where p.tenant_id=p_tenant_id and p.branch_id=p_branch_id
    and p.id=p_printer_id and p.is_active and p.transport='bluetooth'
  for share of p;
  if not found then
    raise exception 'A configured active same-Branch printer and register are required'
      using errcode='23514';
  end if;
  select j.* into v_test from public.sellertray_print_jobs j
  join public.sellertray_installer_test_print_bindings b
    on b.job_id=j.id and b.tenant_id=j.tenant_id
    and b.branch_id=j.branch_id and b.printer_id=j.printer_id
    and b.actor_user_id=p_actor_user_id
    and b.appointment_id=p_appointment_id
  join public.sellertray_internal_setup_staff_assignments a
    on a.id=b.assignment_id and a.staff_user_id=b.actor_user_id
      and a.tenant_id=b.tenant_id and a.branch_id=b.branch_id
      and a.appointment_id=b.appointment_id
      and a.valid_from<=b.requested_at
      and a.revoked_at is null
  where j.id=p_test_job_id and j.tenant_id=p_tenant_id
    and j.branch_id=p_branch_id and j.register_id=v_printer.register_id
    and j.printer_id=v_printer.id and j.job_type='test'
    and j.status='printed' and j.requested_by_user_id=p_actor_user_id
    and j.content_snapshot->>'documentType'='test'
    and j.order_id is null and j.financial_document_id is null
    and j.requested_at is not null and j.started_at is not null
    and j.completed_at is not null
    and j.requested_at<=j.started_at and j.started_at<=j.completed_at
    and j.completed_at<=now()
    and lower(btrim(j.hardware_identifier))=lower(btrim(v_printer.hardware_identifier))
  for share of j;
  if not found then
    raise exception 'A completed native test print by the assigned installer is required'
      using errcode='23514';
  end if;

  -- Installer-reported recipient details remain unapproved. The Admin must
  -- independently verify Branch configuration and merchant walkthrough before
  -- the existing appointment completion command can mark readiness.
  v_evidence:=jsonb_build_object(
    'schemaVersion',1,
    'checklist',jsonb_build_object('branchConfigured',false,'merchantWalkthrough',false),
    'equipment',jsonb_build_array(jsonb_build_object(
      'kind','bluetooth_printer','provisioning','configured',
      'identifier',v_printer.hardware_identifier,'pairingTestResult','passed',
      'testReceiptPrinted',true,'handoverCondition',v_condition
    )),
    'receivedBy',v_received_by,'acknowledgement',v_acknowledgement
  );
  perform public.assert_sellertray_setup_printer_proof(
    p_tenant_id,p_branch_id,v_evidence,now()
  );
  insert into public.sellertray_installer_handover_submissions(
    command_key,actor_user_id,tenant_id,branch_id,appointment_id,
    printer_id,test_job_id,request_facts,evidence,reason
  ) values (
    v_key,p_actor_user_id,p_tenant_id,p_branch_id,p_appointment_id,
    p_printer_id,p_test_job_id,v_facts,v_evidence,v_reason
  ) returning id into v_id;
  -- In a transaction with a pre-existing repeatable-read snapshot, a
  -- locking read may not see a concurrent commit. The unique claim below
  -- still prevents two newly-created submissions for identical facts.
  insert into sellertray_private.installer_handover_command_aliases(
    command_key,submission_id,canonical_facts_hash)
  values(v_key,v_id,encode(sha256(convert_to(v_facts::text,'UTF8')),'hex'));
  return jsonb_build_object(
    'submissionId',v_id,'appointmentId',p_appointment_id,
    'idempotentReplay',false,'requiresAdminCompletion',true
  );
end;
$handover$;
revoke all on function public.platform_installer_submit_handover(
 uuid,uuid,uuid,uuid,uuid,uuid,text,text,text,text,text)
 from public,anon,authenticated;
grant execute on function public.platform_installer_submit_handover(
 uuid,uuid,uuid,uuid,uuid,uuid,text,text,text,text,text) to service_role;

create or replace function public.platform_admin_list_installer_handovers(
  p_actor_user_id uuid,p_tenant_id uuid
) returns jsonb language plpgsql stable security definer set search_path='' as $list$
begin
  if p_actor_user_id is null or p_tenant_id is null or not exists(
    select 1 from public.platform_admins a
      where a.user_id=p_actor_user_id and a.role='admin'
  ) or not public.platform_admin_has_capability(
      p_actor_user_id,'admin.branch_setup.manage',p_tenant_id,now()
  ) then
    raise exception 'ProcessEdge setup review authority required' using errcode='42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'submissionId',h.id,'appointmentId',h.appointment_id,
      'branchId',h.branch_id,'actorUserId',h.actor_user_id,
      'printerId',h.printer_id,'testJobId',h.test_job_id,
      'evidence',h.evidence,'reason',h.reason,'submittedAt',h.submitted_at
    ) order by h.submitted_at desc,h.id)
    from (
      -- Historical repeated submissions remain immutable. Present the first
      -- canonical occurrence of identical facts once, without hiding distinct
      -- corrections or deleting any evidence or command history.
      select * from (
        select distinct on (request_facts) *
        from public.sellertray_installer_handover_submissions
        where tenant_id=p_tenant_id
        order by request_facts,submitted_at,id
      ) canonical
      order by submitted_at desc,id desc limit 100
    ) h
  ),'[]'::jsonb);
end;
$list$;
revoke all on function public.platform_admin_list_installer_handovers(uuid,uuid)
 from public,anon,authenticated;
grant execute on function public.platform_admin_list_installer_handovers(uuid,uuid)
 to service_role;

commit;
