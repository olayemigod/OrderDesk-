begin;

-- C2-6: an Owner's request is historical evidence, never a cancellation,
-- replacement, collection authorization or entitlement transition.
create table public.sellertray_commercial_recovery_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  commercial_order_id uuid not null,
  command_id uuid not null unique,
  requested_by_user_id uuid not null references auth.users(id) on delete restrict,
  requested_action text not null check (requested_action in ('cancel','replace')),
  reason text not null check (char_length(btrim(reason)) between 6 and 1000),
  assessment_snapshot jsonb not null check (
    jsonb_typeof(assessment_snapshot)='object'
    and assessment_snapshot @> '{"requiresAuthorizedReview":true,"cancellationAuthorized":false,"replacementAuthorized":false,"runtimeCutoverActive":false}'::jsonb
  ),
  requested_at timestamptz not null default clock_timestamp(),
  foreign key (tenant_id,commercial_order_id)
    references public.sellertray_commercial_orders(tenant_id,id) on delete restrict
);
create index sellertray_commercial_recovery_requests_order_idx
  on public.sellertray_commercial_recovery_requests(tenant_id,commercial_order_id,requested_at desc);
alter table public.sellertray_commercial_recovery_requests enable row level security;
revoke all on public.sellertray_commercial_recovery_requests from public,anon,authenticated,service_role;
grant select,insert on public.sellertray_commercial_recovery_requests to service_role;
create trigger prevent_sellertray_commercial_recovery_request_mutation
before update or delete on public.sellertray_commercial_recovery_requests
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Internal only. A future Edge entry point must derive actor from verified
-- identity, never accept a client-provided actor ID. No Edge route yet.
create function public.request_sellertray_commercial_purchase_recovery_internal(
  p_tenant_id uuid,
  p_commercial_order_id uuid,
  p_command_id uuid,
  p_requested_action text,
  p_reason text,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
  v_action text:=lower(btrim(coalesce(p_requested_action,'')));
  v_reason text:=btrim(coalesce(p_reason,''));
  v_request public.sellertray_commercial_recovery_requests%rowtype;
  v_snapshot jsonb;
  v_replay boolean:=false;
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_command_id is null
     or p_actor_user_id is null or v_action not in ('cancel','replace')
     or char_length(v_reason) not between 6 and 1000 then
    raise exception 'Business, purchase, recovery action, command and reason are required' using errcode='22023';
  end if;

  if not exists (select 1 from public.tenant_members m
    where m.tenant_id=p_tenant_id and m.user_id=p_actor_user_id and m.role='owner') then
    raise exception 'Only the Business Owner can request purchase recovery' using errcode='42501';
  end if;
  if not exists (select 1 from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id) then
    raise exception 'Commercial purchase not found for this Business' using errcode='22023';
  end if;

  -- Global command identity, followed by the existing commercial order lock.
  -- This serializes the request against already-locking settlement paths;
  -- it is NOT proof that all competing commercial writers share the lock.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('sellertray-recovery-request|'||p_command_id::text,0));
  select q.* into v_request from public.sellertray_commercial_recovery_requests q
  where q.command_id=p_command_id;
  if found then
    if v_request.tenant_id is distinct from p_tenant_id
       or v_request.commercial_order_id is distinct from p_commercial_order_id
       or v_request.requested_by_user_id is distinct from p_actor_user_id
       or v_request.requested_action is distinct from v_action
       or v_request.reason is distinct from v_reason then
      raise exception 'Recovery request command id already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
    v_snapshot:=public.assess_sellertray_commercial_purchase_recovery_internal(
      p_tenant_id,p_commercial_order_id);
    insert into public.sellertray_commercial_recovery_requests(
      tenant_id,commercial_order_id,command_id,requested_by_user_id,
      requested_action,reason,assessment_snapshot
    ) values(p_tenant_id,p_commercial_order_id,p_command_id,p_actor_user_id,
      v_action,v_reason,v_snapshot)
    returning * into strict v_request;
  end if;

  return jsonb_build_object(
    'requestId',v_request.id,'tenantId',v_request.tenant_id,
    'commercialOrderId',v_request.commercial_order_id,
    'requestedAction',v_request.requested_action,'requestedAt',v_request.requested_at,
    'assessmentAtRequest',v_request.assessment_snapshot,
    'idempotentReplay',v_replay,'requiresAuthorizedReview',true,
    'cancellationAuthorized',false,'replacementAuthorized',false,
    'runtimeCutoverActive',false
  );
end;
$$;
revoke all on function public.request_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,text,text,uuid)
  from public,anon,authenticated;
grant execute on function public.request_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,text,text,uuid)
  to service_role;
commit;
