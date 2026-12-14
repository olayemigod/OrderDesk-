begin;

-- C2-6: align commercial and Branch subscription lock ordering without
-- enabling cancellation, replacement, native registration or runtime cutover.

create or replace function public.register_sellertray_branch_subscription_term(
  p_tenant_id uuid,
  p_branch_id uuid,
  p_plan_profile_version_id uuid,
  p_billing_cycle text,
  p_committed_at timestamptz,
  p_commercial_order_id uuid,
  p_commercial_order_line_id uuid,
  p_installment_obligation_id uuid,
  p_setup_required boolean,
  p_required_master_agreement_version_id uuid,
  p_order_form_id uuid,
  p_supersedes_branch_subscription_id uuid,
  p_provenance_kind text,
  p_provenance jsonb,
  p_command_id uuid,
  p_actor_kind text,
  p_actor_user_id uuid
)
returns uuid
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_kind text:=lower(btrim(coalesce(p_provenance_kind,'')));
  v_actor_kind text:=lower(btrim(coalesce(p_actor_kind,'')));
  v_provenance jsonb:=coalesce(p_provenance,'{}'::jsonb);
  v_existing public.sellertray_branch_subscriptions%rowtype;
  v_line public.sellertray_commercial_order_price_snapshots%rowtype;
  v_previous public.sellertray_branch_subscriptions%rowtype;
  v_id uuid;
