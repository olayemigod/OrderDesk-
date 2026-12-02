begin;

-- C2-6: only an evidence-free, unpaid purchase can be cancelled here.
-- Do not extinguish a paid obligation, refund money, change access, or
-- reopen first purchase. The cancellation is a separate immutable fact.
alter table public.sellertray_commercial_recovery_reviews
  add constraint sellertray_recovery_review_subject_key unique (tenant_id,commercial_order_id,request_id,id);
create table public.sellertray_commercial_purchase_cancellations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  commercial_order_id uuid not null,
  request_id uuid not null,
  review_id uuid not null,
  command_id uuid not null unique,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  reason text not null check (char_length(btrim(reason)) between 6 and 1000),
  assessment_snapshot jsonb not null check (
    jsonb_typeof(assessment_snapshot)='object'
    and assessment_snapshot @> '{"reviewCode":"review_unpaid_purchase","providerVerificationRequired":false,"hasEntitlementEvidence":false,"hasConfirmedContractEvidence":false,"hasSetupEvidence":false,"runtimeCutoverActive":false}'::jsonb
  ),
  cancelled_at timestamptz not null default clock_timestamp(),
  unique(tenant_id,commercial_order_id),
  foreign key(tenant_id,commercial_order_id,request_id,review_id)
    references public.sellertray_commercial_recovery_reviews(tenant_id,commercial_order_id,request_id,id) on delete restrict
);
alter table public.sellertray_commercial_purchase_cancellations enable row level security;
revoke all on public.sellertray_commercial_purchase_cancellations from public,anon,authenticated,service_role;
grant select,insert on public.sellertray_commercial_purchase_cancellations to service_role;
create trigger prevent_sellertray_purchase_cancellation_mutation
before update or delete on public.sellertray_commercial_purchase_cancellations
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Defense at persistence, including service-role writes. Preserve existing
-- invalid-subject validation: an absent parent is handled by existing FKs.
-- Do not lock checkout/appointment child rows before their parent order.
create function public.guard_sellertray_cancelled_purchase_evidence()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
declare
  v_row jsonb:=to_jsonb(new);
  v_tenant uuid:=(v_row->>'tenant_id')::uuid;
  v_order uuid:=(v_row->>'commercial_order_id')::uuid;
  v_related uuid;
  v_subject uuid;
begin
  if tg_table_name='sellertray_order_form_confirmations' then
    select f.commercial_order_id into v_related
    from public.sellertray_commercial_order_forms f
    where f.tenant_id=v_tenant and f.id=(v_row->>'order_form_id')::uuid;
  elsif tg_table_name='sellertray_commercial_agreement_acceptances' then
    select a.commercial_order_id into v_related
    from public.sellertray_commercial_agreements a
    where a.tenant_id=v_tenant and a.id=(v_row->>'agreement_id')::uuid;
  elsif tg_table_name='sellertray_branch_subscription_addons' then
    select s.commercial_order_id into v_related
    from public.sellertray_branch_subscriptions s
    where s.tenant_id=v_tenant and s.id=(v_row->>'branch_subscription_id')::uuid;
  end if;
  for v_subject in select distinct subject from unnest(array[v_order,v_related]) x(subject)
    where subject is not null order by subject
  loop
    perform 1 from public.sellertray_commercial_orders o
    where o.tenant_id=v_tenant and o.id=v_subject for update;
    if exists (select 1 from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=v_tenant and c.commercial_order_id=v_subject) then
      raise exception 'Cancelled commercial purchase cannot receive new commercial commitments' using errcode='23514';
    end if;
  end loop;
  return new;
end;
$$;
revoke all on function public.guard_sellertray_cancelled_purchase_evidence() from public,anon,authenticated,service_role;

create trigger aa_guard_cancelled_purchase_evidence before insert on public.billing_checkout_sessions
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_adjustments
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_direct_payment_confirmations
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_installment_payment_confirmations
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_entitlement_events
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_order_forms
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_agreements
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_order_form_confirmations
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_agreement_acceptances
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_setup_appointments
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_branch_setup_readiness
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_branch_subscriptions
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_branch_subscription_addons
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_order_price_snapshots
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();
create trigger aa_guard_cancelled_purchase_evidence before insert on public.sellertray_commercial_installment_obligations
for each row execute function public.guard_sellertray_cancelled_purchase_evidence();

