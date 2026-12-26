-- Private queue primitives for C2 and the legacy installment bridge.
-- No scheduler, backfill, client grants or automatic order-hook activation.
begin;

create or replace function sellertray_private.register_agreement_processing_internal(
  p_tenant_id uuid, p_order_id uuid, p_obligation_id uuid
) returns uuid language plpgsql set search_path='' as $fn$
declare
  v_order public.sellertray_commercial_orders%rowtype;
  v_kind text;
  v_subject uuid;
  v_family text;
  v_id uuid;
begin
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_order_id);
  select o.* into strict v_order from public.sellertray_commercial_orders o
  where o.tenant_id=p_tenant_id and o.id=p_order_id;
  if v_order.created_by_user_id is null
    or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null)
    or exists(select 1 from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=p_tenant_id and c.commercial_order_id=p_order_id) then
    raise exception 'Agreement processing requires an active governed purchase' using errcode='23514';
  end if;
  if not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=p_tenant_id and l.commercial_order_id=p_order_id)
    or (select sum(l.gross_amount) from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=p_tenant_id and l.commercial_order_id=p_order_id) is distinct from v_order.total_gross_amount then
    raise exception 'Commercial purchase price snapshots are incomplete' using errcode='23514';
  end if;

  if v_order.order_kind='branch_commercial_v2' then
    if p_obligation_id is not null then
      raise exception 'Commercial V2 agreement processing requires the complete commercial order' using errcode='23514';
    end if;
    if not exists(select 1 from public.sellertray_branch_commercial_order_subjects s
      where s.tenant_id=p_tenant_id and s.commercial_order_id=p_order_id)
      or exists(
        select 1 from public.sellertray_commercial_installment_obligations io
        where io.tenant_id=p_tenant_id and io.commercial_order_id=p_order_id
          and not exists(select 1 from public.sellertray_branch_commercial_order_subjects s
            where s.tenant_id=io.tenant_id and s.commercial_order_id=io.commercial_order_id
              and s.installment_obligation_id=io.id))
      or exists(
        select 1 from public.sellertray_branch_commercial_order_subjects s
        where s.tenant_id=p_tenant_id and s.commercial_order_id=p_order_id
        and not exists(select 1 from public.sellertray_commercial_installment_obligations io
          where io.tenant_id=s.tenant_id and io.commercial_order_id=s.commercial_order_id
            and io.id=s.installment_obligation_id
            and exists(select 1 from public.sellertray_installment_contract_snapshots cs
              where cs.tenant_id=io.tenant_id and cs.commercial_order_id=io.commercial_order_id
                and cs.installment_obligation_id=io.id)
            and (select sum(l.amount_due) from public.sellertray_commercial_installment_schedule l
              where l.tenant_id=io.tenant_id and l.installment_obligation_id=io.id)=io.obligated_amount))
      or (select sum(io.obligated_amount) from public.sellertray_commercial_installment_obligations io
        where io.tenant_id=p_tenant_id and io.commercial_order_id=p_order_id) is distinct from v_order.total_gross_amount then
      raise exception 'Commercial V2 Branch commitments are incomplete' using errcode='23514';
    end if;
    v_kind:='commercial_order'; v_subject:=p_order_id; v_family:='subscription_order';
  else
    if p_obligation_id is null or not exists(
      select 1 from public.sellertray_commercial_installment_obligations io
      where io.tenant_id=p_tenant_id and io.commercial_order_id=p_order_id and io.id=p_obligation_id
        and (select sum(l.amount_due) from public.sellertray_commercial_installment_schedule l
          where l.tenant_id=io.tenant_id and l.installment_obligation_id=io.id)=io.obligated_amount
    ) then
      raise exception 'Legacy installment agreement requires its complete obligation' using errcode='23514';
    end if;
    v_kind:='installment_obligation'; v_subject:=p_obligation_id; v_family:='installment_agreement';
  end if;

  -- A repeated purchase command must not reset an existing attempt or outcome.
  insert into public.sellertray_agreement_package_processing(
    tenant_id,commercial_order_id,installment_obligation_id,subject_kind,subject_id,
    order_form_family,orchestration_actor_user_id,status,attempt_count
  ) values(p_tenant_id,p_order_id,p_obligation_id,v_kind,v_subject,v_family,
    v_order.created_by_user_id,'pending',0)
  on conflict(tenant_id,subject_kind,subject_id) do nothing;
  select p.id into strict v_id from public.sellertray_agreement_package_processing p
  where p.tenant_id=p_tenant_id and p.subject_kind=v_kind and p.subject_id=v_subject
    and p.commercial_order_id=p_order_id and p.installment_obligation_id is not distinct from p_obligation_id;
  return v_id;