begin
  if p_command_id is null or jsonb_typeof(v_provenance)<>'object'
     or v_kind not in ('commercial_order','legacy_compatibility')
     or v_actor_kind not in ('system','merchant','platform_admin') then
    raise exception 'Valid Branch Subscription provenance, command and actor kind are required' using errcode='22023';
  end if;

  perform public.assert_sellertray_branch_subscription_subject(
    p_tenant_id,p_branch_id,p_plan_profile_version_id,p_billing_cycle,p_committed_at
  );

  -- Commercial order first, then command identity, then Branch. This fixes
  -- the creation/transition lock inversion while preserving independent terms.
  if p_commercial_order_id is not null then
    perform public.lock_sellertray_commercial_order(p_tenant_id,p_commercial_order_id);
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-subscription-command|'||p_command_id::text,0
  ));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-subscription|'||p_tenant_id::text||'|'||p_branch_id::text,0
  ));

  select s.* into v_existing
  from public.sellertray_branch_subscriptions s
  where s.tenant_id=p_tenant_id and s.creation_command_id=p_command_id;

  if found then
    if v_existing.branch_id=p_branch_id
       and v_existing.plan_profile_version_id=p_plan_profile_version_id
       and v_existing.billing_cycle=p_billing_cycle
       and v_existing.committed_at=p_committed_at
       and v_existing.commercial_order_id is not distinct from p_commercial_order_id
       and v_existing.commercial_order_line_id is not distinct from p_commercial_order_line_id
       and v_existing.installment_obligation_id is not distinct from p_installment_obligation_id
       and v_existing.setup_required=coalesce(p_setup_required,false)
       and v_existing.required_master_agreement_version_id is not distinct from p_required_master_agreement_version_id
       and v_existing.order_form_id is not distinct from p_order_form_id
       and v_existing.supersedes_branch_subscription_id is not distinct from p_supersedes_branch_subscription_id
       and v_existing.provenance_kind=v_kind
       and v_existing.provenance=v_provenance
       and v_existing.created_actor_kind=v_actor_kind
       and v_existing.created_by_user_id is not distinct from p_actor_user_id then
      return v_existing.id;
    end if;
    raise exception 'Branch Subscription creation command is already used for different facts' using errcode='23505';
  end if;

  if p_supersedes_branch_subscription_id is not null then
    select s.* into strict v_previous
    from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.id=p_supersedes_branch_subscription_id;
    if v_previous.branch_id<>p_branch_id then
      raise exception 'A Branch Subscription may only supersede a term for the same Branch' using errcode='23514';
    end if;
    if v_previous.committed_at>p_committed_at then
      raise exception 'A replacement Branch Subscription cannot predate the term it supersedes' using errcode='23514';
    end if;
  end if;

  if v_kind='commercial_order' then
    if p_commercial_order_id is null or p_commercial_order_line_id is null then
      raise exception 'Native Branch Subscription requires its governed commercial order line' using errcode='23514';
    end if;

    select l.* into strict v_line
    from public.sellertray_commercial_order_price_snapshots l
    where l.tenant_id=p_tenant_id and l.id=p_commercial_order_line_id
      and l.commercial_order_id=p_commercial_order_id;

    -- C2-6 will introduce this line type and its Plan Profile snapshot. Until
    -- then native C2 registration fails closed, preventing premature cutover.
    if v_line.line_type<>'branch_subscription' or v_line.branch_id is distinct from p_branch_id then
      raise exception 'Native Branch Subscription requires a Branch-bound branch_subscription commercial order line' using errcode='23514';
    end if;
  elsif p_commercial_order_line_id is not null and p_commercial_order_id is null then
    raise exception 'Legacy compatibility lineage cannot reference an order line without its order' using errcode='23514';
  end if;

  insert into public.sellertray_branch_subscriptions(
    tenant_id,branch_id,plan_profile_version_id,billing_cycle,lifecycle_status,committed_at,
    commercial_order_id,commercial_order_line_id,installment_obligation_id,
    setup_required,required_master_agreement_version_id,order_form_id,
    supersedes_branch_subscription_id,provenance_kind,provenance,creation_command_id,
    created_actor_kind,created_by_user_id
  ) values (
    p_tenant_id,p_branch_id,p_plan_profile_version_id,p_billing_cycle,'pending',p_committed_at,
    p_commercial_order_id,p_commercial_order_line_id,p_installment_obligation_id,
    coalesce(p_setup_required,false),p_required_master_agreement_version_id,p_order_form_id,
    p_supersedes_branch_subscription_id,v_kind,v_provenance,p_command_id,
    v_actor_kind,p_actor_user_id
  ) returning id into v_id;

  insert into public.sellertray_branch_subscription_events(
    tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,
    actor_kind,actor_user_id,reason,details
  ) values (
    p_tenant_id,v_id,p_branch_id,p_command_id,'created',p_committed_at,
    v_actor_kind,p_actor_user_id,'Branch Subscription term registered',
    jsonb_build_object(
      'planProfileVersionId',p_plan_profile_version_id,
      'billingCycle',p_billing_cycle,
      'provenanceKind',v_kind,
      'commercialOrderId',p_commercial_order_id,
      'commercialOrderLineId',p_commercial_order_line_id,
      'supersedesBranchSubscriptionId',p_supersedes_branch_subscription_id
    )
  );

  return v_id;
end;
$function$;

