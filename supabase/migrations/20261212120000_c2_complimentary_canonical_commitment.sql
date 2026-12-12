begin;

-- Policy C canonical representation. An approved complimentary term will
-- be a Branch subscription, not a payment or a second access flag.
-- Keep activation physically disabled until the scoped Admin command,
-- prerequisite verification and reporting consumers are implemented.
alter table public.sellertray_branch_subscriptions
  add column complimentary_requested_start timestamptz,
  add column complimentary_requested_end timestamptz;

alter table public.sellertray_branch_subscriptions
  drop constraint sellertray_branch_subscriptions_provenance_kind_check,
  add constraint sellertray_branch_subscriptions_provenance_kind_check
    check (provenance_kind in ('commercial_order','legacy_compatibility','complimentary')),
  add constraint sellertray_branch_complimentary_request_shape_check
    check (case when provenance_kind='complimentary' then
      created_actor_kind='platform_admin' and created_by_user_id is not null
      and coalesce(provenance->>'purpose' in ('testing','demonstration','promotion','commercial_concession'),false)
      and coalesce(char_length(btrim(provenance->>'reason')) between 6 and 1000,false)
      and complimentary_requested_start is not null
      and complimentary_requested_end is not null
      and pg_catalog.isfinite(complimentary_requested_start)
      and pg_catalog.isfinite(complimentary_requested_end)
      and complimentary_requested_start>=committed_at
      and complimentary_requested_end-complimentary_requested_start>=interval '24 hours'
      and complimentary_requested_end-complimentary_requested_start<=interval '2160 hours'
      and mod(extract(epoch from complimentary_requested_end-complimentary_requested_start),86400)=0
      and commercial_order_id is null and commercial_order_line_id is null
      and installment_obligation_id is null and order_form_id is null
      and settlement_qualified_at is null and fully_settled_at is null
      and guarantee_status='not_applicable'
      and guarantee_started_at is null and guarantee_ends_at is null
      else complimentary_requested_start is null and complimentary_requested_end is null end),
  add constraint sellertray_branch_complimentary_activation_hold_check
    check (provenance_kind<>'complimentary' or (
      lifecycle_status in ('pending','cancelled') and activated_at is null
      and entitlement_period_start is null and entitlement_period_end is null
      and expected_full_term_end is null
    ));

-- Existing generic registration deliberately still rejects this new kind.
-- Existing direct service DML must not become a new complimentary interface.
create function sellertray_private.guard_sellertray_complimentary_commitment_internal()
returns trigger
language plpgsql
security invoker
set search_path=''
as $function$
begin
  if new.provenance_kind='complimentary' and tg_op='INSERT'
     and current_user not in ('postgres','supabase_admin') then
    raise exception 'Complimentary subscription creation is not enabled for this authority' using errcode='42501';
  end if;
  if tg_op='UPDATE' and (
    new.complimentary_requested_start is distinct from old.complimentary_requested_start
    or new.complimentary_requested_end is distinct from old.complimentary_requested_end
  ) then
    raise exception 'Complimentary subscription requested period is immutable' using errcode='55000';
  end if;
  return new;
end;
$function$;
revoke all on function sellertray_private.guard_sellertray_complimentary_commitment_internal()
  from public,anon,authenticated,service_role;
create trigger guard_sellertray_complimentary_commitment
before insert or update on public.sellertray_branch_subscriptions
for each row execute function sellertray_private.guard_sellertray_complimentary_commitment_internal();

-- Canonical read model can distinguish non-paid provenance. Preserve paid
-- renewals and do not return a complimentary renewal date or invented revenue.
do $migration$
declare
  v_body text:=pg_get_functiondef('public.resolve_sellertray_branch_entitlement(uuid,uuid,timestamptz)'::regprocedure);
  v_identity text:=$anchor$    'branchSubscriptionId',v_subscription.id,$anchor$;
  v_renewal text:=$anchor$    'nextRenewalAt',v_subscription.entitlement_period_end,$anchor$;
begin
  if strpos(v_body,v_identity)=0 or length(v_body)-length(replace(v_body,v_identity,''))<>length(v_identity)
     or strpos(v_body,v_renewal)=0 or length(v_body)-length(replace(v_body,v_renewal,''))<>length(v_renewal)
     or strpos(v_body,'''runtimeCutoverActive'',false')=0 then
    raise exception 'Unexpected Branch entitlement resolver baseline' using errcode='23514';
  end if;
  v_body:=replace(v_body,v_identity,v_identity||$addition$
    'provenanceKind',v_subscription.provenance_kind,
    'complimentary',v_subscription.provenance_kind='complimentary',
$addition$);
  v_body:=replace(v_body,v_renewal,$addition$    'nextRenewalAt',case when v_subscription.provenance_kind='complimentary' then null else v_subscription.entitlement_period_end end,$addition$);
  execute v_body;
end
$migration$;
commit;
