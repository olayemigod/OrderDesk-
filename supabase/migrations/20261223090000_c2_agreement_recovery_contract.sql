-- Forward-only C2 Agreement Package recovery contract.
-- Evidence: 20261027224913_agreement_package_processing_self_healing from
-- fix/merchant-agreement-lifecycle-convergence-20261029 (blob 8d3d8f94b61447baa6a4f1a2ac3b4433e2425e30).
-- Table and newer commercial/order-form authority already exist in the 568-migration candidate.
-- Do not replay historical DDL, register new automatic triggers, schedule cron,
-- backfill rows, or change subscription/payment/acceptance truth.
begin;

-- Preserve the existing capability registry, adding only these two missing codes.
-- No grants or role assignments are created by the migration.
do $cap$
declare
  v_predicate text;
begin
  select pg_get_expr(c.conbin,c.conrelid) into strict v_predicate
  from pg_constraint c
  where c.conrelid='public.platform_admin_capability_grant_versions'::regclass
    and c.conname='platform_admin_capability_code_check' and c.contype='c';
  if position('admin.agreements.read' in v_predicate)=0 or position('admin.agreements.recover' in v_predicate)=0 then
    alter table public.platform_admin_capability_grant_versions drop constraint platform_admin_capability_code_check;
    execute format('alter table public.platform_admin_capability_grant_versions add constraint platform_admin_capability_code_check check ((%s) or capability_code in (%L,%L))',
      v_predicate,'admin.agreements.read','admin.agreements.recover');
  end if;
end;
$cap$;

