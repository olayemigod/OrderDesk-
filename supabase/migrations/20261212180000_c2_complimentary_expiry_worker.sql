begin;

-- Candidate only. Do not install a schedule or expose a service RPC.
-- The resolver enforces the half-open period even if this job never runs.
-- Reuse sellertray_branch_subscriptions_renewal_idx for tenant and deadline.

create function sellertray_private.expire_due_sellertray_complimentary_internal(
 p_tenant_id uuid, p_limit integer default 50
) returns jsonb language plpgsql security invoker set search_path=''
as $function$
declare
 r record;
 v_command uuid;
 v_result jsonb;
 v_expired integer:=0;
 v_skipped integer:=0;
 v_previous_guard text:=current_setting('sellertray.branch_subscription_mutation',true);
begin
 if p_tenant_id is null or p_limit is null or p_limit not between 1 and 100 then
   raise exception 'Business and batch size from 1 to 100 required' using errcode='22023';
 end if;

 -- No caller clock, user identity or term override. The deadline is immutable.
 for r in
   select s.id,s.branch_id,s.entitlement_period_end
   from public.sellertray_branch_subscriptions s
   where s.tenant_id=p_tenant_id and s.provenance_kind='complimentary'
     and s.lifecycle_status='active' and s.entitlement_period_end<=now()
   order by s.entitlement_period_end,s.id limit p_limit
 loop
   v_command:=md5('sellertray-complimentary-expire|'||p_tenant_id::text||'|'||r.id::text)::uuid;
   -- Same lock order as the transition. Complimentary terms have no parent
   -- order. Never hold the row while waiting for a command or Branch lock.
   if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended(
      'sellertray-branch-subscription-command|'||v_command::text,0)) then
     v_skipped:=v_skipped+1;
     continue;
   end if;
   if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended(
      'sellertray-branch-subscription|'||p_tenant_id::text||'|'||r.branch_id::text,0)) then
     v_skipped:=v_skipped+1;
     continue;
   end if;
   perform 1 from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.id=r.id and s.branch_id=r.branch_id
      and s.provenance_kind='complimentary' and s.lifecycle_status='active'
      and s.entitlement_period_end=r.entitlement_period_end
    for update skip locked;
   if not found then
     v_skipped:=v_skipped+1;
     continue;
   end if;
   v_result:=public.transition_sellertray_branch_subscription(
     p_tenant_id,r.id,'expired',r.entitlement_period_end,null,null,
     v_command,'Complimentary access reached its approved end','system',null);
   perform set_config('sellertray.branch_subscription_mutation',coalesce(v_previous_guard,''),true);
   if v_result->>'status' is distinct from 'expired' or v_result->>'alreadyApplied' is distinct from 'false' then
     raise exception 'Unexpected complimentary expiry transition' using errcode='23514';
   end if;
   v_expired:=v_expired+1;
 end loop;
 return jsonb_build_object('expiredCount',v_expired,'skippedCount',v_skipped,'runtimeCutoverActive',false);
end;
$function$;
revoke all on function sellertray_private.expire_due_sellertray_complimentary_internal(uuid,integer)
 from public,anon,authenticated,service_role;

commit;
