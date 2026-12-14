begin;

-- Explicit assignment is required for both complimentary actions. Existing
-- unrelated Admin capabilities retain their compatibility fallback.
alter table public.platform_admin_capability_grant_versions
  drop constraint if exists platform_admin_capability_code_check;

alter table public.platform_admin_capability_grant_versions
  add constraint platform_admin_capability_code_check check (
    capability_code in (
      'admin.pricing.manage',
      'admin.plans.manage',
      'admin.commercial_tax.manage',
      'admin.commercial_payment_methods.manage',
      'admin.payments.reconcile',
      'admin.installments.manage',
      'admin.branch_setup.manage',
      'admin.agreements.publish',
      'admin.merchants.read',
      'admin.merchants.retire',
      'admin.merchants.act',
      'admin.payments.read',
      'admin.payments.act',
      'admin.audit.read',
      'admin.audit.export',
      'admin.complimentary.grant',
      'admin.complimentary.revoke'
    )
  );


do $migration$
declare
 v_body text:=pg_get_functiondef('public.platform_admin_has_capability(uuid,text,uuid,timestamptz)'::regprocedure);
 v_anchor text:=$anchor$return coalesce(v_enabled,v_role='admin');$anchor$;
begin
 if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor) then
   raise exception 'Unexpected Admin capability resolver baseline' using errcode='23514';
 end if;
 execute replace(v_body,v_anchor,$replacement$return coalesce(v_enabled,v_role='admin' and p_capability_code not in ('admin.complimentary.grant','admin.complimentary.revoke'));$replacement$);
end
$migration$;

-- Private, invoker-only authority. A future transport must preserve verified
-- end-user JWT identity; never accept a caller-supplied assurance level.
create function sellertray_private.authorize_sellertray_complimentary_admin_internal(
 p_tenant_id uuid,p_branch_id uuid,p_action text
) returns uuid language plpgsql stable security invoker set search_path=''
as $function$
declare
 v_actor uuid:=(select auth.uid());
 v_claims jsonb:=(select auth.jwt());
 v_capability text;
begin
 if v_actor is null or v_claims->>'sub' is distinct from v_actor::text
    or v_claims->>'role' is distinct from 'authenticated'
    or v_claims->>'aal' is distinct from 'aal2' then
   raise exception 'Verified administrator MFA is required' using errcode='42501';
 end if;
 if p_action not in ('grant','revoke') or p_action is null then
   raise exception 'Invalid complimentary administration action' using errcode='22023';
 end if;
 v_capability:='admin.complimentary.'||p_action;
 if p_tenant_id is null or p_branch_id is null
   or not exists(select 1 from public.platform_admins a where a.user_id=v_actor and a.role='admin')
   or not coalesce(public.platform_admin_has_capability(v_actor,v_capability,p_tenant_id,now()),false)
   or not exists(select 1 from public.branches b join public.tenants t on t.id=b.tenant_id
     where b.tenant_id=p_tenant_id and b.id=p_branch_id and t.retired_at is null
       and (p_action='revoke' or b.is_active)) then
   raise exception 'Scoped complimentary administration capability required' using errcode='42501';
 end if;
 return v_actor;
end;
$function$;
revoke all on function sellertray_private.authorize_sellertray_complimentary_admin_internal(uuid,uuid,text)
 from public,anon,authenticated,service_role;

-- Protect the generic lifecycle route too, including replay acknowledgements.
-- Existing activation hold stays in force. No new paid-term authority changes.
do $migration$
declare
 v_body text:=pg_get_functiondef('public.transition_sellertray_branch_subscription(uuid,uuid,text,timestamptz,timestamptz,timestamptz,uuid,text,text,uuid)'::regprocedure);
 v_gate text:=$anchor$  -- The parent commitment is immutable. Acquire its lock before the$anchor$;
 v_audit text:=$anchor$  return jsonb_build_object(
    'branchSubscriptionId',p_branch_subscription_id,
    'branchId',v_subscription.branch_id,$anchor$;
begin
 if strpos(v_body,v_gate)=0 or length(v_body)-length(replace(v_body,v_gate,''))<>length(v_gate)
    or strpos(v_body,v_audit)=0 or length(v_body)-length(replace(v_body,v_audit,''))<>length(v_audit) then
   raise exception 'Unexpected Branch subscription lifecycle baseline' using errcode='23514';
 end if;
 v_body:=replace(v_body,v_gate,$addition$  if v_target='cancelled' then
    select s.branch_id into v_branch_id from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.id=p_branch_subscription_id and s.provenance_kind='complimentary';
    if found then
      if v_actor_kind<>'platform_admin' or p_actor_user_id is distinct from
        sellertray_private.authorize_sellertray_complimentary_admin_internal(p_tenant_id,v_branch_id,'revoke') then
        raise exception 'Verified complimentary revocation actor required' using errcode='42501';
      end if;
    end if;
  end if;

$addition$||v_gate);
 v_body:=replace(v_body,v_audit,$addition$  if v_subscription.provenance_kind='complimentary' and v_target='cancelled' then
    insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
    values(p_actor_user_id,p_tenant_id,'complimentary_commitment_cancelled',
      jsonb_build_object('branchId',v_subscription.branch_id,'branchSubscriptionId',p_branch_subscription_id,
        'commandId',p_command_id,'reason',v_reason,'previousStatus',v_subscription.lifecycle_status,
        'runtimeCutoverActive',false));
  end if;

$addition$||v_audit);
 execute v_body;
end
$migration$;

-- Pending commitment cancellation, not an active grant revocation or grant
-- creation endpoint. Reuse the canonical command lock and stored effective time.
create function sellertray_private.cancel_sellertray_pending_complimentary_internal(
 p_tenant_id uuid,p_subscription_id uuid,p_command_id uuid,p_reason text
) returns jsonb language plpgsql security invoker set search_path=''
as $function$
declare
 v_subject public.sellertray_branch_subscriptions%rowtype;
 v_actor uuid;
 v_effective_at timestamptz;
begin
 if p_tenant_id is null or p_subscription_id is null or p_command_id is null
   or char_length(btrim(coalesce(p_reason,''))) not between 6 and 1000 then
   raise exception 'Complimentary commitment, command and reason required' using errcode='22023';
 end if;
 select s.* into v_subject from public.sellertray_branch_subscriptions s
 where s.tenant_id=p_tenant_id and s.id=p_subscription_id and s.provenance_kind='complimentary';
 if not found then raise exception 'Complimentary commitment not found for this Business' using errcode='42501'; end if;
 v_actor:=sellertray_private.authorize_sellertray_complimentary_admin_internal(p_tenant_id,v_subject.branch_id,'revoke');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
   'sellertray-branch-subscription-command|'||p_command_id::text,0));
 select e.effective_at into v_effective_at from public.sellertray_branch_subscription_events e
 where e.tenant_id=p_tenant_id and e.command_id=p_command_id;
 -- Canonical transition validates exact subject, actor, reason and command.
 return public.transition_sellertray_branch_subscription(
   p_tenant_id,p_subscription_id,'cancelled',coalesce(v_effective_at,now()),null,null,
   p_command_id,p_reason,'platform_admin',v_actor);
end;
$function$;
revoke all on function sellertray_private.cancel_sellertray_pending_complimentary_internal(uuid,uuid,uuid,text)
 from public,anon,authenticated,service_role;
commit;
