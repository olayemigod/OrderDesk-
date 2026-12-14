begin;

-- C2-6: use the existing order row lock for legal and setup writers.
-- Preserve all signatures, authorization, replay, evidence and existing grants.
-- No recovery disposition or runtime cutover is enabled by this migration.

create or replace function public.confirm_sellertray_agreement_package(
  p_tenant_id uuid,
  p_order_form_id uuid,
  p_confirmed_legal_name text,
  p_request_evidence jsonb,
  p_command_id uuid,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_role text;
  v_name text := btrim(coalesce(p_confirmed_legal_name,''));
  v_evidence jsonb := coalesce(p_request_evidence,'{}'::jsonb);
  v_form public.sellertray_commercial_order_forms%rowtype;
  v_master public.sellertray_master_agreement_versions%rowtype;
  v_package public.sellertray_agreement_packages%rowtype;
  v_master_acceptance public.sellertray_master_agreement_acceptances%rowtype;
  v_confirmation public.sellertray_order_form_confirmations%rowtype;
  v_command_confirmation public.sellertray_order_form_confirmations%rowtype;
  v_master_id uuid;
begin
  if p_tenant_id is null or p_order_form_id is null or p_actor_user_id is null or p_command_id is null then
    raise exception 'Business, Order Form, representative and command are required' using errcode='22023';
  end if;
  if char_length(v_name) not between 1 and 200 or jsonb_typeof(v_evidence)<>'object' then
    raise exception 'Valid representative name and confirmation evidence are required' using errcode='22023';
  end if;
  if coalesce((v_evidence->>'authority_confirmed')::boolean,false) is not true then
    raise exception 'Confirm your authority before continuing' using errcode='22023';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id;

  if v_role='owner' then
    null;
  elsif v_role='manager' and public.sellertray_user_has_capability(p_tenant_id,p_actor_user_id,'can_accept_commercial_agreements') then
    null;
  else
    raise exception 'You are not authorised to confirm SellerTray purchases' using errcode='42501';
  end if;

  -- The Order Form is immutable; resolve its parent without locking a child.
  -- Serialize against discount supersession and future recovery decisions
  -- before inspecting the current instrument or writing confirmation evidence.
  perform public.lock_sellertray_commercial_order(f.tenant_id,f.commercial_order_id)
  from public.sellertray_commercial_order_forms f
  where f.tenant_id=p_tenant_id and f.id=p_order_form_id;
  perform pg_advisory_xact_lock(hashtextextended('sellertray-package-command:'||p_tenant_id::text||':'||p_command_id::text,0));

  select f.* into strict v_form
  from public.sellertray_commercial_order_forms f
  where f.tenant_id=p_tenant_id and f.id=p_order_form_id
  for share;

  if exists(
    select 1
    from public.sellertray_commercial_order_forms replacement
    where replacement.tenant_id=p_tenant_id
      and replacement.supersedes_order_form_id=v_form.id
  ) then
    raise exception 'This Order Form has been replaced and cannot be confirmed' using errcode='23514';
  end if;

  v_master_id := public.resolve_sellertray_master_agreement_version_id(now());
  if v_master_id is null then
    raise exception 'SellerTray Master Agreement is not yet published' using errcode='23514';
  end if;

  select m.* into strict v_master
  from public.sellertray_master_agreement_versions m
  where m.id=v_master_id;

  -- Critical separation invariant: Order Form confirmation cannot create Master
  -- acceptance. The current Master must already have been accepted independently.
  select a.* into v_master_acceptance
  from public.sellertray_master_agreement_acceptances a
  where a.tenant_id=p_tenant_id
    and a.agreement_version_id=v_master.id;

  if not found then
    raise exception 'Accept the current SellerTray Master Agreement separately before confirming this Order Form'
      using errcode='23514';
  end if;

  perform public.create_sellertray_agreement_package(p_tenant_id,v_form.id,v_master.id);

  select p.* into strict v_package
  from public.sellertray_agreement_packages p
  where p.tenant_id=p_tenant_id
    and p.master_agreement_version_id=v_master.id
    and p.order_form_id=v_form.id;

  select c.* into v_command_confirmation
  from public.sellertray_order_form_confirmations c
  where c.tenant_id=p_tenant_id and c.command_id=p_command_id;

  if found and v_command_confirmation.order_form_id<>v_form.id then
    raise exception 'Purchase confirmation command is already used for a different Order Form' using errcode='23505';
  end if;

  select c.* into v_confirmation
  from public.sellertray_order_form_confirmations c
  where c.tenant_id=p_tenant_id and c.order_form_id=v_form.id;

  if not found then
    insert into public.sellertray_order_form_confirmations(
      tenant_id,
      order_form_id,
      agreement_package_id,
      order_form_content_sha256,
      package_fingerprint,
      confirmed_by_user_id,
      confirmed_legal_name,
      confirmed_role,
      confirmation_method,
      request_evidence,
      command_id
    ) values (
      p_tenant_id,
      v_form.id,
      v_package.id,
      v_form.content_sha256,
      v_package.package_fingerprint,
      p_actor_user_id,
      v_name,
      v_role,
      'merchant_web_authenticated',
      v_evidence||jsonb_build_object(
        'confirmation_component','order_form_confirmation',
        'master_agreement_version_id',v_master.id,
        'master_acceptance_id',v_master_acceptance.id,
        'agreement_package_id',v_package.id,
        'package_fingerprint',v_package.package_fingerprint
      ),
      p_command_id
    ) returning * into v_confirmation;
  elsif v_command_confirmation.id is not null and (
    v_confirmation.id<>v_command_confirmation.id
    or v_confirmation.confirmed_by_user_id<>p_actor_user_id
    or v_confirmation.confirmed_legal_name<>v_name
    or v_confirmation.confirmed_role<>v_role
  ) then
    raise exception 'Purchase confirmation command is already used for different facts' using errcode='23505';
  end if;

  return jsonb_build_object(
    'masterAcceptanceId',v_master_acceptance.id,
    'masterAcceptanceCreated',false,
    'orderFormConfirmationId',v_confirmation.id,
    'orderFormConfirmationCreated',v_confirmation.command_id=p_command_id,
    'agreementPackageId',v_package.id,
    'packageFingerprint',v_package.package_fingerprint,
    'masterAgreementVersionId',v_master.id,
    'orderFormId',v_form.id
  );
end;
$function$;

create or replace function public.ensure_sellertray_agreement_package_for_commercial_order(
  p_tenant_id uuid,
  p_commercial_order_id uuid,
  p_installment_obligation_id uuid,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_order public.sellertray_commercial_orders%rowtype;
  v_obligation public.sellertray_commercial_installment_obligations%rowtype;
  v_form public.sellertray_commercial_order_forms%rowtype;
  v_template public.sellertray_commercial_agreement_template_versions%rowtype;
  v_package public.sellertray_agreement_packages%rowtype;
  v_master_id uuid;
  v_family text;
  v_reference text;
  v_created_form boolean := false;
  v_created_package boolean := false;
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_actor_user_id is null then
    raise exception 'Business, commercial order and orchestration actor are required' using errcode='22023';
  end if;
  -- Order before orchestration lock: adjustment-triggered package issuance
  -- and order recovery must share the same lock ordering.
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  perform pg_advisory_xact_lock(hashtextextended('sellertray-agreement-orchestration:'||p_tenant_id::text||':'||p_commercial_order_id::text,0));
  select o.* into strict v_order from public.sellertray_commercial_orders o where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id;
  if p_installment_obligation_id is not null then
    select io.* into strict v_obligation from public.sellertray_commercial_installment_obligations io where io.tenant_id=p_tenant_id and io.commercial_order_id=p_commercial_order_id and io.id=p_installment_obligation_id;
    v_family := 'installment_agreement';
  else
    v_family := 'subscription_order';
  end if;

  select f.* into v_form
  from public.sellertray_commercial_order_forms f
  where f.tenant_id=p_tenant_id and f.commercial_order_id=p_commercial_order_id
    and f.installment_obligation_id is not distinct from p_installment_obligation_id
    and not exists (select 1 from public.sellertray_commercial_order_forms replacement where replacement.tenant_id=f.tenant_id and replacement.supersedes_order_form_id=f.id)
  order by f.issued_at desc,f.id desc limit 1;

  if found then
    select t.* into v_template
    from public.sellertray_commercial_agreement_template_versions t
    where t.id=v_form.order_form_template_version_id;

    if not found
       or v_template.agreement_family<>v_family
       or v_template.publication_scope<>'production'
       or v_template.production_authorized_at is null
       or v_template.production_authorized_by_user_id is null
       or nullif(btrim(v_template.production_authorization_reason),'') is null
       or v_template.effective_from>v_form.issued_at
       or v_template.production_authorized_at>v_form.issued_at
       or v_template.version_code<>v_form.template_version_code
       or v_template.content_sha256<>v_form.template_content_sha256 then
      return jsonb_build_object(
        'status','order_form_template_not_production_authorized',
        'ready',false,
        'tenantId',p_tenant_id,
        'commercialOrderId',p_commercial_order_id,
        'installmentObligationId',p_installment_obligation_id,
        'orderFormFamily',v_family,
        'orderFormId',v_form.id,
        'agreementPackageId',null,
        'masterAgreementVersionId',public.resolve_sellertray_master_agreement_version_id(now())
      );
    end if;
  else
    select t.* into v_template
    from public.sellertray_commercial_agreement_template_versions t
    where t.agreement_family=v_family
      and t.publication_scope='production'
      and t.production_authorized_at is not null
      and t.production_authorized_by_user_id is not null
      and nullif(btrim(t.production_authorization_reason),'') is not null
      and t.effective_from<=now()
      and t.production_authorized_at<=now()
    order by t.effective_from desc,t.published_at desc,t.id desc limit 1;
    if not found then
      return jsonb_build_object('status','production_order_form_template_missing','ready',false,'tenantId',p_tenant_id,'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,'orderFormFamily',v_family,'orderFormId',null,'agreementPackageId',null,'masterAgreementVersionId',public.resolve_sellertray_master_agreement_version_id(now()));
    end if;
    v_reference := 'ST-OF-'||replace(p_commercial_order_id::text,'-','');
    insert into public.sellertray_commercial_order_forms(
      tenant_id,commercial_order_id,installment_obligation_id,order_form_template_version_id,
      template_version_code,template_content_sha256,order_form_reference,rendered_content,
      commercial_snapshot,commercial_snapshot_sha256,content_sha256,supersedes_order_form_id,
      issued_by_user_id
    ) values (
      p_tenant_id,p_commercial_order_id,p_installment_obligation_id,v_template.id,
      'pending',repeat('0',64),v_reference,'pending','{}'::jsonb,repeat('0',64),repeat('0',64),null,p_actor_user_id
    ) returning * into v_form;
    v_created_form := true;
  end if;

  v_master_id := public.resolve_sellertray_master_agreement_version_id(now());
  if v_master_id is null then
    return jsonb_build_object('status','master_agreement_missing','ready',false,'tenantId',p_tenant_id,'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,'orderFormId',v_form.id,'orderFormCreated',v_created_form,'agreementPackageId',null,'masterAgreementVersionId',null);
  end if;
  select p.* into v_package from public.sellertray_agreement_packages p where p.tenant_id=p_tenant_id and p.master_agreement_version_id=v_master_id and p.order_form_id=v_form.id;
  if not found then
    perform public.create_sellertray_agreement_package(p_tenant_id,v_form.id,v_master_id);
    select p.* into strict v_package from public.sellertray_agreement_packages p where p.tenant_id=p_tenant_id and p.master_agreement_version_id=v_master_id and p.order_form_id=v_form.id;
    v_created_package := true;
  end if;
  return jsonb_build_object('status','ready_for_review','ready',true,'tenantId',p_tenant_id,'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,'orderFormId',v_form.id,'orderFormCreated',v_created_form,'agreementPackageId',v_package.id,'agreementPackageCreated',v_created_package,'masterAgreementVersionId',v_master_id,'packageFingerprint',v_package.package_fingerprint);
end;
$function$;

CREATE OR REPLACE FUNCTION public.mark_sellertray_commercial_branch_setup_ready(p_tenant_id uuid, p_commercial_order_id uuid, p_branch_id uuid, p_command_id uuid, p_evidence jsonb, p_reason text, p_ready_at timestamp with time zone, p_actor_user_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_evidence jsonb := coalesce(p_evidence,'{}'::jsonb);
  v_reason text := btrim(coalesce(p_reason,''));
  v_existing public.sellertray_commercial_branch_setup_readiness%rowtype;
  v_id uuid;
  v_database_owner_session boolean := session_user in ('postgres','supabase_admin');
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_branch_id is null
     or p_command_id is null or p_ready_at is null or p_actor_user_id is null then
    raise exception 'Business, commercial order, Branch, command, setup time and actor are required' using errcode='22023';
  end if;
  if jsonb_typeof(v_evidence)<>'object' then
    raise exception 'Setup readiness evidence must be an object' using errcode='22023';
  end if;
  if char_length(v_reason) not between 1 and 1000 then
    raise exception 'Setup readiness reason is required' using errcode='22023';
  end if;
  if p_ready_at>now()+interval '5 minutes' then
    raise exception 'Setup readiness time cannot be in the future' using errcode='22023';
  end if;
  if not public.platform_admin_has_capability(p_actor_user_id,'admin.branch_setup.manage',p_tenant_id,now()) then
    raise exception 'Branch setup management capability required' using errcode='42501';
  end if;

  -- Direct readiness commands and appointment completion serialize on the
  -- same immutable order, before testing setup or creating readiness facts.
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  perform public.assert_sellertray_setup_subject(p_tenant_id,p_commercial_order_id,p_branch_id);

  -- Preserve idempotent replay of readiness facts that already existed before
  -- OA3. Only creation of a new readiness fact requires appointment completion.
  select r.* into v_existing
  from public.sellertray_commercial_branch_setup_readiness r
  where r.tenant_id=p_tenant_id and r.command_id=p_command_id;

  if not found then
    select r.* into v_existing
    from public.sellertray_commercial_branch_setup_readiness r
    where r.tenant_id=p_tenant_id
      and r.commercial_order_id=p_commercial_order_id
      and r.branch_id=p_branch_id;
  end if;

  if found then
    if v_existing.commercial_order_id<>p_commercial_order_id
       or v_existing.branch_id<>p_branch_id
       or v_existing.evidence is distinct from v_evidence
       or v_existing.actor_user_id<>p_actor_user_id
       or v_existing.reason<>v_reason
       or v_existing.ready_at<>p_ready_at then
      raise exception 'SellerTray setup readiness is already recorded with different facts' using errcode='23505';
    end if;
    return v_existing.id;
  end if;

  if not v_database_owner_session then
    perform public.assert_sellertray_setup_completion_evidence(v_evidence);
  end if;
  -- Apply the device proof to every NEW readiness fact, including database-
  -- owner migration/test sessions; historical idempotent replay returned above.
  perform public.assert_sellertray_setup_printer_proof(
    p_tenant_id,p_branch_id,v_evidence,p_ready_at
  );
  if not v_database_owner_session and not exists (
    select 1
    from public.sellertray_commercial_setup_appointment_events e
    join public.sellertray_commercial_setup_appointments a
      on a.id=e.appointment_id
     and a.tenant_id=e.tenant_id
     and a.commercial_order_id=e.commercial_order_id
     and a.branch_id=e.branch_id
    where e.tenant_id=p_tenant_id
      and e.commercial_order_id=p_commercial_order_id
      and e.branch_id=p_branch_id
      and e.command_id=p_command_id
      and e.event_type='completed'
      and e.actor_user_id=p_actor_user_id
      and a.status='completed'
      and v_evidence = (e.details->'evidence') || jsonb_build_object('source','oa3_setup_appointment','appointmentId',a.id)
      and p_ready_at=a.completed_at
  ) then
    raise exception 'Branch setup readiness must come from a completed governed setup appointment' using errcode='23514';
  end if;

  insert into public.sellertray_commercial_branch_setup_readiness(
    tenant_id,commercial_order_id,branch_id,command_id,evidence,
    actor_user_id,reason,ready_at,recorded_at
  ) values (
    p_tenant_id,p_commercial_order_id,p_branch_id,p_command_id,v_evidence,
    p_actor_user_id,v_reason,p_ready_at,now()
  )
  on conflict do nothing
  returning id into v_id;

  if v_id is not null then return v_id; end if;

  select r.* into v_existing
  from public.sellertray_commercial_branch_setup_readiness r
  where r.tenant_id=p_tenant_id and r.command_id=p_command_id;

  if not found then
    select r.* into strict v_existing
    from public.sellertray_commercial_branch_setup_readiness r
    where r.tenant_id=p_tenant_id and r.commercial_order_id=p_commercial_order_id and r.branch_id=p_branch_id;
  end if;

  if v_existing.commercial_order_id<>p_commercial_order_id
     or v_existing.branch_id<>p_branch_id
     or v_existing.evidence is distinct from v_evidence
     or v_existing.actor_user_id<>p_actor_user_id
     or v_existing.reason<>v_reason
     or v_existing.ready_at<>p_ready_at then
    raise exception 'SellerTray setup readiness is already recorded with different facts' using errcode='23505';
  end if;
  return v_existing.id;
end;
$function$;

create or replace function public.platform_admin_schedule_branch_setup(
  p_actor_user_id uuid,
  p_tenant_id uuid,
  p_commercial_order_id uuid,
  p_branch_id uuid,
  p_worker_id uuid,
  p_service_area_id uuid,
  p_scheduled_start_at timestamptz,
  p_scheduled_end_at timestamptz,
  p_merchant_note text,
  p_internal_note text,
  p_command_id uuid,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_worker public.sellertray_setup_workers%rowtype;
  v_existing_event public.sellertray_commercial_setup_appointment_events%rowtype;
  v_appointment_id uuid;
  v_retired_at timestamptz;
  v_reason text:=btrim(coalesce(p_reason,''));
  v_merchant_note text:=nullif(btrim(coalesce(p_merchant_note,'')),'');
  v_internal_note text:=nullif(btrim(coalesce(p_internal_note,'')),'');
begin
  if not public.platform_admin_has_capability(p_actor_user_id,'admin.branch_setup.manage',p_tenant_id,now()) then
    raise exception 'Branch setup management capability required' using errcode='42501';
  end if;
  if p_command_id is null or char_length(v_reason)<6 then
    raise exception 'Scheduling command and reason are required' using errcode='22023';
  end if;

  -- Preserve idempotent replay before lifecycle validation. Replaying a command
  -- that already created a reservation does not create new capacity after
  -- retirement and therefore does not need to reacquire setup eligibility.
  select e.*
  into v_existing_event
  from public.sellertray_commercial_setup_appointment_events e
  where e.command_id=p_command_id;

  if found then
    if v_existing_event.event_type<>'scheduled'
       or v_existing_event.tenant_id<>p_tenant_id
       or v_existing_event.commercial_order_id<>p_commercial_order_id
       or v_existing_event.branch_id<>p_branch_id then
      raise exception 'Setup scheduling command is already used for different facts' using errcode='23505';
    end if;
    return v_existing_event.appointment_id;
  end if;

  -- Retirement takes the same tenants row lock before cancelling reservations.
  -- This lock therefore serializes a new reservation with retirement:
  -- scheduling first => retirement subsequently cancels it;
  -- retirement first => scheduling observes retired_at and fails.
  select t.retired_at
  into v_retired_at
  from public.tenants t
  where t.id=p_tenant_id
  for update;

  if not found then
    raise exception 'Business not found' using errcode='P0002';
  end if;
  if v_retired_at is not null then
    raise exception 'Retired Businesses cannot receive setup reservations' using errcode='23514';
  end if;

  -- Preserve tenant-before-order ordering for retirement and purchase recovery.
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  perform public.assert_sellertray_setup_subject(
    p_tenant_id,
    p_commercial_order_id,
    p_branch_id
  );

  if exists(
    select 1
    from public.sellertray_commercial_branch_setup_readiness r
    where r.tenant_id=p_tenant_id
      and r.commercial_order_id=p_commercial_order_id
      and r.branch_id=p_branch_id
  ) then
    raise exception 'Completed Branch setup cannot be scheduled again' using errcode='23514';
  end if;

  if not exists(
    select 1
    from public.sellertray_setup_branch_service_areas a
    where a.tenant_id=p_tenant_id
      and a.branch_id=p_branch_id
      and a.service_area_id=p_service_area_id
  ) then
    raise exception 'Branch is not assigned to the selected setup service area' using errcode='23514';
  end if;

  if exists(
    select 1
    from public.sellertray_commercial_setup_appointments a
    where a.tenant_id=p_tenant_id
      and a.commercial_order_id=p_commercial_order_id
      and a.branch_id=p_branch_id
      and a.status in ('scheduled','in_progress')
  ) then
    raise exception 'Branch setup already has an active appointment' using errcode='23505';
  end if;

  perform public.assert_sellertray_setup_capacity(
    p_worker_id,
    p_service_area_id,
    p_scheduled_start_at,
    p_scheduled_end_at,
    null
  );
  select w.*
  into strict v_worker
  from public.sellertray_setup_workers w
  where w.id=p_worker_id;

  insert into public.sellertray_commercial_setup_appointments(
    tenant_id,
    commercial_order_id,
    branch_id,
    worker_id,
    service_area_id,
    scheduled_start_at,
    scheduled_end_at,
    travel_buffer_minutes_snapshot,
    status,
    merchant_note,
    internal_note,
    created_by_user_id
  ) values (
    p_tenant_id,
    p_commercial_order_id,
    p_branch_id,
    p_worker_id,
    p_service_area_id,
    p_scheduled_start_at,
    p_scheduled_end_at,
    v_worker.travel_buffer_minutes,
    'scheduled',
    v_merchant_note,
    v_internal_note,
    p_actor_user_id
  )
  returning id into v_appointment_id;

  insert into public.sellertray_commercial_setup_appointment_events(
    appointment_id,
    tenant_id,
    commercial_order_id,
    branch_id,
    command_id,
    event_type,
    actor_user_id,
    actor_kind,
    reason,
    details
  ) values (
    v_appointment_id,
    p_tenant_id,
    p_commercial_order_id,
    p_branch_id,
    p_command_id,
    'scheduled',
    p_actor_user_id,
    'platform',
    v_reason,
    jsonb_build_object(
      'workerId',p_worker_id,
      'serviceAreaId',p_service_area_id,
      'scheduledStartAt',p_scheduled_start_at,
      'scheduledEndAt',p_scheduled_end_at,
      'merchantNote',v_merchant_note
    )
  );

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(
    p_actor_user_id,
    p_tenant_id,
    'branch_setup_scheduled',
    jsonb_build_object(
      'appointmentId',v_appointment_id,
      'commercialOrderId',p_commercial_order_id,
      'branchId',p_branch_id,
      'commandId',p_command_id
    )
  );

  return v_appointment_id;
end;
$function$;

create or replace function public.platform_admin_reschedule_branch_setup(
  p_actor_user_id uuid,
  p_tenant_id uuid,
  p_appointment_id uuid,
  p_worker_id uuid,
  p_service_area_id uuid,
  p_scheduled_start_at timestamptz,
  p_scheduled_end_at timestamptz,
  p_merchant_note text,
  p_internal_note text,
  p_reschedule_request_id uuid,
  p_command_id uuid,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
  v_appointment public.sellertray_commercial_setup_appointments%rowtype;
  v_worker public.sellertray_setup_workers%rowtype;
  v_existing_event public.sellertray_commercial_setup_appointment_events%rowtype;
  v_reason text:=btrim(coalesce(p_reason,''));
  v_event_type text;
begin
  if not public.platform_admin_has_capability(p_actor_user_id,'admin.branch_setup.manage',p_tenant_id,now()) then raise exception 'Branch setup management capability required' using errcode='42501'; end if;
  if p_command_id is null or char_length(v_reason)<6 then raise exception 'Reschedule command and reason are required' using errcode='22023'; end if;
  select e.* into v_existing_event from public.sellertray_commercial_setup_appointment_events e where e.command_id=p_command_id;
  if found then
    if v_existing_event.appointment_id<>p_appointment_id or v_existing_event.event_type not in ('rescheduled','reassigned') then raise exception 'Setup reschedule command is already used for different facts' using errcode='23505'; end if;
    return p_appointment_id;
  end if;

  -- Same order-before-appointment boundary as setup completion.
  perform public.lock_sellertray_commercial_order(a.tenant_id,a.commercial_order_id)
  from public.sellertray_commercial_setup_appointments a
  where a.id=p_appointment_id and a.tenant_id=p_tenant_id;
  select a.* into strict v_appointment from public.sellertray_commercial_setup_appointments a where a.id=p_appointment_id and a.tenant_id=p_tenant_id for update;
  if v_appointment.status<>'scheduled' then raise exception 'Only scheduled setup appointments can be rescheduled' using errcode='23514'; end if;
  if not exists(select 1 from public.sellertray_setup_branch_service_areas a where a.tenant_id=p_tenant_id and a.branch_id=v_appointment.branch_id and a.service_area_id=p_service_area_id) then raise exception 'Branch is not assigned to the selected setup service area' using errcode='23514'; end if;

  perform public.assert_sellertray_setup_capacity(p_worker_id,p_service_area_id,p_scheduled_start_at,p_scheduled_end_at,p_appointment_id);
  select w.* into strict v_worker from public.sellertray_setup_workers w where w.id=p_worker_id;
  v_event_type:=case when v_appointment.worker_id<>p_worker_id then 'reassigned' else 'rescheduled' end;

  update public.sellertray_commercial_setup_appointments
  set worker_id=p_worker_id,service_area_id=p_service_area_id,scheduled_start_at=p_scheduled_start_at,scheduled_end_at=p_scheduled_end_at,
      travel_buffer_minutes_snapshot=v_worker.travel_buffer_minutes,
      merchant_note=nullif(btrim(coalesce(p_merchant_note,'')),''),internal_note=nullif(btrim(coalesce(p_internal_note,'')),''),updated_at=now()
  where id=p_appointment_id;

  insert into public.sellertray_commercial_setup_appointment_events(
    appointment_id,tenant_id,commercial_order_id,branch_id,command_id,event_type,actor_user_id,actor_kind,reason,details
  ) values (
    p_appointment_id,p_tenant_id,v_appointment.commercial_order_id,v_appointment.branch_id,p_command_id,v_event_type,p_actor_user_id,'platform',v_reason,
    jsonb_build_object('from',jsonb_build_object('workerId',v_appointment.worker_id,'serviceAreaId',v_appointment.service_area_id,'scheduledStartAt',v_appointment.scheduled_start_at,'scheduledEndAt',v_appointment.scheduled_end_at),'to',jsonb_build_object('workerId',p_worker_id,'serviceAreaId',p_service_area_id,'scheduledStartAt',p_scheduled_start_at,'scheduledEndAt',p_scheduled_end_at))
  );

  if p_reschedule_request_id is not null then
    update public.sellertray_setup_reschedule_requests
    set status='accepted',resolved_by_user_id=p_actor_user_id,resolution_note=v_reason,resolved_at=now()
    where id=p_reschedule_request_id and appointment_id=p_appointment_id and tenant_id=p_tenant_id and status='pending';
  end if;
  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(p_actor_user_id,p_tenant_id,'branch_setup_rescheduled',jsonb_build_object('appointmentId',p_appointment_id,'commandId',p_command_id,'reason',v_reason));
  return p_appointment_id;
end;
$$;

commit;