-- Internal only; the Admin transport must require verified identity/AAL2.
-- A prior review is not permission to execute against later facts.
create function public.cancel_sellertray_unpaid_commercial_purchase_internal(
  p_tenant_id uuid,p_commercial_order_id uuid,p_review_id uuid,
  p_command_id uuid,p_reason text,p_actor_user_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
  v_reason text:=btrim(coalesce(p_reason,''));
  v_review public.sellertray_commercial_recovery_reviews%rowtype;
  v_request public.sellertray_commercial_recovery_requests%rowtype;
  v_cancel public.sellertray_commercial_purchase_cancellations%rowtype;
  v_snapshot jsonb;
  v_replay boolean:=false;
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_review_id is null
     or p_command_id is null or p_actor_user_id is null or char_length(v_reason) not between 6 and 1000 then
    raise exception 'Business, purchase, review, command and cancellation reason are required' using errcode='22023';
  end if;
  if not public.platform_admin_has_capability(p_actor_user_id,'admin.installments.manage',p_tenant_id,now()) then
    raise exception 'Commercial installment management capability required' using errcode='42501';
  end if;
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-purchase-cancel|'||p_command_id::text,0));
  select c.* into v_cancel from public.sellertray_commercial_purchase_cancellations c where c.command_id=p_command_id;
  if found then
    if v_cancel.tenant_id is distinct from p_tenant_id
       or v_cancel.commercial_order_id is distinct from p_commercial_order_id
       or v_cancel.review_id is distinct from p_review_id
       or v_cancel.actor_user_id is distinct from p_actor_user_id
       or v_cancel.reason is distinct from v_reason then
      raise exception 'Cancellation command id already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    if exists(select 1 from public.sellertray_commercial_purchase_cancellations c
       where c.tenant_id=p_tenant_id and c.commercial_order_id=p_commercial_order_id) then
      raise exception 'Commercial purchase is already cancelled' using errcode='23514';
    end if;
    select q.* into v_review from public.sellertray_commercial_recovery_reviews q
    where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id and q.id=p_review_id;
    if not found or v_review.outcome<>'unpaid_candidate' then
      raise exception 'Current unpaid candidate review is required' using errcode='23514';
    end if;
    if v_review.id is distinct from (
      select q.id from public.sellertray_commercial_recovery_reviews q
      where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id
      order by q.reviewed_at desc,q.id desc limit 1
    ) then
      raise exception 'Current unpaid candidate review is required' using errcode='23514';
    end if;
    select q.* into strict v_request from public.sellertray_commercial_recovery_requests q
    where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id and q.id=v_review.request_id;
    if v_request.requested_action<>'cancel' then
      raise exception 'Replacement requests require the replacement authority' using errcode='23514';
    end if;
    if v_request.id is distinct from (
      select q.id from public.sellertray_commercial_recovery_requests q
      where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id
      order by q.requested_at desc,q.id desc limit 1
    ) then
      raise exception 'Current recovery request is required' using errcode='23514';
    end if;

    v_snapshot:=public.assess_sellertray_commercial_purchase_recovery_internal(p_tenant_id,p_commercial_order_id);
    if v_snapshot is distinct from v_review.assessment_snapshot
       or v_snapshot->>'reviewCode' is distinct from 'review_unpaid_purchase'
       or v_snapshot->>'providerVerificationRequired' is distinct from 'false'
       or v_snapshot->>'hasEntitlementEvidence' is distinct from 'false'
       or v_snapshot->>'hasConfirmedContractEvidence' is distinct from 'false'
       or v_snapshot->>'hasSetupEvidence' is distinct from 'false'
       or exists(select 1 from public.sellertray_branch_subscriptions b
          where b.tenant_id=p_tenant_id and b.commercial_order_id=p_commercial_order_id) then
      raise exception 'Commercial recovery evidence changed or requires further review' using errcode='23514';
    end if;
    insert into public.sellertray_commercial_purchase_cancellations(
      tenant_id,commercial_order_id,request_id,review_id,command_id,actor_user_id,reason,assessment_snapshot
    ) values(p_tenant_id,p_commercial_order_id,v_request.id,v_review.id,p_command_id,p_actor_user_id,v_reason,v_snapshot)
    returning * into strict v_cancel;
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'sellertray_commercial_purchase_cancelled',
      jsonb_build_object('commercialOrderId',p_commercial_order_id,'requestId',v_request.id,
        'reviewId',v_review.id,'cancellationId',v_cancel.id,'commandId',p_command_id,'reason',v_reason));
  end if;
  return jsonb_build_object('cancellationId',v_cancel.id,'commercialOrderId',v_cancel.commercial_order_id,
    'status','cancelled','cancelledAt',v_cancel.cancelled_at,'idempotentReplay',v_replay,
    'replacementAuthorized',false,'runtimeCutoverActive',false);
end;
$$;
revoke all on function public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid)
  from public,anon,authenticated;
grant execute on function public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid) to service_role;

-- Separate disposition from the immutable historical financial amounts.
-- Consumers must NOT infer paid/settled from cancellation.
create function public.get_sellertray_commercial_purchase_disposition_internal(p_tenant_id uuid,p_commercial_order_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path=''
as $$
declare
  v_c public.sellertray_commercial_purchase_cancellations%rowtype;
  v_settlement jsonb;
begin
  v_settlement:=public.get_sellertray_commercial_settlement_state(p_tenant_id,p_commercial_order_id);
  select c.* into v_c from public.sellertray_commercial_purchase_cancellations c
  where c.tenant_id=p_tenant_id and c.commercial_order_id=p_commercial_order_id;
  return jsonb_build_object('commercialOrderId',p_commercial_order_id,
    'purchaseDisposition',case when v_c.id is null then 'open' else 'cancelled' end,
    'cancellationId',v_c.id,'cancelledAt',v_c.cancelled_at,
    'collectibleOutstandingAmount',case when v_c.id is null then (v_settlement->>'outstandingAmount')::numeric else 0 end,
    'historicalSettlement',v_settlement,'replacementAuthorized',false,'runtimeCutoverActive',false);
end;
$$;
revoke all on function public.get_sellertray_commercial_purchase_disposition_internal(uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_sellertray_commercial_purchase_disposition_internal(uuid,uuid) to service_role;
commit;