create or replace function public.transition_sellertray_branch_subscription(
  p_tenant_id uuid,
  p_branch_subscription_id uuid,
  p_target_status text,
  p_effective_at timestamptz,
  p_entitlement_period_end timestamptz,
  p_expected_full_term_end timestamptz,
  p_command_id uuid,
  p_reason text,
  p_actor_kind text,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_target text:=lower(btrim(coalesce(p_target_status,'')));
  v_actor_kind text:=lower(btrim(coalesce(p_actor_kind,'')));
  v_reason text:=btrim(coalesce(p_reason,''));
  v_branch_id uuid;
  v_subscription public.sellertray_branch_subscriptions%rowtype;
  v_existing_event public.sellertray_branch_subscription_events%rowtype;
  v_event_type text;
  v_new_period_end timestamptz;
  v_expected_end timestamptz;
  v_suspended_from text;
begin
  if p_tenant_id is null or p_branch_subscription_id is null or p_command_id is null
     or p_effective_at is null or v_target not in ('provisional','active','suspended','expired','cancelled')
     or v_actor_kind not in ('system','merchant','platform_admin')
     or char_length(v_reason) not between 6 and 1000 then
    raise exception 'Valid Branch Subscription transition facts are required' using errcode='22023';
  end if;

  -- The parent commitment is immutable. Acquire its lock before the
  -- command/Branch locks so recovery and entitlement cannot race.
  perform public.lock_sellertray_commercial_order(s.tenant_id,s.commercial_order_id)
  from public.sellertray_branch_subscriptions s
  where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id
    and s.commercial_order_id is not null;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-subscription-command|'||p_command_id::text,0
  ));

  select e.* into v_existing_event
  from public.sellertray_branch_subscription_events e
  where e.tenant_id=p_tenant_id and e.command_id=p_command_id;

  if found then
    if v_existing_event.branch_subscription_id=p_branch_subscription_id
       and v_existing_event.effective_at=p_effective_at
       and v_existing_event.actor_kind=v_actor_kind
       and v_existing_event.actor_user_id is not distinct from p_actor_user_id
       and v_existing_event.reason=v_reason
       and v_existing_event.details->>'targetStatus'=v_target
       and nullif(v_existing_event.details->>'requestedEntitlementPeriodEnd','')::timestamptz is not distinct from p_entitlement_period_end
       and nullif(v_existing_event.details->>'requestedExpectedFullTermEnd','')::timestamptz is not distinct from p_expected_full_term_end then
      return jsonb_build_object(
        'branchSubscriptionId',p_branch_subscription_id,
        'status',(select lifecycle_status from public.sellertray_branch_subscriptions where tenant_id=p_tenant_id and id=p_branch_subscription_id),
        'alreadyApplied',true
      );
    end if;
    raise exception 'Branch Subscription lifecycle command is already used for different facts' using errcode='23505';
  end if;

  -- Branch identity is immutable. Read it without a row lock, then acquire the
  -- same Branch advisory lock used by add-on registration before taking FOR UPDATE.
  select s.branch_id into strict v_branch_id
  from public.sellertray_branch_subscriptions s
  where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-subscription|'||p_tenant_id::text||'|'||v_branch_id::text,0
  ));

  select s.* into strict v_subscription
  from public.sellertray_branch_subscriptions s
  where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id
  for update;

  if v_subscription.lifecycle_status='suspended' then
    select nullif(e.details->>'previousStatus','') into v_suspended_from
    from public.sellertray_branch_subscription_events e
    where e.tenant_id=p_tenant_id
      and e.branch_subscription_id=p_branch_subscription_id
      and e.event_type='suspended'
    order by e.effective_at desc,e.lifecycle_sequence desc
    limit 1;

    if v_suspended_from not in ('provisional','active') then
      raise exception 'Suspended Branch Subscription is missing its prior entitlement state' using errcode='23514';
    end if;
  end if;

  if v_subscription.lifecycle_status in ('expired','cancelled') then
    raise exception 'Expired or cancelled Branch Subscription terms are terminal' using errcode='23514';
  end if;

  if v_target='provisional' then
    if v_subscription.lifecycle_status='pending' then
      if p_entitlement_period_end is null or p_entitlement_period_end<=p_effective_at
         or p_expected_full_term_end is null or p_expected_full_term_end<p_entitlement_period_end then
        raise exception 'Provisional activation requires a valid provisional and expected full-term window' using errcode='22023';
      end if;
    elsif v_subscription.lifecycle_status='suspended' and v_suspended_from='provisional' then
      if v_subscription.entitlement_period_end is null or p_effective_at>=v_subscription.entitlement_period_end then
        raise exception 'An expired provisional Branch Subscription term cannot be resumed' using errcode='23514';
      end if;
      if p_entitlement_period_end is not null
         and p_entitlement_period_end is distinct from v_subscription.entitlement_period_end then
        raise exception 'Provisional resume cannot rewrite the governed provisional boundary' using errcode='23514';
      end if;
      if p_expected_full_term_end is not null
         and p_expected_full_term_end is distinct from v_subscription.expected_full_term_end then
        raise exception 'Provisional resume cannot rewrite the governed full-term boundary' using errcode='23514';
      end if;
    else
      raise exception 'Only a pending or provisionally suspended Branch Subscription can become provisional' using errcode='23514';
    end if;
  elsif v_target='active' then
    if v_subscription.lifecycle_status not in ('pending','provisional','suspended') then
      raise exception 'Only pending, provisional or suspended Branch Subscription may become active' using errcode='23514';
    end if;
    if v_subscription.lifecycle_status='pending'
       and (p_entitlement_period_end is null or p_entitlement_period_end<=p_effective_at) then
      raise exception 'Activation requires a valid Branch entitlement period' using errcode='22023';
    end if;
    if v_subscription.lifecycle_status='suspended'
       and v_subscription.entitlement_period_end is not null
       and p_effective_at>=v_subscription.entitlement_period_end then
      raise exception 'An expired Branch Subscription term cannot be resumed or fully activated' using errcode='23514';
    end if;
  elsif v_target='suspended' then
    if v_subscription.lifecycle_status not in ('provisional','active') then
      raise exception 'Only an entitled Branch Subscription may be suspended' using errcode='23514';
    end if;
    if v_subscription.entitlement_period_end is not null and p_effective_at>=v_subscription.entitlement_period_end then
      raise exception 'An expired Branch Subscription term cannot be suspended' using errcode='23514';
    end if;
  elsif v_target='expired' then
    if v_subscription.lifecycle_status not in ('provisional','active','suspended') then
      raise exception 'Only an activated Branch Subscription may expire' using errcode='23514';
    end if;
  elsif v_target='cancelled' then
    if v_subscription.lifecycle_status not in ('pending','provisional','active','suspended') then
      raise exception 'Branch Subscription cannot be cancelled from its current state' using errcode='23514';
    end if;
  end if;

  if v_target in ('provisional','active') and v_subscription.lifecycle_status='pending'
     and v_subscription.provenance_kind='commercial_order' then
    if v_subscription.commercial_order_id is null or v_subscription.commercial_order_line_id is null
       or v_subscription.settlement_qualified_at is null
       or (v_subscription.setup_required and v_subscription.setup_readiness_id is null)
       or (v_subscription.required_master_agreement_version_id is not null and v_subscription.master_agreement_acceptance_id is null) then
      raise exception 'Native Branch Subscription prerequisites are incomplete' using errcode='23514';
    end if;
  end if;

  if v_target='provisional' and v_subscription.lifecycle_status='pending' then
    v_new_period_end:=p_entitlement_period_end;
    v_expected_end:=p_expected_full_term_end;
  elsif v_target='provisional' and v_subscription.lifecycle_status='suspended' and v_suspended_from='provisional' then
    v_new_period_end:=v_subscription.entitlement_period_end;
    v_expected_end:=v_subscription.expected_full_term_end;
  elsif v_target='active' and v_subscription.lifecycle_status='pending' then
    v_new_period_end:=p_entitlement_period_end;
    v_expected_end:=coalesce(p_expected_full_term_end,p_entitlement_period_end);
  elsif v_target='active' and (
    v_subscription.lifecycle_status='provisional'
    or (v_subscription.lifecycle_status='suspended' and v_suspended_from='provisional')
  ) then
    v_new_period_end:=coalesce(p_entitlement_period_end,v_subscription.expected_full_term_end);
    v_expected_end:=coalesce(v_subscription.expected_full_term_end,p_expected_full_term_end,v_new_period_end);
    if v_new_period_end is null or v_new_period_end<v_subscription.entitlement_period_end
       or (v_subscription.expected_full_term_end is not null and v_new_period_end>v_subscription.expected_full_term_end) then
      raise exception 'Full activation must preserve or extend provisional entitlement only to the governed full-term boundary' using errcode='23514';
    end if;
  elsif v_target='active' and v_subscription.lifecycle_status='suspended' and v_suspended_from='active' then
    if p_entitlement_period_end is not null
       and p_entitlement_period_end is distinct from v_subscription.entitlement_period_end then
      raise exception 'Active resume cannot rewrite the governed entitlement boundary' using errcode='23514';
    end if;
    if p_expected_full_term_end is not null
       and p_expected_full_term_end is distinct from v_subscription.expected_full_term_end then
      raise exception 'Active resume cannot rewrite the governed full-term boundary' using errcode='23514';
    end if;
    v_new_period_end:=v_subscription.entitlement_period_end;
    v_expected_end:=v_subscription.expected_full_term_end;
  else
    v_new_period_end:=v_subscription.entitlement_period_end;
    v_expected_end:=v_subscription.expected_full_term_end;
  end if;

  if v_target in ('provisional','active') then
    -- Pending/provisional resume may carry add-ons through the expected full term;
    -- once full active entitlement is being set, assignments must fit the actual
    -- resulting active term.
    perform public.assert_sellertray_branch_subscription_addons_fit_term(
      p_tenant_id,
      p_branch_subscription_id,
      coalesce(v_subscription.entitlement_period_start,p_effective_at),
      case when v_target='provisional' then coalesce(v_expected_end,v_new_period_end) else v_new_period_end end
    );
  end if;

  perform set_config('sellertray.branch_subscription_mutation','governed',true);

  update public.sellertray_branch_subscriptions
  set lifecycle_status=v_target,
      activated_at=case
        when lifecycle_status='pending' and v_target in ('provisional','active') then p_effective_at
        else activated_at
      end,
      entitlement_period_start=case
        when lifecycle_status='pending' and v_target in ('provisional','active') then p_effective_at
        else entitlement_period_start
      end,
      entitlement_period_end=case
        when v_target in ('provisional','active') then v_new_period_end
        else entitlement_period_end
      end,
      expected_full_term_end=case
        when v_target in ('provisional','active') then v_expected_end
        else expected_full_term_end
      end,
      updated_at=now()
  where tenant_id=p_tenant_id and id=p_branch_subscription_id;

  v_event_type:=case
    when v_target='provisional' and v_subscription.lifecycle_status='suspended' then 'resumed'
    when v_target='provisional' then 'provisional_activated'
    when v_target='active' and v_subscription.lifecycle_status='suspended' and v_suspended_from='active' then 'resumed'
    when v_target='active' then 'activated'
    else v_target
  end;

  insert into public.sellertray_branch_subscription_events(
    tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,
    actor_kind,actor_user_id,reason,details
  ) values (
    p_tenant_id,p_branch_subscription_id,v_subscription.branch_id,p_command_id,v_event_type,p_effective_at,
    v_actor_kind,p_actor_user_id,v_reason,
    jsonb_build_object(
      'previousStatus',v_subscription.lifecycle_status,
      'suspendedFrom',v_suspended_from,
      'targetStatus',v_target,
      'requestedEntitlementPeriodEnd',p_entitlement_period_end,
      'requestedExpectedFullTermEnd',p_expected_full_term_end,
      'entitlementPeriodEnd',case when v_target in ('provisional','active') then v_new_period_end else v_subscription.entitlement_period_end end,
      'expectedFullTermEnd',case when v_target in ('provisional','active') then v_expected_end else v_subscription.expected_full_term_end end
    )
  );

  return jsonb_build_object(
    'branchSubscriptionId',p_branch_subscription_id,
    'branchId',v_subscription.branch_id,
    'previousStatus',v_subscription.lifecycle_status,
    'status',v_target,
    'alreadyApplied',false,
    'entitlementPeriodStart',(select entitlement_period_start from public.sellertray_branch_subscriptions where id=p_branch_subscription_id),
    'entitlementPeriodEnd',(select entitlement_period_end from public.sellertray_branch_subscriptions where id=p_branch_subscription_id),
    'expectedFullTermEnd',(select expected_full_term_end from public.sellertray_branch_subscriptions where id=p_branch_subscription_id)
  );
