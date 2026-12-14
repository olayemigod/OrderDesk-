begin;
-- Use the verified end-user JWT, never a request-supplied actor or assurance
-- level. The same checks apply if PostgREST is reached without the Edge UI.
create function public.sellertray_admin_complimentary(
 p_tenant_id uuid, p_branch_id uuid, p_action text,
 p_command_id uuid default null, p_reason text default null,
 p_plan_id uuid default null, p_cycle text default null, p_purpose text default null,
 p_days integer default null, p_subscription_id uuid default null
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
 actor uuid;
 context_data jsonb;
 outcome jsonb;
 choices jsonb;
 term jsonb;
begin
 if p_action is null or p_action not in ('prepare_grant','prepare_revoke','grant','revoke') then
   raise exception 'Invalid complimentary action' using errcode='22023';
 end if;
 actor:=sellertray_private.authorize_sellertray_complimentary_admin_internal(
   p_tenant_id,p_branch_id,case when p_action in ('prepare_grant','grant') then 'grant' else 'revoke' end);
 if public.platform_admin_has_capability(actor,'admin.merchants.read',p_tenant_id,now()) is not true then
   raise exception 'Business inspection required' using errcode='42501';
 end if;
 context_data:=jsonb_build_object('tenantId',p_tenant_id,'branchId',p_branch_id,
   'action',p_action,'runtimeCutoverActive',false);
 if p_action in ('prepare_grant','prepare_revoke') then
   if num_nonnulls(p_command_id,p_reason,p_plan_id,p_cycle,p_purpose,p_days,p_subscription_id)>0 then
     raise exception 'Review cannot include a command' using errcode='22023';
   end if;
   if p_action='prepare_grant' then
     perform sellertray_private.assert_sellertray_complimentary_activation_evidence_internal(p_tenant_id,p_branch_id);
     select jsonb_agg(jsonb_build_object('id',v.id,'name',v.display_name,'version',v.version,
       'cycles',v.allowed_billing_cycles) order by p.sort_order,v.display_name,v.version desc)
     into choices from public.sellertray_plan_profile_versions v
     join public.sellertray_plan_profiles p on p.id=v.plan_profile_id
     where v.status='published' and p.status='active' and v.effective_from<=now()
       and (v.effective_until is null or v.effective_until>now());
     return context_data||jsonb_build_object('plans',coalesce(choices,'[]'::jsonb));
   end if;
   select jsonb_build_object('id',s.id,'name',v.display_name,'endsAt',s.entitlement_period_end)
     into term from public.sellertray_branch_subscriptions s
     join public.sellertray_plan_profile_versions v on v.id=s.plan_profile_version_id
     where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.provenance_kind='complimentary'
       and s.lifecycle_status='active' and s.entitlement_period_start<=statement_timestamp()
       and s.entitlement_period_end>statement_timestamp();
   if term is null then raise exception 'No current complimentary term' using errcode='23514'; end if;
   return context_data||jsonb_build_object('term',term);
 end if;
 if p_command_id is null or char_length(btrim(coalesce(p_reason,''))) not between 6 and 1000
    or char_length(regexp_replace(p_reason,'[[:space:]]','','g'))<6 then
   raise exception 'Command and reason required' using errcode='22023';
 end if;
 if p_action='grant' then
   if p_subscription_id is not null or num_nonnulls(p_plan_id,p_cycle,p_purpose,p_days)<>4
      or p_days not between 1 and 90 then
     raise exception 'Invalid complimentary grant' using errcode='22023';
   end if;
   outcome:=sellertray_private.grant_sellertray_complimentary_internal(
     p_tenant_id,p_branch_id,p_plan_id,p_cycle,p_purpose,p_reason,p_command_id,p_days);
 else
   if p_subscription_id is null or num_nonnulls(p_plan_id,p_cycle,p_purpose,p_days)>0 then
     raise exception 'Invalid complimentary revocation' using errcode='22023';
   end if;
   perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
     'sellertray-branch-subscription-command|'||p_command_id::text,0));
   if not exists(select from public.sellertray_branch_subscriptions s
       where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id and s.id=p_subscription_id
       and s.provenance_kind='complimentary' and (
         (s.lifecycle_status='active' and s.entitlement_period_start<=statement_timestamp()
           and s.entitlement_period_end>statement_timestamp())
         or (s.lifecycle_status='cancelled' and exists(
           select from public.sellertray_branch_subscription_events e where e.tenant_id=s.tenant_id
             and e.branch_subscription_id=s.id and e.command_id=p_command_id and e.event_type='cancelled'
             and e.actor_user_id=actor and e.reason=btrim(p_reason))))) then
     raise exception 'Review the current complimentary term' using errcode='23514';
   end if;
   outcome:=sellertray_private.cancel_sellertray_pending_complimentary_internal(
     p_tenant_id,p_subscription_id,p_command_id,btrim(p_reason));
 end if;
 return context_data||jsonb_build_object('commandId',p_command_id,'branchSubscriptionId',outcome->'branchSubscriptionId',
   'status',outcome->'status','alreadyApplied',outcome->'alreadyApplied');
end
$fn$;
revoke all on function public.sellertray_admin_complimentary(uuid,uuid,text,uuid,text,uuid,text,text,integer,uuid)
 from public,anon,service_role;
grant execute on function public.sellertray_admin_complimentary(uuid,uuid,text,uuid,text,uuid,text,text,integer,uuid)
 to authenticated;
commit;
