begin;

-- Internal replacement authority. Never reuse the ordinary initial purchase
-- guard to pretend that the historical initial order did not exist.
-- Only the replacement command may execute a replace-intent cancellation.
create function public.execute_sellertray_unpaid_purchase_disposition_internal(
  p_tenant_id uuid,p_commercial_order_id uuid,p_review_id uuid,
  p_command_id uuid,p_reason text,p_actor_user_id uuid,p_requested_action text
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
     or p_command_id is null or p_actor_user_id is null or char_length(v_reason) not between 6 and 1000
     or p_requested_action is null or p_requested_action not in ('cancel','replace') then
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
    if not exists(select 1 from public.sellertray_commercial_recovery_requests q where q.id=v_cancel.request_id and q.requested_action=p_requested_action) then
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
    if v_request.requested_action<>p_requested_action then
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
revoke all on function public.execute_sellertray_unpaid_purchase_disposition_internal(uuid,uuid,uuid,uuid,text,uuid,text)
  from public,anon,authenticated,service_role;

create or replace function public.cancel_sellertray_unpaid_commercial_purchase_internal(
  p_tenant_id uuid,p_commercial_order_id uuid,p_review_id uuid,
  p_command_id uuid,p_reason text,p_actor_user_id uuid
)
returns jsonb language sql security definer set search_path=''
as $$
  select public.execute_sellertray_unpaid_purchase_disposition_internal(
    p_tenant_id,p_commercial_order_id,p_review_id,p_command_id,p_reason,p_actor_user_id,'cancel')
$$;
revoke all on function public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid)
  from public,anon,authenticated;
grant execute on function public.cancel_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid) to service_role;

alter table public.sellertray_commercial_purchase_cancellations
  add constraint sellertray_purchase_cancellation_subject_key unique(tenant_id,commercial_order_id,id);

create table public.sellertray_commercial_purchase_replacements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  original_order_id uuid not null,
  replacement_order_id uuid not null,
  cancellation_id uuid not null,
  request_id uuid not null,
  review_id uuid not null,
  command_id uuid not null unique,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  reason text not null check(char_length(btrim(reason)) between 6 and 1000),
  purchase_selection jsonb not null check(jsonb_typeof(purchase_selection)='object'),
  created_at timestamptz not null default clock_timestamp(),
  unique(tenant_id,original_order_id),
  unique(tenant_id,replacement_order_id),
  check(original_order_id<>replacement_order_id),
  foreign key(tenant_id,original_order_id,cancellation_id)
    references public.sellertray_commercial_purchase_cancellations(tenant_id,commercial_order_id,id) on delete restrict,
  foreign key(tenant_id,original_order_id,request_id,review_id)
    references public.sellertray_commercial_recovery_reviews(tenant_id,commercial_order_id,request_id,id) on delete restrict,
  foreign key(tenant_id,replacement_order_id)
    references public.sellertray_commercial_orders(tenant_id,id) on delete restrict
);
alter table public.sellertray_commercial_purchase_replacements enable row level security;
revoke all on public.sellertray_commercial_purchase_replacements from public,anon,authenticated,service_role;
grant select on public.sellertray_commercial_purchase_replacements to service_role;
create trigger prevent_sellertray_purchase_replacement_mutation
before update or delete on public.sellertray_commercial_purchase_replacements
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- New draft at current governed prices and installment policy. Owner must
-- confirm the new Order Form, even if the Master Agreement is unchanged.
-- No active status, subscription period or historical payment is rewritten.
create function public.replace_sellertray_unpaid_commercial_purchase_internal(
  p_tenant_id uuid,p_original_order_id uuid,p_review_id uuid,p_command_id uuid,
  p_plan_code text,p_branch_ids uuid[],p_reason text,p_actor_user_id uuid
)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_plan text:=btrim(coalesce(p_plan_code,''));
  v_reason text:=btrim(coalesce(p_reason,''));
  v_branches uuid[];
  v_selection jsonb;
  v_original public.sellertray_commercial_orders%rowtype;
  v_review public.sellertray_commercial_recovery_reviews%rowtype;
  v_request public.sellertray_commercial_recovery_requests%rowtype;
  v_cancel public.sellertray_commercial_purchase_cancellations%rowtype;
  v_link public.sellertray_commercial_purchase_replacements%rowtype;
  v_snapshot jsonb;
  v_subscription_price public.sellertray_commercial_price_versions%rowtype;
  v_setup_price public.sellertray_commercial_price_versions%rowtype;
  v_order_id uuid;
  v_obligation_id uuid;
  v_ordered_at timestamptz;
  v_total numeric(18,2);
  v_line integer:=2;
  v_branch record;
  v_replay boolean:=false;