end;
$function$;

create or replace function public.register_sellertray_branch_subscription_addon(
  p_tenant_id uuid,
  p_branch_subscription_id uuid,
  p_addon_version_id uuid,
  p_billing_cycle text,
  p_entitlement_from timestamptz,
  p_entitlement_until timestamptz,
  p_commercial_order_id uuid,
  p_commercial_order_line_id uuid,
  p_command_id uuid,
  p_actor_user_id uuid,
  p_provenance jsonb
)
returns uuid
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_branch_id uuid;
  v_subscription public.sellertray_branch_subscriptions%rowtype;
  v_addon public.sellertray_addon_versions%rowtype;
  v_existing public.sellertray_branch_subscription_addons%rowtype;
  v_definition_id uuid;
  v_order_id uuid;
  v_id uuid;
begin
  if p_tenant_id is null or p_branch_subscription_id is null or p_addon_version_id is null
     or p_command_id is null or p_billing_cycle not in ('monthly','yearly','one_time')
     or p_entitlement_from is null or p_entitlement_until is null or p_entitlement_until<=p_entitlement_from
     or jsonb_typeof(coalesce(p_provenance,'{}'::jsonb))<>'object' then
    raise exception 'Valid Branch add-on entitlement facts are required' using errcode='22023';
  end if;

  -- An add-on may come from a different commercial order than its term.
  -- Lock both immutable parent identities in UUID order, without locking
  -- unrelated Branches or imposing a Business-wide subscription lock.
  for v_order_id in
    select distinct subject.order_id from (
      select s.commercial_order_id as order_id
      from public.sellertray_branch_subscriptions s
      where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id
      union all select p_commercial_order_id
    ) subject where subject.order_id is not null order by subject.order_id
  loop
    perform public.lock_sellertray_commercial_order(p_tenant_id,v_order_id);
  end loop;

  -- Command identity is serialized before any mutable Branch-state decision.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-addon-command|'||p_command_id::text,0
  ));

  select a.* into v_existing
  from public.sellertray_branch_subscription_addons a
  where a.tenant_id=p_tenant_id and a.creation_command_id=p_command_id;

  if found then
    if v_existing.branch_subscription_id=p_branch_subscription_id
       and v_existing.addon_version_id=p_addon_version_id
       and v_existing.billing_cycle=p_billing_cycle
       and v_existing.entitlement_from=p_entitlement_from
       and v_existing.entitlement_until=p_entitlement_until
       and v_existing.commercial_order_id is not distinct from p_commercial_order_id
       and v_existing.commercial_order_line_id is not distinct from p_commercial_order_line_id
       and v_existing.actor_user_id is not distinct from p_actor_user_id
       and v_existing.provenance=coalesce(p_provenance,'{}'::jsonb) then
      return v_existing.id;
    end if;
    raise exception 'Branch add-on creation command is already used for different facts' using errcode='23505';
  end if;

  -- Branch identity is immutable. Read only that identity before the Branch lock,
  -- then re-read all subscription state after acquiring the same serialization
  -- lock used by lifecycle transitions.
  select s.branch_id into strict v_branch_id
  from public.sellertray_branch_subscriptions s
  where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'sellertray-branch-subscription|'||p_tenant_id::text||'|'||v_branch_id::text,0
  ));

  select s.* into strict v_subscription
  from public.sellertray_branch_subscriptions s
  where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id;

  select a.* into strict v_addon
  from public.sellertray_addon_versions a
  where a.id=p_addon_version_id;

  if v_addon.status not in ('published','retired')
     or v_addon.effective_from is null
     or v_addon.effective_from>p_entitlement_from
     or (v_addon.effective_until is not null and v_addon.effective_until<=p_entitlement_from)
     or not (p_billing_cycle=any(v_addon.allowed_billing_cycles)) then
    raise exception 'Add-on Version is not eligible for this Branch Subscription term' using errcode='23514';
  end if;

  if p_entitlement_from<v_subscription.committed_at then
    raise exception 'Branch add-on entitlement cannot begin before its Branch Subscription commitment' using errcode='23514';
  end if;

  if v_subscription.entitlement_period_start is not null and (
       p_entitlement_from<v_subscription.entitlement_period_start
       or p_entitlement_until>coalesce(v_subscription.expected_full_term_end,v_subscription.entitlement_period_end)
     ) then
    raise exception 'Add-on entitlement must remain within the Branch Subscription term' using errcode='23514';
  end if;

  select a.addon_definition_id into v_definition_id
  from public.sellertray_addon_versions a where a.id=p_addon_version_id;

  if exists(
    select 1
    from public.sellertray_branch_subscription_addons current_addon
    join public.sellertray_addon_versions current_version on current_version.id=current_addon.addon_version_id
    where current_addon.tenant_id=p_tenant_id
      and current_addon.branch_subscription_id=p_branch_subscription_id
      and current_version.addon_definition_id=v_definition_id
      and tstzrange(current_addon.entitlement_from,current_addon.entitlement_until,'[)')
          && tstzrange(p_entitlement_from,p_entitlement_until,'[)')
  ) then
    raise exception 'Overlapping versions of one add-on cannot apply to the same Branch Subscription term' using errcode='23P01';
  end if;

  insert into public.sellertray_branch_subscription_addons(
    tenant_id,branch_subscription_id,branch_id,addon_version_id,billing_cycle,
    entitlement_from,entitlement_until,commercial_order_id,commercial_order_line_id,
    creation_command_id,actor_user_id,provenance
  ) values (
    p_tenant_id,p_branch_subscription_id,v_subscription.branch_id,p_addon_version_id,p_billing_cycle,
    p_entitlement_from,p_entitlement_until,p_commercial_order_id,p_commercial_order_line_id,
    p_command_id,p_actor_user_id,coalesce(p_provenance,'{}'::jsonb)
  ) returning id into v_id;

  return v_id;
