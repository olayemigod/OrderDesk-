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

create or replace function sellertray_private.process_next_agreement_package_internal(
  p_tenant_id uuid
) returns jsonb language plpgsql set search_path='' as $fn$
declare
  v_processing public.sellertray_agreement_package_processing%rowtype;
  v_form public.sellertray_commercial_order_forms%rowtype;
  v_id uuid;
  v_master uuid;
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

  -- Never issue a new form under an unaccepted Master. An already-issued C2
  -- form retains its pinned version; preparation cannot substitute acceptance.
  if v_form.id is null or v_form.required_master_agreement_version_id is null then
    v_master:=public.resolve_sellertray_master_agreement_version_id(now());
    if v_master is null then v_code:='master_agreement_missing';
    elsif not exists(select 1 from public.sellertray_master_agreement_acceptances a
      where a.tenant_id=p_tenant_id and a.agreement_version_id=v_master) then
      v_code:='master_acceptance_required';
    end if;
    if v_code is not null then
      update public.sellertray_agreement_package_processing set status='retryable',
        last_result_code=v_code,last_error_detail=null,next_retry_at=now()+interval '6 hours',
        resolved_at=null,updated_at=now()
      where id=v_id and tenant_id=p_tenant_id;
      return jsonb_build_object('processed',1,'processingId',v_id,'processingStatus','retryable','status',v_code);
    end if;
  end if;

  v_result:=public.ensure_sellertray_agreement_package_managed(
    v_processing.tenant_id,v_processing.commercial_order_id,
    v_processing.installment_obligation_id,v_processing.orchestration_actor_user_id);
  return v_result||jsonb_build_object('processed',1,'processingId',v_id);
end;
$fn$;

revoke all on function sellertray_private.register_agreement_processing_internal(uuid,uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function sellertray_private.process_next_agreement_package_internal(uuid) from public,anon,authenticated,service_role;

commit;
