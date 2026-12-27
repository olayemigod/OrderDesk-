-- Private queue primitives for C2 and the legacy installment bridge.
-- New completed purchase commands register exact subjects. No scheduler, backfill or client grants.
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
as $managed$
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
$managed$;

-- Preserve the service-only ACL of the qualified recovery functions.
revoke all on function public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid) from public,anon,authenticated;
revoke all on function public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.ensure_sellertray_agreement_package_for_commercial_order(uuid,uuid,uuid,uuid) to service_role;
grant execute on function public.ensure_sellertray_agreement_package_managed(uuid,uuid,uuid,uuid) to service_role;

create or replace function sellertray_private.claim_next_agreement_package_internal(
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
  -- NULL is reserved for the private platform dispatcher. The scoped
  -- entry below still requires a Business. One order per transaction. Claim the canonical ORDER, never the processing
  -- row first; concurrent workers skip an order being recovered by an Admin.
  select p.id,p.tenant_id into v_id,p_tenant_id
  from public.sellertray_agreement_package_processing p
  join public.sellertray_commercial_orders o on o.tenant_id=p.tenant_id and o.id=p.commercial_order_id
  join public.tenants t on t.id=p.tenant_id and t.retired_at is null
  where (p_tenant_id is null or p.tenant_id=p_tenant_id)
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

  -- The retry budget limits new preparation, not recognition of already
  -- confirmed immutable evidence. The confirmed-form branch above never
  -- consumes an attempt or issues a replacement.
  if v_processing.attempt_count>=8 then
    update public.sellertray_agreement_package_processing set status='manual_attention',
      last_result_code='automatic_retry_limit_reached',last_error_detail=null,
      next_retry_at=null,resolved_at=null,updated_at=now()
    where id=v_id and tenant_id=p_tenant_id;
    return jsonb_build_object('processed',1,'processingId',v_id,
      'processingStatus','manual_attention','status','automatic_retry_limit_reached');
  end if;

  -- Managed orchestration owns the common new-issuance prerequisite.
  v_result:=public.ensure_sellertray_agreement_package_managed(
    v_processing.tenant_id,v_processing.commercial_order_id,
    v_processing.installment_obligation_id,v_processing.orchestration_actor_user_id);
  return v_result||jsonb_build_object('processed',1,'processingId',v_id);
end;
$fn$;

revoke all on function sellertray_private.register_agreement_processing_internal(uuid,uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function sellertray_private.claim_next_agreement_package_internal(uuid) from public,anon,authenticated,service_role;

create or replace function sellertray_private.process_next_agreement_package_internal(p_tenant_id uuid)
returns jsonb language plpgsql set search_path='' as $scoped$
begin
  if p_tenant_id is null then
    raise exception 'Business is required' using errcode='22023';
  end if;
  return sellertray_private.claim_next_agreement_package_internal(p_tenant_id);
end;
$scoped$;
revoke all on function sellertray_private.process_next_agreement_package_internal(uuid)
from public,anon,authenticated,service_role;

-- Owner-only, one eligible subject per invocation. No external HTTP,
-- scheduler installation, provider request or client-triggered mutation.
create or replace function sellertray_private.dispatch_next_agreement_package_internal()
returns jsonb language sql set search_path='' as $dispatch$
  select sellertray_private.claim_next_agreement_package_internal(null::uuid);
$dispatch$;
revoke all on function sellertray_private.dispatch_next_agreement_package_internal()
from public,anon,authenticated,service_role;

-- One read authority for current legal subject, reused by billing and new
-- checkout reservation. Preserve legitimate historic whole-order legacy forms,
-- but never substitute them for a registered exact installment subject.
create or replace function sellertray_private.get_agreement_subject_readiness_internal(
  p_tenant_id uuid,p_order_id uuid,p_obligation_id uuid
) returns jsonb language plpgsql stable set search_path='' as $read$
declare
  v_kind text;
  v_subject uuid;
  v_form public.sellertray_commercial_order_forms%rowtype;
  v_processing_status text;
  v_state text;
begin
  select o.order_kind into strict v_kind from public.sellertray_commercial_orders o
  where o.tenant_id=p_tenant_id and o.id=p_order_id;
  if p_obligation_id is not null and not exists(
    select 1 from public.sellertray_commercial_installment_obligations io
    where io.tenant_id=p_tenant_id and io.commercial_order_id=p_order_id and io.id=p_obligation_id
  ) then raise exception 'Commercial obligation not found for this purchase' using errcode='42501'; end if;
  v_subject:=case when v_kind='branch_commercial_v2' then null else p_obligation_id end;
  select p.status into v_processing_status from public.sellertray_agreement_package_processing p
  where p.tenant_id=p_tenant_id and p.commercial_order_id=p_order_id
    and p.installment_obligation_id is not distinct from v_subject;
  select f.* into v_form from public.sellertray_commercial_order_forms f
  where f.tenant_id=p_tenant_id and f.commercial_order_id=p_order_id
    and f.installment_obligation_id is not distinct from v_subject
    and not exists(select 1 from public.sellertray_commercial_order_forms r
      where r.tenant_id=f.tenant_id and r.supersedes_order_form_id=f.id)
  order by f.issued_at desc,f.created_at desc,f.id desc limit 1;
  if v_form.id is null and v_kind is distinct from 'branch_commercial_v2' and v_subject is not null
      and v_processing_status is null then
    select f.* into v_form from public.sellertray_commercial_order_forms f
    where f.tenant_id=p_tenant_id and f.commercial_order_id=p_order_id
      and f.installment_obligation_id is null
      and not exists(select 1 from public.sellertray_commercial_order_forms r
        where r.tenant_id=f.tenant_id and r.supersedes_order_form_id=f.id)
    order by f.issued_at desc,f.created_at desc,f.id desc limit 1;
    if found then
      select p.status into v_processing_status from public.sellertray_agreement_package_processing p
      where p.tenant_id=p_tenant_id and p.commercial_order_id=p_order_id and p.installment_obligation_id is null;
    end if;
  end if;
  if v_form.id is not null and exists(select 1 from public.sellertray_order_form_confirmations c
    where c.tenant_id=p_tenant_id and c.order_form_id=v_form.id) then
    v_state:='confirmed';
  elsif v_form.id is not null and
    (v_processing_status is null or v_processing_status='resolved'
      or exists(select 1 from public.sellertray_agreement_packages p
        where p.tenant_id=p_tenant_id and p.commercial_order_id=p_order_id
          and p.order_form_id=v_form.id and p.order_form_content_sha256=v_form.content_sha256
          and p.order_form_commercial_snapshot_sha256=v_form.commercial_snapshot_sha256
          and (v_form.required_master_agreement_version_id is null
            or p.master_agreement_version_id=v_form.required_master_agreement_version_id))) then
    v_state:='ready_for_review';
  elsif v_kind='branch_commercial_v2' or v_processing_status is not null
    or exists(select 1 from public.sellertray_agreement_package_processing p
      where p.tenant_id=p_tenant_id and p.commercial_order_id=p_order_id)
    or exists(select 1 from public.sellertray_commercial_order_forms f
      where f.tenant_id=p_tenant_id and f.commercial_order_id=p_order_id) then
    v_state:='preparing';
  else v_state:='legacy';
  end if;
  return jsonb_build_object('orderFormState',v_state,'orderFormId',v_form.id,
    'orderFormReference',v_form.order_form_reference,'agreementProcessingStatus',v_processing_status);
end;
$read$;
revoke all on function sellertray_private.get_agreement_subject_readiness_internal(uuid,uuid,uuid)
from public,anon,authenticated,service_role;
-- The existing checkout RPC is a service-only SECURITY INVOKER command.
-- Keep the private schema closed to service_role as well as browser roles.
-- This narrow service-only bridge exposes only governed readiness facts,
-- never processing error detail, legal acceptance or mutation authority.
create or replace function public.get_sellertray_agreement_subject_readiness_service(
  p_tenant_id uuid,p_order_id uuid,p_obligation_id uuid
) returns jsonb language sql stable security definer set search_path='' as $bridge$
  select sellertray_private.get_agreement_subject_readiness_internal(
    p_tenant_id,p_order_id,p_obligation_id);
$bridge$;
revoke all on function public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)
from public,anon,authenticated;
grant execute on function public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)
to service_role;

-- Expose only explicitly published merchant-facing methods supported by the
-- current transport. Choose the latest effective version per active method,
-- never an older version after a new one disables a supported transport.
-- Do not project provider configuration, internal reasons or credentials.
create or replace function sellertray_private.merchant_commercial_payment_options_internal()
returns jsonb language sql stable set search_path='' as $options$
  with latest as (
    select distinct on (m.id) m.code,v.id,v.display_name,v.method_type,v.confirmation_mode,v.instructions
    from public.sellertray_commercial_payment_methods m
    join public.sellertray_commercial_payment_method_versions v on v.payment_method_id=m.id
    where m.status='active' and v.effective_from<=now()
      and (v.effective_until is null or v.effective_until>now())
    order by m.id,v.effective_from desc,v.version desc,v.id desc
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',id,'displayName',display_name,
    'onlineCheckout',code='paystack' and method_type='paystack' and confirmation_mode='automatic',
    'instructions',case when code='bank_transfer' and method_type='bank_transfer'
      and confirmation_mode in ('manual_verification','manual_confirmation') then instructions else null end
  ) order by display_name,id),'[]'::jsonb)
  from latest
  where (code='paystack' and method_type='paystack' and confirmation_mode='automatic')
    or (code='bank_transfer' and method_type='bank_transfer'
      and confirmation_mode in ('manual_verification','manual_confirmation')
      and nullif(btrim(coalesce(instructions,'')),'') is not null);
$options$;
revoke all on function sellertray_private.merchant_commercial_payment_options_internal()
from public,anon,authenticated,service_role;

-- New merchant entry point; the qualified internal command remains shared
-- by existing Admin/system callers. Replay is authorized on every request.
create or replace function public.select_sellertray_commercial_payment_method_merchant(
  p_tenant_id uuid,p_installment_obligation_id uuid,p_payment_method_version_id uuid,
  p_command_id uuid,p_actor_user_id uuid
) returns uuid language plpgsql security definer set search_path='' as $merchant_selection$
declare
  v_obligation public.sellertray_commercial_installment_obligations%rowtype;
  v_existing public.sellertray_commercial_payment_method_selections%rowtype;
  v_state jsonb;
begin
  if p_tenant_id is null or p_installment_obligation_id is null
    or p_payment_method_version_id is null or p_command_id is null or p_actor_user_id is null then
    raise exception 'Business, commercial obligation, payment method and command are required' using errcode='22023';
  end if;
  if not exists(select 1 from public.tenant_members tm
      join public.tenants t on t.id=tm.tenant_id and t.retired_at is null
      where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id and tm.role='owner') then
    raise exception 'Only the Business Owner can select a commercial payment method' using errcode='42501';
  end if;
  -- Same lock order as the underlying selection command: command, then order.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-commercial-payment-selection|'||p_tenant_id::text||'|'||p_command_id::text,0));
  select s.* into v_existing from public.sellertray_commercial_payment_method_selections s
    where s.tenant_id=p_tenant_id and s.command_id=p_command_id;
  if found then
    return public.select_sellertray_commercial_payment_method(p_tenant_id,p_installment_obligation_id,
      p_payment_method_version_id,p_command_id,p_actor_user_id);
  end if;
  select io.* into v_obligation from public.sellertray_commercial_installment_obligations io
  join public.sellertray_commercial_orders o on o.tenant_id=io.tenant_id and o.id=io.commercial_order_id
  where io.tenant_id=p_tenant_id and io.id=p_installment_obligation_id
    and io.obligation_scope='branch_subscription' and o.order_kind='branch_commercial_v2';
  if not found then
    raise exception 'Branch commercial obligation not found for this Business' using errcode='42501';
  end if;
  perform public.lock_sellertray_commercial_order(p_tenant_id,v_obligation.commercial_order_id);
  if exists(select 1 from public.sellertray_commercial_purchase_cancellations c
    where c.tenant_id=p_tenant_id and c.commercial_order_id=v_obligation.commercial_order_id) then
    raise exception 'This SellerTray purchase is no longer payable' using errcode='23514';
  end if;
  if sellertray_private.get_agreement_subject_readiness_internal(p_tenant_id,
      v_obligation.commercial_order_id,p_installment_obligation_id)->>'orderFormState' is distinct from 'confirmed' then
    raise exception 'Review and confirm this SellerTray Order Form before selecting payment' using errcode='23514';
  end if;
  v_state:=public.get_sellertray_commercial_obligation_settlement_state(p_tenant_id,p_installment_obligation_id);
  if coalesce((v_state->>'outstandingAmount')::numeric,0)<0.005
    or nullif(v_state->>'nextInstallmentScheduleId','') is null then
    raise exception 'No payable Branch installment remains' using errcode='23514';
  end if;
  if not exists(select 1 from jsonb_array_elements(
      sellertray_private.merchant_commercial_payment_options_internal()) a
      where a->>'id'=p_payment_method_version_id::text) then
    raise exception 'Selected commercial payment method is not currently available' using errcode='23514';
  end if;
  -- An already opened provider checkout may still collect money. Do not
  -- switch its payment route until the existing governed checkout is resolved.
  if exists(select 1 from public.billing_checkout_sessions s
    where s.tenant_id=p_tenant_id and s.installment_obligation_id=p_installment_obligation_id
      and s.checkout_kind='installment' and s.status in ('preparing','initialized')
      and s.commercial_payment_method_version_id is distinct from p_payment_method_version_id) then
    raise exception 'Resolve the existing secure checkout before changing payment method' using errcode='23514';
  end if;
  return public.select_sellertray_commercial_payment_method(p_tenant_id,p_installment_obligation_id,
    p_payment_method_version_id,p_command_id,p_actor_user_id);
end;
$merchant_selection$;
revoke all on function public.select_sellertray_commercial_payment_method_merchant(uuid,uuid,uuid,uuid,uuid)
from public,anon,authenticated;
grant execute on function public.select_sellertray_commercial_payment_method_merchant(uuid,uuid,uuid,uuid,uuid)
to service_role;

