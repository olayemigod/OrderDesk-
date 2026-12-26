-- Forward-only: identify an existing Agreement Package exception by its exact
-- processing row and record an immutable idempotency receipt for every Admin retry.
-- No historical replay, role assignment, producer, scheduler or provider activity.
begin;

create table public.sellertray_agreement_recovery_commands (
  command_id uuid primary key,
  tenant_id uuid not null,
  processing_id uuid not null,
  commercial_order_id uuid not null,
  actor_user_id uuid not null,
  reason text not null check (char_length(reason) between 6 and 1000),
  result jsonb not null check (jsonb_typeof(result)='object'),
  created_at timestamptz not null default now()
);

-- Evidence outlives the mutable processing projection. Its exact tenant/order/
-- subject/actor facts are written only by the scoped command below.
alter table public.sellertray_agreement_recovery_commands enable row level security;
revoke all on table public.sellertray_agreement_recovery_commands from public,anon,authenticated,service_role;
create trigger prevent_sellertray_agreement_recovery_command_mutation
before update or delete on public.sellertray_agreement_recovery_commands
for each row execute function public.prevent_sellertray_commercial_history_mutation();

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
    'orderReference',q.order_reference,
    'installmentAmount',q.installment_amount,
    'installmentCurrency',q.installment_currency,
    'branchName',q.branch_name,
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
    select p.*,o.order_reference,io.obligated_amount as installment_amount,
      io.currency as installment_currency,b.name as branch_name,
      case p.status when 'manual_attention' then 0 when 'retryable' then 1 when 'pending' then 2 else 3 end as sort_rank
    from public.sellertray_agreement_package_processing p
    join public.sellertray_commercial_orders o on o.tenant_id=p.tenant_id and o.id=p.commercial_order_id
    left join public.sellertray_commercial_installment_obligations io
      on io.tenant_id=p.tenant_id and io.commercial_order_id=p.commercial_order_id and io.id=p.installment_obligation_id
    left join public.branches b on b.tenant_id=p.tenant_id and b.id=io.branch_id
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

create or replace function public.reconcile_sellertray_agreement_processing_subject_admin(
  p_tenant_id uuid,
  p_processing_id uuid,
  p_actor_user_id uuid,
  p_reason text,
  p_command_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_reason text := btrim(coalesce(p_reason,''));
  v_existing public.sellertray_agreement_recovery_commands%rowtype;
  v_processing public.sellertray_agreement_package_processing%rowtype;
  v_result jsonb;
begin
  -- Authorize on every call (including replay); actor is the verified AAL2
  -- identity at the Edge boundary, never a caller-supplied merchant identity.
  if p_tenant_id is null or p_processing_id is null or p_command_id is null then
    raise exception 'Business, Agreement Package exception and command are required' using errcode='22023';
  end if;
  if p_actor_user_id is null or not public.platform_admin_has_capability(
    p_actor_user_id,'admin.agreements.recover',p_tenant_id,now()
  ) or not public.platform_admin_has_capability(p_actor_user_id,'admin.agreements.read',p_tenant_id,now()) then
    raise exception 'Agreement reconciliation capability required' using errcode='42501';
  end if;
  if char_length(v_reason) not between 6 and 1000 then
    raise exception 'Agreement reconciliation reason must be between 6 and 1000 characters' using errcode='22023';
  end if;

  -- Serialize commands globally before reading their immutable receipt. Different
  -- commands on the same subject then serialize on the canonical commercial order.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-agreement-recovery-command:'||p_command_id::text,0));
  select c.* into v_existing from public.sellertray_agreement_recovery_commands c
  where c.command_id=p_command_id;
  if found then
    if v_existing.tenant_id<>p_tenant_id or v_existing.processing_id<>p_processing_id
      or v_existing.actor_user_id<>p_actor_user_id or v_existing.reason<>v_reason then
      raise exception 'Agreement recovery command is already used for different facts' using errcode='23505';
    end if;
    return v_existing.result || jsonb_build_object('idempotentReplay',true);
  end if;

  if not exists (select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
    raise exception 'Active Business is required for Agreement Package recovery' using errcode='23514';
  end if;

  -- A supplied processing ID can never select another Business or an alternative
  -- installment obligation on the same order. Re-read after locking the order.
  select p.* into v_processing from public.sellertray_agreement_package_processing p
  where p.tenant_id=p_tenant_id and p.id=p_processing_id;
  if not found then
    raise exception 'Agreement Package exception not found for this Business' using errcode='P0002';
  end if;
  perform public.lock_sellertray_commercial_order(v_processing.tenant_id,v_processing.commercial_order_id);
  select p.* into v_processing from public.sellertray_agreement_package_processing p
  where p.tenant_id=p_tenant_id and p.id=p_processing_id
  for update;
  if not found or v_processing.status not in ('retryable','manual_attention') then
    raise exception 'No recoverable Agreement Package exception is registered for this subject' using errcode='P0002';
  end if;
  if exists (select 1 from public.sellertray_commercial_purchase_cancellations c
    where c.tenant_id=v_processing.tenant_id and c.commercial_order_id=v_processing.commercial_order_id) then
    raise exception 'Cancelled purchases cannot be recovered' using errcode='23514';
  end if;

  v_result := public.ensure_sellertray_agreement_package_managed(
    v_processing.tenant_id,v_processing.commercial_order_id,
    v_processing.installment_obligation_id,v_processing.orchestration_actor_user_id
  ) || jsonb_build_object('processingId',v_processing.id);

  -- Preserve the result even when orchestration stays retryable or needs manual
  -- attention. Network replay is not a fresh attempt and must not write audit twice.
  insert into public.sellertray_agreement_recovery_commands(
    command_id,tenant_id,processing_id,commercial_order_id,actor_user_id,reason,result
  ) values (
    p_command_id,p_tenant_id,v_processing.id,v_processing.commercial_order_id,
    p_actor_user_id,v_reason,v_result
  );
  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(p_actor_user_id,p_tenant_id,'sellertray_agreement_package_reconciled',jsonb_build_object(
    'commandId',p_command_id,
    'commercialOrderId',v_processing.commercial_order_id,
    'processingId',v_processing.id,
    'installmentObligationId',v_processing.installment_obligation_id,
    'resultStatus',v_result->>'status',
    'processingStatus',v_result->>'processingStatus',
    'reason',v_reason
  ));

  return v_result || jsonb_build_object('idempotentReplay',false);
end;
$$;

revoke all on function public.get_sellertray_agreement_processing_admin(uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.get_sellertray_agreement_processing_admin(uuid,uuid,text,integer) to service_role;
revoke all on function public.reconcile_sellertray_agreement_processing_subject_admin(uuid,uuid,uuid,text,uuid) from public,anon,authenticated;
grant execute on function public.reconcile_sellertray_agreement_processing_subject_admin(uuid,uuid,uuid,text,uuid) to service_role;

-- The deployed v10 gateway still uses the order-only compatibility RPC. Do not
-- revoke it until a separately approved, coordinated gateway transition.
commit;
