begin;

-- Candidate-only lifecycle for previously prepared Branches. No public grant
-- transport and no legacy Business runtime update. Generic paid registration
-- still rejects complimentary provenance.
alter table public.sellertray_branch_subscriptions
 drop constraint sellertray_branch_complimentary_activation_hold_check,
 add constraint sellertray_branch_complimentary_lifecycle_shape_check check (
  provenance_kind<>'complimentary' or (
    (lifecycle_status in ('pending','cancelled') and activated_at is null
     and entitlement_period_start is null and entitlement_period_end is null and expected_full_term_end is null)
    or (lifecycle_status in ('active','expired','cancelled')
      and activated_at is not null and entitlement_period_start=complimentary_requested_start
      and activated_at=complimentary_requested_start
      and entitlement_period_end=complimentary_requested_end
      and expected_full_term_end=complimentary_requested_end
      and setup_required and setup_readiness_id is not null
      and required_master_agreement_version_id is not null and master_agreement_acceptance_id is not null)
  )
 );

-- Keep the direct DML boundary even for service callers. Only the owner
-- lifecycle may change a complimentary row. New records must start pending.
create or replace function sellertray_private.guard_sellertray_complimentary_commitment_internal()
returns trigger language plpgsql security invoker set search_path=''
as $function$
begin
 if new.provenance_kind='complimentary' then
   if current_user not in ('postgres','supabase_admin') then
     raise exception 'Complimentary subscription mutation is not enabled for this authority' using errcode='42501';
   end if;
   if tg_op='INSERT' and new.lifecycle_status<>'pending' then
     raise exception 'Complimentary subscription must start pending' using errcode='23514';
   end if;
 end if;
 if tg_op='UPDATE' and (
   new.complimentary_requested_start is distinct from old.complimentary_requested_start
   or new.complimentary_requested_end is distinct from old.complimentary_requested_end
   or (old.provenance_kind='complimentary' and (
     new.setup_readiness_id is distinct from old.setup_readiness_id
     or new.master_agreement_acceptance_id is distinct from old.master_agreement_acceptance_id))
 ) then
   raise exception 'Complimentary subscription requested period is immutable' using errcode='55000';
 end if;
 return new;
end;
$function$;

create function sellertray_private.lock_sellertray_complimentary_subject_internal(p_tenant_id uuid)
returns void language plpgsql security invoker set search_path=''
as $function$
declare v_order uuid;
begin
 -- Existing first-purchase/retirement lock order; acquire the immutable
 -- commercial parent locks in deterministic order before command/Branch.
 perform 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null for update;
 if not found then raise exception 'Active SellerTray Business is required' using errcode='42501'; end if;
 for v_order in select o.id from public.sellertray_commercial_orders o where o.tenant_id=p_tenant_id order by o.id
 loop perform public.lock_sellertray_commercial_order(p_tenant_id,v_order); end loop;
end;
$function$;
revoke all on function sellertray_private.lock_sellertray_complimentary_subject_internal(uuid)
 from public,anon,authenticated,service_role;

create function sellertray_private.assert_sellertray_complimentary_activation_evidence_internal(
 p_tenant_id uuid,p_branch_id uuid
) returns jsonb language plpgsql stable security invoker set search_path=''
as $function$
declare v_evidence jsonb;
begin
 -- No ambiguous legacy suspension or still-effective Business access is
 -- superseded by a complimentary commitment before compatibility retirement.
 if not exists(select 1 from public.tenant_subscriptions s where s.tenant_id=p_tenant_id
      and s.status not in ('suspended'))
    or public.orderdesk_subscription_can_write(p_tenant_id) then
   raise exception 'Existing or suspended legacy Business access requires resolution' using errcode='23514';
 end if;
 if exists(select 1 from public.sellertray_provider_charge_observations o
   left join public.billing_provider_events e on e.event_fingerprint=o.event_fingerprint
    and e.provider=o.provider and e.event_type='charge.success'
   where o.tenant_id=p_tenant_id and (e.event_fingerprint is null
     or e.tenant_id is distinct from o.tenant_id or e.processing_error is not null or e.processed_at is null)) then
   raise exception 'Unresolved provider charge evidence requires review' using errcode='23514';
 end if;
 v_evidence:=sellertray_private.assess_sellertray_complimentary_prerequisites_internal(p_tenant_id,p_branch_id);
 if v_evidence->>'prerequisitesSatisfied' is distinct from 'true' then
   raise exception 'Complimentary service delivery prerequisites are incomplete' using errcode='23514';
 end if;
 return v_evidence;
end;
$function$;
revoke all on function sellertray_private.assert_sellertray_complimentary_activation_evidence_internal(uuid,uuid)
 from public,anon,authenticated,service_role;