end;
$fn$;

-- Shared prerequisite for new issuance only. Existing exact forms retain their
-- immutable pinned legal evidence; this is not a payment/entitlement gate.
create or replace function sellertray_private.agreement_new_form_blocker_internal(
  p_tenant_id uuid,p_order_id uuid,p_obligation_id uuid
) returns text language plpgsql stable set search_path='' as $fn$
declare v_master uuid;
begin
  if exists(select 1 from public.sellertray_commercial_order_forms f
    where f.tenant_id=p_tenant_id and f.commercial_order_id=p_order_id
      and f.installment_obligation_id is not distinct from p_obligation_id
      and not exists(select 1 from public.sellertray_commercial_order_forms r
        where r.tenant_id=f.tenant_id and r.supersedes_order_form_id=f.id)) then
    return null;
  end if;
  v_master:=public.resolve_sellertray_master_agreement_version_id(now());
  if v_master is null then return 'master_agreement_missing'; end if;
  if not exists(select 1 from public.sellertray_master_agreement_acceptances a
    where a.tenant_id=p_tenant_id and a.agreement_version_id=v_master) then
    return 'master_acceptance_required';
  end if;
  return null;
end;
$fn$;
revoke all on function sellertray_private.agreement_new_form_blocker_internal(uuid,uuid,uuid)
from public,anon,authenticated,service_role;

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
  v_blocker text;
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
    v_blocker:=sellertray_private.agreement_new_form_blocker_internal(
      p_tenant_id,p_commercial_order_id,p_installment_obligation_id);
    if v_blocker is not null then
      return jsonb_build_object('status',v_blocker,'ready',false,'tenantId',p_tenant_id,
        'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,
        'orderFormFamily',v_family,'orderFormId',null,'agreementPackageId',null,
        'masterAgreementVersionId',public.resolve_sellertray_master_agreement_version_id(now()));
    end if;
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
    -- Whole-order C2 identity stays stable. Legacy subjects require distinct
    -- references, even when several obligations belong to one commercial order.
    v_reference := 'ST-OF-'||replace(p_commercial_order_id::text,'-','')
      ||case when p_installment_obligation_id is null then ''
        else '-'||replace(p_installment_obligation_id::text,'-','') end;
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
as $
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
  v_blocker text;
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

  -- Waiting for publication/acceptance is not an orchestration failure.
  -- Preserve the same processing subject and attempt count, including Admin replay.
  v_blocker:=sellertray_private.agreement_new_form_blocker_internal(
    p_tenant_id,p_commercial_order_id,p_installment_obligation_id);
  if v_blocker is not null then
    v_next_retry_at:=now()+interval '6 hours';
    insert into public.sellertray_agreement_package_processing(
      tenant_id,commercial_order_id,installment_obligation_id,subject_kind,subject_id,
      order_form_family,orchestration_actor_user_id,status,attempt_count,last_result_code,next_retry_at
    ) values(p_tenant_id,p_commercial_order_id,p_installment_obligation_id,
      v_subject_kind,v_subject_id,v_family,p_actor_user_id,'retryable',0,v_blocker,v_next_retry_at)
    on conflict(tenant_id,subject_kind,subject_id) do update set
      status='retryable',last_result_code=v_blocker,last_error_detail=null,
      next_retry_at=v_next_retry_at,resolved_at=null,updated_at=now()
    returning attempt_count into v_attempt;
    return jsonb_build_object('status',v_blocker,'ready',false,'tenantId',p_tenant_id,
      'commercialOrderId',p_commercial_order_id,'installmentObligationId',p_installment_obligation_id,
      'processingStatus','retryable','processingAttempt',v_attempt,'nextRetryAt',v_next_retry_at);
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

  if v_result_code in ('master_agreement_missing','master_acceptance_required','order_form_template_missing','production_order_form_template_missing') then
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
$;

-- Preserve the service-only ACL of the qualified recovery functions.
revoke all on function public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid) from public,anon,authenticated;
revoke all on function public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid) to service_role;
grant execute on function public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid) to service_role;

create or replace function sellertray_private.process_next_agreement_package_internal(
  p_tenant_id uuid
) returns jsonb language plpgsql set search_path='' as $fn$
declare
  v_processing public.sellertray_agreement_package_processing%rowtype;
  v_form public.sellertray_commercial_order_forms%rowtype;
  v_id uuid;
  v_code text;
  v_confirmation_exists boolean;
  v_confirmation_valid boolean;
  v_result jsonb;