CREATE OR REPLACE FUNCTION public.ensure_sellertray_agreement_package_for_commercial_order(p_tenant_id uuid, p_commercial_order_id uuid, p_installment_obligation_id uuid, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  if v_order.order_kind='branch_commercial_v2' and p_installment_obligation_id is not null then
    raise exception 'Commercial V2 agreement recovery requires the complete commercial order' using errcode='23514';
  end if;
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

  -- C2 Order Forms retain the Master version pinned at issuance, even when a newer
  -- version is current for new purchases. Legacy C1 keeps its existing resolver.
  if v_order.order_kind='branch_commercial_v2' and v_form.required_master_agreement_version_id is null then
    raise exception 'Commercial V2 Order Form must pin its required Master Agreement version' using errcode='23514';
  end if;
  v_master_id := coalesce(v_form.required_master_agreement_version_id,public.resolve_sellertray_master_agreement_version_id(now()));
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

create or replace function public.ensure_sellertray_agreement_package_managed(
  p_tenant_id uuid,
  p_commercial_order_id uuid,
  p_installment_obligation_id uuid,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_subject_kind text;
  v_subject_id uuid;
  v_family text;
  v_attempt integer;
  v_orchestration_actor uuid;
  v_result jsonb;
  v_result_code text;
  v_error_state text;
  v_error_message text;
  v_next_retry_at timestamptz;
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_actor_user_id is null then
    raise exception 'Business, commercial order and orchestration actor are required' using errcode='22023';
  end if;

  -- Preserve order-before-processing lock order used by canonical issuance/recovery.
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  if exists (select 1 from public.sellertray_commercial_purchase_cancellations c
    where c.tenant_id=p_tenant_id and c.commercial_order_id=p_commercial_order_id) then
    raise exception 'Cancelled purchases cannot be recovered' using errcode='23514';
  end if;
  if p_installment_obligation_id is not null and exists (
    select 1 from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id
      and o.order_kind='branch_commercial_v2') then
    raise exception 'Commercial V2 agreement processing must use the complete commercial order' using errcode='23514';
  end if;

  if p_installment_obligation_id is null then
    v_subject_kind := 'commercial_order';
    v_subject_id := p_commercial_order_id;
    v_family := 'subscription_order';
  else
    v_subject_kind := 'installment_obligation';
    v_subject_id := p_installment_obligation_id;
    v_family := 'installment_agreement';
  end if;

  insert into public.sellertray_agreement_package_processing(
    tenant_id,commercial_order_id,installment_obligation_id,subject_kind,subject_id,
    order_form_family,orchestration_actor_user_id,status,attempt_count,last_result_code,
    last_error_detail,last_attempt_at,next_retry_at,resolved_at,updated_at
  ) values (
    p_tenant_id,p_commercial_order_id,p_installment_obligation_id,v_subject_kind,v_subject_id,
    v_family,p_actor_user_id,'pending',1,null,null,now(),null,null,now()
  )
  on conflict (tenant_id,subject_kind,subject_id) do update set
    status='pending',
    attempt_count=public.sellertray_agreement_package_processing.attempt_count+1,
    last_result_code=null,
    last_error_detail=null,
    last_attempt_at=now(),
    next_retry_at=null,
    resolved_at=null,
    updated_at=now()
  returning attempt_count,orchestration_actor_user_id into v_attempt,v_orchestration_actor;

  begin
    v_result := public.ensure_sellertray_agreement_package_for_commercial_order(
      p_tenant_id,p_commercial_order_id,p_installment_obligation_id,v_orchestration_actor
    );
  exception
    when serialization_failure or deadlock_detected then raise;
    when others then
    get stacked diagnostics v_error_state = returned_sqlstate, v_error_message = message_text;
    if v_attempt>=8 then
      update public.sellertray_agreement_package_processing
      set status='manual_attention',
          last_result_code='orchestration_error',
          last_error_detail='['||coalesce(v_error_state,'XXXXX')||'] Agreement orchestration failed',
          next_retry_at=null,
          resolved_at=null,
          updated_at=now()
      where tenant_id=p_tenant_id and subject_kind=v_subject_kind and subject_id=v_subject_id;

      return jsonb_build_object(
        'status','manual_attention','ready',false,'tenantId',p_tenant_id,
        'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,
        'processingStatus','manual_attention','processingAttempt',v_attempt
      );
    end if;

    v_next_retry_at := now() + interval '1 minute' * least(60,power(2,least(greatest(v_attempt-1,0),6))::integer);
    update public.sellertray_agreement_package_processing
    set status='retryable',
        last_result_code='orchestration_error',
        last_error_detail='['||coalesce(v_error_state,'XXXXX')||'] Agreement orchestration failed',
        next_retry_at=v_next_retry_at,
        resolved_at=null,
        updated_at=now()
    where tenant_id=p_tenant_id and subject_kind=v_subject_kind and subject_id=v_subject_id;

    return jsonb_build_object(
      'status','orchestration_retry_scheduled','ready',false,'tenantId',p_tenant_id,
      'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,
      'processingStatus','retryable','processingAttempt',v_attempt,'nextRetryAt',v_next_retry_at
    );
  end;

  v_result_code := coalesce(v_result->>'status','unknown');
  if coalesce((v_result->>'ready')::boolean,false) then
    update public.sellertray_agreement_package_processing
    set status='resolved',
        last_result_code=v_result_code,
        last_error_detail=null,
        next_retry_at=null,
        resolved_at=now(),
        updated_at=now()
    where tenant_id=p_tenant_id and subject_kind=v_subject_kind and subject_id=v_subject_id;
    return v_result || jsonb_build_object('processingStatus','resolved','processingAttempt',v_attempt);
  end if;

  if v_result_code in ('master_agreement_missing','order_form_template_missing','production_order_form_template_missing') then
    -- Persist the retry eligibility. This migration does not install a scheduler.
    v_next_retry_at := now()+interval '6 hours';
    update public.sellertray_agreement_package_processing
    set status='retryable',
        last_result_code=v_result_code,
        last_error_detail=null,
        next_retry_at=v_next_retry_at,
        resolved_at=null,
        updated_at=now()
    where tenant_id=p_tenant_id and subject_kind=v_subject_kind and subject_id=v_subject_id;
    return v_result || jsonb_build_object(
      'processingStatus','retryable','processingAttempt',v_attempt,'nextRetryAt',v_next_retry_at
    );
  end if;

  update public.sellertray_agreement_package_processing
  set status='manual_attention',
      last_result_code=v_result_code,
      last_error_detail='Agreement orchestration returned an unrecognised non-ready result',
      next_retry_at=null,
      resolved_at=null,
      updated_at=now()
  where tenant_id=p_tenant_id and subject_kind=v_subject_kind and subject_id=v_subject_id;

  return v_result || jsonb_build_object('processingStatus','manual_attention','processingAttempt',v_attempt);
end;
$$;

create or replace function public.get_sellertray_agreement_processing_admin(
  p_actor_user_id uuid,
  p_tenant_id uuid default null,
  p_status text default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
security definer
set search_path=''
as $$
declare
  v_limit integer := least(200,greatest(1,coalesce(p_limit,100)));
  v_summary jsonb;
  v_items jsonb;
begin
  if p_actor_user_id is null or not public.platform_admin_has_capability(
    p_actor_user_id,'admin.agreements.recover',p_tenant_id,now()
  ) or not public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.read',p_tenant_id,now()) then
    raise exception 'Agreement recovery capability required' using errcode='42501';
  end if;
  if p_status is not null and p_status not in ('pending','retryable','resolved','manual_attention') then
    raise exception 'Unsupported agreement processing status' using errcode='22023';
  end if;

  select jsonb_build_object(
    'pending',count(*) filter (where p.status='pending'),
    'retryable',count(*) filter (where p.status='retryable'),
    'resolved',count(*) filter (where p.status='resolved'),
    'manualAttention',count(*) filter (where p.status='manual_attention')
  ) into v_summary
  from public.sellertray_agreement_package_processing p
  where (p_tenant_id is null or p.tenant_id=p_tenant_id)
    and (p_status is null or p.status=p_status)
    and public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.read',p.tenant_id,now())
    and public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.recover',p.tenant_id,now());

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',q.id,
    'tenantId',q.tenant_id,
    'commercialOrderId',q.commercial_order_id,
    'installmentObligationId',q.installment_obligation_id,
    'subjectKind',q.subject_kind,
    'orderFormFamily',q.order_form_family,
    'status',q.status,
    'attemptCount',q.attempt_count,
    'lastResultCode',q.last_result_code,
    'lastErrorDetail',q.last_error_detail,
    'lastAttemptAt',q.last_attempt_at,
    'nextRetryAt',q.next_retry_at,
    'resolvedAt',q.resolved_at,
    'updatedAt',q.updated_at
  ) order by q.sort_rank,q.updated_at desc,q.id),'[]'::jsonb)
  into v_items
  from (
    select p.*,
      case p.status when 'manual_attention' then 0 when 'retryable' then 1 when 'pending' then 2 else 3 end as sort_rank
    from public.sellertray_agreement_package_processing p
    where (p_tenant_id is null or p.tenant_id=p_tenant_id)
      and (p_status is null or p.status=p_status)
    and public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.read',p.tenant_id,now())
    and public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.recover',p.tenant_id,now())
    order by sort_rank,p.updated_at desc,p.id
    limit v_limit
  ) q;

  return jsonb_build_object('summary',coalesce(v_summary,'{}'::jsonb),'items',v_items);