-- Extend the canonical transition, preserving its existing event, overlap,
-- actor and replay contracts. No alternate operational entitlement path.
do $migration$
declare
 v_body text:=pg_get_functiondef('public.transition_sellertray_branch_subscription(uuid,uuid,text,timestamptz,timestamptz,timestamptz,uuid,text,text,uuid)'::regprocedure);
 v_declare text:=$anchor$  v_suspended_from text;$anchor$;
 v_gate text:=$anchor$  -- The parent commitment is immutable. Acquire its lock before the$anchor$;
 v_locked text:=$anchor$  if v_subscription.lifecycle_status='suspended' then$anchor$;
 v_audit text:=$anchor$  if v_subscription.provenance_kind='complimentary' and v_target='cancelled' then$anchor$;
begin
 if strpos(v_body,v_declare)=0 or strpos(v_body,v_gate)=0
   or strpos(v_body,v_locked)=0 or strpos(v_body,v_audit)=0 then
   raise exception 'Unexpected complimentary transition baseline' using errcode='23514';
 end if;
 v_body:=replace(v_body,v_declare,v_declare||$addition$
  v_complimentary_evidence jsonb;
$addition$);
 v_body:=replace(v_body,v_gate,$addition$  if v_target='active' then
    select s.* into v_subscription from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id and s.provenance_kind='complimentary';
    if found then
      if v_subscription.setup_readiness_id is null or v_subscription.master_agreement_acceptance_id is null then
        raise exception 'Complimentary service delivery prerequisites are incomplete' using errcode='23514';
      end if;
      if v_actor_kind<>'platform_admin' or p_actor_user_id is distinct from
        sellertray_private.authorize_sellertray_complimentary_admin_internal(p_tenant_id,v_subscription.branch_id,'grant') then
        raise exception 'Verified complimentary grant actor required' using errcode='42501';
      end if;
      perform sellertray_private.lock_sellertray_complimentary_subject_internal(p_tenant_id);
    end if;
  end if;

$addition$||v_gate);
 v_body:=replace(v_body,v_locked,$addition$  if v_subscription.provenance_kind='complimentary' then
    if v_target='active' then
      if v_subscription.lifecycle_status<>'pending'
        or p_effective_at is distinct from now()
        or p_effective_at is distinct from v_subscription.complimentary_requested_start
        or p_entitlement_period_end is distinct from v_subscription.complimentary_requested_end
        or p_expected_full_term_end is distinct from v_subscription.complimentary_requested_end then
        raise exception 'Complimentary activation must preserve the approved immediate term' using errcode='23514';
      end if;
      v_complimentary_evidence:=sellertray_private.assert_sellertray_complimentary_activation_evidence_internal(p_tenant_id,v_subscription.branch_id);
      if v_complimentary_evidence->>'setupReadinessId' is distinct from v_subscription.setup_readiness_id::text
        or v_complimentary_evidence->>'requiredMasterAgreementVersionId' is distinct from v_subscription.required_master_agreement_version_id::text
        or v_complimentary_evidence->>'masterAgreementAcceptanceId' is distinct from v_subscription.master_agreement_acceptance_id::text
        or exists(select 1 from public.sellertray_branch_subscriptions s
          where s.tenant_id=p_tenant_id and s.branch_id=v_subscription.branch_id and s.id<>v_subscription.id
           and (s.lifecycle_status='pending' or (s.lifecycle_status in ('active','provisional','suspended')
             and tstzrange(s.entitlement_period_start,coalesce(s.expected_full_term_end,s.entitlement_period_end),'[)')
               && tstzrange(p_effective_at,p_entitlement_period_end,'[)')))) then
        raise exception 'Complimentary activation evidence or existing commitment changed' using errcode='23514';
      end if;
    elsif v_target='expired' then
      if v_actor_kind<>'system' or p_actor_user_id is not null
        or p_effective_at is distinct from v_subscription.entitlement_period_end or p_effective_at>now()
        or p_entitlement_period_end is not null or p_expected_full_term_end is not null then
        raise exception 'Complimentary expiry must occur at its governed boundary' using errcode='23514';
      end if;
    elsif v_target='cancelled' then
      if p_effective_at is distinct from now() then
        raise exception 'Complimentary revocation must use current server time' using errcode='23514';
      end if;
    else
      raise exception 'Complimentary terms cannot be provisionally activated, suspended or resumed' using errcode='23514';
    end if;
  end if;

$addition$||v_locked);
 v_body:=replace(v_body,v_audit,$addition$  if v_subscription.provenance_kind='complimentary' and v_target='active' then
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'complimentary_access_activated',
      jsonb_build_object('branchId',v_subscription.branch_id,'branchSubscriptionId',p_branch_subscription_id,
        'commandId',p_command_id,'reason',v_reason,'purpose',v_subscription.provenance->>'purpose',
        'startsAt',p_effective_at,'endsAt',v_new_period_end,'prerequisites',v_complimentary_evidence,
        'runtimeCutoverActive',false));
  end if;

$addition$||v_audit);
 execute v_body;
end
$migration$;