begin
  if p_tenant_id is null then
    raise exception 'Business is required' using errcode='22023';
  end if;
  -- One order per transaction. Claim the canonical ORDER, never the processing
  -- row first; concurrent workers skip an order being recovered by an Admin.
  select p.id into v_id
  from public.sellertray_agreement_package_processing p
  join public.sellertray_commercial_orders o on o.tenant_id=p.tenant_id and o.id=p.commercial_order_id
  join public.tenants t on t.id=p.tenant_id and t.retired_at is null
  where p.tenant_id=p_tenant_id
    and (p.status='pending' or (p.status='retryable' and p.next_retry_at<=now()))
    and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=p.tenant_id and c.commercial_order_id=p.commercial_order_id)
  order by coalesce(p.next_retry_at,p.created_at),p.id
  limit 1 for update of o skip locked;
  if not found then return jsonb_build_object('processed',0); end if;

  select p.* into v_processing from public.sellertray_agreement_package_processing p
  where p.tenant_id=p_tenant_id and p.id=v_id for update;
  if not found or not (v_processing.status='pending' or
      (v_processing.status='retryable' and coalesce(v_processing.next_retry_at<=now(),false)))
    or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null)
    or exists(select 1 from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=p_tenant_id and c.commercial_order_id=v_processing.commercial_order_id) then
    return jsonb_build_object('processed',0);
  end if;

  -- Refuse stale or malformed queue facts before any issuance.
  if exists(select 1 from public.sellertray_commercial_orders o
      where o.tenant_id=p_tenant_id and o.id=v_processing.commercial_order_id
        and o.order_kind='branch_commercial_v2' and v_processing.installment_obligation_id is not null) then
    v_code:='invalid_commercial_subject';
  elsif v_processing.attempt_count>=8 then
    v_code:='automatic_retry_limit_reached';
  end if;
  if v_code is not null then
    update public.sellertray_agreement_package_processing set status='manual_attention',
      last_result_code=v_code,last_error_detail=null,next_retry_at=null,resolved_at=null,updated_at=now()
    where id=v_id and tenant_id=p_tenant_id;
    return jsonb_build_object('processed',1,'processingId',v_id,'processingStatus','manual_attention','status',v_code);
  end if;

  select f.* into v_form from public.sellertray_commercial_order_forms f
  where f.tenant_id=p_tenant_id and f.commercial_order_id=v_processing.commercial_order_id
    and f.installment_obligation_id is not distinct from v_processing.installment_obligation_id
    and not exists(select 1 from public.sellertray_commercial_order_forms r
      where r.tenant_id=f.tenant_id and r.supersedes_order_form_id=f.id)
  order by f.issued_at desc,f.id desc limit 1;

  -- Confirmed documents are historical authority, not new issuance work.
  if v_form.id is not null then
    select exists(select 1 from public.sellertray_order_form_confirmations c
      where c.tenant_id=p_tenant_id and c.order_form_id=v_form.id),
      exists(select 1 from public.sellertray_order_form_confirmations c
        join public.sellertray_agreement_packages p on p.tenant_id=c.tenant_id
          and p.id=c.agreement_package_id and p.order_form_id=c.order_form_id
          and p.package_fingerprint=c.package_fingerprint
        where c.tenant_id=p_tenant_id and c.order_form_id=v_form.id
          and (v_form.required_master_agreement_version_id is null
               or p.master_agreement_version_id=v_form.required_master_agreement_version_id))
      into v_confirmation_exists,v_confirmation_valid;
    if v_confirmation_exists then
      update public.sellertray_agreement_package_processing set
        status=case when v_confirmation_valid then 'resolved' else 'manual_attention' end,
        last_result_code=case when v_confirmation_valid then 'existing_confirmation_verified' else 'confirmation_evidence_requires_review' end,
        last_error_detail=null,next_retry_at=null,
        resolved_at=case when v_confirmation_valid then now() else null end,updated_at=now()
      where id=v_id and tenant_id=p_tenant_id;
      return jsonb_build_object('processed',1,'processingId',v_id,'processingStatus',
        case when v_confirmation_valid then 'resolved' else 'manual_attention' end);
    end if;
  end if;

  -- Managed orchestration owns the common new-issuance prerequisite.
  v_result:=public.ensure_sellertray_agreement_package_managed(
    v_processing.tenant_id,v_processing.commercial_order_id,
    v_processing.installment_obligation_id,v_processing.orchestration_actor_user_id);
  return v_result||jsonb_build_object('processed',1,'processingId',v_id);
end;
$fn$;

revoke all on function sellertray_private.register_agreement_processing_internal(uuid,uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function sellertray_private.process_next_agreement_package_internal(uuid) from public,anon,authenticated,service_role;

commit;