CREATE OR REPLACE FUNCTION public.get_sellertray_commercial_settlement_detail_internal(p_tenant_id uuid, p_commercial_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order public.sellertray_commercial_orders%rowtype;
  v_plan_code text;
  v_billing_cycle text;
  v_obligation_id uuid;
  v_settlement jsonb;
  v_billing jsonb;
  v_policy jsonb;
  v_contract jsonb;
  v_adjustments jsonb;
  v_direct_payments jsonb;
  v_gateway_payments jsonb;
  v_branch_obligations jsonb:='[]'::jsonb;
begin
  select o.* into strict v_order
  from public.sellertray_commercial_orders o
  where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id;

  select s.plan_code,s.billing_cycle into v_plan_code,v_billing_cycle
  from public.sellertray_commercial_order_price_snapshots s
  where s.tenant_id=p_tenant_id and s.commercial_order_id=p_commercial_order_id and s.line_type='subscription'
  order by s.line_no limit 1;

  if v_order.order_kind is distinct from 'branch_commercial_v2' then
    select io.id into v_obligation_id
    from public.sellertray_commercial_installment_obligations io
    where io.tenant_id=p_tenant_id and io.commercial_order_id=p_commercial_order_id
      and io.obligation_scope='commercial_order'
    order by io.created_at,io.id limit 1;
  end if;

  v_settlement := public.get_sellertray_commercial_settlement_state(p_tenant_id,p_commercial_order_id);

  -- The existing settlement authority already returns each native obligation.
  -- Add labels and the latest selected Paystack method's actual eligibility;
  -- never call the legacy single-obligation billing reader for C2.
  if v_order.order_kind='branch_commercial_v2' then
    select coalesce(jsonb_agg(x.state || jsonb_build_object(
      'branchName',b.name,
      'availablePaymentMethods',sellertray_private.merchant_commercial_payment_options_internal(),
      'paymentMethodChangeBlocked',exists(select 1 from public.billing_checkout_sessions s
        where s.tenant_id=p_tenant_id and s.installment_obligation_id=(x.state->>'installmentObligationId')::uuid
          and s.checkout_kind='installment' and s.status in ('preparing','initialized')),
      'paymentCheckoutAvailable',exists(
        select 1 from public.sellertray_commercial_payment_method_versions mv
        join public.sellertray_commercial_payment_methods m on m.id=mv.payment_method_id
        where mv.id=(x.state#>>'{paymentMethodSelection,paymentMethodVersionId}')::uuid
          and m.code='paystack' and m.status='active' and mv.method_type='paystack'
          and mv.confirmation_mode='automatic' and mv.effective_from<=now()
          and (mv.effective_until is null or mv.effective_until>now())
      )
    ) order by b.name,b.id,x.state->>'installmentObligationId'),'[]'::jsonb)
    into v_branch_obligations
    from jsonb_array_elements(v_settlement->'obligations') x(state)
    join public.branches b on b.tenant_id=p_tenant_id and b.id=(x.state->>'branchId')::uuid;
  end if;

  if v_obligation_id is not null then
    v_billing := public.get_sellertray_installment_billing_state(p_tenant_id,v_obligation_id);
    select jsonb_build_object(
      'id',cs.id,'policyVersionId',cs.policy_version_id,'templateId',cs.template_id,
      'templateCode',cs.template_code,'templateVersion',cs.template_version,
      'templateDisplayName',t.display_name,'provisionalEntitlementMonths',cs.provisional_entitlement_months,
      'qualifyingSettlementSequence',cs.qualifying_settlement_sequence,'snapshottedAt',cs.snapshotted_at
    ) into v_contract
    from public.sellertray_installment_contract_snapshots cs
    join public.sellertray_installment_schedule_templates t on t.id=cs.template_id
    where cs.tenant_id=p_tenant_id and cs.installment_obligation_id=v_obligation_id;
  else
    v_billing := null;
    v_contract := null;
  end if;

  if v_plan_code is not null and v_billing_cycle is not null then
    v_policy := public.resolve_sellertray_installment_policy(
      p_tenant_id,p_commercial_order_id,v_plan_code,v_billing_cycle,now()
    );
  else
    v_policy := null;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,'commandId',a.command_id,'type',a.adjustment_type,'amount',a.amount,
    'installmentObligationId',a.installment_obligation_id,'branchId',io.branch_id,'branchName',b.name,
    'currency',a.currency,'discountInputType',a.discount_input_type,
    'discountInputValue',a.discount_input_value,
    'discountCalculationBaseAmount',a.discount_calculation_base_amount,
    'reason',a.reason,'evidence',a.evidence,'actorUserId',a.actor_user_id,
    'approvedAt',a.approved_at,'recordedAt',a.recorded_at
  ) order by a.approved_at desc,a.recorded_at desc,a.id desc),'[]'::jsonb)
  into v_adjustments
  from public.sellertray_commercial_adjustments a
  left join public.sellertray_commercial_installment_obligations io
    on io.tenant_id=a.tenant_id and io.commercial_order_id=a.commercial_order_id and io.id=a.installment_obligation_id
  left join public.branches b on b.tenant_id=io.tenant_id and b.id=io.branch_id
  where a.tenant_id=p_tenant_id and a.commercial_order_id=p_commercial_order_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',d.id,'commandId',d.command_id,'paymentReference',d.payment_reference,
    'installmentObligationId',d.installment_obligation_id,'branchId',io.branch_id,'branchName',b.name,
    'paymentMethod',d.payment_method,'amount',d.amount,'currency',d.currency,
    'reason',d.reason,'evidence',d.evidence,'actorUserId',d.actor_user_id,
    'paidAt',d.paid_at,'recordedAt',d.recorded_at
  ) order by d.paid_at desc,d.recorded_at desc,d.id desc),'[]'::jsonb)
  into v_direct_payments
  from public.sellertray_commercial_direct_payment_confirmations d
  left join public.sellertray_commercial_installment_obligations io
    on io.tenant_id=d.tenant_id and io.commercial_order_id=d.commercial_order_id and io.id=d.installment_obligation_id
  left join public.branches b on b.tenant_id=io.tenant_id and b.id=io.branch_id
  where d.tenant_id=p_tenant_id and d.commercial_order_id=p_commercial_order_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,'installmentScheduleId',p.installment_schedule_id,'provider',p.provider,
    'installmentObligationId',p.installment_obligation_id,'branchId',io.branch_id,'branchName',b.name,
    'providerReference',p.provider_reference,'amount',p.amount,'currency',p.currency,
    'paidAt',p.paid_at,'recordedAt',p.recorded_at
  ) order by p.paid_at desc,p.recorded_at desc,p.id desc),'[]'::jsonb)
  into v_gateway_payments
  from public.sellertray_commercial_installment_payment_confirmations p
  left join public.sellertray_commercial_installment_obligations io
    on io.tenant_id=p.tenant_id and io.commercial_order_id=p.commercial_order_id and io.id=p.installment_obligation_id
  left join public.branches b on b.tenant_id=io.tenant_id and b.id=io.branch_id
  where p.tenant_id=p_tenant_id and p.commercial_order_id=p_commercial_order_id;

  return jsonb_build_object(
    'tenantId',p_tenant_id,'commercialOrderId',v_order.id,'orderReference',v_order.order_reference,
    'orderedAt',v_order.ordered_at,'currency',v_order.currency,'grossAmount',v_order.total_gross_amount,
    'planCode',v_plan_code,'billingCycle',v_billing_cycle,'installmentObligationId',v_obligation_id,
    'settlement',v_settlement,'billingState',v_billing,'contractSnapshot',v_contract,
    'currentInstallmentPolicy',v_policy,'adjustments',v_adjustments,
    'directPayments',v_direct_payments,'gatewayPayments',v_gateway_payments,
    'purchaseRecovery',public.get_sellertray_commercial_purchase_disposition_internal(p_tenant_id,p_commercial_order_id)-'historicalSettlement',
    'orderKind',v_order.order_kind,'branchObligations',v_branch_obligations
  ) || sellertray_private.get_agreement_subject_readiness_internal(p_tenant_id,p_commercial_order_id,v_obligation_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_installment_contract_checkout_policy(p_tenant_id uuid, p_installment_obligation_id uuid, p_as_of timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_obligation public.sellertray_commercial_installment_obligations%rowtype;
  v_snapshot public.sellertray_installment_contract_snapshots%rowtype;
  v_plan_code text;
  v_plan_profile_version_id uuid;
  v_billing_cycle text;
  v_policy jsonb;
  v_policy_enabled boolean:=false;
  v_policy_template_id uuid;
  v_master jsonb;
  v_order_form_id uuid;
  v_order_form_confirmed boolean:=false;
  v_agreement_readiness jsonb;
begin
  select o.* into strict v_obligation
  from public.sellertray_commercial_installment_obligations o
  where o.tenant_id=p_tenant_id and o.id=p_installment_obligation_id;
  select s.* into strict v_snapshot
  from public.sellertray_installment_contract_snapshots s
  where s.tenant_id=p_tenant_id and s.installment_obligation_id=v_obligation.id;

  if v_obligation.obligation_scope='branch_subscription' then
    select s.plan_profile_version_id,s.billing_cycle
      into strict v_plan_profile_version_id,v_billing_cycle
    from public.sellertray_commercial_order_price_snapshots s
    where s.tenant_id=p_tenant_id and s.id=v_obligation.commercial_order_line_id
      and s.line_type='branch_subscription';
    v_policy:=public.resolve_sellertray_installment_policy_v2(
      p_tenant_id,v_obligation.commercial_order_id,v_plan_profile_version_id,v_billing_cycle,p_as_of
    );
  else
    select s.plan_code,s.billing_cycle into strict v_plan_code,v_billing_cycle
    from public.sellertray_commercial_order_price_snapshots s
    where s.tenant_id=p_tenant_id and s.commercial_order_id=v_obligation.commercial_order_id
      and s.line_type='subscription';
    v_policy:=public.resolve_sellertray_installment_policy(
      p_tenant_id,v_obligation.commercial_order_id,v_plan_code,v_billing_cycle,p_as_of
    );
  end if;

  v_policy_enabled:=coalesce((v_policy->>'enabled')::boolean,false);
  v_policy_template_id:=nullif(v_policy->>'defaultTemplateId','')::uuid;
  v_master:=public.get_sellertray_master_agreement_state(p_tenant_id,p_as_of);

  v_agreement_readiness:=sellertray_private.get_agreement_subject_readiness_internal(
    p_tenant_id,v_obligation.commercial_order_id,v_obligation.id);
  v_order_form_id:=nullif(v_agreement_readiness->>'orderFormId','')::uuid;
  v_order_form_confirmed:=v_agreement_readiness->>'orderFormState'='confirmed';

  return jsonb_build_object(
    'tenantId',p_tenant_id,'commercialOrderId',v_obligation.commercial_order_id,
    'installmentObligationId',v_obligation.id,'planCode',v_plan_code,
    'planProfileVersionId',v_plan_profile_version_id,'billingCycle',v_billing_cycle,
    'agreementAccepted',true,'agreementAcceptedAt',null,
    'masterAgreementPublished',coalesce((v_master->>'published')::boolean,false),
    'masterAgreementAccepted',coalesce((v_master->>'accepted')::boolean,false),
    'masterAgreementAcceptedAt',v_master->'acceptance'->>'acceptedAt',
    'contractTemplateId',v_snapshot.template_id,'contractTemplateCode',v_snapshot.template_code,
    'contractTemplateVersion',v_snapshot.template_version,'currentPolicy',v_policy,
    'draftEligible',case
      when v_obligation.obligation_scope='branch_subscription'
        then v_order_form_confirmed or public.sellertray_c2_installment_template_allowed(v_policy,v_snapshot.template_id)
      else v_policy_enabled and v_policy_template_id=v_snapshot.template_id end,
    'orderFormId',v_order_form_id,'orderFormConfirmed',v_order_form_confirmed,
    'checkoutEligible',case
      when v_obligation.obligation_scope='branch_subscription' then v_order_form_confirmed
      else true end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.reserve_sellertray_installment_checkout(p_tenant_id uuid, p_installment_schedule_id uuid, p_command_id uuid, p_actor_user_id uuid, p_billing_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_email text:=lower(btrim(coalesce(p_billing_email,'')));
  v_schedule public.sellertray_commercial_installment_schedule%rowtype;
  v_obligation public.sellertray_commercial_installment_obligations%rowtype;
  v_order public.sellertray_commercial_orders%rowtype;
  v_plan_code text;
  v_plan_profile_version_id uuid;
  v_payment_method_version_id uuid;
  v_state jsonb;
  v_next_schedule_id uuid;
  v_next_amount numeric(18,2);
  v_existing public.billing_checkout_sessions%rowtype;
  v_reference text;
  v_session public.billing_checkout_sessions%rowtype;
  v_agreement_readiness jsonb;
begin
  if p_tenant_id is null or p_installment_schedule_id is null
     or p_command_id is null or p_actor_user_id is null then
    raise exception 'Business, installment, command and user are required' using errcode='22023';
  end if;
  if char_length(v_email) not between 3 and 320 or position('@' in v_email)=0 then
    raise exception 'A valid billing email is required' using errcode='22023';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id;
  if v_role is distinct from 'owner' then
    raise exception 'Only the business Owner can start installment billing' using errcode='42501';
  end if;

  select sch.* into strict v_schedule
  from public.sellertray_commercial_installment_schedule sch
  where sch.tenant_id=p_tenant_id and sch.id=p_installment_schedule_id;
  select o.* into strict v_obligation
  from public.sellertray_commercial_installment_obligations o
  where o.tenant_id=p_tenant_id and o.id=v_schedule.installment_obligation_id;
  select o.* into strict v_order
  from public.sellertray_commercial_orders o
  where o.tenant_id=p_tenant_id and o.id=v_obligation.commercial_order_id;

  -- Serialize checkout reservation against a concurrent method selection.
  perform public.lock_sellertray_commercial_order(p_tenant_id,v_order.id);
  if exists(select 1 from public.sellertray_commercial_purchase_cancellations c
    where c.tenant_id=p_tenant_id and c.commercial_order_id=v_order.id) then
    raise exception 'This SellerTray purchase has been cancelled or replaced and cannot be paid' using errcode='23514';
  end if;

  if v_obligation.obligation_scope='branch_subscription' then
    select s.plan_profile_version_id into strict v_plan_profile_version_id
    from public.sellertray_commercial_order_price_snapshots s
    where s.tenant_id=p_tenant_id and s.id=v_obligation.commercial_order_line_id
      and s.line_type='branch_subscription';

    -- Selection order is authoritative; do not look backward for an older
    -- Paystack method after the merchant switches to bank/manual payment.
    select latest.payment_method_version_id into v_payment_method_version_id
    from (
      select sel.payment_method_version_id
      from public.sellertray_commercial_payment_method_selections sel
      where sel.tenant_id=p_tenant_id
        and sel.installment_obligation_id=v_obligation.id
      order by sel.selected_at desc,sel.created_at desc,sel.id desc
      limit 1
    ) latest
    join public.sellertray_commercial_payment_method_versions mv
      on mv.id=latest.payment_method_version_id
    join public.sellertray_commercial_payment_methods m
      on m.id=mv.payment_method_id
    where m.code='paystack' and m.status='active'
      and mv.method_type='paystack' and mv.confirmation_mode='automatic'
      and mv.effective_from<=now() and (mv.effective_until is null or mv.effective_until>now());
    if v_payment_method_version_id is null then
      raise exception 'Select the available Paystack commercial payment method before starting checkout'
        using errcode='23514';
    end if;
  else
    select s.plan_code into strict v_plan_code
    from public.sellertray_commercial_order_price_snapshots s
    where s.tenant_id=p_tenant_id and s.commercial_order_id=v_order.id
      and s.line_type='subscription';
  end if;

  perform public.supersede_sellertray_stale_installment_checkouts(p_tenant_id,v_order.id);
  if v_obligation.obligation_scope='branch_subscription' then
    v_state:=public.get_sellertray_commercial_obligation_settlement_state(p_tenant_id,v_obligation.id);
  else
    v_state:=public.get_sellertray_commercial_settlement_state(p_tenant_id,v_order.id);
  end if;
  v_next_schedule_id:=nullif(v_state->>'nextInstallmentScheduleId','')::uuid;
  v_next_amount:=coalesce((v_state->>'nextPayableAmount')::numeric,0);

  if coalesce((v_state->>'outstandingAmount')::numeric,0)<0.005 then
    return jsonb_build_object(
      'status','paid','installmentScheduleId',p_installment_schedule_id,
      'amount',0,'currency',v_obligation.currency,'planCode',v_plan_code,
      'planProfileVersionId',v_plan_profile_version_id,
      'commercialPaymentMethodVersionId',v_payment_method_version_id,
      'needsProviderInitialization',false
    );
  end if;

  select s.* into v_existing
  from public.billing_checkout_sessions s
  where s.tenant_id=p_tenant_id and s.checkout_kind='installment' and s.command_id=p_command_id;
  if found then
    if v_existing.installment_schedule_id<>v_schedule.id
       or v_existing.requested_by_user_id<>p_actor_user_id
       or lower(v_existing.billing_email)<>v_email then
      raise exception 'Installment checkout command is already used for different facts'
        using errcode='23505';
    end if;
    return jsonb_build_object(
      'sessionId',v_existing.id,'status',v_existing.status,'reference',v_existing.reference,
      'authorizationUrl',v_existing.authorization_url,
      'installmentScheduleId',v_existing.installment_schedule_id,'amount',v_existing.amount,
      'currency',v_existing.currency,'planCode',v_existing.plan_code,
      'planProfileVersionId',v_existing.plan_profile_version_id,
      'commercialPaymentMethodVersionId',v_existing.commercial_payment_method_version_id,
      'needsProviderInitialization',v_existing.status='preparing' and v_existing.authorization_url is null
    );
  end if;

  if v_next_schedule_id is distinct from p_installment_schedule_id then
    raise exception 'Selected installment is not the current authoritative payable schedule'
      using errcode='23514';
  end if;

  select s.* into v_existing
  from public.billing_checkout_sessions s
  where s.tenant_id=p_tenant_id and s.checkout_kind='installment'
    and s.installment_schedule_id=v_schedule.id
    and s.status in ('preparing','initialized','paid')
  order by s.created_at desc
  limit 1;
  if found then
    return jsonb_build_object(
      'sessionId',v_existing.id,'status',v_existing.status,'reference',v_existing.reference,
      'authorizationUrl',v_existing.authorization_url,
      'installmentScheduleId',v_existing.installment_schedule_id,'amount',v_existing.amount,
      'currency',v_existing.currency,'planCode',v_existing.plan_code,
      'planProfileVersionId',v_existing.plan_profile_version_id,
      'commercialPaymentMethodVersionId',v_existing.commercial_payment_method_version_id,
      'needsProviderInitialization',false
    );
  end if;

  -- Only a fresh reservation checks current document readiness. Committed
  -- checkout identities above retain their existing replay semantics.
  v_agreement_readiness:=public.get_sellertray_agreement_subject_readiness_service(
    p_tenant_id,v_order.id,v_obligation.id);
  if v_agreement_readiness->>'orderFormState'='ready_for_review' then
    raise exception 'Review and confirm this SellerTray Order Form before payment' using errcode='23514';
  elsif v_agreement_readiness->>'orderFormState' not in ('confirmed','legacy')
      or v_agreement_readiness->>'orderFormState' is null then
    if v_order.order_kind='branch_commercial_v2' then
      raise exception 'SellerTray Order Form must be issued and confirmed before Branch subscription payment' using errcode='23514';
    end if;
    raise exception 'SellerTray is preparing the Order Form for this purchase. Review and confirm it before payment' using errcode='23514';
  end if;

  v_reference:='sti-'||substr(replace(p_tenant_id::text,'-',''),1,8)
    ||'-'||replace(p_command_id::text,'-','');

  insert into public.billing_checkout_sessions(
    tenant_id,plan_code,plan_profile_version_id,commercial_payment_method_version_id,
    requested_by_user_id,billing_email,provider,reference,status,checkout_kind,command_id,
    commercial_order_id,installment_obligation_id,installment_schedule_id,amount,currency,
    created_at,updated_at
  ) values(
    p_tenant_id,v_plan_code,v_plan_profile_version_id,v_payment_method_version_id,
    p_actor_user_id,v_email,'paystack',v_reference,'preparing','installment',p_command_id,
    v_order.id,v_obligation.id,v_schedule.id,v_next_amount,v_obligation.currency,now(),now()
  ) returning * into v_session;

  return jsonb_build_object(
    'sessionId',v_session.id,'status',v_session.status,'reference',v_session.reference,
    'authorizationUrl',v_session.authorization_url,
    'installmentScheduleId',v_session.installment_schedule_id,'amount',v_session.amount,
    'currency',v_session.currency,'planCode',v_session.plan_code,
    'planProfileVersionId',v_session.plan_profile_version_id,
    'commercialPaymentMethodVersionId',v_session.commercial_payment_method_version_id,
    'needsProviderInitialization',true
  );
end;
$function$;

-- Completed purchase producers; no trigger on a partial schedule, and no
-- change to exact-command replay or the atomic replacement command.
-- Availability for a NEW commercial commitment is distinct from the historical
-- subject assertion. A retired version can remain the basis of already
-- accepted/pending orders and paid entitlement, but is no longer a new offer.
create function sellertray_private.branch_plan_withdrawn_internal(
 p_plan_version_id uuid,p_as_of timestamptz
) returns boolean language sql stable set search_path='' as $withdrawn_plan$
 select exists(select 1 from public.sellertray_plan_profile_versions v
   join public.sellertray_plan_profiles p on p.id=v.plan_profile_id
   where v.id=p_plan_version_id and (v.status='retired' or p.status='retired'
     or (v.effective_until is not null and v.effective_until<=p_as_of)));
$withdrawn_plan$;
revoke all on function sellertray_private.branch_plan_withdrawn_internal(uuid,timestamptz)
 from public,anon,authenticated,service_role;

-- Protect the historical commitment-time check against a retroactively
-- chosen retirement cutoff. The new-order creator locks the same version
-- and profile rows before it snapshots a price, serializing withdrawal with
-- new orders. Neither a retirement nor a later purchase changes a paid term.
create function sellertray_private.guard_plan_retirement_commitments_internal()
returns trigger language plpgsql set search_path='' as $retirement_guard$
begin
 if old.status='published' and new.status='retired' then
   if exists(select 1 from public.sellertray_commercial_order_price_snapshots l
       join public.sellertray_commercial_orders o on o.tenant_id=l.tenant_id and o.id=l.commercial_order_id
       where l.plan_profile_version_id=old.id and l.line_type='branch_subscription'
         and o.ordered_at>=new.effective_until)
      or exists(select 1 from public.sellertray_branch_subscriptions s
       where s.plan_profile_version_id=old.id and s.committed_at>=new.effective_until) then
     raise exception 'Plan retirement cutoff would invalidate an existing Branch commitment' using errcode='23514';
   end if;
 end if;
 return new;
end;
$retirement_guard$;
revoke all on function sellertray_private.guard_plan_retirement_commitments_internal()
 from public,anon,authenticated,service_role;
create trigger guard_plan_retirement_commitments
 before update of status,effective_until on public.sellertray_plan_profile_versions
 for each row execute function sellertray_private.guard_plan_retirement_commitments_internal();

CREATE OR REPLACE FUNCTION public.create_sellertray_c2_branch_commercial_order(p_tenant_id uuid, p_currency text, p_branch_commitments jsonb, p_order_reference text, p_command_id uuid, p_actor_kind text, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_currency text:=upper(btrim(coalesce(p_currency,'')));
  v_reference text:=btrim(coalesce(p_order_reference,''));
  v_actor_kind text:=lower(btrim(coalesce(p_actor_kind,'')));
  v_ordered_at timestamptz:=now();
  v_canonical jsonb;
  v_fingerprint text;
  v_existing public.sellertray_commercial_orders%rowtype;
  v_order_id uuid;
  v_total numeric(18,2):=0;
  v_line_no integer:=1;
  v_seen_branches uuid[]:='{}'::uuid[];
  v_item jsonb;
  v_branch_id uuid;
  v_plan_version_id uuid;
  v_cycle text;
  v_setup_required boolean;
  v_supersedes uuid;
  v_subscription_price_id uuid;
  v_setup_price_id uuid;
  v_addon_price_id uuid;
  v_addon_version_id uuid;
  v_addon_cycle text;
  v_addon_definition_id uuid;
  v_addon_item jsonb;
  v_addon_version public.sellertray_addon_versions%rowtype;
  v_addon_price public.sellertray_commercial_price_versions%rowtype;
  v_seen_addon_definitions uuid[];
  v_addon_line_id uuid;
  v_addon_lines jsonb;
  v_subscription_price public.sellertray_commercial_price_versions%rowtype;
  v_setup_price public.sellertray_commercial_price_versions%rowtype;
  v_subscription_line_id uuid;
  v_setup_line_id uuid;
  v_obligation_id uuid;
  v_obligation public.sellertray_commercial_installment_obligations%rowtype;
  v_policy jsonb;
  v_template_id uuid;
  v_requested_template_id uuid;
  v_template public.sellertray_installment_schedule_templates%rowtype;
  v_template_line record;
  v_schedule_count integer;
  v_allocated numeric(18,2);
  v_amount numeric(18,2);
  v_results jsonb:='[]'::jsonb;
begin
  if p_tenant_id is null or p_command_id is null or p_actor_user_id is null
     or v_actor_kind not in ('system','merchant','platform_admin')
     or v_currency!~'^[A-Z]{3}$' or char_length(v_reference) not between 1 and 128
     or jsonb_typeof(p_branch_commitments)<>'array' or jsonb_array_length(p_branch_commitments)=0 then
    raise exception 'Valid Business, currency, Branch commitments, order reference, command and actor are required' using errcode='22023';
  end if;
  if not exists(select 1 from public.tenants t where t.id=p_tenant_id) then
    raise exception 'Business not found' using errcode='P0002';
  end if;

  select jsonb_agg(x.value order by x.value->>'branchId') into v_canonical
  from jsonb_array_elements(p_branch_commitments) x(value);
  v_fingerprint:=encode(extensions.digest(convert_to(jsonb_build_object(
    'tenantId',p_tenant_id,'currency',v_currency,'orderReference',v_reference,
    'branchCommitments',v_canonical,'actorKind',v_actor_kind,'actorUserId',p_actor_user_id
  )::text,'UTF8'),'sha256'),'hex');

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-c2-commercial-order|'||p_tenant_id::text||'|'||p_command_id::text,0));
  select o.* into v_existing
  from public.sellertray_commercial_orders o
  where o.tenant_id=p_tenant_id and o.creation_command_id=p_command_id;
  if found then
    if v_existing.order_kind='branch_commercial_v2'
       and v_existing.creation_request_fingerprint=v_fingerprint then
      select coalesce(jsonb_agg(jsonb_build_object(
        'subjectId',s.id,'branchId',s.branch_id,'planProfileVersionId',s.plan_profile_version_id,
        'billingCycle',s.billing_cycle,'branchSubscriptionLineId',s.branch_subscription_line_id,
        'branchSetupLineId',s.branch_setup_line_id,'installmentObligationId',s.installment_obligation_id,
        'installmentTemplateId',s.installment_template_id,'setupRequired',s.setup_required,
        'supersedesBranchSubscriptionId',s.supersedes_branch_subscription_id,
        'addonLines',coalesce((
          select jsonb_agg(jsonb_build_object(
            'addonVersionId',l.addon_version_id,
            'billingCycle',l.billing_cycle,
            'addonLineId',l.id
          ) order by l.line_no)
          from public.sellertray_commercial_order_price_snapshots l
          where l.tenant_id=s.tenant_id
            and l.commercial_order_id=s.commercial_order_id
            and l.branch_id=s.branch_id and l.line_type='branch_addon'
        ),'[]'::jsonb)
      ) order by s.branch_id),'[]'::jsonb) into v_results
      from public.sellertray_branch_commercial_order_subjects s
      where s.tenant_id=p_tenant_id and s.commercial_order_id=v_existing.id;
      return jsonb_build_object(
        'commercialOrderId',v_existing.id,'orderReference',v_existing.order_reference,
        'currency',v_existing.currency,'totalGrossAmount',v_existing.total_gross_amount,
        'subjects',v_results,'idempotentReplay',true
      );
    end if;
    raise exception 'Commercial V2 order command is already used for different facts' using errcode='23505';
  end if;
  if exists(select 1 from public.sellertray_commercial_orders o where o.order_reference=v_reference) then
    raise exception 'Commercial order reference is already used' using errcode='23505';
  end if;

  for v_item in select value from jsonb_array_elements(v_canonical) loop
    begin
      v_branch_id:=(v_item->>'branchId')::uuid;
      v_plan_version_id:=(v_item->>'planProfileVersionId')::uuid;
      v_requested_template_id:=nullif(v_item->>'installmentTemplateId','')::uuid;
      v_supersedes:=nullif(v_item->>'supersedesBranchSubscriptionId','')::uuid;
    exception when invalid_text_representation then
      raise exception 'Branch commitment contains an invalid identifier' using errcode='22023';
    end;
    v_cycle:=lower(btrim(coalesce(v_item->>'billingCycle','')));
    v_setup_required:=coalesce((v_item->>'setupRequired')::boolean,false);
    if v_branch_id=any(v_seen_branches) then raise exception 'Commercial order cannot contain the same Branch twice' using errcode='23514'; end if;
    v_seen_branches:=array_append(v_seen_branches,v_branch_id);
    -- Do not use the historical assertion as a new-sale availability gate.
    -- Lock catalogue rows so a concurrent retirement cannot slip between
    -- the availability check and the immutable order snapshot.
    perform 1 from public.sellertray_plan_profile_versions v
      join public.sellertray_plan_profiles p on p.id=v.plan_profile_id
      where v.id=v_plan_version_id and v.status='published' and p.status='active'
        and v.effective_from<=v_ordered_at and (v.effective_until is null or v.effective_until>v_ordered_at)
      for share of v,p;
    if not found then
      raise exception 'Plan Profile Version is not available for a new Branch commitment' using errcode='23514';
    end if;
    perform public.assert_sellertray_branch_subscription_subject(p_tenant_id,v_branch_id,v_plan_version_id,v_cycle,v_ordered_at);
    if v_supersedes is not null and not exists(
      select 1 from public.sellertray_branch_subscriptions s
      where s.tenant_id=p_tenant_id and s.id=v_supersedes and s.branch_id=v_branch_id
    ) then raise exception 'Replacement Branch Subscription must belong to the same Branch' using errcode='23514'; end if;

    v_subscription_price_id:=coalesce(
      sellertray_private.resolve_branch_grandfather_command_internal(
        p_tenant_id,p_command_id,v_branch_id,p_actor_user_id,v_plan_version_id,v_cycle,v_currency,v_ordered_at),
      public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'subscription',v_plan_version_id,null,v_cycle,v_currency,v_ordered_at));
    if v_subscription_price_id is null then raise exception 'No governed Branch subscription price is effective for this commitment' using errcode='23514'; end if;
    select p.* into strict v_subscription_price from public.sellertray_commercial_price_versions p where p.id=v_subscription_price_id;
    v_total:=v_total+v_subscription_price.gross_amount;
    if v_setup_required then
      v_setup_price_id:=public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'branch_setup',null,null,null,v_currency,v_ordered_at);
      if v_setup_price_id is null then raise exception 'No governed Branch setup price is effective for this commitment' using errcode='23514'; end if;
      select p.* into strict v_setup_price from public.sellertray_commercial_price_versions p where p.id=v_setup_price_id;
      v_total:=v_total+v_setup_price.gross_amount;
    end if;
    if jsonb_typeof(coalesce(v_item->'addonSelections','[]'::jsonb))<>'array' then
      raise exception 'Branch add-on selections must be an array' using errcode='22023';
    end if;
    v_seen_addon_definitions:='{}'::uuid[];
    for v_addon_item in
      select a.value from jsonb_array_elements(coalesce(v_item->'addonSelections','[]'::jsonb)) a(value)
    loop
      if jsonb_typeof(v_addon_item)<>'object' then
        raise exception 'Each add-on selection must be an object' using errcode='22023';
      end if;
      begin
        v_addon_version_id:=(v_addon_item->>'addonVersionId')::uuid;
      exception when invalid_text_representation then
        raise exception 'Add-on version identifier is invalid' using errcode='22023';
      end;
      v_addon_cycle:=lower(btrim(coalesce(v_addon_item->>'billingCycle','')));
      if v_addon_version_id is null or v_addon_cycle not in (v_cycle,'one_time') then
        raise exception 'Add-on selection requires a version and the Branch cycle or one-time billing'
          using errcode='23514';
      end if;
      select av.* into v_addon_version
      from public.sellertray_addon_versions av
      join public.sellertray_addon_definitions ad on ad.id=av.addon_definition_id
      where av.id=v_addon_version_id and av.status='published'
        and ad.status='active' and av.effective_from<=v_ordered_at
        and (av.effective_until is null or av.effective_until>v_ordered_at)
        and v_addon_cycle=any(av.allowed_billing_cycles);
      if not found then
        raise exception 'Selected add-on is not published and effective for this cycle'
          using errcode='23514';
      end if;
      v_addon_definition_id:=v_addon_version.addon_definition_id;
      if v_addon_definition_id=any(v_seen_addon_definitions) then
        raise exception 'A Branch cannot buy overlapping versions of the same add-on'
          using errcode='23514';
      end if;
      v_seen_addon_definitions:=array_append(v_seen_addon_definitions,v_addon_definition_id);
      v_addon_price_id:=public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'addon',null,v_addon_version_id,v_addon_cycle,v_currency,v_ordered_at
      );
      if v_addon_price_id is null then
        raise exception 'No governed add-on price is effective for the selected Branch add-on'
          using errcode='23514';
      end if;
      select p.* into strict v_addon_price
      from public.sellertray_commercial_price_versions p where p.id=v_addon_price_id;
      v_total:=v_total+v_addon_price.gross_amount;
    end loop;
  end loop;

  insert into public.sellertray_commercial_orders(
    tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id,
    order_kind,creation_command_id,creation_request_fingerprint
  ) values(
    p_tenant_id,v_reference,v_currency,v_total,v_ordered_at,p_actor_user_id,
    'branch_commercial_v2',p_command_id,v_fingerprint
  ) returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(v_canonical) loop
    v_branch_id:=(v_item->>'branchId')::uuid;
    v_plan_version_id:=(v_item->>'planProfileVersionId')::uuid;
    v_cycle:=lower(btrim(v_item->>'billingCycle'));
    v_setup_required:=coalesce((v_item->>'setupRequired')::boolean,false);
    v_requested_template_id:=nullif(v_item->>'installmentTemplateId','')::uuid;
    v_supersedes:=nullif(v_item->>'supersedesBranchSubscriptionId','')::uuid;

    v_subscription_price_id:=coalesce(
      sellertray_private.resolve_branch_grandfather_command_internal(
        p_tenant_id,p_command_id,v_branch_id,p_actor_user_id,v_plan_version_id,v_cycle,v_currency,v_ordered_at),
      public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'subscription',v_plan_version_id,null,v_cycle,v_currency,v_ordered_at));
    insert into public.sellertray_commercial_order_price_snapshots(
      tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
      description_snapshot,quantity,currency,unit_gross_amount,gross_amount
    ) values(
      p_tenant_id,v_order_id,v_line_no,'branch_subscription',v_subscription_price_id,v_branch_id,
      '',1,v_currency,0,0
    ) returning id into v_subscription_line_id;
    v_line_no:=v_line_no+1;

    v_setup_line_id:=null;
    if v_setup_required then
      v_setup_price_id:=public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'branch_setup',null,null,null,v_currency,v_ordered_at);
      insert into public.sellertray_commercial_order_price_snapshots(
        tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
        description_snapshot,quantity,currency,unit_gross_amount,gross_amount
      ) select p_tenant_id,v_order_id,v_line_no,'branch_setup',v_setup_price_id,b.id,
               format('Branch setup · %s',b.name),1,v_currency,0,0
        from public.branches b where b.tenant_id=p_tenant_id and b.id=v_branch_id
      returning id into v_setup_line_id;
      v_line_no:=v_line_no+1;
    end if;


    v_addon_lines:='[]'::jsonb;
    for v_addon_item in
      select a.value from jsonb_array_elements(coalesce(v_item->'addonSelections','[]'::jsonb)) a(value)
    loop
      v_addon_version_id:=(v_addon_item->>'addonVersionId')::uuid;
      v_addon_cycle:=lower(btrim(v_addon_item->>'billingCycle'));
      v_addon_price_id:=public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'addon',null,v_addon_version_id,v_addon_cycle,v_currency,v_ordered_at
      );
      insert into public.sellertray_commercial_order_price_snapshots(
        tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
        description_snapshot,quantity,currency,unit_gross_amount,gross_amount
      ) values(
        p_tenant_id,v_order_id,v_line_no,'branch_addon',v_addon_price_id,v_branch_id,
        '',1,v_currency,0,0
      ) returning id into v_addon_line_id;
      v_addon_lines:=v_addon_lines||jsonb_build_array(jsonb_build_object(
        'addonVersionId',v_addon_version_id,'billingCycle',v_addon_cycle,
        'addonLineId',v_addon_line_id
      ));
      v_line_no:=v_line_no+1;
    end loop;

    v_policy:=public.resolve_sellertray_installment_policy_v2(
      p_tenant_id,v_order_id,v_plan_version_id,v_cycle,v_ordered_at
    );
    -- The configured default is always the fallback; no template code is semantic.
    -- An alternative is allowed only when explicitly published on this policy version.
    v_template_id:=coalesce(v_requested_template_id,nullif(v_policy->>'defaultTemplateId','')::uuid);
    if not public.sellertray_c2_installment_template_allowed(v_policy,v_template_id) then
      raise exception 'Selected installment structure is not authorised by the effective Commercial V2 policy'
        using errcode='23514';
    end if;
    if v_template_id is null then raise exception 'Installment policy does not resolve a usable schedule template' using errcode='23514'; end if;
    select t.* into strict v_template from public.sellertray_installment_schedule_templates t where t.id=v_template_id;
    if v_template.status<>'published' or v_template.effective_from>v_ordered_at
       or (v_template.effective_until is not null and v_template.effective_until<=v_ordered_at) then
      raise exception 'Installment schedule template is not effective for this commitment' using errcode='23514';
    end if;

    insert into public.sellertray_commercial_installment_obligations(
      tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id,
      obligation_scope,commercial_order_line_id,branch_id
    ) values(
      p_tenant_id,v_order_id,v_template.template_code,v_currency,1,p_actor_user_id,
      'branch_subscription',v_subscription_line_id,v_branch_id
    ) returning * into v_obligation;
    v_obligation_id:=v_obligation.id;

    select count(*)::integer into v_schedule_count
    from public.sellertray_installment_schedule_template_lines l where l.template_id=v_template_id;
    if v_schedule_count=0 then raise exception 'Installment schedule template has no allocation lines' using errcode='23514'; end if;
    v_allocated:=0;
    for v_template_line in
      select l.*,row_number() over(order by l.sequence_no) as row_no
      from public.sellertray_installment_schedule_template_lines l
      where l.template_id=v_template_id order by l.sequence_no
    loop
      if v_template_line.percentage is not null then
        if v_template_line.row_no=v_schedule_count then
          v_amount:=v_obligation.obligated_amount-v_allocated;
        else
          v_amount:=round((v_obligation.obligated_amount*v_template_line.percentage/100)::numeric,2);
        end if;
        insert into public.sellertray_commercial_installment_schedule(
          tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at,allocation_mode,fixed_amount_snapshot
        ) values(
          p_tenant_id,v_obligation_id,v_template_line.sequence_no,v_template_line.percentage,v_amount,
          case when v_template_line.due_offset_days is null then null else v_ordered_at+make_interval(days=>v_template_line.due_offset_days) end,
          'percentage',null
        );
      else
        v_amount:=v_template_line.fixed_amount;
        insert into public.sellertray_commercial_installment_schedule(
          tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at,allocation_mode,fixed_amount_snapshot
        ) values(
          p_tenant_id,v_obligation_id,v_template_line.sequence_no,null,v_amount,
          case when v_template_line.due_offset_days is null then null else v_ordered_at+make_interval(days=>v_template_line.due_offset_days) end,
          'fixed',v_template_line.fixed_amount
        );
      end if;
      v_allocated:=v_allocated+v_amount;
    end loop;
    if abs(v_allocated-v_obligation.obligated_amount)>=0.005 then
      raise exception 'Selected installment template does not reconcile to this Branch obligation amount' using errcode='23514';
    end if;

    insert into public.sellertray_installment_contract_snapshots(
      tenant_id,commercial_order_id,installment_obligation_id,policy_version_id,
      template_id,template_code,template_version,provisional_entitlement_months,
      qualifying_settlement_sequence,snapshotted_at
    ) values(
      p_tenant_id,v_order_id,v_obligation_id,nullif(v_policy->>'policyVersionId','')::uuid,
      v_template.id,v_template.template_code,v_template.version,v_template.provisional_entitlement_months,
      v_template.qualifying_settlement_sequence,v_ordered_at
    );

    insert into public.sellertray_branch_commercial_order_subjects(
      tenant_id,commercial_order_id,branch_id,branch_subscription_line_id,branch_setup_line_id,
      plan_profile_version_id,billing_cycle,installment_obligation_id,installment_template_id,
      installment_policy_version_id,setup_required,supersedes_branch_subscription_id
    ) values(
      p_tenant_id,v_order_id,v_branch_id,v_subscription_line_id,v_setup_line_id,
      v_plan_version_id,v_cycle,v_obligation_id,v_template.id,nullif(v_policy->>'policyVersionId','')::uuid,
      v_setup_required,v_supersedes
    );

    v_results:=v_results||jsonb_build_array(jsonb_build_object(
      'branchId',v_branch_id,'planProfileVersionId',v_plan_version_id,'billingCycle',v_cycle,
      'branchSubscriptionLineId',v_subscription_line_id,'branchSetupLineId',v_setup_line_id,
      'installmentObligationId',v_obligation_id,'installmentTemplateId',v_template.id,
      'installmentTemplateCode',v_template.template_code,'setupRequired',v_setup_required,
      'addonLines',v_addon_lines,
      'supersedesBranchSubscriptionId',v_supersedes
    ));
  end loop;

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(p_actor_user_id,p_tenant_id,'sellertray_create_c2_branch_commercial_order',jsonb_build_object(
    'commercialOrderId',v_order_id,'orderReference',v_reference,'currency',v_currency,
    'totalGrossAmount',v_total,'commandId',p_command_id,'actorKind',v_actor_kind,
    'branchSubjectCount',jsonb_array_length(v_results),
    'addonLineCount',(select count(*) from public.sellertray_commercial_order_price_snapshots l
      where l.tenant_id=p_tenant_id and l.commercial_order_id=v_order_id
        and l.line_type='branch_addon')
  ));

  -- Register only after every price line, Branch commitment, obligation,
  -- schedule and contract snapshot exists. The exact replay branch above
  -- deliberately does not register or reset historical processing.
  perform sellertray_private.register_agreement_processing_internal(p_tenant_id,v_order_id,null);

  return jsonb_build_object(
    'commercialOrderId',v_order_id,'orderReference',v_reference,'currency',v_currency,
    'totalGrossAmount',v_total,'subjects',v_results,'idempotentReplay',false
  );