begin
  if p_tenant_id is null or p_original_order_id is null or p_review_id is null
     or p_command_id is null or p_actor_user_id is null or v_plan=''
     or char_length(v_reason) not between 6 and 1000
     or p_branch_ids is null or cardinality(p_branch_ids)=0 then
    raise exception 'Business, purchase, review, command, plan, Branches and replacement reason are required' using errcode='22023';
  end if;
  select array_agg(distinct x order by x) into v_branches from unnest(p_branch_ids) x where x is not null;
  if v_branches is null or cardinality(v_branches)<>cardinality(p_branch_ids) then
    raise exception 'Branch selection contains duplicates or missing identities' using errcode='22023';
  end if;
  v_selection:=jsonb_build_object('planCode',v_plan,'branchIds',to_jsonb(v_branches));
  if not public.platform_admin_has_capability(p_actor_user_id,'admin.installments.manage',p_tenant_id,now()) then
    raise exception 'Commercial installment management capability required' using errcode='42501';
  end if;

  -- Tenant before order, then command. Ordinary initial purchase is serialized
  -- on the same tenant row; concurrent different-reference successors cannot fork.
  perform 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null for update;
  if not found then raise exception 'Active Business is required for replacement' using errcode='23514'; end if;
  perform public.lock_sellertray_commercial_order(p_tenant_id,p_original_order_id);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-purchase-replace|'||p_command_id::text,0));
  select l.* into v_link from public.sellertray_commercial_purchase_replacements l where l.command_id=p_command_id;
  if found then
    if v_link.tenant_id is distinct from p_tenant_id or v_link.original_order_id is distinct from p_original_order_id
       or v_link.review_id is distinct from p_review_id or v_link.actor_user_id is distinct from p_actor_user_id
       or v_link.reason is distinct from v_reason or v_link.purchase_selection is distinct from v_selection then
      raise exception 'Replacement command id already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    if exists(select 1 from public.sellertray_commercial_purchase_replacements l
      where l.tenant_id=p_tenant_id and l.original_order_id=p_original_order_id) then
      raise exception 'Commercial purchase already has a replacement' using errcode='23514';
    end if;
    select o.* into strict v_original from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id and o.id=p_original_order_id;
    if not exists(select 1 from public.sellertray_commercial_order_price_snapshots s
      where s.tenant_id=p_tenant_id and s.commercial_order_id=p_original_order_id
        and s.line_type='subscription' and s.billing_cycle='yearly') then
      raise exception 'Replacement requires a governed initial annual purchase' using errcode='23514';
    end if;
    -- Every other subscription purchase must be a cancelled ancestor of the
    -- exact original, never an unrelated cancelled or live purchase.
    if exists (
      with recursive ancestors(id) as (
        select p_original_order_id
        union
        select l.original_order_id from public.sellertray_commercial_purchase_replacements l
        join ancestors a on a.id=l.replacement_order_id where l.tenant_id=p_tenant_id
      )
      select 1 from public.sellertray_commercial_orders o
      join public.sellertray_commercial_order_price_snapshots s on s.tenant_id=o.tenant_id and s.commercial_order_id=o.id and s.line_type='subscription'
      where o.tenant_id=p_tenant_id and o.id<>p_original_order_id and (
        not exists(select 1 from ancestors a where a.id=o.id)
        or not exists(select 1 from public.sellertray_commercial_purchase_cancellations c
          where c.tenant_id=p_tenant_id and c.commercial_order_id=o.id)
      )
    ) then
      raise exception 'Replacement cannot create a competing subscription purchase' using errcode='23514';
    end if;

    select q.* into v_review from public.sellertray_commercial_recovery_reviews q
    where q.tenant_id=p_tenant_id and q.commercial_order_id=p_original_order_id and q.id=p_review_id;
    if not found or v_review.outcome<>'unpaid_candidate' or v_review.id is distinct from (
      select q.id from public.sellertray_commercial_recovery_reviews q
      where q.tenant_id=p_tenant_id and q.commercial_order_id=p_original_order_id
      order by q.reviewed_at desc,q.id desc limit 1
    ) then
      raise exception 'Current unpaid candidate review is required' using errcode='23514';
    end if;
    select q.* into strict v_request from public.sellertray_commercial_recovery_requests q
    where q.tenant_id=p_tenant_id and q.commercial_order_id=p_original_order_id and q.id=v_review.request_id;
    if v_request.requested_action<>'replace' or v_request.id is distinct from (
      select q.id from public.sellertray_commercial_recovery_requests q
      where q.tenant_id=p_tenant_id and q.commercial_order_id=p_original_order_id
      order by q.requested_at desc,q.id desc limit 1
    ) then
      raise exception 'Current Owner replacement request is required' using errcode='23514';
    end if;
    if not exists(select 1 from public.tenant_members m where m.tenant_id=p_tenant_id
      and m.user_id=v_request.requested_by_user_id and m.role='owner') then
      raise exception 'Replacement request must remain authorized by the Business Owner' using errcode='42501';
    end if;
    v_snapshot:=public.assess_sellertray_commercial_purchase_recovery_internal(p_tenant_id,p_original_order_id);
    if v_snapshot is distinct from v_review.assessment_snapshot
       or v_snapshot->>'reviewCode' is distinct from 'review_unpaid_purchase'
       or v_snapshot->>'providerVerificationRequired' is distinct from 'false'
       or v_snapshot->>'hasEntitlementEvidence' is distinct from 'false'
       or v_snapshot->>'hasConfirmedContractEvidence' is distinct from 'false'
       or v_snapshot->>'hasSetupEvidence' is distinct from 'false'
       or exists(select 1 from public.sellertray_branch_subscriptions b where b.tenant_id=p_tenant_id and b.commercial_order_id=p_original_order_id) then
      raise exception 'Commercial recovery evidence changed or requires further review' using errcode='23514';
    end if;
    if not exists(select 1 from public.tenant_subscriptions s where s.tenant_id=p_tenant_id and s.status='trial')
       or public.sellertray_master_agreement_accepted_at(p_tenant_id,now()) is null then
      raise exception 'Replacement requires the current Master Agreement and initial purchase preparation state' using errcode='23514';
    end if;
    if not exists(select 1 from public.subscription_plans p where p.code=v_plan and p.is_active)
       or (select count(*) from public.branches b where b.tenant_id=p_tenant_id and b.is_active and b.id=any(v_branches))<>cardinality(v_branches) then
      raise exception 'Replacement requires an active plan and active Branches belonging to this Business' using errcode='23514';
    end if;

    -- Use the same governed price and snapshot authorities as first purchase;
    -- do not copy stale prices, discounts, payment or setup evidence.
    v_ordered_at:=greatest(clock_timestamp(),v_original.ordered_at+interval '1 microsecond');
    select p.* into v_subscription_price from public.sellertray_commercial_price_versions p
    where p.id=public.resolve_sellertray_commercial_price_version_for_tenant(p_tenant_id,'subscription',v_plan,'yearly',v_original.currency,v_ordered_at);
    select p.* into v_setup_price from public.sellertray_commercial_price_versions p
    where p.id=public.resolve_sellertray_commercial_price_version_for_tenant(p_tenant_id,'branch_setup',null,null,v_original.currency,v_ordered_at);
    if v_subscription_price.id is null or v_setup_price.id is null then
      raise exception 'Current governed replacement prices are unavailable' using errcode='23514';
    end if;
    v_total:=v_subscription_price.gross_amount+v_setup_price.gross_amount*cardinality(v_branches);
    if v_total<=0 then raise exception 'Zero-value replacement requires separate review' using errcode='23514'; end if;

    select c.* into v_cancel from public.sellertray_commercial_purchase_cancellations c
    where c.tenant_id=p_tenant_id and c.commercial_order_id=p_original_order_id;
    if not found then
      perform public.execute_sellertray_unpaid_purchase_disposition_internal(
        p_tenant_id,p_original_order_id,p_review_id,p_command_id,v_reason,p_actor_user_id,'replace');
      select c.* into strict v_cancel from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=p_tenant_id and c.commercial_order_id=p_original_order_id;
    end if;

    insert into public.sellertray_commercial_orders(tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id)
    values(p_tenant_id,'ST-REPLACE-'||upper(replace(p_command_id::text,'-','')),v_original.currency,v_total,v_ordered_at,p_actor_user_id)
    returning id into v_order_id;
    insert into public.sellertray_commercial_order_price_snapshots(
      tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,description_snapshot,quantity,currency,unit_gross_amount,gross_amount
    ) values(p_tenant_id,v_order_id,1,'subscription',v_subscription_price.id,'',1,v_original.currency,0,0);
    for v_branch in select b.id,b.name from public.branches b where b.tenant_id=p_tenant_id and b.id=any(v_branches) order by b.id loop
      insert into public.sellertray_commercial_order_price_snapshots(
        tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,description_snapshot,quantity,currency,unit_gross_amount,gross_amount
      ) values(p_tenant_id,v_order_id,v_line,'branch_setup',v_setup_price.id,v_branch.id,format('Branch setup · %s',v_branch.name),1,v_original.currency,0,0);
      v_line:=v_line+1;
    end loop;
    v_obligation_id:=public.materialize_sellertray_installment_obligation_internal(p_tenant_id,v_order_id,p_actor_user_id);
    -- Force the current exact Order Form gate for this NEW purchase. If no
    -- production-authorized instrument exists, roll back the whole replacement.
    if not coalesce((public.ensure_sellertray_agreement_package_for_commercial_order(p_tenant_id,v_order_id,v_obligation_id,p_actor_user_id)->>'ready')::boolean,false) then
      raise exception 'Current replacement Order Form is not ready' using errcode='23514';
    end if;
    insert into public.sellertray_commercial_purchase_replacements(
      tenant_id,original_order_id,replacement_order_id,cancellation_id,request_id,review_id,command_id,actor_user_id,reason,purchase_selection
    ) values(p_tenant_id,p_original_order_id,v_order_id,v_cancel.id,v_request.id,v_review.id,p_command_id,p_actor_user_id,v_reason,v_selection)
    returning * into strict v_link;
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'sellertray_commercial_purchase_replaced',jsonb_build_object(
      'originalOrderId',p_original_order_id,'replacementOrderId',v_order_id,'replacementId',v_link.id,
      'cancellationId',v_cancel.id,'requestId',v_request.id,'reviewId',v_review.id,'commandId',p_command_id,
      'reason',v_reason,'purchaseSelection',v_selection));
  end if;
  return jsonb_build_object('replacementId',v_link.id,'originalOrderId',v_link.original_order_id,
    'commercialOrderId',v_link.replacement_order_id,'cancellationId',v_link.cancellation_id,
    'idempotentReplay',v_replay,'requiresOrderFormConfirmation',true,'runtimeCutoverActive',false);
end;
$$;
revoke all on function public.replace_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid[],text,uuid)
  from public,anon,authenticated;
grant execute on function public.replace_sellertray_unpaid_commercial_purchase_internal(uuid,uuid,uuid,uuid,text,uuid[],text,uuid) to service_role;

commit;