end;
$$;

create or replace function public.get_sellertray_order_forms_admin(p_actor_user_id uuid,p_tenant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=''
as $$
declare
  v_master jsonb;
  v_forms jsonb;
  v_can_recover boolean;
  v_processing jsonb;
begin
  if not public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.read',p_tenant_id,now()) then
    raise exception 'Agreement read capability required' using errcode='42501';
  end if;
  v_master := public.get_sellertray_master_agreement_admin(p_actor_user_id,p_tenant_id);
  v_can_recover := public.platform_admin_has_capability(
    p_actor_user_id,'admin.agreements.recover',p_tenant_id,now()
  );

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',f.id,
    'reference',f.order_form_reference,
    'commercialOrderId',f.commercial_order_id,
    'installmentObligationId',f.installment_obligation_id,
    'templateVersionId',f.order_form_template_version_id,
    'templateVersionCode',f.template_version_code,
    'contentSha256',f.content_sha256,
    'commercialSnapshotSha256',f.commercial_snapshot_sha256,
    'supersedesOrderFormId',f.supersedes_order_form_id,
    'issuedAt',f.issued_at,
    'confirmed',c.id is not null,
    'confirmedAt',c.confirmed_at,
    'packageFingerprint',c.package_fingerprint
  ) order by f.issued_at desc,f.id desc),'[]'::jsonb)
  into v_forms
  from public.sellertray_commercial_order_forms f
  left join public.sellertray_order_form_confirmations c
    on c.tenant_id=f.tenant_id and c.order_form_id=f.id
  where p_tenant_id is not null and f.tenant_id=p_tenant_id;

  if v_can_recover then
    v_processing := public.get_sellertray_agreement_processing_admin(
      p_actor_user_id,p_tenant_id,null,100
    );
  else
    v_processing := jsonb_build_object(
      'summary',jsonb_build_object('pending',0,'retryable',0,'resolved',0,'manualAttention',0),
      'items','[]'::jsonb
    );
  end if;

  return v_master || jsonb_build_object(
    'canIssueOrderForms',false,
    'canRecoverAgreementPackages',v_can_recover,
    'orderForms',v_forms,
    'agreementProcessing',v_processing
  );