end;
$function$;

-- Reconcile the two older first-purchase producers with the native producer.
-- The compatibility core and Admin implementation were historically directly
-- executable by service_role. Their only supported callers are the existing
-- SECURITY DEFINER wrappers, which enforce actor and Business serialization.
-- Keep invoker mode and the legacy preparation/replay semantics, but close
-- raw helper execution in this unapplied candidate. Put registration after
-- all snapshots, schedule lines and the audit fact, before fresh result only.
do $legacy_producers$
declare
 v_signature text;
 v_definition text;
 v_fresh_return constant text:=E'  return jsonb_build_object(\n    ''commercialOrderId'',v_order_id,\n    ''installmentObligationId'',v_obligation_id,';
 v_admin_guard constant text:='if v_role<>''admin'' then raise exception';
begin
 foreach v_signature in array array[
   'public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)',
   'public.create_sellertray_initial_installment_purchase_admin_impl(uuid,text,text,uuid[],text,text,text,uuid)'
 ] loop
   select pg_get_functiondef(p.oid) into strict v_definition from pg_catalog.pg_proc p
   where p.oid=pg_catalog.to_regprocedure(v_signature) and not p.prosecdef;
   if length(v_definition)-length(replace(v_definition,v_fresh_return,''))<>length(v_fresh_return)
     or strpos(v_definition,'''idempotentReplay'',true')=0
     or strpos(v_definition,'''idempotentReplay'',true')>=strpos(v_definition,v_fresh_return)
     or strpos(v_definition,'''sellertray_create_initial_installment_purchase''')=0
     or strpos(v_definition,'''sellertray_create_initial_installment_purchase''')>=strpos(v_definition,v_fresh_return)
     or strpos(v_definition,'register_agreement_processing_internal')<>0 then
     raise exception 'Unexpected legacy first-purchase producer baseline: %',v_signature;
   end if;
   if v_signature like '%_admin_impl(%' then
     if length(v_definition)-length(replace(v_definition,v_admin_guard,''))<>length(v_admin_guard) then
       raise exception 'Unexpected legacy Admin implementation role guard';
     end if;
     v_definition:=replace(v_definition,v_admin_guard,'if v_role is distinct from ''admin'' then raise exception');
   end if;
   execute replace(v_definition,v_fresh_return,
     E'  perform sellertray_private.register_agreement_processing_internal(p_tenant_id,v_order_id,v_obligation_id);\n\n'||v_fresh_return);
 end loop;
end
$legacy_producers$;
revoke all on function public.create_sellertray_initial_installment_purchase_core(uuid,text,text,uuid[],text,text,text,uuid)
 from public,anon,authenticated,service_role;
revoke all on function public.create_sellertray_initial_installment_purchase_admin_impl(uuid,text,text,uuid[],text,text,text,uuid)
 from public,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.create_sellertray_initial_installment_purchase_merchant(p_tenant_id uuid, p_plan_code text, p_currency text, p_branch_ids uuid[], p_structure_code text, p_command_id uuid, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_reference text;
  v_result jsonb;
  v_state jsonb;
  v_is_replay boolean := false;
begin
  if p_tenant_id is null or p_actor_user_id is null or p_command_id is null then
    raise exception 'Business, user and purchase command are required' using errcode='22023';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id;

  if v_role is distinct from 'owner' then
    raise exception 'Only the Business Owner can create the first SellerTray purchase' using errcode='42501';
  end if;

  perform 1 from public.tenants t where t.id=p_tenant_id for update;
  if not found then
    raise exception 'Business not found' using errcode='P0002';
  end if;

  v_reference:='ST-FIRST-'||upper(replace(p_command_id::text,'-',''));

  select exists(
    select 1
    from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id
      and o.order_reference=v_reference
  ) into v_is_replay;

  -- Preserve exact-command replay after the first call has advanced onboarding.
  -- New commands may create the first purchase only when shared onboarding
  -- authority says plan selection is the current Merchant Web action.
  if not v_is_replay then
    v_state:=public.get_sellertray_onboarding_state_core(p_tenant_id);
    if coalesce(v_state #>> '{nextAction,code}','') <> 'select_plan'
       or coalesce(v_state #>> '{nextAction,surface}','') <> 'merchant_web' then
      raise exception 'SellerTray first purchase is not the current onboarding action for this Business' using errcode='23514';
    end if;
  end if;

  v_result:=public.create_sellertray_initial_installment_purchase_core(
    p_tenant_id,
    btrim(coalesce(p_plan_code,'')),
    upper(btrim(coalesce(p_currency,''))),
    p_branch_ids,
    btrim(coalesce(p_structure_code,'')),
    v_reference,
    'Business Owner created the governed initial SellerTray purchase from SellerTray Billing.',
    p_actor_user_id
  );

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(
    p_actor_user_id,
    p_tenant_id,
    'sellertray_merchant_create_initial_installment_purchase',
    jsonb_build_object(
      'actorRole',v_role,
      'commandId',p_command_id,
      'commercialOrderId',v_result->>'commercialOrderId',
      'orderReference',v_result->>'orderReference',
      'idempotentReplay',coalesce((v_result->>'idempotentReplay')::boolean,false),
      'onboardingGuard',case when v_is_replay then 'exact_command_replay' else 'select_plan' end
    )
  );

  if not coalesce((v_result->>'idempotentReplay')::boolean,false) then
    -- The core registered the exact subject atomically on fresh creation.
    -- The Owner has already passed the existing onboarding authority.
    -- Managed preparation retains a retryable exception if the approved
    -- template is unavailable. Neither purchase replay nor a read retries it.
    perform public.ensure_sellertray_agreement_package_managed(
      p_tenant_id,(v_result->>'commercialOrderId')::uuid,
      (v_result->>'installmentObligationId')::uuid,p_actor_user_id);
  end if;

  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_sellertray_initial_installment_purchase_admin(p_tenant_id uuid, p_plan_code text, p_currency text, p_branch_ids uuid[], p_structure_code text, p_order_reference text, p_reason text, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_result jsonb;
begin
  select pa.role into v_role
  from public.platform_admins pa
  where pa.user_id=p_actor_user_id;

  if v_role is distinct from 'admin' then
    raise exception 'Platform admin role required for this action' using errcode='42501';
  end if;

  if p_tenant_id is null then
    raise exception 'Business not found' using errcode='P0002';
  end if;

  perform 1
  from public.tenants t
  where t.id=p_tenant_id
  for update;

  if not found then
    raise exception 'Business not found' using errcode='P0002';
  end if;

  v_result:=public.create_sellertray_initial_installment_purchase_admin_impl(
    p_tenant_id,
    p_plan_code,
    p_currency,
    p_branch_ids,
    p_structure_code,
    p_order_reference,
    p_reason,
    p_actor_user_id
  );
  if not coalesce((v_result->>'idempotentReplay')::boolean,false) then
    -- The implementation already registered the complete subject.
    -- Preserve the existing Admin entry authority, but no new legal
    -- instrument is issued until the Business accepts the required Master.
    perform public.ensure_sellertray_agreement_package_managed(
      p_tenant_id,(v_result->>'commercialOrderId')::uuid,
      (v_result->>'installmentObligationId')::uuid,p_actor_user_id);
  end if;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_agreement_package_center(p_tenant_id uuid, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_can_accept boolean:=false;
  v_master_id uuid;
  v_master jsonb:=null;
  v_master_accepted boolean:=false;
  v_forms jsonb:='[]'::jsonb;
  v_purchases jsonb:='[]'::jsonb;
begin
  -- The existing authenticated direct-read grant must bind the supplied
  -- actor to the actual JWT, just as the verified service gateway does.
  if (current_setting('role',true)='authenticated' or auth.role()='authenticated')
      and auth.uid() is distinct from p_actor_user_id then
    raise exception 'Agreement access requires the current authenticated user' using errcode='42501';
  end if;
  select tm.role
  into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id
    and tm.user_id=p_actor_user_id;

  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Agreement access requires a Business Owner or Manager' using errcode='42501';
  end if;

  v_can_accept:=public.sellertray_user_has_capability(
    p_tenant_id,
    p_actor_user_id,
    'can_accept_commercial_agreements'
  );
  v_master_id:=public.resolve_sellertray_master_agreement_version_id(now());

  if v_master_id is not null then
    select
      jsonb_build_object(
        'id',v.id,
        'versionCode',v.version_code,
        'title',v.title,
        'contentBody',v.content_body,
        'contentSha256',v.content_sha256,
        'effectiveFrom',v.effective_from,
        'acceptance',case when a.id is null then null else jsonb_build_object(
          'id',a.id,
          'acceptedAt',a.accepted_at,
          'acceptedLegalName',a.accepted_legal_name,
          'acceptedRole',a.accepted_role,
          'acceptedByCurrentUser',a.accepted_by_user_id=p_actor_user_id
        ) end
      ),
      a.id is not null
    into v_master,v_master_accepted
    from public.sellertray_master_agreement_versions v
    left join public.sellertray_master_agreement_acceptances a
      on a.tenant_id=p_tenant_id
      and a.agreement_version_id=v.id
    where v.id=v_master_id;
  end if;

  select coalesce(jsonb_agg(row_value order by is_current desc,issued_at desc,form_id),'[]'::jsonb)
  into v_forms
  from (
    select
      f.id form_id,
      f.issued_at,
      not exists (
        select 1
        from public.sellertray_commercial_order_forms r
        where r.tenant_id=f.tenant_id
          and r.supersedes_order_form_id=f.id
      ) is_current,
      jsonb_build_object(
        'id',f.id,
        'reference',f.order_form_reference,
        'title',t.title,
        'templateVersion',f.template_version_code,
        'renderedContent',f.rendered_content,
        'contentSha256',f.content_sha256,
        'commercialSnapshot',f.commercial_snapshot,
        'commercialSnapshotSha256',f.commercial_snapshot_sha256,
        'commercialOrderId',f.commercial_order_id,
        'installmentObligationId',f.installment_obligation_id,
        'requiredMasterAgreementVersionId',f.required_master_agreement_version_id,
        'requiredMasterAccepted',required_acceptance.id is not null,
        'supersedesOrderFormId',f.supersedes_order_form_id,
        'isCurrent',not exists (
          select 1
          from public.sellertray_commercial_order_forms r
          where r.tenant_id=f.tenant_id
            and r.supersedes_order_form_id=f.id
        ),
        'issuedAt',f.issued_at,
        'confirmation',case when c.id is null then null else jsonb_build_object(
          'id',c.id,
          'confirmedAt',c.confirmed_at,
          'confirmedLegalName',c.confirmed_legal_name,
          'confirmedRole',c.confirmed_role,
          'confirmedByCurrentUser',c.confirmed_by_user_id=p_actor_user_id,
          'packageFingerprint',c.package_fingerprint
        ) end
      ) row_value
    from public.sellertray_commercial_order_forms f
    join public.sellertray_commercial_agreement_template_versions t
      on t.id=f.order_form_template_version_id
    left join public.sellertray_master_agreement_acceptances required_acceptance
      on required_acceptance.tenant_id=f.tenant_id
     and required_acceptance.agreement_version_id=coalesce(
       f.required_master_agreement_version_id,v_master_id
     )
    left join public.sellertray_order_form_confirmations c
      on c.tenant_id=f.tenant_id
      and c.order_form_id=f.id
    where f.tenant_id=p_tenant_id
  ) projected;

  -- Native orders have exactly one subject. Legacy orders project each
  -- exact installment; historical non-installment orders retain order scope.
  -- Cancelled purchases retain document history but no longer block workflow.
  select coalesce(jsonb_agg(
    jsonb_build_object('commercialOrderId',o.id,'orderReference',o.order_reference,
      'installmentObligationId',subject.obligation_id)
    || (readiness.state-'agreementProcessingStatus')
    || jsonb_build_object('needsSupport',
      coalesce(readiness.state->>'agreementProcessingStatus'='manual_attention',false))
    order by o.ordered_at desc,o.id,subject.obligation_id),'[]'::jsonb)
    into v_purchases
  from public.sellertray_commercial_orders o
  cross join lateral (
    select io.id obligation_id
    from public.sellertray_commercial_installment_obligations io
    where io.tenant_id=o.tenant_id and io.commercial_order_id=o.id
      and o.order_kind is distinct from 'branch_commercial_v2'
    union all select null::uuid
    where o.order_kind='branch_commercial_v2'
      or not exists(select 1 from public.sellertray_commercial_installment_obligations io
        where io.tenant_id=o.tenant_id and io.commercial_order_id=o.id)
  ) subject
  cross join lateral (
    select sellertray_private.get_agreement_subject_readiness_internal(
      o.tenant_id,o.id,subject.obligation_id) state
  ) readiness
  where o.tenant_id=p_tenant_id
    and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=o.tenant_id and c.commercial_order_id=o.id);

  return jsonb_build_object(
    'tenantId',p_tenant_id,
    'actorRole',v_role,
    'canAccept',v_can_accept,
    'masterAgreement',v_master,
    'masterAcceptanceRequired',v_master_id is not null and not v_master_accepted,
    'orderForms',v_forms,
    'purchaseReadiness',v_purchases
  );
end;
$function$;
-- Preserve self-read compatibility, but remove unauthenticated execution.
revoke all on function public.get_sellertray_agreement_package_center(uuid,uuid) from public,anon;
grant execute on function public.get_sellertray_agreement_package_center(uuid,uuid) to authenticated,service_role;

-- Private, append-only next-renewal pricing treatment. This is not a
-- general price override, migration, or grandfathering authority. A price
-- change for an existing native term requires explicit scoped approval.
create table sellertray_private.branch_renewal_price_decisions(
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  predecessor_id uuid not null,
  revision integer not null check (revision>0),
  price_version_id uuid references public.sellertray_commercial_price_versions(id),
  plan_impact jsonb check(plan_impact is null or (price_version_id is not null and jsonb_typeof(plan_impact)='object')),
  reason text not null check(char_length(btrim(reason)) between 6 and 1000),
  actor_user_id uuid not null references auth.users(id),
  command_id uuid not null unique,
  recorded_at timestamptz not null default clock_timestamp(),
  unique(tenant_id,predecessor_id,revision),
  unique(tenant_id,id),
  foreign key(tenant_id,predecessor_id) references public.sellertray_branch_subscriptions(tenant_id,id)
);
alter table sellertray_private.branch_renewal_price_decisions enable row level security;
revoke all on sellertray_private.branch_renewal_price_decisions from public,anon,authenticated,service_role;
create trigger freeze_branch_renewal_price_decisions before update or delete on sellertray_private.branch_renewal_price_decisions
  for each row execute function public.prevent_sellertray_commercial_history_mutation();

create table sellertray_private.branch_renewal_price_receipts(
  tenant_id uuid not null,
  commercial_order_id uuid primary key,
  decision_id uuid not null,
  withdrawn_plan_replacement boolean not null default false,
  recorded_at timestamptz not null default clock_timestamp(),
  foreign key(tenant_id,commercial_order_id) references public.sellertray_commercial_orders(tenant_id,id),
  foreign key(tenant_id,decision_id) references sellertray_private.branch_renewal_price_decisions(tenant_id,id)
);
alter table sellertray_private.branch_renewal_price_receipts enable row level security;
revoke all on sellertray_private.branch_renewal_price_receipts from public,anon,authenticated,service_role;
create trigger freeze_branch_renewal_price_receipts before update or delete on sellertray_private.branch_renewal_price_receipts
  for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Grandfathering is a specific next-renewal decision on the predecessor's
-- exact immutable price. It does not publish a general merchant price override.
-- An explicitly paused/deactivated/voided price, retired Plan Profile, or
-- different effective tax authority requires separate review.
create function sellertray_private.branch_grandfather_price_eligible_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_price_id uuid,p_as_of timestamptz
) returns boolean language sql stable set search_path='' as $grandfather$
 select exists(
  select 1 from public.sellertray_branch_subscriptions s
  join public.sellertray_commercial_order_price_snapshots l
    on l.tenant_id=s.tenant_id and l.commercial_order_id=s.commercial_order_id
    and l.id=s.commercial_order_line_id and l.branch_id=s.branch_id and l.line_type='branch_subscription'
  join public.sellertray_commercial_price_versions old on old.id=l.source_price_version_id
  join public.sellertray_plan_profile_versions v on v.id=s.plan_profile_version_id
  join public.sellertray_plan_profiles plan on plan.id=v.plan_profile_id
  join public.sellertray_commercial_price_versions cur on cur.id=
    public.resolve_sellertray_commercial_v2_price_version(s.tenant_id,'subscription',
      s.plan_profile_version_id,null,s.billing_cycle,l.currency,p_as_of)
  where s.tenant_id=p_tenant_id and s.id=p_predecessor_id and s.provenance_kind='commercial_order'
    and s.lifecycle_status='active' and s.fully_settled_at is not null
    and old.id=p_price_id and old.id<>cur.id and old.status='published'
    and old.price_kind='subscription' and old.plan_profile_version_id=s.plan_profile_version_id
    and old.billing_cycle=s.billing_cycle and old.currency=l.currency
    and (old.price_scope='standard' or (old.price_scope='merchant_override' and old.tenant_id=s.tenant_id))
    and old.effective_from<=p_as_of
    and public.sellertray_commercial_price_version_state(old.id,p_as_of)='active'
    and old.commercial_tax_profile_version_id is not distinct from cur.commercial_tax_profile_version_id
    and old.tax_rate_percent is not distinct from cur.tax_rate_percent
    and plan.status='active' and v.status='published' and v.effective_from<=p_as_of
    and (v.effective_until is null or v.effective_until>p_as_of)
    and s.billing_cycle=any(v.allowed_billing_cycles)
 );
$grandfather$;
revoke all on function sellertray_private.branch_grandfather_price_eligible_internal(uuid,uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;

-- Private, immutable reservation for one staged merchant command, created
-- under the same Business and canonical order-command locks. It binds the
-- historical-price exception to exactly one Branch/decision/actor.
create table sellertray_private.branch_grandfather_commands(
 tenant_id uuid not null,
 command_id uuid not null,
 branch_id uuid not null,
 predecessor_id uuid not null,
 decision_id uuid not null,
 actor_user_id uuid not null references auth.users(id),
 primary key(tenant_id,command_id),
 foreign key(tenant_id,predecessor_id) references public.sellertray_branch_subscriptions(tenant_id,id),
 foreign key(tenant_id,decision_id) references sellertray_private.branch_renewal_price_decisions(tenant_id,id)
);
alter table sellertray_private.branch_grandfather_commands enable row level security;
revoke all on sellertray_private.branch_grandfather_commands from public,anon,authenticated,service_role;
create trigger freeze_branch_grandfather_commands before update or delete on sellertray_private.branch_grandfather_commands
 for each row execute function public.prevent_sellertray_commercial_history_mutation();

create function sellertray_private.resolve_branch_grandfather_command_internal(
 p_tenant_id uuid,p_command_id uuid,p_branch_id uuid,p_actor_user_id uuid,
 p_plan_version_id uuid,p_cycle text,p_currency text,p_as_of timestamptz
) returns uuid language sql stable set search_path='' as $grandfather_command$
 select d.price_version_id from sellertray_private.branch_grandfather_commands g
 join sellertray_private.branch_renewal_price_decisions d
  on d.tenant_id=g.tenant_id and d.id=g.decision_id and d.predecessor_id=g.predecessor_id
 join public.sellertray_branch_subscriptions s
  on s.tenant_id=g.tenant_id and s.id=g.predecessor_id and s.branch_id=g.branch_id
 join public.sellertray_commercial_price_versions p on p.id=d.price_version_id
 where g.tenant_id=p_tenant_id and g.command_id=p_command_id
   and g.branch_id=p_branch_id and g.actor_user_id=p_actor_user_id
   and p.plan_profile_version_id=p_plan_version_id and p.billing_cycle=p_cycle and p.currency=p_currency
   and d.revision=(select max(last.revision) from sellertray_private.branch_renewal_price_decisions last
      where last.tenant_id=g.tenant_id and last.predecessor_id=g.predecessor_id)
   and sellertray_private.branch_grandfather_price_eligible_internal(g.tenant_id,g.predecessor_id,d.price_version_id,p_as_of);
$grandfather_command$;
revoke all on function sellertray_private.resolve_branch_grandfather_command_internal(uuid,uuid,uuid,uuid,uuid,text,text,timestamptz)
 from public,anon,authenticated,service_role;

-- Compare immutable plan grants, not current authorization or usage.
-- Usage meters are not connected in the C2 resolver. Never infer that a
-- restrictive change is safe from missing usage; stage nonrestrictive changes.
create function sellertray_private.branch_plan_impact_internal(p_prior_plan uuid,p_target_plan uuid)
returns jsonb language sql stable set search_path='' as $plan_impact$
 with feature_loss as (
   select c.code,c.display_name from public.sellertray_plan_profile_feature_grants g
   join public.sellertray_feature_catalogue c on c.code=g.feature_code
   where g.plan_profile_version_id=p_prior_plan and g.enabled
     and not exists(select 1 from public.sellertray_plan_profile_feature_grants n
       where n.plan_profile_version_id=p_target_plan and n.feature_code=g.feature_code and n.enabled)
 ), capability_loss as (
   select c.code,c.display_name from public.sellertray_plan_profile_capability_grants g
   join public.sellertray_capability_catalogue c on c.code=g.capability_code
   where g.plan_profile_version_id=p_prior_plan and g.enabled
     and not exists(select 1 from public.sellertray_plan_profile_capability_grants n
       where n.plan_profile_version_id=p_target_plan and n.capability_code=g.capability_code and n.enabled)
 ), limit_changes as (
   select c.code,c.display_name,o.limit_value old_value,o.is_unlimited old_unlimited,
     n.limit_value new_value,n.is_unlimited new_unlimited,
     o.enforcement_mode old_mode,n.enforcement_mode new_mode,
     n.limit_code is null as missing_target,
     case when n.limit_code is null then true
       when n.is_unlimited then false when o.is_unlimited then true
       when n.limit_value<o.limit_value then true
       when n.enforcement_mode='hard' and o.enforcement_mode<>'hard' then true
       when n.enforcement_mode='soft' and o.enforcement_mode='informational' then true else false end restrictive
   from public.sellertray_plan_profile_limit_values o
   join public.sellertray_limit_definitions c on c.code=o.limit_code
   left join public.sellertray_plan_profile_limit_values n on n.plan_profile_version_id=p_target_plan and n.limit_code=o.limit_code
   where o.plan_profile_version_id=p_prior_plan
     and (n.limit_value is distinct from o.limit_value or n.is_unlimited is distinct from o.is_unlimited
       or n.enforcement_mode is distinct from o.enforcement_mode)
   union all
   select c.code,c.display_name,null::numeric,null::boolean,n.limit_value,n.is_unlimited,null::text,
     n.enforcement_mode,false,not n.is_unlimited
   from public.sellertray_plan_profile_limit_values n
   join public.sellertray_limit_definitions c on c.code=n.limit_code
   where n.plan_profile_version_id=p_target_plan and not exists(select 1 from public.sellertray_plan_profile_limit_values o
     where o.plan_profile_version_id=p_prior_plan and o.limit_code=n.limit_code)
 )
 select jsonb_build_object('priorPlanVersionId',p_prior_plan,'targetPlanVersionId',p_target_plan,
   'removedFeatures',coalesce((select jsonb_agg(display_name order by code) from feature_loss),'[]'::jsonb),
   'removedCapabilities',coalesce((select jsonb_agg(display_name order by code) from capability_loss),'[]'::jsonb),
   'limitChanges',coalesce((select jsonb_agg(jsonb_build_object('name',display_name,
     'priorLimit',old_value,'priorUnlimited',old_unlimited,'targetLimit',new_value,'targetUnlimited',new_unlimited,
     'priorEnforcement',old_mode,'targetEnforcement',new_mode,'targetMissing',missing_target,
     'restrictive',restrictive) order by code) from limit_changes),'[]'::jsonb),
   'usageVerified',false,'restrictive',exists(select 1 from feature_loss) or exists(select 1 from capability_loss)
     or exists(select 1 from limit_changes where restrictive));
$plan_impact$;
revoke all on function sellertray_private.branch_plan_impact_internal(uuid,uuid)
 from public,anon,authenticated,service_role;

-- Base-plan comparison cannot establish that scoped effective entitlements
-- are nonrestrictive when add-ons or merchant overrides are involved.
-- Include future override records and assignments, not just current grants.
-- Keep a paid commitment immutable if new evidence requires settlement review.
create function sellertray_private.branch_plan_scope_review_required_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_target_plan uuid,p_since timestamptz
) returns boolean language sql stable set search_path='' as $scope_review$
 select not exists(select 1 from public.sellertray_branch_subscriptions s
   where s.tenant_id=p_tenant_id and s.id=p_predecessor_id)
 or exists(select 1 from public.sellertray_branch_subscriptions s
   join public.sellertray_commercial_entitlement_override_versions o on o.tenant_id=s.tenant_id
     and o.plan_profile_version_id in (s.plan_profile_version_id,p_target_plan)
   where s.tenant_id=p_tenant_id and s.id=p_predecessor_id
     and (o.effective_until is null or o.effective_until>least(p_since,s.entitlement_period_end-interval '1 microsecond')))
 or exists(select 1 from public.sellertray_branch_subscription_addons a
   join public.sellertray_branch_subscriptions s on s.tenant_id=a.tenant_id and s.id=a.branch_subscription_id
   where a.tenant_id=p_tenant_id and a.branch_subscription_id=p_predecessor_id
     and a.entitlement_until>least(p_since,s.entitlement_period_end-interval '1 microsecond'));
$scope_review$;
revoke all on function sellertray_private.branch_plan_scope_review_required_internal(uuid,uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;

create function sellertray_private.branch_scoped_plan_impact_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_target_plan uuid
) returns jsonb language sql stable set search_path='' as $scoped_impact$
 select impact||jsonb_build_object('effectiveEntitlementReviewRequired',scope_review,
   'restrictive',coalesce((impact->>'restrictive')::boolean,true) or scope_review)
 from public.sellertray_branch_subscriptions s
 cross join lateral (select sellertray_private.branch_plan_impact_internal(s.plan_profile_version_id,p_target_plan) impact,
   sellertray_private.branch_plan_scope_review_required_internal(p_tenant_id,p_predecessor_id,p_target_plan,clock_timestamp()) scope_review) q
 where s.tenant_id=p_tenant_id and s.id=p_predecessor_id;
$scoped_impact$;
revoke all on function sellertray_private.branch_scoped_plan_impact_internal(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- NULL price withdraws future approval. Plan migration requires separately
-- reviewed exact impact and both pricing and plan management authority.
create function sellertray_private.record_branch_renewal_treatment_internal(
  p_tenant_id uuid,p_predecessor_id uuid,p_price_version_id uuid,p_reason text,p_command_id uuid,p_reviewed_impact jsonb
) returns uuid language plpgsql security invoker set search_path='' as $decision$
declare
  v_actor uuid:=auth.uid();
  v_claims jsonb:=auth.jwt();
  v_reason text:=btrim(coalesce(p_reason,''));
  v_prior public.sellertray_branch_subscriptions%rowtype;
  v_currency text;
  v_target public.sellertray_commercial_price_versions%rowtype;
  v_impact jsonb;
  v_existing sellertray_private.branch_renewal_price_decisions%rowtype;
  v_revision integer;
  v_id uuid;
  v_recovery boolean:=false;
  v_withdrawn boolean:=false;
begin
  if v_actor is null or v_claims->>'sub' is distinct from v_actor::text
    or v_claims->>'role' is distinct from 'authenticated'
    or v_claims->>'aal' is distinct from 'aal2'
    or not exists(select 1 from public.platform_admins a where a.user_id=v_actor and a.role='admin')
    or not coalesce(public.platform_admin_has_capability(v_actor,'admin.pricing.manage',p_tenant_id,now()),false) then
    raise exception 'Verified scoped administrator pricing authority is required' using errcode='42501';
  end if;
  if p_tenant_id is null or p_predecessor_id is null or p_command_id is null
    or char_length(v_reason) not between 6 and 1000 then
    raise exception 'Business, predecessor, reason and command are required' using errcode='22023';
  end if;
  perform 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null for update;
  if not found then raise exception 'Business not found' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-renewal-price-decision|'||p_command_id::text,0));
  select d.* into v_existing from sellertray_private.branch_renewal_price_decisions d
    where d.command_id=p_command_id;
  if found then
    if v_existing.tenant_id=p_tenant_id and v_existing.predecessor_id=p_predecessor_id
      and v_existing.price_version_id is not distinct from p_price_version_id
      and v_existing.reason=v_reason and v_existing.actor_user_id=v_actor
      and v_existing.plan_impact is not distinct from p_reviewed_impact then
      return v_existing.id;
    end if;
    raise exception 'Renewal price decision command is already used for different facts' using errcode='23505';
  end if;
  select s.* into v_prior from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.id=p_predecessor_id for share;
  if not found or v_prior.provenance_kind is distinct from 'commercial_order'
    or v_prior.fully_settled_at is null or v_prior.entitlement_period_start is null
    or v_prior.entitlement_period_start>clock_timestamp() or v_prior.entitlement_period_end is null then
    raise exception 'Renewal price decision requires an active fully settled native subscription' using errcode='23514';
  end if;
  v_recovery:=v_prior.entitlement_period_end<=clock_timestamp();
  if (not v_recovery and v_prior.lifecycle_status is distinct from 'active')
    or (v_recovery and not sellertray_private.branch_expired_recovery_eligible_internal(
      p_tenant_id,p_predecessor_id,clock_timestamp())) then
    raise exception 'Renewal price decision requires an active fully settled native subscription' using errcode='23514';
  end if;
  select l.currency into strict v_currency from public.sellertray_commercial_order_price_snapshots l
    where l.tenant_id=p_tenant_id and l.commercial_order_id=v_prior.commercial_order_id
      and l.id=v_prior.commercial_order_line_id and l.branch_id=v_prior.branch_id and l.line_type='branch_subscription';
  v_withdrawn:=sellertray_private.branch_plan_withdrawn_internal(v_prior.plan_profile_version_id,now());
  if v_recovery and p_reviewed_impact is not null and not v_withdrawn then
    raise exception 'Expired plan migration requires explicit withdrawn-plan replacement review' using errcode='23514';
  end if;
  if p_reviewed_impact is null and p_price_version_id is not null and v_withdrawn then
    raise exception 'A withdrawn Plan Profile requires a reviewed replacement, not a new same-plan price' using errcode='23514';
  end if;
  if v_recovery and p_reviewed_impact is null and p_price_version_id is not null
    and p_price_version_id is distinct from public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'subscription',v_prior.plan_profile_version_id,null,v_prior.billing_cycle,v_currency,now()) then
    raise exception 'Expired subscription price review requires the current governed same-plan price' using errcode='23514';
  end if;
  if p_reviewed_impact is not null then
    if not coalesce(public.platform_admin_has_capability(v_actor,'admin.plans.manage',p_tenant_id,now()),false) then
      raise exception 'Verified scoped plan management authority is required' using errcode='42501';
    end if;
    select p.* into v_target from public.sellertray_commercial_price_versions p where p.id=p_price_version_id;
    if not found or v_target.plan_profile_version_id is null
      or v_target.plan_profile_version_id=v_prior.plan_profile_version_id
      or v_target.billing_cycle is distinct from v_prior.billing_cycle or v_target.currency is distinct from v_currency
      or v_target.id is distinct from public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'subscription',v_target.plan_profile_version_id,null,v_prior.billing_cycle,v_currency,now())
      or not exists(select 1 from public.sellertray_plan_profile_versions v
        join public.sellertray_plan_profiles p on p.id=v.plan_profile_id
        where v.id=v_target.plan_profile_version_id and v.status='published' and p.status='active'
          and v.effective_from<=now() and (v.effective_until is null or v.effective_until>now())
          and v_prior.billing_cycle=any(v.allowed_billing_cycles)) then
      raise exception 'Plan migration requires a current published target for the same cycle and currency' using errcode='23514';
    end if;
    v_impact:=sellertray_private.branch_scoped_plan_impact_internal(p_tenant_id,p_predecessor_id,v_target.plan_profile_version_id);
    if v_impact is distinct from p_reviewed_impact then
      raise exception 'Plan impact has changed; review the exact target again' using errcode='23514';
    end if;
    if (v_impact->>'restrictive')::boolean is distinct from false then
      raise exception 'Restrictive plan migration requires verified usage and enforcement review' using errcode='23514';
    end if;
  elsif p_price_version_id is not null and p_price_version_id is distinct from
    public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'subscription',
      v_prior.plan_profile_version_id,null,v_prior.billing_cycle,v_currency,now())
    and not sellertray_private.branch_grandfather_price_eligible_internal(p_tenant_id,p_predecessor_id,p_price_version_id,now()) then
    raise exception 'Renewal price decision requires a governed current or eligible grandfathered same-plan price' using errcode='23514';
  end if;
  select coalesce(max(d.revision),0)+1 into v_revision from sellertray_private.branch_renewal_price_decisions d
    where d.tenant_id=p_tenant_id and d.predecessor_id=p_predecessor_id;
  if p_price_version_id is null and v_revision=1 then
    raise exception 'No renewal price decision exists to withdraw' using errcode='23514';
  end if;
  insert into sellertray_private.branch_renewal_price_decisions(
    tenant_id,predecessor_id,revision,price_version_id,plan_impact,reason,actor_user_id,command_id)
  values(p_tenant_id,p_predecessor_id,v_revision,p_price_version_id,v_impact,v_reason,v_actor,p_command_id)
  returning id into v_id;
  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(v_actor,p_tenant_id,'sellertray_record_branch_renewal_price_decision',jsonb_build_object(
    'decisionId',v_id,'predecessorId',p_predecessor_id,'branchId',v_prior.branch_id,
    'priceVersionId',p_price_version_id,'planImpact',v_impact,'revision',v_revision,'reason',v_reason,'commandId',p_command_id));
  return v_id;
end;
$decision$;
revoke all on function sellertray_private.record_branch_renewal_treatment_internal(uuid,uuid,uuid,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
create function sellertray_private.record_branch_renewal_price_decision_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_price_version_id uuid,p_reason text,p_command_id uuid
) returns uuid language sql set search_path='' as $price_decision$
 select sellertray_private.record_branch_renewal_treatment_internal(
   p_tenant_id,p_predecessor_id,p_price_version_id,p_reason,p_command_id,null::jsonb);
$price_decision$;
revoke all on function sellertray_private.record_branch_renewal_price_decision_internal(uuid,uuid,uuid,text,uuid)
  from public,anon,authenticated,service_role;

create function sellertray_private.record_branch_plan_migration_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_price_version_id uuid,p_reason text,p_command_id uuid,p_reviewed_impact jsonb
) returns uuid language plpgsql set search_path='' as $migration_decision$
begin
 if jsonb_typeof(p_reviewed_impact) is distinct from 'object' then
   raise exception 'Reviewed plan impact is required' using errcode='22023';
 end if;
 return sellertray_private.record_branch_renewal_treatment_internal(
   p_tenant_id,p_predecessor_id,p_price_version_id,p_reason,p_command_id,p_reviewed_impact);
end;
$migration_decision$;
revoke all on function sellertray_private.record_branch_plan_migration_internal(uuid,uuid,uuid,text,uuid,jsonb)
 from public,anon,authenticated,service_role;

create or replace function public.snapshot_sellertray_commercial_order_price()
returns trigger
language plpgsql
set search_path=''
as $function$
declare
  v_order public.sellertray_commercial_orders%rowtype;
  v_price public.sellertray_commercial_price_versions%rowtype;
  v_plan_name text;
  v_resolved_price_id uuid;
begin
  select o.* into strict v_order
  from public.sellertray_commercial_orders o
  where o.id=new.commercial_order_id and o.tenant_id=new.tenant_id;

  select p.* into strict v_price
  from public.sellertray_commercial_price_versions p
  where p.id=new.source_price_version_id;

  if v_price.currency<>v_order.currency then
    raise exception 'Commercial order and price version currency must match' using errcode='23514';
  end if;
  if v_price.price_scope='merchant_override' and v_price.tenant_id<>new.tenant_id then
    raise exception 'Merchant-scoped commercial price belongs to a different Business' using errcode='42501';
  end if;

  if v_price.plan_code is not null or v_price.charge_type_code is null then
    v_resolved_price_id:=public.resolve_sellertray_commercial_price_version_for_tenant(
      new.tenant_id,v_price.price_kind,v_price.plan_code,v_price.billing_cycle,v_price.currency,v_order.ordered_at
    );
  else
    v_resolved_price_id:=public.resolve_sellertray_commercial_v2_price_version(
      new.tenant_id,v_price.price_kind,v_price.plan_profile_version_id,v_price.addon_version_id,
      v_price.billing_cycle,v_price.currency,v_order.ordered_at
    );
  end if;

  if new.line_type='branch_subscription' and v_order.order_kind='branch_commercial_v2'
    and v_resolved_price_id is distinct from v_price.id then
    v_resolved_price_id:=coalesce(
      sellertray_private.resolve_branch_grandfather_command_internal(new.tenant_id,v_order.creation_command_id,
        new.branch_id,v_order.created_by_user_id,v_price.plan_profile_version_id,
        v_price.billing_cycle,v_price.currency,v_order.ordered_at),v_resolved_price_id);
  end if;
  if v_resolved_price_id is null or v_resolved_price_id<>v_price.id then
    raise exception 'Commercial order must snapshot the governed Business price version effective at the order time' using errcode='23514';
  end if;

  if new.line_type='subscription' then
    if v_price.price_kind<>'subscription' or v_price.plan_code is null then
      raise exception 'Legacy subscription order line requires a legacy subscription price version' using errcode='23514';
    end if;
    select p.name into strict v_plan_name from public.subscription_plans p where p.code=v_price.plan_code;
    new.plan_code:=v_price.plan_code;
    new.addon_version_id:=null;
    new.plan_profile_version_id:=null;
    new.billing_cycle:=v_price.billing_cycle;
    new.branch_id:=null;
    new.quantity:=1;
    if nullif(btrim(new.description_snapshot),'') is null then new.description_snapshot:=v_plan_name; end if;
  elsif new.line_type='branch_subscription' then
    if v_price.price_kind<>'subscription'
       or v_price.plan_code is not null
       or v_price.plan_profile_version_id is null
       or v_price.charge_type_code<>'branch_subscription' then
      raise exception 'Branch subscription order line requires a Commercial V2 Branch subscription price version' using errcode='23514';
    end if;
    if new.branch_id is null then
      raise exception 'Branch subscription order line requires a Branch' using errcode='23514';
    end if;
    select v.display_name into strict v_plan_name
    from public.sellertray_plan_profile_versions v
    where v.id=v_price.plan_profile_version_id;
    new.plan_code:=null;
    new.addon_version_id:=null;
    new.plan_profile_version_id:=v_price.plan_profile_version_id;
    new.billing_cycle:=v_price.billing_cycle;
    new.quantity:=1;
    if nullif(btrim(new.description_snapshot),'') is null then new.description_snapshot:=v_plan_name; end if;
  elsif new.line_type='branch_addon' then
    if v_price.price_kind<>'addon' or v_price.plan_code is not null
       or v_price.plan_profile_version_id is not null
       or v_price.addon_version_id is null or v_price.charge_type_code<>'addon' then
      raise exception 'Branch add-on requires governed add-on price identity' using errcode='23514';
    end if;
    if new.branch_id is null then
      raise exception 'Branch add-on requires a Branch' using errcode='23514';
    end if;
    select av.display_name into v_plan_name
    from public.sellertray_addon_versions av
    join public.sellertray_addon_definitions ad on ad.id=av.addon_definition_id
    where av.id=v_price.addon_version_id and av.status='published'
      and ad.status='active' and av.effective_from<=v_order.ordered_at
      and (av.effective_until is null or av.effective_until>v_order.ordered_at)
      and v_price.billing_cycle=any(av.allowed_billing_cycles);
    if not found then
      raise exception 'Selected add-on must be published, effective and active'
        using errcode='23514';
    end if;
    new.plan_code:=null;
    new.plan_profile_version_id:=null;
    new.addon_version_id:=v_price.addon_version_id;
    new.billing_cycle:=v_price.billing_cycle;
    new.quantity:=1;
    if nullif(btrim(new.description_snapshot),'') is null then
      new.description_snapshot:=v_plan_name;
    end if;
  elsif new.line_type='branch_setup' then
    if v_price.price_kind<>'branch_setup' then
      raise exception 'Branch setup order line requires a branch setup price version' using errcode='23514';
    end if;
    if new.branch_id is null then raise exception 'Branch setup order line requires a Branch' using errcode='23514'; end if;
    new.plan_code:=null;
    new.plan_profile_version_id:=null;
    new.addon_version_id:=null;
    new.billing_cycle:=null;
    new.quantity:=1;
  else
    raise exception 'Unsupported SellerTray commercial order line type' using errcode='23514';
  end if;

  new.charge_type_code:=v_price.charge_type_code;
  new.commercial_tax_profile_version_id:=v_price.commercial_tax_profile_version_id;
  new.price_scope_snapshot:=v_price.price_scope;
  new.currency:=v_price.currency;
  new.unit_gross_amount:=v_price.gross_amount;
  new.gross_amount:=round((new.quantity*v_price.gross_amount)::numeric,2);
  if v_price.net_amount is null then
    new.net_amount:=null;
    new.tax_rate_percent:=null;
    new.tax_amount:=null;
  else
    new.net_amount:=round((new.quantity*v_price.net_amount)::numeric,2);
    new.tax_rate_percent:=v_price.tax_rate_percent;
    new.tax_amount:=new.gross_amount-new.net_amount;
  end if;
  new.snapshotted_at:=now();
  return new;
end;
$function$;

-- At settlement, a changed Plan Profile needs the exact committed decision
-- receipt. No mid-cycle activation; the existing due worker retains the
-- predecessor's anniversary and all payment/setup/agreement prerequisites.
create function sellertray_private.branch_plan_migration_receipt_valid_internal(
 p_tenant_id uuid,p_order_id uuid,p_predecessor_id uuid,p_branch_id uuid,p_target_plan uuid
) returns boolean language sql stable set search_path='' as $migration_receipt$
 select exists(select 1 from sellertray_private.branch_renewal_price_receipts r
   join sellertray_private.branch_renewal_price_decisions d on d.tenant_id=r.tenant_id and d.id=r.decision_id
   join public.sellertray_branch_subscriptions prior on prior.tenant_id=d.tenant_id and prior.id=d.predecessor_id
   join public.sellertray_commercial_order_price_snapshots l on l.tenant_id=r.tenant_id
     and l.commercial_order_id=r.commercial_order_id and l.branch_id=prior.branch_id and l.line_type='branch_subscription'
   where r.tenant_id=p_tenant_id and r.commercial_order_id=p_order_id and d.predecessor_id=p_predecessor_id
     and prior.branch_id=p_branch_id and l.plan_profile_version_id=p_target_plan and l.source_price_version_id=d.price_version_id
     and d.plan_impact->>'priorPlanVersionId'=prior.plan_profile_version_id::text
     and d.plan_impact->>'targetPlanVersionId'=p_target_plan::text
     and d.plan_impact->>'restrictive'='false');
$migration_receipt$;
revoke all on function sellertray_private.branch_plan_migration_receipt_valid_internal(uuid,uuid,uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

do $patch_plan_boundary$
declare
 body text:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
 anchor text:='     if prior.entitlement_period_end>checked_at and prior.lifecycle_status=''active''';
 same_plan text:='and prior.plan_profile_version_id=term.plan_profile_version_id and prior.billing_cycle=term.billing_cycle then';
begin
 if strpos(body,anchor)=0 or strpos(body,same_plan)=0 then
   raise exception 'Unexpected renewal settlement authority';
 end if;
 body:=replace(body,anchor,'     if prior.plan_profile_version_id is distinct from term.plan_profile_version_id then
       if not sellertray_private.branch_plan_migration_receipt_valid_internal(p_tenant_id,term.commercial_order_id,
         prior.id,term.branch_id,term.plan_profile_version_id) or target<>''active''
         or sellertray_private.branch_plan_scope_review_required_internal(p_tenant_id,prior.id,
           term.plan_profile_version_id,term.committed_at)
         or (queued_at is null and (prior.lifecycle_status<>''active'' or prior.entitlement_period_end<=checked_at)
           and not coalesce(prior.entitlement_period_end<=checked_at
             and sellertray_private.branch_expired_recovery_commitment_valid_internal(p_tenant_id,prior.id,term.id),false)) then
         return summary||jsonb_build_object(''outcome'',''renewal_review'');
       end if;
     end if;
'||anchor);
 execute replace(body,same_plan,'and prior.billing_cycle=term.billing_cycle and (prior.plan_profile_version_id=term.plan_profile_version_id
         or sellertray_private.branch_plan_migration_receipt_valid_internal(p_tenant_id,term.commercial_order_id,
           prior.id,term.branch_id,term.plan_profile_version_id)) then');
end;
$patch_plan_boundary$;

-- Recurring paid add-on lines are materialized only after the canonical
-- agreement, payment, setup and term transition succeed. Never reinterpret
-- one-time purchases as recurring entitlements. The caller acquires the
-- deterministic add-on command locks before the Branch lifecycle lock.
create function sellertray_private.materialize_paid_recurring_addons_internal(
 p_tenant_id uuid,p_term_id uuid,p_from timestamptz
) returns void language plpgsql set search_path='' as $paid_addons$
declare
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_line record;
begin
 select s.* into strict v_term from public.sellertray_branch_subscriptions s
 where s.tenant_id=p_tenant_id and s.id=p_term_id
   and s.provenance_kind='commercial_order' and s.lifecycle_status='active'
   and s.fully_settled_at is not null;
 if p_from is null or p_from<v_term.entitlement_period_start or p_from>=v_term.entitlement_period_end then
   raise exception 'Recurring add-on release requires an eligible paid term window' using errcode='23514';
 end if;
 for v_line in select l.* from public.sellertray_commercial_order_price_snapshots l
   where l.tenant_id=p_tenant_id and l.commercial_order_id=v_term.commercial_order_id
     and l.branch_id=v_term.branch_id and l.line_type='branch_addon'
     and l.billing_cycle=v_term.billing_cycle order by l.id
 loop
   perform public.register_sellertray_branch_subscription_addon(p_tenant_id,v_term.id,
     v_line.addon_version_id,v_line.billing_cycle,p_from,v_term.entitlement_period_end,
     v_term.commercial_order_id,v_line.id,md5('sellertray-paid-addon|'||v_term.id::text||'|'||v_line.id::text)::uuid,
     null,jsonb_build_object('source','paid_branch_settlement','orderLineId',v_line.id));
 end loop;
end;
$paid_addons$;
revoke all on function sellertray_private.materialize_paid_recurring_addons_internal(uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;

do $patch_paid_addons$
declare
 body text:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
 branch_lock text:=' perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(''sellertray-branch-subscription|''||p_tenant_id::text||''|''||term.branch_id::text,0));';
 restore_guard text:=' perform set_config(''sellertray.branch_subscription_mutation'',coalesce(previous_guard,''''),true);';
begin
 if length(body)-length(replace(body,branch_lock,''))<>length(branch_lock)
   or length(body)-length(replace(body,restore_guard,''))<>length(restore_guard) then
   raise exception 'Unexpected paid Branch add-on activation authority';
 end if;
 body:=replace(body,branch_lock,' if target=''active'' then
   perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
     ''sellertray-branch-addon-command|''||md5(''sellertray-paid-addon|''||term.id::text||''|''||l.id::text)::uuid::text,0))
   from public.sellertray_commercial_order_price_snapshots l
   where l.tenant_id=p_tenant_id and l.commercial_order_id=term.commercial_order_id
     and l.branch_id=term.branch_id and l.line_type=''branch_addon'' and l.billing_cycle=term.billing_cycle
   order by l.id;
 end if;
'||branch_lock);
 execute replace(body,restore_guard,' if target=''active'' and exists(select 1 from public.sellertray_commercial_order_price_snapshots l
   where l.tenant_id=p_tenant_id and l.commercial_order_id=term.commercial_order_id
     and l.branch_id=term.branch_id and l.line_type=''branch_addon'' and l.billing_cycle=term.billing_cycle) then
   perform sellertray_private.materialize_paid_recurring_addons_internal(p_tenant_id,term.id,
     case when term.lifecycle_status=''pending'' then first_at else checked_at end);
 end if;
'||restore_guard);
end;
$patch_paid_addons$;

-- A fresh paid term may follow a naturally expired paid native term. Neither
-- elapsed provisional access nor elapsed security suspension is a renewal
-- entitlement. The effective event history, not a raw lifecycle label, decides.
-- The optional successor is only the exact pending term being reconciled.
create function sellertray_private.branch_expired_recovery_eligible_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_as_of timestamptz,p_successor_id uuid default null
) returns boolean language sql stable set search_path='' as $expired_recovery$
 select exists(
   select 1 from public.sellertray_branch_subscriptions s
   join public.tenants t on t.id=s.tenant_id and t.retired_at is null
   join public.branches b on b.tenant_id=s.tenant_id and b.id=s.branch_id and b.is_active
   where s.tenant_id=p_tenant_id and s.id=p_predecessor_id
     and s.provenance_kind='commercial_order' and s.lifecycle_status in ('active','expired')
     and s.fully_settled_at is not null and s.entitlement_period_start is not null
     and s.entitlement_period_end<=p_as_of and s.entitlement_period_end=s.expected_full_term_end
     and public.sellertray_branch_subscription_effective_status(s.id,s.entitlement_period_end-interval '1 microsecond')='active'
     and public.sellertray_branch_subscription_effective_status(s.id,p_as_of)='expired'
     and not exists(select 1 from public.tenant_subscriptions ts
       where ts.tenant_id=s.tenant_id and ts.status='suspended')
     and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
       where c.tenant_id=s.tenant_id and c.commercial_order_id=s.commercial_order_id)
     and not exists(select 1 from public.sellertray_branch_subscriptions other
       where other.tenant_id=s.tenant_id and other.branch_id=s.branch_id and other.id<>s.id
         and other.id is distinct from p_successor_id and other.lifecycle_status<>'cancelled'
         and (other.entitlement_period_start>=s.entitlement_period_start
           or other.committed_at>s.committed_at or other.lifecycle_status in ('pending','provisional','suspended')))
     and not exists(select 1 from public.sellertray_branch_commercial_order_subjects subject
       where subject.tenant_id=s.tenant_id and subject.branch_id=s.branch_id
         and subject.commercial_order_id<>s.commercial_order_id
         and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
           where c.tenant_id=subject.tenant_id and c.commercial_order_id=subject.commercial_order_id)
         and not exists(select 1 from public.sellertray_branch_subscriptions registered
           where registered.tenant_id=subject.tenant_id and registered.branch_id=subject.branch_id
             and registered.commercial_order_id=subject.commercial_order_id))
 );
$expired_recovery$;
revoke all on function sellertray_private.branch_expired_recovery_eligible_internal(uuid,uuid,timestamptz,uuid)
 from public,anon,authenticated,service_role;

-- A service-side order creator must not bypass the same reviewed-price
-- treatment or silently drop/replace paid recurring add-on lines. Compare the
-- committed snapshots, not the current catalogue at settlement: a later
-- publication must not rewrite an already signed purchase.
create function sellertray_private.branch_expired_recovery_commitment_valid_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_successor_id uuid
) returns boolean language sql stable set search_path='' as $recovery_commitment$
 select exists(
   select 1 from public.sellertray_branch_subscriptions prior
   join public.sellertray_branch_subscriptions successor
     on successor.tenant_id=prior.tenant_id and successor.branch_id=prior.branch_id
     and successor.supersedes_branch_subscription_id=prior.id
   join public.sellertray_commercial_order_price_snapshots old_line
     on old_line.tenant_id=prior.tenant_id and old_line.commercial_order_id=prior.commercial_order_id
     and old_line.branch_id=prior.branch_id and old_line.id=prior.commercial_order_line_id
     and old_line.line_type='branch_subscription'
   join public.sellertray_commercial_order_price_snapshots new_line
     on new_line.tenant_id=successor.tenant_id and new_line.commercial_order_id=successor.commercial_order_id
     and new_line.branch_id=successor.branch_id and new_line.id=successor.commercial_order_line_id
     and new_line.line_type='branch_subscription'
   where prior.tenant_id=p_tenant_id and prior.id=p_predecessor_id and successor.id=p_successor_id
     and (prior.plan_profile_version_id=successor.plan_profile_version_id
       or (sellertray_private.branch_plan_migration_receipt_valid_internal(
         successor.tenant_id,successor.commercial_order_id,prior.id,prior.branch_id,successor.plan_profile_version_id)
         and exists(select 1 from sellertray_private.branch_renewal_price_receipts r
           where r.tenant_id=successor.tenant_id and r.commercial_order_id=successor.commercial_order_id
             and r.withdrawn_plan_replacement)
         and not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
           where l.tenant_id=prior.tenant_id and l.branch_id=prior.branch_id
             and l.commercial_order_id in (prior.commercial_order_id,successor.commercial_order_id)
             and l.line_type='branch_addon')))
     and prior.billing_cycle=successor.billing_cycle and old_line.currency=new_line.currency
     and old_line.source_price_version_id is not null and new_line.source_price_version_id is not null
     and (old_line.source_price_version_id=new_line.source_price_version_id
       or exists(select 1 from sellertray_private.branch_renewal_price_receipts r
         join sellertray_private.branch_renewal_price_decisions d on d.tenant_id=r.tenant_id and d.id=r.decision_id
         where r.tenant_id=successor.tenant_id and r.commercial_order_id=successor.commercial_order_id
           and d.predecessor_id=prior.id and d.price_version_id=new_line.source_price_version_id
           and (d.plan_impact is null or (r.withdrawn_plan_replacement
             and d.plan_impact->>'priorPlanVersionId'=prior.plan_profile_version_id::text
             and d.plan_impact->>'targetPlanVersionId'=successor.plan_profile_version_id::text
             and d.plan_impact->>'restrictive'='false'))))
     and not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=prior.tenant_id and l.branch_id=prior.branch_id
         and l.commercial_order_id in (prior.commercial_order_id,successor.commercial_order_id)
         and l.line_type='branch_addon' and l.billing_cycle is distinct from prior.billing_cycle)
     and not exists(select 1 from public.sellertray_branch_subscription_addons a
       where a.tenant_id=prior.tenant_id and a.branch_subscription_id=prior.id
         and a.entitlement_until>prior.entitlement_period_end-interval '1 microsecond'
         and (a.commercial_order_id is distinct from prior.commercial_order_id
           or not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
             where l.tenant_id=prior.tenant_id and l.commercial_order_id=prior.commercial_order_id
               and l.branch_id=prior.branch_id and l.line_type='branch_addon' and l.id=a.commercial_order_line_id)))
     and not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=prior.tenant_id and l.commercial_order_id=prior.commercial_order_id
         and l.branch_id=prior.branch_id and l.line_type='branch_addon'
         and not exists(select 1 from public.sellertray_branch_subscription_addons a
           where a.tenant_id=prior.tenant_id and a.branch_subscription_id=prior.id and a.branch_id=prior.branch_id
             and a.commercial_order_id=prior.commercial_order_id and a.commercial_order_line_id=l.id
             and a.addon_version_id=l.addon_version_id and a.billing_cycle=l.billing_cycle
             and a.entitlement_from<prior.entitlement_period_end and a.entitlement_until=prior.entitlement_period_end))
     and (select coalesce(jsonb_agg(jsonb_build_array(l.addon_version_id,l.billing_cycle,l.source_price_version_id,
         l.currency,l.quantity,l.gross_amount) order by l.addon_version_id),'[]'::jsonb)
       from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=prior.tenant_id and l.branch_id=prior.branch_id
         and l.commercial_order_id=prior.commercial_order_id and l.line_type='branch_addon')
       =(select coalesce(jsonb_agg(jsonb_build_array(l.addon_version_id,l.billing_cycle,l.source_price_version_id,
         l.currency,l.quantity,l.gross_amount) order by l.addon_version_id),'[]'::jsonb)
       from public.sellertray_commercial_order_price_snapshots l
       where l.tenant_id=successor.tenant_id and l.branch_id=successor.branch_id
         and l.commercial_order_id=successor.commercial_order_id and l.line_type='branch_addon')
 );
$recovery_commitment$;
revoke all on function sellertray_private.branch_expired_recovery_commitment_valid_internal(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- Apply these prerequisites again under the existing reconciliation locks.
-- A late, unqueued renewal cannot backdate to a missed anniversary, release
-- provisional entitlement, or treat an expired suspension as a paid renewal.
do $patch_expired_recovery$
declare
 body text:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
 anchor text:='     if prior.plan_profile_version_id is distinct from term.plan_profile_version_id then';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected expired Branch recovery authority';
 end if;
 execute replace(body,anchor,'     if queued_at is not null and queued_at<=checked_at
       and public.sellertray_branch_subscription_effective_status(prior.id,queued_at-interval ''1 microsecond'') is distinct from ''active'' then
       return summary||jsonb_build_object(''outcome'',''renewal_review'');
     end if;
     if queued_at is null and prior.entitlement_period_end<=checked_at
       and (not sellertray_private.branch_expired_recovery_eligible_internal(p_tenant_id,prior.id,checked_at,term.id)
         or target<>''active'' or term.setup_required
         or prior.billing_cycle<>term.billing_cycle
         or not sellertray_private.branch_expired_recovery_commitment_valid_internal(p_tenant_id,prior.id,term.id)) then
       return summary||jsonb_build_object(''outcome'',''renewal_review'');
     end if;
'||anchor);
end;
$patch_expired_recovery$;

-- Exact same-plan recurring continuity only. A changed price, unavailable
-- version, missing paid assignment, one-time line, or separate entitlement
-- is not silently carried or dropped. NULL means a separate review is needed.
create function sellertray_private.branch_recurring_renewal_lines_internal(
 p_tenant_id uuid,p_predecessor_id uuid,p_as_of timestamptz
) returns jsonb language plpgsql stable set search_path='' as $recurring_renewal$
declare
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_lines jsonb;
 v_expected integer;
 v_matched integer;
begin
 select s.* into v_term from public.sellertray_branch_subscriptions s
 where s.tenant_id=p_tenant_id and s.id=p_predecessor_id
   and s.provenance_kind='commercial_order' and s.fully_settled_at is not null
   and (s.lifecycle_status='active' or (s.lifecycle_status='expired'
      and s.entitlement_period_end<=clock_timestamp()));
 if not found then return null; end if;
 select count(*) into v_expected from public.sellertray_commercial_order_price_snapshots l
 where l.tenant_id=p_tenant_id and l.commercial_order_id=v_term.commercial_order_id
   and l.branch_id=v_term.branch_id and l.line_type='branch_addon';
 if exists(select 1 from public.sellertray_branch_subscription_addons a
   where a.tenant_id=p_tenant_id and a.branch_subscription_id=v_term.id
     and a.entitlement_until>least(p_as_of,v_term.entitlement_period_end-interval '1 microsecond')
     and (a.commercial_order_id is distinct from v_term.commercial_order_id
       or not exists(select 1 from public.sellertray_commercial_order_price_snapshots l
         where l.tenant_id=p_tenant_id and l.commercial_order_id=v_term.commercial_order_id
           and l.branch_id=v_term.branch_id and l.line_type='branch_addon' and l.id=a.commercial_order_line_id))) then
   return null;
 end if;
 select count(*),coalesce(jsonb_agg(jsonb_build_object('addonVersionId',l.addon_version_id,
   'billingCycle',l.billing_cycle,'priceVersionId',l.source_price_version_id,'amount',l.gross_amount,
   'displayName',l.description_snapshot) order by l.addon_version_id),'[]'::jsonb)
 into v_matched,v_lines
 from public.sellertray_commercial_order_price_snapshots l
 join public.sellertray_addon_versions av on av.id=l.addon_version_id
 join public.sellertray_addon_definitions ad on ad.id=av.addon_definition_id
 where l.tenant_id=p_tenant_id and l.commercial_order_id=v_term.commercial_order_id
   and l.branch_id=v_term.branch_id and l.line_type='branch_addon'
   and l.billing_cycle=v_term.billing_cycle and l.quantity=1
   and av.status='published' and ad.status='active'
   and av.effective_from<=p_as_of and (av.effective_until is null or av.effective_until>greatest(p_as_of,v_term.entitlement_period_end))
   and l.billing_cycle=any(av.allowed_billing_cycles)
   and l.source_price_version_id=public.resolve_sellertray_commercial_v2_price_version(
     p_tenant_id,'addon',null,l.addon_version_id,l.billing_cycle,l.currency,p_as_of)
   and exists(select 1 from public.sellertray_branch_subscription_addons a
     where a.tenant_id=p_tenant_id and a.branch_subscription_id=v_term.id
       and a.branch_id=v_term.branch_id and a.commercial_order_id=v_term.commercial_order_id
       and a.commercial_order_line_id=l.id and a.addon_version_id=l.addon_version_id
       and a.billing_cycle=l.billing_cycle and a.entitlement_from<=clock_timestamp()
       and a.entitlement_until=v_term.entitlement_period_end);
 if v_expected<>v_matched then return null; end if;
 return v_lines;
end;
$recurring_renewal$;
revoke all on function sellertray_private.branch_recurring_renewal_lines_internal(uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;

-- Read-only exact renewal offers, independently of generic purchase comparison.
create function sellertray_private.project_branch_renewal_internal(
 p_tenant_id uuid,p_branch_id uuid,p_options jsonb,p_setup_required boolean
) returns jsonb language plpgsql stable set search_path='' as $renewal_preview$
declare
 v_prior public.sellertray_branch_subscriptions%rowtype;
 v_price public.sellertray_commercial_order_price_snapshots%rowtype;
 v_decision sellertray_private.branch_renewal_price_decisions%rowtype;
 v_now timestamptz:=clock_timestamp();
 v_count integer;
 v_recovery boolean:=false;
 v_withdrawn boolean:=false;
 v_options jsonb:='[]'::jsonb;
 v_addons jsonb;
 v_addon_total numeric;
 v_base jsonb:=jsonb_build_object('renewalEnabled',false,'options','[]'::jsonb);
begin
 select count(*) into v_count from public.sellertray_branch_subscriptions s
 where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.lifecycle_status='active'
   and s.entitlement_period_start<=v_now and s.entitlement_period_end>v_now;
 if v_count=1 then
   select s.* into strict v_prior from public.sellertray_branch_subscriptions s
   where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.lifecycle_status='active'
     and s.entitlement_period_start<=v_now and s.entitlement_period_end>v_now;
 elsif v_count=0 then
   -- Use the most recent completed interval, never an older historical plan
   -- when a later term or a conflicting pending purchase exists.
   select s.* into v_prior from public.sellertray_branch_subscriptions s
   where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id
     and s.lifecycle_status<>'cancelled' and s.entitlement_period_end<=v_now
   order by s.entitlement_period_end desc,s.committed_at desc,s.id limit 1;
   v_recovery:=found;
 end if;
 if v_prior.id is null then
   return v_base||jsonb_build_object('status',case when exists(
     select 1 from public.sellertray_branch_subscriptions s where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id)
     then 'subscription_review' else 'no_subscription' end);
 end if;
 v_withdrawn:=sellertray_private.branch_plan_withdrawn_internal(v_prior.plan_profile_version_id,now());
 v_base:=v_base||jsonb_build_object('predecessorId',v_prior.id,'renewalDueAt',v_prior.entitlement_period_end,
   'expiredRecovery',v_recovery,'priorPlanWithdrawn',v_withdrawn,'priorPlanName',
   (select v.display_name from public.sellertray_plan_profile_versions v where v.id=v_prior.plan_profile_version_id));
 if v_prior.provenance_kind is distinct from 'commercial_order' or v_prior.fully_settled_at is null then
   return v_base||jsonb_build_object('status','subscription_review');
 end if;
 select l.* into v_price from public.sellertray_commercial_order_price_snapshots l
 where l.tenant_id=p_tenant_id and l.commercial_order_id=v_prior.commercial_order_id
   and l.id=v_prior.commercial_order_line_id and l.branch_id=p_branch_id and l.line_type='branch_subscription';
 if not found or v_price.source_price_version_id is null then
   return v_base||jsonb_build_object('status','subscription_review');
 end if;
 v_base:=v_base||jsonb_build_object('currentSubscriptionAmount',v_price.gross_amount,'currency',v_price.currency);
 if exists(select 1 from public.sellertray_branch_commercial_order_subjects s
   where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.supersedes_branch_subscription_id=v_prior.id
     and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
       where c.tenant_id=s.tenant_id and c.commercial_order_id=s.commercial_order_id))
   or exists(select 1 from public.sellertray_branch_subscriptions s
     where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.id<>v_prior.id
       and s.lifecycle_status in ('pending','provisional','active')
       and (s.entitlement_period_end is null or s.entitlement_period_end>v_now)) then
   return v_base||jsonb_build_object('status','renewal_pending');
 end if;
 if v_recovery and not sellertray_private.branch_expired_recovery_eligible_internal(p_tenant_id,v_prior.id,v_now) then
   return v_base||jsonb_build_object('status','subscription_review');
 end if;
 v_addons:=sellertray_private.branch_recurring_renewal_lines_internal(p_tenant_id,v_prior.id,now());
 if p_setup_required or v_addons is null then
   return v_base||jsonb_build_object('status','subscription_review');
 end if;
 select d.* into v_decision from sellertray_private.branch_renewal_price_decisions d
 where d.tenant_id=p_tenant_id and d.predecessor_id=v_prior.id order by d.revision desc limit 1;
 select coalesce(jsonb_agg(a order by a->>'templateId'),'[]'::jsonb) into v_options
 from jsonb_array_elements(p_options) a
 where a->>'billingCycle'=v_prior.billing_cycle and a->>'currency'=v_price.currency
   and nullif(a->>'setupPriceVersionId','') is null and jsonb_array_length(a->'installments')=1
   and ((not v_withdrawn and a->>'planVersionId'=v_prior.plan_profile_version_id::text
     and (a->>'subscriptionPriceVersionId'=v_price.source_price_version_id::text
       or (v_decision.plan_impact is null and a->>'subscriptionPriceVersionId'=v_decision.price_version_id::text)))
     or (v_decision.plan_impact is not null and a->>'subscriptionPriceVersionId'=v_decision.price_version_id::text
       and a->>'planVersionId'=v_decision.plan_impact->>'targetPlanVersionId'
       and v_decision.plan_impact=sellertray_private.branch_scoped_plan_impact_internal(
         p_tenant_id,v_prior.id,(a->>'planVersionId')::uuid)));
 if jsonb_array_length(v_addons)>0 then
   select sum((a->>'amount')::numeric) into v_addon_total from jsonb_array_elements(v_addons) a;
   select coalesce(jsonb_agg(
     jsonb_set(a||jsonb_build_object('addonLines',v_addons,'addonAmount',v_addon_total,
       'totalAmount',(a->>'totalAmount')::numeric+v_addon_total),'{installments,0,amount}',
       to_jsonb((a->>'totalAmount')::numeric+v_addon_total)) order by a->>'templateId'),'[]'::jsonb)
   into v_options from jsonb_array_elements(v_options) a
   where a->>'planVersionId'=v_prior.plan_profile_version_id::text
     and (a#>>'{installments,0,percentage}')::numeric=100;
 end if;
 if v_withdrawn then
   -- Mark exact reviewed replacements. Never expose a retired plan itself as
   -- an offer, even if its legacy price record still resolves.
   select coalesce(jsonb_agg(a||jsonb_build_object('replacesWithdrawnPlan',true)
     order by a->>'templateId'),'[]'::jsonb) into v_options
   from jsonb_array_elements(v_options) a
   where a->>'planVersionId'<>v_prior.plan_profile_version_id::text
     and v_decision.plan_impact->>'restrictive'='false';
 end if;
 if v_recovery then
   -- A lapse begins a new paid period. An unavailable prior plan requires
   -- the reviewed current replacement; other migrations stay under review.
   select coalesce(jsonb_agg(a||jsonb_build_object('termStartPolicy','after_verified_settlement')
     order by a->>'templateId'),'[]'::jsonb) into v_options
   from jsonb_array_elements(v_options) a
   where ((not v_withdrawn and a->>'planVersionId'=v_prior.plan_profile_version_id::text)
       or (v_withdrawn and a->>'replacesWithdrawnPlan'='true'))
     and a->>'subscriptionPriceVersionId'=public.resolve_sellertray_commercial_v2_price_version(
       p_tenant_id,'subscription',(a->>'planVersionId')::uuid,null,v_prior.billing_cycle,v_price.currency,now())::text;
 end if;
 return v_base||jsonb_build_object('status',case when jsonb_array_length(v_options)>0 then
     case when v_recovery then 'recovery_offer_available' else 'offer_available' end
   when v_withdrawn then 'withdrawn_plan_review_required' else 'subscriber_treatment_required' end,'options',v_options,'planMigrationImpact',
   case when exists(select 1 from jsonb_array_elements(v_options) a
     where a->>'subscriptionPriceVersionId'=v_decision.price_version_id::text) then v_decision.plan_impact else null end);
end;
$renewal_preview$;
revoke all on function sellertray_private.project_branch_renewal_internal(uuid,uuid,jsonb,boolean)
 from public,anon,authenticated,service_role;

-- Preserve existing AI Insights request identity and legacy Business-level
-- telemetry. No default Branch or retrospective attribution is inferred.
alter table public.sellertray_ai_insight_attempts
 add column service_branch_id uuid,
 add constraint sellertray_ai_insight_attempts_service_branch_fk
   foreign key(tenant_id,service_branch_id) references public.branches(tenant_id,id);
create index sellertray_ai_insight_attempts_branch_recorded_idx
 on public.sellertray_ai_insight_attempts(tenant_id,service_branch_id,created_at)
 where service_branch_id is not null;
comment on column public.sellertray_ai_insight_attempts.service_branch_id is
 'Verified selected service Branch, distinct from Business-wide management report data. NULL is legacy/unassigned, never allocated retrospectively.';

create function sellertray_private.protect_ai_insight_attribution_internal()
returns trigger language plpgsql set search_path='' as $ai_scope$
begin
 if row(new.request_id,new.tenant_id,new.service_branch_id,new.created_at)
    is distinct from row(old.request_id,old.tenant_id,old.service_branch_id,old.created_at) then
   raise exception 'AI insight telemetry identity and Branch attribution are immutable' using errcode='23514';
 end if;
 return new;
end;
$ai_scope$;
revoke all on function sellertray_private.protect_ai_insight_attribution_internal()
 from public,anon,authenticated,service_role;
create trigger protect_ai_insight_attribution
 before update of request_id,tenant_id,service_branch_id,created_at on public.sellertray_ai_insight_attempts
 for each row execute function sellertray_private.protect_ai_insight_attribution_internal();

-- Both server RPC signatures share the original ledger and normalized write.
-- The legacy RPC cannot supply or backfill a Branch. The new server-only RPC
-- is called only after the actual merchant JWT's Branch access is verified.
-- Revalidate membership and read authority at capture, not a new commercial
-- gate: a request may finish after its operational entitlement changes.
create function sellertray_private.record_ai_insight_attempt_internal(
  p_request_id uuid,p_tenant_id uuid,p_service_branch_id uuid,p_actor_user_id uuid,
  p_model text,p_outcome text,p_provider_http_status integer,p_context_days integer,p_question_length integer,
  p_input_tokens integer,p_cached_input_tokens integer,p_output_tokens integer,p_reasoning_tokens integer,
  p_total_tokens integer,p_latency_ms integer
) returns void language plpgsql set search_path='' as $ai_telemetry$
declare
 v_existing public.sellertray_ai_insight_attempts%rowtype;
 v_id uuid;
 v_model text:=nullif(btrim(coalesce(p_model,'')),'');
 v_context_days integer:=greatest(1,least(coalesce(p_context_days,30),365));
 v_question_length integer:=greatest(1,least(coalesce(p_question_length,1),1200));
begin
 if p_request_id is null or p_tenant_id is null or p_actor_user_id is null then
   raise exception 'AI insight telemetry identifiers are required' using errcode='22023';
 end if;
 if not exists(select 1 from public.tenant_members tm
     where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id) then
   raise exception 'SellerTray business membership required' using errcode='42501';
 end if;
 if p_service_branch_id is not null and (
      not exists(select 1 from public.tenant_members tm
        join public.tenants te on te.id=tm.tenant_id and te.retired_at is null
        where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id and tm.role in ('owner','manager'))
      or not coalesce(public.sellertray_user_has_capability(p_tenant_id,p_actor_user_id,'can_view_reports'),false)
      or not coalesce(public.sellertray_user_can_read_branch(p_tenant_id,p_service_branch_id,p_actor_user_id),false)
    ) then
   raise exception 'AI insight telemetry requires verified Business management and selected Branch scope' using errcode='42501';
 end if;
 insert into public.sellertray_ai_insight_attempts(
   request_id,tenant_id,service_branch_id,actor_user_id,model,outcome,provider_http_status,
   context_days,question_length,input_tokens,cached_input_tokens,output_tokens,reasoning_tokens,total_tokens,latency_ms,created_at
 ) values(
   p_request_id,p_tenant_id,p_service_branch_id,p_actor_user_id,v_model,p_outcome,p_provider_http_status,
   v_context_days,v_question_length,p_input_tokens,p_cached_input_tokens,p_output_tokens,p_reasoning_tokens,
   p_total_tokens,p_latency_ms,case when p_service_branch_id is null then now() else clock_timestamp() end
 ) on conflict(request_id) do nothing returning id into v_id;
 -- Preserve the legacy no-op on retry. For new attributed writes require an
 -- identical immutable subject and normalized terminal payload; never upgrade
 -- an old unassigned row to a Branch or replay into a sibling or other Business.
 if v_id is null and p_service_branch_id is not null then
   select * into strict v_existing from public.sellertray_ai_insight_attempts where request_id=p_request_id;
   if row(v_existing.tenant_id,v_existing.service_branch_id,v_existing.actor_user_id,v_existing.model,v_existing.outcome,
          v_existing.provider_http_status,v_existing.context_days,v_existing.question_length,v_existing.input_tokens,
          v_existing.cached_input_tokens,v_existing.output_tokens,v_existing.reasoning_tokens,v_existing.total_tokens,v_existing.latency_ms)
      is distinct from row(p_tenant_id,p_service_branch_id,p_actor_user_id,v_model,p_outcome,
          p_provider_http_status,v_context_days,v_question_length,p_input_tokens,p_cached_input_tokens,p_output_tokens,
          p_reasoning_tokens,p_total_tokens,p_latency_ms) then
     raise exception 'AI insight request identity or terminal telemetry conflicts with recorded request' using errcode='23505';
   end if;
 end if;
end;
$ai_telemetry$;
revoke all on function sellertray_private.record_ai_insight_attempt_internal(uuid,uuid,uuid,uuid,text,text,integer,integer,integer,integer,integer,integer,integer,integer,integer)
 from public,anon,authenticated,service_role;

create or replace function public.record_sellertray_ai_insight_attempt(
  p_request_id uuid,p_tenant_id uuid,p_actor_user_id uuid,
  p_model text,p_outcome text,p_provider_http_status integer,p_context_days integer,p_question_length integer,
  p_input_tokens integer,p_cached_input_tokens integer,p_output_tokens integer,p_reasoning_tokens integer,
  p_total_tokens integer,p_latency_ms integer
) returns void language sql security definer set search_path='' as $legacy_ai$
 select sellertray_private.record_ai_insight_attempt_internal(p_request_id,p_tenant_id,null::uuid,p_actor_user_id,p_model,p_outcome,p_provider_http_status,
    p_context_days,p_question_length,p_input_tokens,p_cached_input_tokens,p_output_tokens,p_reasoning_tokens,
    p_total_tokens,p_latency_ms);
$legacy_ai$;
revoke all on function public.record_sellertray_ai_insight_attempt(uuid,uuid,uuid,text,text,integer,integer,integer,integer,integer,integer,integer,integer,integer)
 from public,anon,authenticated;
grant execute on function public.record_sellertray_ai_insight_attempt(uuid,uuid,uuid,text,text,integer,integer,integer,integer,integer,integer,integer,integer,integer) to service_role;

create function public.record_sellertray_ai_insight_attempt_for_branch(
  p_request_id uuid,p_tenant_id uuid,p_service_branch_id uuid,p_actor_user_id uuid,
  p_model text,p_outcome text,p_provider_http_status integer,p_context_days integer,p_question_length integer,
  p_input_tokens integer,p_cached_input_tokens integer,p_output_tokens integer,p_reasoning_tokens integer,
  p_total_tokens integer,p_latency_ms integer
) returns void language plpgsql security definer set search_path='' as $branch_ai$
begin
 if p_service_branch_id is null then
   raise exception 'AI insight telemetry requires the verified selected Branch' using errcode='22023';
 end if;
 perform sellertray_private.record_ai_insight_attempt_internal(p_request_id,p_tenant_id,p_service_branch_id,p_actor_user_id,p_model,p_outcome,p_provider_http_status,
    p_context_days,p_question_length,p_input_tokens,p_cached_input_tokens,p_output_tokens,p_reasoning_tokens,
    p_total_tokens,p_latency_ms);
end;
$branch_ai$;
revoke all on function public.record_sellertray_ai_insight_attempt_for_branch(uuid,uuid,uuid,uuid,text,text,integer,integer,integer,integer,integer,integer,integer,integer,integer)
 from public,anon,authenticated;
grant execute on function public.record_sellertray_ai_insight_attempt_for_branch(uuid,uuid,uuid,uuid,text,text,integer,integer,integer,integer,integer,integer,integer,integer,integer) to service_role;

-- Define the reset vocabulary without choosing a commercial reset policy.
-- Historical catalogue seeds and grants are unchanged; NULL means undecided.
alter table public.sellertray_limit_definitions
 add column reset_period text,
 add constraint sellertray_limit_definitions_reset_period_check
   check (reset_period in ('daily','monthly','billing_cycle','annual','lifetime','current_count'));
comment on column public.sellertray_limit_definitions.reset_period is
 'Governed commercial reset period. NULL means policy has not been configured; an observation window is not a reset policy.';

-- Outbound queue records historically referenced an inbound message by ID
-- alone. Guard new/changed references using the existing same-Business key;
-- leave historical rows unvalidated until an authorized hosted audit. Both
-- the original FK and the new FK preserve source-message deletion behaviour.
alter table public.outbound_notifications
 add constraint outbound_notifications_source_message_same_tenant
 foreign key(tenant_id,source_inbound_message_id)
 references public.inbound_messages(tenant_id,id)
 on delete set null (source_inbound_message_id) not valid;

-- Indexed read-only observations, not a second queue or a delivery ledger.
create index outbound_notifications_usage_created_idx
 on public.outbound_notifications(tenant_id,created_at) where channel='whatsapp';
create index outbound_notifications_usage_sent_idx
 on public.outbound_notifications(tenant_id,sent_at) where channel='whatsapp' and sent_at is not null;
create index outbound_notifications_usage_provider_idx
 on public.outbound_notifications(tenant_id,(nullif(btrim(provider_message_id),'')))
 where channel='whatsapp';

-- Resolve evidence only from surviving, exact Business/customer source
-- identities. A non-null but invalid source never falls through to the other
-- source; disagreeing Branches remain unassigned. Order-only lifecycle sends
-- are supported; conversational events without their inbound source are not
-- allocated retrospectively to the order or current connection/default Branch.
create view sellertray_private.whatsapp_outbound_observation_sources
 with (security_invoker=true) as
 select n.id,n.tenant_id,n.created_at,n.sent_at,n.delivery_status,n.attempt_count,
   nullif(btrim(n.provider_message_id),'') provider_identity,
   nullif(btrim(n.from_phone_number_id),'') sender_identity,
   case
     when n.source_inbound_message_id is not null and im.id is null then null
     when n.order_id is not null and o.id is null then null
     when im.id is not null and o.id is not null and im.branch_id is distinct from o.branch_id then null
     when im.id is not null then im.branch_id
     when o.id is not null and n.event_key in ('order_received','order_accepted','order_ready',
       'order_out_for_delivery','order_rejected','order_cancelled','payment_confirmed') then o.branch_id
     else null
   end as evidence_branch_id
 from public.outbound_notifications n
 left join public.inbound_messages im on im.tenant_id=n.tenant_id and im.id=n.source_inbound_message_id
   and im.customer_id=n.customer_id
 left join public.orders o on o.tenant_id=n.tenant_id and o.id=n.order_id and o.customer_id=n.customer_id
 where n.channel='whatsapp';
revoke all on sellertray_private.whatsapp_outbound_observation_sources from public,anon,authenticated,service_role;

-- The caller has already established a current fully settled Branch term.
-- Inbound and queue state are received/created-window cohorts, not separate
-- events to sum. A retry changes one row's state rather than creating another
-- inbound or queue record. Successful provider identities use the persisted
-- sent_at window, not queue creation time; the provider response is not a
-- recipient delivery/read receipt. Missing or conflicting identities are
-- deliberately not counted as provider-acknowledged messages.
create function sellertray_private.branch_whatsapp_activity_internal(
 p_tenant_id uuid,p_branch_id uuid,p_start timestamptz,p_end timestamptz
) returns jsonb language sql stable set search_path='' as $whatsapp_observations$
 with inbound as (
   select count(*) received,
     count(*) filter(where m.processing_status='completed') completed,
     count(*) filter(where m.processing_status='failed') failed,
     count(*) filter(where m.processing_status in ('received','processing')) awaiting,
     count(*) filter(where m.processing_attempts>1) retried
   from public.inbound_messages m
   where m.tenant_id=p_tenant_id and m.branch_id=p_branch_id
     and m.received_at>=p_start and m.received_at<p_end
 ), queue as (
   select count(*) queued,
     count(*) filter(where n.delivery_status='sent') sent_state,
     count(*) filter(where n.delivery_status='failed') failed,
     count(*) filter(where n.delivery_status in ('pending','sending','template_required')) awaiting,
     count(*) filter(where n.delivery_status='skipped') skipped
   from sellertray_private.whatsapp_outbound_observation_sources n
   where n.tenant_id=p_tenant_id and n.evidence_branch_id=p_branch_id
     and n.created_at>=p_start and n.created_at<p_end
 ), sent_window as (
   select n.provider_identity,n.sender_identity,n.created_at,n.sent_at
   from sellertray_private.whatsapp_outbound_observation_sources n
   where n.tenant_id=p_tenant_id and n.evidence_branch_id=p_branch_id
     and n.delivery_status='sent' and n.sent_at>=p_start and n.sent_at<p_end
 ), candidate_identities as (
   select distinct provider_identity from sent_window where provider_identity is not null
 ), identity_qualification as (
   -- Qualify each selected provider identity against *all* matching records
   -- in this Business, including another Branch, unassigned records, or a
   -- previous term. Identical repeated records in one Branch/term count once.
   -- No cross-Business lookup and no ambiguous timestamp reallocation.
   select k.provider_identity,
     bool_and(coalesce(n.evidence_branch_id=p_branch_id and n.delivery_status='sent'
       and n.sender_identity is not null and n.sent_at>=p_start and n.sent_at<p_end
       and n.created_at<=n.sent_at,false)) and count(distinct n.sender_identity)=1 as qualified
   from candidate_identities k
   join sellertray_private.whatsapp_outbound_observation_sources n
     on n.tenant_id=p_tenant_id and n.provider_identity=k.provider_identity
   group by k.provider_identity
 ), acknowledged as (
   select count(*) filter(where qualified) accepted,count(*) filter(where not qualified) unqualified
   from identity_qualification
 )
 select jsonb_build_object(
   'recordedInboundMessages',i.received,'recordedInboundCompleted',i.completed,
   'recordedInboundFailed',i.failed,'recordedInboundAwaiting',i.awaiting,'recordedInboundRetried',i.retried,
   'recordedOutboundQueued',q.queued,'recordedOutboundSentState',q.sent_state,
   'recordedOutboundFailed',q.failed,'recordedOutboundAwaiting',q.awaiting,'recordedOutboundSkipped',q.skipped,
   'recordedOutboundProviderAcknowledged',a.accepted,'recordedOutboundProviderIdentityUnqualified',a.unqualified,
   'recordedOutboundSentWithoutProviderIdentity',(select count(*) from sent_window where provider_identity is null))
 from inbound i cross join queue q cross join acknowledged a;
$whatsapp_observations$;
revoke all on function sellertray_private.branch_whatsapp_activity_internal(uuid,uuid,timestamptz,timestamptz)
 from public,anon,authenticated,service_role;

-- Current Cashier membership and Branch-scope observations. Reuse the
-- existing read/operate authorities, rather than treating a membership,
-- historical access, default fallback or Business management as a seat.
-- These are current permission/configuration facts, not authentication,
-- commercial availability, seat reservation or historical consumption.
create function sellertray_private.branch_staff_population_internal(
 p_tenant_id uuid,p_branch_id uuid,p_observed_at timestamptz
) returns jsonb language sql stable set search_path='' as $staff_population$
 with branch as (
   select b.id,b.is_default from public.branches b where b.tenant_id=p_tenant_id and b.id=p_branch_id
 ), members as materialized (
   select m.user_id,m.role from public.tenant_members m where m.tenant_id=p_tenant_id
 ), scoped_cashiers as materialized (
   select public.sellertray_user_can_read_branch(p_tenant_id,b.id,m.user_id) as read_scope,
     public.sellertray_user_can_operate_branch(p_tenant_id,b.id,m.user_id) as operate_scope,
     exists(select 1 from public.branch_user_access a
       where a.tenant_id=p_tenant_id and a.branch_id=b.id and a.user_id=m.user_id and a.can_operate) as explicit_assignment,
     b.is_default and not exists(select 1 from public.branch_user_access a
       where a.tenant_id=p_tenant_id and a.user_id=m.user_id) as default_fallback
   from members m cross join branch b where m.role='staff'
 ), cashier_scope as (
   select count(*) filter(where read_scope) as read_count,
     count(*) filter(where operate_scope) as operate_count,
     count(*) filter(where operate_scope and explicit_assignment) as explicit_count,
     count(*) filter(where operate_scope and default_fallback) as fallback_count,
     count(*) filter(where read_scope and not operate_scope) as read_only_count
   from scoped_cashiers
 ), business_members as (
   select count(*) filter(where role='staff') as cashiers,
     count(*) filter(where role='manager') as managers,
     count(*) filter(where role='owner') as owners from members
 ), pending as (
   -- Invitations have Business scope, not Branch ownership. A still-pending
   -- unexpired record is not proof of sender eligibility, acceptance or a
   -- reserved seat; expired/cancelled/declined/accepted offers are excluded.
   select count(*) filter(where i.role='staff') as cashiers,
     count(*) filter(where i.role='manager') as managers
   from public.tenant_invitations i
   where i.tenant_id=p_tenant_id and i.status='pending' and i.expires_at>p_observed_at
 )
 select jsonb_build_object(
   'staffWithReadAccess',s.read_count,'staffWithOperatingScope',s.operate_count,
   'staffWithExplicitOperatingScope',s.explicit_count,'staffWithDefaultOperatingScope',s.fallback_count,
   'staffWithReadScopeOnly',s.read_only_count,
   'staffPopulationContext',jsonb_build_object('scopeKind','business',
     'currentCashierMemberships',m.cashiers,'currentManagerMemberships',m.managers,'currentOwnerMemberships',m.owners,
     'unexpiredPendingCashierInvitations',i.cashiers,'unexpiredPendingManagerInvitations',i.managers))
 from branch b cross join cashier_scope s cross join business_members m cross join pending i;
$staff_population$;
revoke all on function sellertray_private.branch_staff_population_internal(uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;

-- Versioned, source-owned candidate meter contract. The source inventory maps
-- actual observation semantics to a proposed limit, NOT a commercial binding.
-- A source can never be promoted merely by matching its unit or having data.
-- There is deliberately no consumption, overage, settlement or access gate.
create function sellertray_private.branch_meter_readiness_internal(p_evidence jsonb)
returns jsonb language sql stable set search_path='' as $meter_readiness$
 with sources(limit_code,source_code,display_name,unit_code,window_kind,evidence_key,coverage) as (
   values
    ('staff_seats','staff_branch_read_access','Cashiers with Branch read scope','users','current_snapshot','staffWithReadAccess','seat_population_unapproved'),
    ('staff_seats','staff_branch_operating_scope','Cashiers with Branch operating scope','users','current_snapshot','staffWithOperatingScope','branch_permission_not_commercial_availability'),
    ('staff_seats','staff_explicit_operating_scope','Operating scope — explicit assignment','users','current_snapshot','staffWithExplicitOperatingScope','operating_scope_explicit_subset'),
    ('staff_seats','staff_default_operating_scope','Operating scope — default Branch fallback','users','current_snapshot','staffWithDefaultOperatingScope','operating_scope_default_subset'),
    ('staff_seats','staff_branch_read_scope_only','Cashiers with read scope only','users','current_snapshot','staffWithReadScopeOnly','historical_read_not_operating_scope'),
    ('device_count','active_register_records','Active register records','registers','current_snapshot','activeRegisters','not_physical_device_identity'),
    ('device_count','register_records_with_open_shift','Registers with an open shift','registers','current_snapshot','registersWithOpenShifts','logical_register_shift_not_physical_device'),
    ('device_count','active_printer_records','Active printer records','printer_records','current_snapshot','activePrinterRecords','not_physical_device_identity'),
    ('device_count','active_printers_on_active_registers','Active printers on active registers','printer_records','current_snapshot','activePrintersOnActiveRegisters','printer_configuration_subset_not_pos_device'),
    ('device_count','verified_pos_installations','Verified POS installations','installations','current_snapshot','verifiedPosInstallations','durable_branch_installation_identity_unavailable'),
    ('ai_usage','recorded_ai_order_activity','Recorded AI order activity this term','order_activity_units','settled_term_to_observation','recordedAiOrderActivityUnits','not_all_ai_requests'),
    ('ai_usage','recorded_branch_ai_insight_attempts','Branch-attributed AI Insights records this term','insight_attempt_records','settled_term_to_observation','recordedBranchAiInsightAttempts','recorded_attributed_attempts_only'),
    ('ai_usage','recorded_branch_ai_insight_successes','Successful Branch-attributed AI Insights records this term','successful_insight_records','settled_term_to_observation','recordedBranchAiInsightSuccesses','recorded_attributed_successes_only'),
    ('ai_usage','recorded_whatsapp_ai_parser_attempts','Recorded WhatsApp AI parser attempts this term','parser_message_provider_records','settled_term_to_observation','recordedWhatsappAiParserAttempts','deduplicated_parser_records_not_all_requests'),
    ('whatsapp_usage','recorded_inbound_messages','Inbound messages this term','inbound_messages','settled_term_to_observation','recordedInboundMessages','not_all_governed_whatsapp_events'),
    ('whatsapp_usage','recorded_inbound_completed','Received this term — processing completed','inbound_message_records','settled_term_to_observation','recordedInboundCompleted','received_term_cohort_current_processing_state'),
    ('whatsapp_usage','recorded_inbound_failed','Received this term — processing failed','inbound_message_records','settled_term_to_observation','recordedInboundFailed','received_term_cohort_current_processing_state'),
    ('whatsapp_usage','recorded_inbound_awaiting','Received this term — awaiting processing','inbound_message_records','settled_term_to_observation','recordedInboundAwaiting','received_term_cohort_current_processing_state'),
    ('whatsapp_usage','recorded_inbound_retried','Received this term — processing retried','inbound_message_records','settled_term_to_observation','recordedInboundRetried','received_term_cohort_retry_subset'),
    ('whatsapp_usage','recorded_outbound_queued','Outbound messages queued this term','outbound_queue_records','settled_term_to_observation','recordedOutboundQueued','unambiguous_source_linked_queue_cohort'),
    ('whatsapp_usage','recorded_outbound_sent_state','Queued this term — marked sent','outbound_queue_records','settled_term_to_observation','recordedOutboundSentState','queue_cohort_current_state_not_delivery'),
    ('whatsapp_usage','recorded_outbound_failed','Queued this term — send failed','outbound_queue_records','settled_term_to_observation','recordedOutboundFailed','queue_cohort_current_state'),
    ('whatsapp_usage','recorded_outbound_awaiting','Queued this term — awaiting send','outbound_queue_records','settled_term_to_observation','recordedOutboundAwaiting','queue_cohort_current_state'),
    ('whatsapp_usage','recorded_outbound_skipped','Queued this term — skipped','outbound_queue_records','settled_term_to_observation','recordedOutboundSkipped','queue_cohort_current_state'),
    ('whatsapp_usage','recorded_outbound_provider_acknowledged','Provider-acknowledged sends this term','distinct_provider_message_identities','settled_term_to_observation','recordedOutboundProviderAcknowledged','qualified_recorded_provider_identity_not_delivery'),
    ('whatsapp_usage','recorded_outbound_identity_unqualified','Send identities requiring reconciliation','provider_message_identities','settled_term_to_observation','recordedOutboundProviderIdentityUnqualified','ambiguous_identity_excluded_from_acknowledged'),
    ('whatsapp_usage','recorded_outbound_sent_without_identity','Marked sent without a provider ID this term','outbound_queue_records','settled_term_to_observation','recordedOutboundSentWithoutProviderIdentity','no_provider_acknowledgement_identity')
 ), observations as (
   select s.limit_code,jsonb_agg(jsonb_build_object(
     'sourceCode',s.source_code,'displayName',s.display_name,'unitCode',s.unit_code,
     'windowKind',s.window_kind,'coverage',s.coverage,
     'observationState',case
       when jsonb_typeof(p_evidence->s.evidence_key)='number' then 'observed'
       when s.window_kind='settled_term_to_observation' and p_evidence->>'termId' is null then 'no_settled_current_term'
       else 'unavailable' end,
     'observedValue',case when jsonb_typeof(p_evidence->s.evidence_key)='number' then p_evidence->s.evidence_key else null end
   ) order by case s.source_code
     when 'staff_branch_read_access' then 1 when 'staff_branch_operating_scope' then 2
     when 'staff_explicit_operating_scope' then 3 when 'staff_default_operating_scope' then 4
     when 'staff_branch_read_scope_only' then 5
     when 'active_register_records' then 1 when 'register_records_with_open_shift' then 2
     when 'active_printer_records' then 3 when 'active_printers_on_active_registers' then 4
     when 'verified_pos_installations' then 5
     when 'recorded_inbound_messages' then 1 when 'recorded_inbound_completed' then 2
     when 'recorded_inbound_failed' then 3 when 'recorded_inbound_awaiting' then 4 when 'recorded_inbound_retried' then 5
     when 'recorded_outbound_queued' then 6 when 'recorded_outbound_sent_state' then 7
     when 'recorded_outbound_failed' then 8 when 'recorded_outbound_awaiting' then 9 when 'recorded_outbound_skipped' then 10
     when 'recorded_outbound_provider_acknowledged' then 11 when 'recorded_outbound_identity_unqualified' then 12
     when 'recorded_outbound_sent_without_identity' then 13 else 100 end,s.source_code) as items
   from sources s group by s.limit_code
 )
 select jsonb_build_object('contractVersion',1,'quotaMeasurementVerified',false,'enforcementReady',false,
   'limits',coalesce(jsonb_agg(jsonb_build_object(
     'code',d.code,'displayName',d.display_name,'unitCode',d.unit_code,
     'scopeKind',d.scope_kind,'measurementKind',d.measurement_kind,'definitionStatus',d.status,
     'resetPeriod',d.reset_period,'meterCode',d.meter_code,
     'commercialUsage',null,'available',null,'enforcementReady',false,
     'commercialState',case when d.status<>'active' then 'definition_not_active'
       when d.meter_code is null then 'meter_unbound' else 'meter_not_verified' end,
     'blockers',to_jsonb(array_remove(array[
       case when d.status<>'active' then 'definition_not_active' end,
       case when d.reset_period is null then 'reset_policy_unconfigured' end,
       case when d.meter_code is null then 'meter_unbound' else 'binding_not_verified' end,
       case when o.items is null then 'no_observation_source' else 'source_coverage_unverified' end
     ]::text[],null)),
     'observations',coalesce(o.items,'[]'::jsonb)
   ) order by d.code),'[]'::jsonb))
 from public.sellertray_limit_definitions d left join observations o on o.limit_code=d.code
 where d.status<>'retired';
$meter_readiness$;
revoke all on function sellertray_private.branch_meter_readiness_internal(jsonb)
 from public,anon,authenticated,service_role;

-- Current resource inventory and exact, existing Branch-attributed activity.
-- These are observations, not activated quota meters. In particular, a
-- configured register is not necessarily a physical device, staff assignment
-- is not a commercial seat definition, and billed AI order activity is not
-- all AI requests. Do not change candidate limit definitions or enforcement.
create function sellertray_private.branch_usage_evidence_internal(
 p_tenant_id uuid,p_branch_id uuid,p_predecessor_id uuid
) returns jsonb language plpgsql stable set search_path='' as $usage_evidence$
declare
 v_observed_at timestamptz:=clock_timestamp();
 v_term public.sellertray_branch_subscriptions%rowtype;
 v_staff jsonb;
 v_registers bigint;
 v_open_shift_registers bigint;
 v_printers bigint;
 v_printers_on_active_registers bigint;
 v_whatsapp jsonb;
 v_ai numeric;
 v_ai_insight_attempts bigint;
 v_ai_insight_successes bigint;
 v_parser_attempts bigint;
 v_evidence jsonb;
begin
 if not exists(select 1 from public.branches b where b.tenant_id=p_tenant_id and b.id=p_branch_id) then
   raise exception 'Branch usage scope not found' using errcode='42501';
 end if;
 v_staff:=sellertray_private.branch_staff_population_internal(p_tenant_id,p_branch_id,v_observed_at);
 select count(*) into v_registers from public.sellertray_registers r
   where r.tenant_id=p_tenant_id and r.branch_id=p_branch_id and r.is_active;
 -- Shifts identify a logical register, not an installation. Keep the
 -- open-state observation distinct even if its register was deactivated.
 select count(distinct s.register_id) into v_open_shift_registers from public.sellertray_cash_shifts s
   where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.status='open';
 select count(*),count(*) filter(where r.is_active)
   into v_printers,v_printers_on_active_registers
 from public.sellertray_printers p
 join public.sellertray_registers r
   on r.tenant_id=p.tenant_id and r.branch_id=p.branch_id and r.id=p.register_id
 where p.tenant_id=p_tenant_id and p.branch_id=p_branch_id and p.is_active;
 select s.* into v_term from public.sellertray_branch_subscriptions s
   where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.id=p_predecessor_id
     and s.lifecycle_status='active' and s.fully_settled_at is not null
     and s.entitlement_period_start<=v_observed_at and s.entitlement_period_end>v_observed_at;
 if found then
   v_whatsapp:=sellertray_private.branch_whatsapp_activity_internal(
     p_tenant_id,p_branch_id,v_term.entitlement_period_start,v_observed_at);
   -- The legacy usage ledger has a same-Business source-message FK and the
   -- receiving Branch is immutable. Do not allocate by default Branch or
   -- reinterpret a billable order-activity event as a general AI request.
   select coalesce(sum(e.quantity),0) into v_ai from public.usage_events e
     join public.inbound_messages m on m.tenant_id=e.tenant_id and m.id=e.source_message_id
     where e.tenant_id=p_tenant_id and m.branch_id=p_branch_id and e.event_code='AI_ORDER_ACTIVITY'
       and e.occurred_at>=v_term.entitlement_period_start and e.occurred_at<v_observed_at;
   -- Distinct recorded sources, never summed into a general AI quota.
   -- Legacy Insight rows with NULL Branch are deliberately excluded. Count
   -- terminal telemetry record time, not an inferred provider request start.
   select count(*),count(*) filter(where a.outcome='success')
     into v_ai_insight_attempts,v_ai_insight_successes
     from public.sellertray_ai_insight_attempts a
     where a.tenant_id=p_tenant_id and a.service_branch_id=p_branch_id
       and a.created_at>=v_term.entitlement_period_start and a.created_at<v_observed_at;
   -- Parser attempts are one deduplicated row per immutable inbound message
   -- and provider, not a complete provider call log or billable order units.
   select count(*) into v_parser_attempts from public.ai_parser_attempts a
     join public.inbound_messages m on m.tenant_id=a.tenant_id and m.id=a.source_message_id
     where a.tenant_id=p_tenant_id and m.branch_id=p_branch_id
       and a.created_at>=v_term.entitlement_period_start and a.created_at<v_observed_at;
 end if;
 v_evidence:=jsonb_build_object('observedAt',v_observed_at,'termId',v_term.id,
   'periodStart',v_term.entitlement_period_start,'periodEndExclusive',case when v_term.id is not null then v_observed_at else null end,
   'activeRegisters',v_registers,'registersWithOpenShifts',v_open_shift_registers,
   'activePrinterRecords',v_printers,'activePrintersOnActiveRegisters',v_printers_on_active_registers,
   'verifiedPosInstallations',null,
   'recordedInboundMessages',null,'recordedInboundCompleted',null,'recordedInboundFailed',null,
   'recordedInboundAwaiting',null,'recordedInboundRetried',null,
   'recordedOutboundQueued',null,'recordedOutboundSentState',null,'recordedOutboundFailed',null,
   'recordedOutboundAwaiting',null,'recordedOutboundSkipped',null,'recordedOutboundProviderAcknowledged',null,
   'recordedOutboundProviderIdentityUnqualified',null,'recordedOutboundSentWithoutProviderIdentity',null,
   'recordedAiOrderActivityUnits',v_ai,
   'recordedBranchAiInsightAttempts',v_ai_insight_attempts,'recordedBranchAiInsightSuccesses',v_ai_insight_successes,
   'recordedWhatsappAiParserAttempts',v_parser_attempts,
   'quotaMeasurementVerified',false,'enforcementReady',false,'reportExports',null);
 v_evidence:=v_evidence || v_staff || coalesce(v_whatsapp,'{}'::jsonb);
 return v_evidence || jsonb_build_object('meterReadiness',sellertray_private.branch_meter_readiness_internal(v_evidence));
end;
$usage_evidence$;
revoke all on function sellertray_private.branch_usage_evidence_internal(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- Show proposed Plan Profile differences before Admin treatment approval.
-- Keep this separate from the immutable approval impact snapshot: live usage
-- and observation timestamps must not invalidate an otherwise identical replay.
create function sellertray_private.branch_plan_change_reviews_internal(
 p_tenant_id uuid,p_branch_id uuid,p_predecessor_id uuid,p_options jsonb
) returns jsonb language sql stable set search_path='' as $change_reviews$
 select coalesce(jsonb_agg(sellertray_private.branch_scoped_plan_impact_internal(
   p_tenant_id,p_predecessor_id,targets.id) order by targets.id),'[]'::jsonb)
 from public.sellertray_branch_subscriptions s
 cross join lateral (select distinct (a->>'planVersionId')::uuid id
   from jsonb_array_elements(p_options) a) targets
 where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.id=p_predecessor_id
   and targets.id<>s.plan_profile_version_id
   and ((s.lifecycle_status='active' and s.entitlement_period_end>clock_timestamp())
     or (sellertray_private.branch_plan_withdrawn_internal(s.plan_profile_version_id,now())
       and sellertray_private.branch_expired_recovery_eligible_internal(p_tenant_id,s.id,clock_timestamp())));
$change_reviews$;
revoke all on function sellertray_private.branch_plan_change_reviews_internal(uuid,uuid,uuid,jsonb)
 from public,anon,authenticated,service_role;

-- Native Branch plan comparison is read-only until the approved purchase
-- entry/cutover boundary is qualified. Reuse actual plan, price, setup and
-- installment policy authorities; never trust prices or setup flags from UI.
create or replace function public.get_sellertray_branch_purchase_preview_service(
  p_tenant_id uuid,p_branch_id uuid,p_actor_user_id uuid
) returns jsonb language plpgsql stable security definer set search_path='' as $preview$
declare
  v_branch public.branches%rowtype;
  v_setup_required boolean;
  v_options jsonb;
  v_all_options jsonb;
  v_renewal jsonb;
  v_predecessor_id uuid;
  v_grandfather_price uuid;
  v_as_of timestamptz:=now();
begin
  if not exists(select 1 from public.tenant_members m
      join public.tenants t on t.id=m.tenant_id and t.retired_at is null
      where m.tenant_id=p_tenant_id and m.user_id=p_actor_user_id
        and m.role in ('owner','manager'))
    or not coalesce(public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,p_actor_user_id),false) then
    raise exception 'Branch plan comparison requires Business and Branch access' using errcode='42501';
  end if;
  select b.* into strict v_branch from public.branches b
    where b.tenant_id=p_tenant_id and b.id=p_branch_id;
  v_setup_required:=public.sellertray_branch_requires_commercial_setup(p_tenant_id,p_branch_id,null);
  select d.price_version_id into v_grandfather_price
  from public.sellertray_branch_subscriptions s
  join lateral (select d.* from sellertray_private.branch_renewal_price_decisions d
    where d.tenant_id=s.tenant_id and d.predecessor_id=s.id order by d.revision desc limit 1) d on true
  where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.lifecycle_status='active'
    and s.entitlement_period_start<=clock_timestamp() and s.entitlement_period_end>clock_timestamp()
    and sellertray_private.branch_grandfather_price_eligible_internal(p_tenant_id,s.id,d.price_version_id,v_as_of)
  limit 1;
  with candidates as (
    select distinct v.id as plan_id,v.display_name,v.merchant_summary,cycle.code as cycle,
      p.currency
    from public.sellertray_plan_profiles profile
    join public.sellertray_plan_profile_versions v on v.plan_profile_id=profile.id
    cross join lateral unnest(v.allowed_billing_cycles) cycle(code)
    join public.sellertray_commercial_price_versions p on p.plan_profile_version_id=v.id
      and p.price_kind='subscription' and p.billing_cycle=cycle.code
      and (p.price_scope='standard' or (p.price_scope='merchant_override' and p.tenant_id=p_tenant_id))
    where profile.status='active' and v.status='published'
      and v.effective_from<=v_as_of and (v.effective_until is null or v.effective_until>v_as_of)
      and cycle.code in ('monthly','yearly')
  ), prices as (
    select c.*,p.id price_id,p.gross_amount subscription_amount,
      setup.id setup_id,case when v_setup_required then setup.gross_amount else 0::numeric end setup_amount,
      public.resolve_sellertray_installment_policy_v2(p_tenant_id,null,c.plan_id,c.cycle,v_as_of) policy
    from candidates c
    join public.sellertray_commercial_price_versions p on
      p.id=public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'subscription',c.plan_id,null,c.cycle,c.currency,v_as_of)
      or (p.id=v_grandfather_price and p.plan_profile_version_id=c.plan_id
          and p.billing_cycle=c.cycle and p.currency=c.currency)
    left join public.sellertray_commercial_price_versions setup on v_setup_required and setup.id=
      public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'branch_setup',null,null,null,c.currency,v_as_of)
    where not v_setup_required or setup.id is not null
  ), offers as (
    select p.*,t.id template_id,t.display_name template_name,
      p.subscription_amount+p.setup_amount total_amount,
      t.id::text=p.policy->>'defaultTemplateId' is_default,
      coalesce(schedule.lines,'[]'::jsonb) installments
    from prices p
    join public.sellertray_installment_schedule_templates t on
      public.sellertray_c2_installment_template_allowed(p.policy,t.id)
      and t.status='published' and t.effective_from<=v_as_of
      and (t.effective_until is null or t.effective_until>v_as_of)
    cross join lateral (
      select jsonb_agg(jsonb_build_object('sequence',line.sequence_no,'amount',line.amount,
        'percentage',line.percentage,'dueOffsetDays',line.due_offset_days)
        order by line.sequence_no) lines,
        sum(line.amount) allocated,min(line.amount) minimum_amount
      from (
        select x.*,
          case when x.percentage is not null and x.row_no=x.line_count
            then p.subscription_amount+p.setup_amount-coalesce(sum(x.raw_amount) over (
              order by x.sequence_no rows between unbounded preceding and 1 preceding),0)
            else x.raw_amount end amount
        from (
          select l.*,row_number() over(order by l.sequence_no) row_no,
            count(*) over() line_count,
            case when l.percentage is not null then
              round((p.subscription_amount+p.setup_amount)*l.percentage/100,2)
              else l.fixed_amount end raw_amount
          from public.sellertray_installment_schedule_template_lines l where l.template_id=t.id
        ) x
      ) line
    ) schedule
    where schedule.allocated=p.subscription_amount+p.setup_amount and schedule.minimum_amount>=0
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'planVersionId',plan_id,'planName',display_name,'summary',merchant_summary,
    'billingCycle',cycle,'currency',currency,'subscriptionAmount',subscription_amount,
    'setupAmount',setup_amount,'totalAmount',total_amount,'templateId',template_id,
    'subscriptionPriceVersionId',price_id,'setupPriceVersionId',setup_id,
    'installmentPolicyVersionId',policy->'policyVersionId',
    'templateName',template_name,'isDefault',is_default,'installments',installments
  ) order by display_name,cycle,currency,is_default desc,template_name,template_id),'[]'::jsonb)
  into v_all_options from offers;
  select coalesce(jsonb_agg(a),'[]'::jsonb) into v_options from jsonb_array_elements(v_all_options) a
    where a->>'subscriptionPriceVersionId' is distinct from v_grandfather_price::text;
  v_renewal:=sellertray_private.project_branch_renewal_internal(p_tenant_id,p_branch_id,v_all_options,v_setup_required);
  v_predecessor_id:=(v_renewal->>'predecessorId')::uuid;
  return jsonb_build_object('tenantId',p_tenant_id,'branchId',v_branch.id,
    'branchName',v_branch.name,'setupRequired',v_setup_required,'asOf',v_as_of,
    'purchaseEnabled',false,'previewOnly',true,'options',v_options,'renewal',v_renewal,
    'usageEvidence',sellertray_private.branch_usage_evidence_internal(p_tenant_id,p_branch_id,v_predecessor_id),
    'planChangeReviews',sellertray_private.branch_plan_change_reviews_internal(p_tenant_id,p_branch_id,v_predecessor_id,v_options));
end;
$preview$;
revoke all on function public.get_sellertray_branch_purchase_preview_service(uuid,uuid,uuid)
from public,anon,authenticated;
grant execute on function public.get_sellertray_branch_purchase_preview_service(uuid,uuid,uuid) to service_role;

-- Staged merchant purchase command. No public RPC, gateway route, scheduler
-- or runtime switch invokes it. Qualify the commercial mutation independently
-- before an approved cutover. Share exact reviewed-offer validation between
-- distinct purchase and renewal commands without exposing either to clients.
create or replace function sellertray_private.prepare_merchant_branch_commitment_internal(
  p_tenant_id uuid,p_branch_id uuid,p_offer jsonb,p_command_id uuid,p_actor_user_id uuid,
  p_predecessor_id uuid
) returns jsonb language plpgsql set search_path='' as $merchant_branch$
declare
  v_commitment jsonb;
  v_reference text;
  v_preview jsonb;
  v_master uuid;
  v_result jsonb;
  v_order_id uuid;
  v_obligation_id uuid;
  v_actual_schedule jsonb;
  v_price_id uuid;
  v_setup_price_id uuid;
  v_policy_id uuid;
  v_prior public.sellertray_branch_subscriptions%rowtype;
  v_prior_price uuid;
  v_renewal_addons jsonb;
  v_actual_addons jsonb;
  v_eligibility_at timestamptz;
  v_recovery boolean:=false;
  v_withdrawn boolean:=false;
  v_price_decision sellertray_private.branch_renewal_price_decisions%rowtype;
begin
  if p_tenant_id is null or p_branch_id is null or p_command_id is null
     or p_actor_user_id is null or jsonb_typeof(p_offer) is distinct from 'object' then
    raise exception 'Business, Branch, reviewed offer and purchase command are required' using errcode='22023';
  end if;
  -- Same Business lock as the existing first-purchase entry. Recheck
  -- membership after acquiring it; no concurrent merchant entry may create
  -- a second commitment for the same Branch.
  perform 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null for update;
  if not found or not exists(select 1 from public.tenant_members m
      where m.tenant_id=p_tenant_id and m.user_id=p_actor_user_id and m.role='owner')
    or not public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,p_actor_user_id) then
    raise exception 'Only the Business Owner can prepare this Branch purchase' using errcode='42501';
  end if;
  v_reference:='ST-BRANCH-'||upper(replace(p_tenant_id::text,'-',''))||'-'||upper(replace(p_command_id::text,'-',''));
  -- Bind reviewed offer, including exact effective price/policy identities,
  -- to the existing canonical creation fingerprint. These extra facts are
  -- not pricing inputs; the canonical creator still resolves its own facts.
  v_commitment:=jsonb_build_array(jsonb_build_object(
    'branchId',p_branch_id,'planProfileVersionId',p_offer->'planVersionId',
    'billingCycle',p_offer->'billingCycle','installmentTemplateId',p_offer->'templateId',
    'setupRequired',nullif(p_offer->>'setupPriceVersionId','') is not null,
    'reviewedOffer',p_offer));
  if p_predecessor_id is not null then
    v_commitment:=jsonb_build_array(v_commitment->0||jsonb_build_object(
      'supersedesBranchSubscriptionId',p_predecessor_id));
    if jsonb_typeof(p_offer->'addonLines')='array' and jsonb_array_length(p_offer->'addonLines')>0 then
      v_commitment:=jsonb_build_array(v_commitment->0||jsonb_build_object('addonSelections',p_offer->'addonLines'));
    end if;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-c2-commercial-order|'||p_tenant_id::text||'|'||p_command_id::text,0));
  if exists(select 1 from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id and o.creation_command_id=p_command_id) then
    -- Do not reprice, reissue, or reopen a cancelled purchase on exact replay.
    return public.create_sellertray_c2_branch_commercial_order(
      p_tenant_id,p_offer->>'currency',v_commitment,v_reference,p_command_id,'merchant',p_actor_user_id);
  end if;
  v_master:=public.resolve_sellertray_master_agreement_version_id(now());
  if v_master is null or not exists(select 1 from public.sellertray_master_agreement_acceptances a
    where a.tenant_id=p_tenant_id and a.agreement_version_id=v_master) then
    raise exception 'Accept the current SellerTray Master Agreement before preparing this purchase' using errcode='23514';
  end if;
  if p_predecessor_id is null then
    if exists(select 1 from public.sellertray_branch_subscriptions s
        where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id)
      or exists(select 1 from public.sellertray_commercial_order_price_snapshots l
        where l.tenant_id=p_tenant_id and l.branch_id=p_branch_id
          and l.line_type in ('branch_subscription','branch_setup')
          and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
            where c.tenant_id=l.tenant_id and c.commercial_order_id=l.commercial_order_id)) then
      raise exception 'This Branch already has a commercial commitment; use its existing purchase or governed renewal' using errcode='23514';
    end if;
  else
    -- Deliberately narrow first renewal slice: the existing paid native term,
    -- same plan/cycle, fulfilled setup and a currently allowed single
    -- full-payment offer. A changed price requires an explicit decision.
    -- Explicit eligible prior-price grandfathering uses the canonical snapshot.
    -- An expired paid term uses the same exact offer path but starts anew only
    -- after settlement. Provisional/suspended terms require separate review.
    select s.* into v_prior from public.sellertray_branch_subscriptions s
      where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.id=p_predecessor_id
      for share;
    -- Recheck elapsed entitlement time after acquiring the predecessor lock.
    -- The transaction start can precede a settlement in this transaction;
    -- pricing/order snapshots still use the canonical creator's own clock.
    v_eligibility_at:=clock_timestamp();
    if not found or v_prior.provenance_kind is distinct from 'commercial_order'
      or v_prior.fully_settled_at is null or v_prior.entitlement_period_end is null
      or v_prior.entitlement_period_start is null or v_prior.entitlement_period_start>v_eligibility_at
      or (v_prior.entitlement_period_end>v_eligibility_at and v_prior.lifecycle_status is distinct from 'active')
      or (v_prior.entitlement_period_end<=v_eligibility_at and v_prior.lifecycle_status not in ('active','expired')) then
      raise exception 'Renewal requires the exact active fully settled Branch subscription' using errcode='23514';
    end if;
    v_recovery:=v_prior.entitlement_period_end<=v_eligibility_at;
    v_withdrawn:=sellertray_private.branch_plan_withdrawn_internal(v_prior.plan_profile_version_id,now());
    if v_withdrawn and (p_offer->>'replacesWithdrawnPlan' is distinct from 'true'
      or v_prior.plan_profile_version_id::text=p_offer->>'planVersionId') then
      raise exception 'Withdrawn Branch plan requires a freshly reviewed replacement offer' using errcode='23514';
    end if;
    if v_recovery and (
      p_offer->>'termStartPolicy' is distinct from 'after_verified_settlement'
      or (not v_withdrawn and v_prior.plan_profile_version_id::text is distinct from p_offer->>'planVersionId')
      or not sellertray_private.branch_expired_recovery_eligible_internal(p_tenant_id,p_predecessor_id,v_eligibility_at)) then
      raise exception 'Expired Branch subscription requires an eligible freshly reviewed recovery offer' using errcode='23514';
    end if;
    select l.source_price_version_id into v_prior_price
      from public.sellertray_commercial_order_price_snapshots l
      where l.tenant_id=p_tenant_id and l.commercial_order_id=v_prior.commercial_order_id
        and l.id=v_prior.commercial_order_line_id and l.branch_id=p_branch_id
        and l.line_type='branch_subscription' and l.currency=p_offer->>'currency';
    v_renewal_addons:=sellertray_private.branch_recurring_renewal_lines_internal(p_tenant_id,p_predecessor_id,now());
    if v_prior_price is null
      or v_prior.billing_cycle is distinct from p_offer->>'billingCycle'
      or nullif(p_offer->>'setupPriceVersionId','') is not null
      or public.sellertray_branch_requires_commercial_setup(p_tenant_id,p_branch_id,null)
      or v_renewal_addons is null
      or v_renewal_addons is distinct from coalesce(p_offer->'addonLines','[]'::jsonb)
      or (jsonb_array_length(v_renewal_addons)>0 and v_prior.plan_profile_version_id::text is distinct from p_offer->>'planVersionId') then
      raise exception 'Renewal requires governed subscriber treatment for changed terms or add-ons' using errcode='23514';
    end if;
    if v_prior.plan_profile_version_id::text is distinct from p_offer->>'planVersionId'
      or v_prior_price::text is distinct from p_offer->>'subscriptionPriceVersionId'
      or sellertray_private.branch_grandfather_price_eligible_internal(p_tenant_id,p_predecessor_id,
        (p_offer->>'subscriptionPriceVersionId')::uuid,now()) then
      select d.* into v_price_decision from sellertray_private.branch_renewal_price_decisions d
        where d.tenant_id=p_tenant_id and d.predecessor_id=p_predecessor_id
        order by d.revision desc limit 1;
      if not found or v_price_decision.price_version_id is null
        or v_price_decision.price_version_id::text is distinct from p_offer->>'subscriptionPriceVersionId'
        or (v_prior.plan_profile_version_id::text is distinct from p_offer->>'planVersionId'
          and (v_price_decision.plan_impact is null or v_price_decision.plan_impact is distinct from
            sellertray_private.branch_scoped_plan_impact_internal(p_tenant_id,p_predecessor_id,(p_offer->>'planVersionId')::uuid)
            or (v_price_decision.plan_impact->>'restrictive')::boolean is distinct from false))
        or (v_prior.plan_profile_version_id::text=p_offer->>'planVersionId' and v_price_decision.plan_impact is not null) then
        raise exception 'Renewal requires governed subscriber treatment for changed terms or add-ons' using errcode='23514';
      end if;
    end if;
    if jsonb_typeof(p_offer->'installments') is distinct from 'array'
      or jsonb_array_length(p_offer->'installments')<>1 then
      raise exception 'Staged prepaid renewal requires an eligible full-payment offer' using errcode='23514';
    end if;
    if exists(select 1 from public.sellertray_branch_commercial_order_subjects s
      where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id
        and s.supersedes_branch_subscription_id=p_predecessor_id
        and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
          where c.tenant_id=s.tenant_id and c.commercial_order_id=s.commercial_order_id))
      or exists(select 1 from public.sellertray_branch_subscriptions s
        where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id
          and s.id<>p_predecessor_id and s.lifecycle_status in ('pending','provisional','active')
          and (s.entitlement_period_end is null or s.entitlement_period_end>v_eligibility_at)) then
      raise exception 'This Branch already has a pending renewal or overlapping subscription' using errcode='23514';
    end if;
  end if;
  v_preview:=public.get_sellertray_branch_purchase_preview_service(p_tenant_id,p_branch_id,p_actor_user_id);
  if (p_predecessor_id is null and not exists(select 1 from jsonb_array_elements(v_preview->'options') a where a=p_offer))
    or (p_predecessor_id is not null and (
      v_preview->'renewal'->>'predecessorId' is distinct from p_predecessor_id::text
      or not exists(select 1 from jsonb_array_elements(v_preview->'renewal'->'options') a where a=p_offer))) then
    raise exception 'Branch offer has changed; refresh and review current commercial terms' using errcode='23514';
  end if;
  if v_price_decision.id is not null
    and sellertray_private.branch_grandfather_price_eligible_internal(p_tenant_id,p_predecessor_id,v_price_decision.price_version_id,now()) then
    insert into sellertray_private.branch_grandfather_commands(tenant_id,command_id,branch_id,predecessor_id,decision_id,actor_user_id)
    values(p_tenant_id,p_command_id,p_branch_id,p_predecessor_id,v_price_decision.id,p_actor_user_id);
  end if;
  v_result:=public.create_sellertray_c2_branch_commercial_order(
    p_tenant_id,p_offer->>'currency',v_commitment,v_reference,p_command_id,'merchant',p_actor_user_id);
  v_order_id:=(v_result->>'commercialOrderId')::uuid;
  v_obligation_id:=(v_result->'subjects'->0->>'installmentObligationId')::uuid;
  select l.source_price_version_id into strict v_price_id
    from public.sellertray_commercial_order_price_snapshots l
    where l.tenant_id=p_tenant_id and l.commercial_order_id=v_order_id
      and l.branch_id=p_branch_id and l.line_type='branch_subscription';
  select l.source_price_version_id into v_setup_price_id
    from public.sellertray_commercial_order_price_snapshots l
    where l.tenant_id=p_tenant_id and l.commercial_order_id=v_order_id
      and l.branch_id=p_branch_id and l.line_type='branch_setup';
  select c.policy_version_id into strict v_policy_id
    from public.sellertray_installment_contract_snapshots c
    where c.tenant_id=p_tenant_id and c.commercial_order_id=v_order_id
      and c.installment_obligation_id=v_obligation_id;
  select jsonb_agg(jsonb_build_object('sequence',s.sequence_no,'amount',s.amount_due,
      'percentage',s.percentage,'dueOffsetDays',case when s.due_at is null then null
        else extract(epoch from s.due_at-o.ordered_at)/86400 end)
      order by s.sequence_no) into v_actual_schedule
    from public.sellertray_commercial_installment_schedule s
    join public.sellertray_commercial_orders o on o.tenant_id=s.tenant_id and o.id=v_order_id
    where s.tenant_id=p_tenant_id and s.installment_obligation_id=v_obligation_id;
  select coalesce(jsonb_agg(jsonb_build_object('addonVersionId',l.addon_version_id,
    'billingCycle',l.billing_cycle,'priceVersionId',l.source_price_version_id,'amount',l.gross_amount,
    'displayName',l.description_snapshot) order by l.addon_version_id),'[]'::jsonb) into v_actual_addons
  from public.sellertray_commercial_order_price_snapshots l
  where l.tenant_id=p_tenant_id and l.commercial_order_id=v_order_id and l.branch_id=p_branch_id and l.line_type='branch_addon';
  -- Check the persisted commercial authority, not merely the preview. Any
  -- difference (including a concurrent configuration publication) aborts
  -- the entire purchase and its processing registration.
  if v_price_id is distinct from (p_offer->>'subscriptionPriceVersionId')::uuid
    or v_setup_price_id is distinct from (p_offer->>'setupPriceVersionId')::uuid
    or v_policy_id is distinct from (p_offer->>'installmentPolicyVersionId')::uuid
    or (v_result->>'totalGrossAmount')::numeric is distinct from (p_offer->>'totalAmount')::numeric
    or v_actual_schedule is distinct from p_offer->'installments'
    or v_actual_addons is distinct from coalesce(p_offer->'addonLines','[]'::jsonb)
    or v_result->'subjects'->0->>'installmentTemplateId' is distinct from p_offer->>'templateId' then
    raise exception 'Branch offer changed during purchase preparation; refresh and review current commercial terms' using errcode='23514';
  end if;
  if v_price_decision.id is not null then
    insert into sellertray_private.branch_renewal_price_receipts(tenant_id,commercial_order_id,decision_id,withdrawn_plan_replacement)
    values(p_tenant_id,v_order_id,v_price_decision.id,v_withdrawn and v_price_decision.plan_impact is not null);
  end if;
  return v_result;
end;
$merchant_branch$;
revoke all on function sellertray_private.prepare_merchant_branch_commitment_internal(uuid,uuid,jsonb,uuid,uuid,uuid)
from public,anon,authenticated,service_role;

create or replace function sellertray_private.create_merchant_branch_purchase_internal(
  p_tenant_id uuid,p_branch_id uuid,p_offer jsonb,p_command_id uuid,p_actor_user_id uuid
) returns jsonb language sql set search_path='' as $purchase$
  select sellertray_private.prepare_merchant_branch_commitment_internal(
    p_tenant_id,p_branch_id,p_offer,p_command_id,p_actor_user_id,null::uuid);
$purchase$;
revoke all on function sellertray_private.create_merchant_branch_purchase_internal(uuid,uuid,jsonb,uuid,uuid)
from public,anon,authenticated,service_role;

create or replace function sellertray_private.create_merchant_branch_renewal_internal(
  p_tenant_id uuid,p_branch_id uuid,p_predecessor_id uuid,p_offer jsonb,p_command_id uuid,p_actor_user_id uuid
) returns jsonb language plpgsql set search_path='' as $renewal$
begin
  if p_predecessor_id is null then
    raise exception 'Exact predecessor subscription is required' using errcode='22023';
  end if;
  return sellertray_private.prepare_merchant_branch_commitment_internal(
    p_tenant_id,p_branch_id,p_offer,p_command_id,p_actor_user_id,p_predecessor_id);
end;
$renewal$;
revoke all on function sellertray_private.create_merchant_branch_renewal_internal(uuid,uuid,uuid,jsonb,uuid,uuid)
from public,anon,authenticated,service_role;

commit;