-- Owner-only immediate grant, atomic term creation + canonical activation.
-- End-user JWT verification must be supplied by a future approved transport.
create function sellertray_private.grant_sellertray_complimentary_internal(
 p_tenant_id uuid,p_branch_id uuid,p_plan_profile_version_id uuid,p_billing_cycle text,
 p_purpose text,p_reason text,p_command_id uuid,p_duration_days integer default 30
) returns jsonb language plpgsql security invoker set search_path=''
as $function$
declare
 v_actor uuid;
 v_request jsonb;
 v_evidence jsonb;
 v_existing public.sellertray_branch_subscriptions%rowtype;
 v_id uuid;
 v_start timestamptz:=now();
 v_end timestamptz;
 v_days integer:=coalesce(p_duration_days,30);
 v_purpose text:=lower(btrim(coalesce(p_purpose,'')));
 v_reason text:=btrim(coalesce(p_reason,''));
 v_activation_command uuid;
 v_result jsonb;
begin
 if p_command_id is null then raise exception 'Complimentary command is required' using errcode='22023'; end if;
 v_actor:=sellertray_private.authorize_sellertray_complimentary_admin_internal(p_tenant_id,p_branch_id,'grant');
 perform sellertray_private.lock_sellertray_complimentary_subject_internal(p_tenant_id);
 v_activation_command:=md5('sellertray-complimentary-activate|'||p_command_id::text)::uuid;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-branch-subscription-command|'||p_command_id::text,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-branch-subscription-command|'||v_activation_command::text,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-branch-subscription|'||p_tenant_id::text||'|'||p_branch_id::text,0));

 select s.* into v_existing from public.sellertray_branch_subscriptions s
 where s.tenant_id=p_tenant_id and s.creation_command_id=p_command_id;
 if found then
   if v_existing.provenance_kind='complimentary' and v_existing.branch_id=p_branch_id
      and v_existing.plan_profile_version_id=p_plan_profile_version_id and v_existing.billing_cycle=p_billing_cycle
      and v_existing.created_by_user_id=v_actor and v_existing.provenance->>'purpose'=v_purpose
      and v_existing.provenance->>'reason'=v_reason
      and v_existing.complimentary_requested_end-v_existing.complimentary_requested_start=v_days*interval '24 hours'
      and exists(select 1 from public.sellertray_branch_subscription_events e
        where e.tenant_id=p_tenant_id and e.branch_subscription_id=v_existing.id
         and e.command_id=v_activation_command and e.event_type='activated') then
     return jsonb_build_object('branchSubscriptionId',v_existing.id,'status',v_existing.lifecycle_status,
       'alreadyApplied',true,'runtimeCutoverActive',false);
   end if;
   raise exception 'Complimentary grant command is already used for different facts' using errcode='23505';
 end if;
 v_evidence:=sellertray_private.assert_sellertray_complimentary_activation_evidence_internal(p_tenant_id,p_branch_id);
 v_request:=sellertray_private.validate_sellertray_complimentary_request_internal(
   p_tenant_id,p_branch_id,p_plan_profile_version_id,p_billing_cycle,v_purpose,v_reason,v_start,v_days);
 v_end:=(v_request->>'endsAt')::timestamptz;
 insert into public.sellertray_branch_subscriptions(
   tenant_id,branch_id,plan_profile_version_id,billing_cycle,committed_at,
   setup_required,setup_readiness_id,required_master_agreement_version_id,master_agreement_acceptance_id,
   provenance_kind,provenance,creation_command_id,created_actor_kind,created_by_user_id,
   complimentary_requested_start,complimentary_requested_end
 ) values(p_tenant_id,p_branch_id,p_plan_profile_version_id,p_billing_cycle,v_start,true,
   (v_evidence->>'setupReadinessId')::uuid,(v_evidence->>'requiredMasterAgreementVersionId')::uuid,
   (v_evidence->>'masterAgreementAcceptanceId')::uuid,'complimentary',
   jsonb_build_object('purpose',v_purpose,'reason',v_reason),p_command_id,'platform_admin',v_actor,v_start,v_end)
 returning id into v_id;
 insert into public.sellertray_branch_subscription_events(
   tenant_id,branch_subscription_id,branch_id,command_id,event_type,effective_at,actor_kind,actor_user_id,reason,details
 ) values(p_tenant_id,v_id,p_branch_id,p_command_id,'created',v_start,'platform_admin',v_actor,v_reason,
   jsonb_build_object('provenanceKind','complimentary','purpose',v_purpose,'prerequisites',v_evidence));
 v_result:=public.transition_sellertray_branch_subscription(p_tenant_id,v_id,'active',v_start,v_end,v_end,
   v_activation_command,v_reason,'platform_admin',v_actor);
 return v_result||jsonb_build_object('runtimeCutoverActive',false);
end;
$function$;
revoke all on function sellertray_private.grant_sellertray_complimentary_internal(uuid,uuid,uuid,text,text,text,uuid,integer)
 from public,anon,authenticated,service_role;

commit;