end;
$$;

create or replace function public.reconcile_sellertray_agreement_package_admin(
  p_tenant_id uuid,
  p_commercial_order_id uuid,
  p_actor_user_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_reason text := btrim(coalesce(p_reason,''));
  v_processing public.sellertray_agreement_package_processing%rowtype;
  v_result jsonb;
begin
  if p_actor_user_id is null or not public.platform_admin_has_capability(
    p_actor_user_id,'admin.agreements.recover',p_tenant_id,now()
  ) or not public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.read',p_tenant_id,now()) then
    raise exception 'Agreement reconciliation capability required' using errcode='42501';
  end if;
  if p_tenant_id is null or p_commercial_order_id is null then
    raise exception 'Business and commercial order are required' using errcode='22023';
  end if;
  if char_length(v_reason) not between 6 and 1000 then
    raise exception 'Agreement reconciliation reason must be between 6 and 1000 characters' using errcode='22023';
  end if;

  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  -- Multiple exception subjects cannot be guessed from an order-only request.
  if (select count(*) from public.sellertray_agreement_package_processing p
      where p.tenant_id=p_tenant_id and p.commercial_order_id=p_commercial_order_id
        and p.status in ('retryable','manual_attention')) > 1 then
    raise exception 'Multiple agreement exceptions require subject-specific review' using errcode='22023';
  end if;

  select p.* into v_processing
  from public.sellertray_agreement_package_processing p
  where p.tenant_id=p_tenant_id
    and p.commercial_order_id=p_commercial_order_id
    and p.status in ('retryable','manual_attention')
  order by case p.status when 'manual_attention' then 0 else 1 end,p.updated_at desc,p.id desc
  limit 1
  for update;

  if not found then
    raise exception 'No zero-touch Agreement Package exception is registered for this commercial order' using errcode='P0002';
  end if;

  v_result := public.ensure_sellertray_agreement_package_managed(
    v_processing.tenant_id,
    v_processing.commercial_order_id,
    v_processing.installment_obligation_id,
    v_processing.orchestration_actor_user_id
  );

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values (p_actor_user_id,p_tenant_id,'sellertray_agreement_package_reconciled',jsonb_build_object(
    'commercialOrderId',p_commercial_order_id,
    'processingId',v_processing.id,
    'installmentObligationId',v_processing.installment_obligation_id,
    'resultStatus',v_result->>'status',
    'processingStatus',v_result->>'processingStatus',
    'reason',v_reason
  ));

  return v_result;
end;
$$;

revoke all on function public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid) to service_role;

revoke all on function public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid) to service_role;

revoke all on function public.get_sellertray_agreement_processing_admin(uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.get_sellertray_agreement_processing_admin(uuid,uuid,text,integer) to service_role;

revoke all on function public.get_sellertray_order_forms_admin(uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_sellertray_order_forms_admin(uuid,uuid) to service_role;

revoke all on function public.reconcile_sellertray_agreement_package_admin(uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.reconcile_sellertray_agreement_package_admin(uuid,uuid,uuid,text) to service_role;

commit;