end;
$function$;

create or replace function public.assess_sellertray_commercial_purchase_recovery_internal(
  p_tenant_id uuid,
  p_commercial_order_id uuid
)
returns jsonb
language plpgsql
stable
security invoker
set search_path=''
as $$
declare
  v_settlement jsonb;
  v_paid numeric;
  v_outstanding numeric;
  v_adjustment numeric;
  v_checkout_count integer;
  v_unlinked_checkout_count integer;
  v_unmatched_charge_count integer;
  v_entitlement_evidence boolean;
  v_addon_evidence boolean;
  v_contract_evidence boolean;
  v_setup_evidence boolean;
  v_review_code text;
begin
  if p_tenant_id is null or p_commercial_order_id is null then
    raise exception 'Business and commercial purchase are required' using errcode='22023';
  end if;
  if not exists (select 1 from public.sellertray_commercial_orders o
    where o.tenant_id=p_tenant_id and o.id=p_commercial_order_id) then
    raise exception 'Commercial purchase not found for this Business' using errcode='22023';
  end if;

  v_settlement:=public.get_sellertray_commercial_settlement_state(p_tenant_id,p_commercial_order_id);
  v_paid:=(v_settlement->>'totalConfirmedPaymentAmount')::numeric;
  v_outstanding:=(v_settlement->>'outstandingAmount')::numeric;
  v_adjustment:=(v_settlement->>'approvedAdjustmentAmount')::numeric;

  -- Terminal local status alone does not establish that money never reached
  -- the provider. Unlinked legacy checkout history is also ambiguous.
  select count(*) filter (where s.commercial_order_id=p_commercial_order_id)::integer,
         count(*) filter (where s.commercial_order_id is null)::integer
    into v_checkout_count,v_unlinked_checkout_count
  from public.billing_checkout_sessions s
  where s.tenant_id=p_tenant_id
    and (s.commercial_order_id=p_commercial_order_id or s.commercial_order_id is null);

  -- Provider receipts can survive without a checkout link. Distinguish a
  -- tenant-attributed charge from unrelated metered-usage settlement.
  -- An unattributed provider event cannot safely be assigned to this Business.
  select count(*)::integer into v_unmatched_charge_count
  from public.billing_provider_events e
  where e.tenant_id=p_tenant_id and e.event_type='charge.success'
    and not exists (
      select 1 from public.billing_checkout_sessions s
      where s.tenant_id=e.tenant_id and s.provider=e.provider
        and s.reference=e.provider_reference
    )
    and not exists (
      select 1 from public.usage_settlements u
      where u.tenant_id=e.tenant_id and u.provider=e.provider
        and u.provider_reference=e.provider_reference
    );

  select exists (
    select 1 from public.sellertray_commercial_entitlement_events e
    where e.tenant_id=p_tenant_id and e.commercial_order_id=p_commercial_order_id
  ) or exists (
    select 1 from public.sellertray_branch_subscriptions b
    where b.tenant_id=p_tenant_id and b.commercial_order_id=p_commercial_order_id
      and (b.activated_at is not null or b.entitlement_period_start is not null
           or b.settlement_qualified_at is not null
           or b.lifecycle_status not in ('pending','cancelled'))
  ) into v_entitlement_evidence;

  -- An assigned add-on is a distinct immutable entitlement commitment.
  -- Preserve it whether purchased on this order or attached to its term.
  select exists (
    select 1 from public.sellertray_branch_subscription_addons a
    join public.sellertray_branch_subscriptions b
      on b.tenant_id=a.tenant_id and b.id=a.branch_subscription_id
    where a.tenant_id=p_tenant_id
      and (a.commercial_order_id=p_commercial_order_id
           or b.commercial_order_id=p_commercial_order_id)
  ) into v_addon_evidence;
  v_entitlement_evidence:=v_entitlement_evidence or v_addon_evidence;

  -- A superseded signed instrument is still historical legal evidence.
  -- Business-wide Master Agreement acceptance is not an Order Form confirmation.
  select exists (
    select 1 from public.sellertray_commercial_order_forms f
    join public.sellertray_order_form_confirmations c
      on c.tenant_id=f.tenant_id and c.order_form_id=f.id
    where f.tenant_id=p_tenant_id and f.commercial_order_id=p_commercial_order_id
  ) or exists (
    select 1 from public.sellertray_commercial_agreements a
    join public.sellertray_commercial_agreement_acceptances c
      on c.tenant_id=a.tenant_id and c.agreement_id=a.id
    where a.tenant_id=p_tenant_id and a.commercial_order_id=p_commercial_order_id
  ) into v_contract_evidence;

  select exists (
    select 1 from public.sellertray_commercial_setup_appointments a
    where a.tenant_id=p_tenant_id and a.commercial_order_id=p_commercial_order_id
  ) or exists (
    select 1 from public.sellertray_commercial_branch_setup_readiness r
    where r.tenant_id=p_tenant_id and r.commercial_order_id=p_commercial_order_id
  ) into v_setup_evidence;

  v_review_code:=case
    when v_paid is null or v_outstanding is null or v_adjustment is null then 'settlement_evidence_incomplete'
    when v_entitlement_evidence then 'review_entitlement_history'
    when v_outstanding=0 then 'review_settled_purchase'
    when v_paid>0 then 'review_partial_payment'
    when v_checkout_count>0 or v_unlinked_checkout_count>0 or v_unmatched_charge_count>0 then 'verify_provider_payment_history'
    when v_contract_evidence or v_setup_evidence or v_adjustment>0 then 'review_contract_or_setup_history'
    else 'review_unpaid_purchase'
  end;

  return jsonb_build_object(
    'assessmentVersion',3,
    'tenantId',p_tenant_id,
    'commercialOrderId',p_commercial_order_id,
    'reviewCode',v_review_code,
    'settlement',v_settlement,
    'linkedCheckoutCount',v_checkout_count,
    'unlinkedCheckoutCount',v_unlinked_checkout_count,
    'unmatchedChargeSuccessCount',v_unmatched_charge_count,
    'providerVerificationRequired',(v_checkout_count>0 or v_unlinked_checkout_count>0 or v_unmatched_charge_count>0),
    'hasEntitlementEvidence',v_entitlement_evidence,
    'hasAddonEvidence',v_addon_evidence,
    'hasConfirmedContractEvidence',v_contract_evidence,
    'hasSetupEvidence',v_setup_evidence,
    'requiresAuthorizedReview',true,
    'cancellationAuthorized',false,
    'replacementAuthorized',false,
    'runtimeCutoverActive',false
  );
end;
$$;

commit;
