begin;

-- An authorized review is an immutable assessment of the requested recovery.
-- It never cancels a purchase, authorizes a financial adjustment or activates
-- a Branch. Execution is a distinct, revalidated future command.
alter table public.sellertray_commercial_recovery_requests
  add constraint sellertray_recovery_request_subject_key unique (tenant_id,commercial_order_id,id);

create table public.sellertray_commercial_recovery_reviews (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  commercial_order_id uuid not null,
  request_id uuid not null,
  command_id uuid not null unique,
  reviewer_user_id uuid not null references auth.users(id) on delete restrict,
  outcome text not null check (outcome in ('declined','further_review_required','unpaid_candidate')),
  reason text not null check (char_length(btrim(reason)) between 6 and 1000),
  assessment_snapshot jsonb not null check (
    jsonb_typeof(assessment_snapshot)='object'
    and assessment_snapshot @> '{"requiresAuthorizedReview":true,"cancellationAuthorized":false,"replacementAuthorized":false,"runtimeCutoverActive":false}'::jsonb
  ),
  reviewed_at timestamptz not null default clock_timestamp(),
  foreign key (tenant_id,commercial_order_id,request_id)
    references public.sellertray_commercial_recovery_requests(tenant_id,commercial_order_id,id) on delete restrict
);
create index sellertray_recovery_reviews_request_idx
  on public.sellertray_commercial_recovery_reviews(tenant_id,request_id,reviewed_at desc,id);
alter table public.sellertray_commercial_recovery_reviews enable row level security;
revoke all on public.sellertray_commercial_recovery_reviews from public,anon,authenticated,service_role;
grant select,insert on public.sellertray_commercial_recovery_reviews to service_role;
create trigger prevent_sellertray_commercial_recovery_review_mutation
before update or delete on public.sellertray_commercial_recovery_reviews
for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- The existing scoped installment-management capability governs this
-- commercial review. The future Admin Edge transport must require verified
-- identity and AAL2 before supplying actor. No route is exposed here.
create function public.review_sellertray_commercial_purchase_recovery_internal(
  p_tenant_id uuid,
  p_commercial_order_id uuid,
  p_request_id uuid,
  p_command_id uuid,
  p_outcome text,
  p_reason text,
  p_expected_assessment jsonb,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
  v_outcome text:=lower(btrim(coalesce(p_outcome,'')));
  v_reason text:=btrim(coalesce(p_reason,''));
  v_request public.sellertray_commercial_recovery_requests%rowtype;
  v_review public.sellertray_commercial_recovery_reviews%rowtype;
  v_snapshot jsonb;
  v_replay boolean:=false;
begin
  if p_tenant_id is null or p_commercial_order_id is null or p_request_id is null
     or p_command_id is null or p_actor_user_id is null
     or v_outcome not in ('declined','further_review_required','unpaid_candidate')
     or char_length(v_reason) not between 6 and 1000
     or p_expected_assessment is null or jsonb_typeof(p_expected_assessment)<>'object' then
    raise exception 'Business, recovery request, review outcome, evidence, command and reason are required' using errcode='22023';
  end if;

  if not public.platform_admin_has_capability(p_actor_user_id,'admin.installments.manage',p_tenant_id,now()) then
    raise exception 'Commercial installment management capability required' using errcode='42501';
  end if;
  select q.* into v_request from public.sellertray_commercial_recovery_requests q
  where q.tenant_id=p_tenant_id and q.commercial_order_id=p_commercial_order_id and q.id=p_request_id;
  if not found then
    raise exception 'Recovery request not found for this purchase' using errcode='22023';
  end if;

  perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('sellertray-recovery-review|'||p_command_id::text,0));

  select q.* into v_review from public.sellertray_commercial_recovery_reviews q
  where q.command_id=p_command_id;
  if found then
    if v_review.tenant_id is distinct from p_tenant_id
       or v_review.commercial_order_id is distinct from p_commercial_order_id
       or v_review.request_id is distinct from p_request_id
       or v_review.reviewer_user_id is distinct from p_actor_user_id
       or v_review.outcome is distinct from v_outcome
       or v_review.reason is distinct from v_reason
       or v_review.assessment_snapshot is distinct from p_expected_assessment then
      raise exception 'Recovery review command id already belongs to different facts' using errcode='23505';
    end if;
    v_replay:=true;
  else
    v_snapshot:=public.assess_sellertray_commercial_purchase_recovery_internal(p_tenant_id,p_commercial_order_id);
    if v_snapshot is distinct from p_expected_assessment then
      raise exception 'Commercial recovery evidence changed; refresh the assessment before reviewing' using errcode='23514';
    end if;
    if v_outcome='unpaid_candidate' and (
      v_snapshot->>'reviewCode' is distinct from 'review_unpaid_purchase'
      or v_snapshot->>'providerVerificationRequired' is distinct from 'false'
      or v_snapshot->>'hasEntitlementEvidence' is distinct from 'false'
      or v_snapshot->>'hasConfirmedContractEvidence' is distinct from 'false'
      or v_snapshot->>'hasSetupEvidence' is distinct from 'false'
    ) then
      raise exception 'Commercial purchase requires further evidence review' using errcode='23514';
    end if;

    insert into public.sellertray_commercial_recovery_reviews(
      tenant_id,commercial_order_id,request_id,command_id,reviewer_user_id,outcome,reason,assessment_snapshot
    ) values(p_tenant_id,p_commercial_order_id,p_request_id,p_command_id,p_actor_user_id,v_outcome,v_reason,v_snapshot)
    returning * into strict v_review;

    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'sellertray_commercial_recovery_reviewed',
      jsonb_build_object('commercialOrderId',p_commercial_order_id,'requestId',p_request_id,
        'reviewId',v_review.id,'commandId',p_command_id,'outcome',v_outcome,'reason',v_reason,
        'reviewCode',v_snapshot->>'reviewCode','cancellationAuthorized',false,'replacementAuthorized',false));
  end if;

  return jsonb_build_object(
    'reviewId',v_review.id,'requestId',v_review.request_id,'tenantId',v_review.tenant_id,
    'commercialOrderId',v_review.commercial_order_id,'outcome',v_review.outcome,
    'reviewedAt',v_review.reviewed_at,'assessmentAtReview',v_review.assessment_snapshot,
    'idempotentReplay',v_replay,'requiresAuthorizedReview',true,
    'cancellationAuthorized',false,'replacementAuthorized',false,'runtimeCutoverActive',false
  );
end;
$$;
revoke all on function public.review_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,jsonb,uuid)
  from public,anon,authenticated;
grant execute on function public.review_sellertray_commercial_purchase_recovery_internal(uuid,uuid,uuid,uuid,text,text,jsonb,uuid)
  to service_role;
commit;
