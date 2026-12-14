begin;
-- AI is a paid-service operation distinct from ordinary historical reporting.
-- Its selected Branch is the service subject, while the existing management
-- report context remains explicitly Business-wide. No target grant activates
-- the legacy runtime, and no candidate usage allowance becomes a live quota.
create function public.get_sellertray_ai_insight_access(p_tenant_id uuid,p_branch_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $access$
declare
 v_actor uuid:=(select auth.uid());
 v_role text;
 v_branch jsonb;
 v_current boolean;
 v_feature boolean;
 v_capability boolean;
begin
 select tm.role into v_role from public.tenant_members tm
 join public.tenants t on t.id=tm.tenant_id and t.retired_at is null
 where tm.tenant_id=p_tenant_id and tm.user_id=v_actor;
 if v_actor is null or coalesce(v_role,'') not in ('owner','manager')
  or not coalesce(public.sellertray_user_has_capability(p_tenant_id,v_actor,'can_view_reports'),false) then
  raise exception 'Owner or Manager report access is required for SellerTray AI insights' using errcode='42501';
 end if;
 if not coalesce(public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,v_actor),false) then
  raise exception 'SellerTray Branch read access required' using errcode='42501';
 end if;
 v_branch:=public.resolve_sellertray_branch_entitlement(p_tenant_id,p_branch_id,now());
 v_current:=public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,v_actor);
 v_feature:=exists(select 1 from jsonb_array_elements(v_branch->'features') f
   where f->>'code'='ai_insights' and f->>'effectiveEnabled'='true');
 v_capability:=exists(select 1 from jsonb_array_elements(v_branch->'capabilities') c
   where c->>'code'='ai.insights.use' and c->>'effectiveEnabled'='true');
 return jsonb_build_object('tenantId',p_tenant_id,'branchId',p_branch_id,'actorUserId',v_actor,
  'runtimeCutoverActive',false,'currentAllowed',v_current,
  'reasonCode',case when v_current then null else 'branch_access_restricted' end,
  'targetFeatureEnabled',v_feature,'targetCapabilityEnabled',v_capability,
  'targetEntitlementAllows',v_feature and v_capability and coalesce(v_branch->>'accessMode'='full',false),
  'dataScope','business_management_reports','resolvedAt',now());
end;
$access$;
revoke all on function public.get_sellertray_ai_insight_access(uuid,uuid) from public,anon,service_role;
grant execute on function public.get_sellertray_ai_insight_access(uuid,uuid) to authenticated;

-- Close null-membership and report-capability gaps in the existing read model.
-- Keep its existing signature and report calculations for compatible reads.
do $migration$
declare
 v_source text:=pg_get_functiondef('public.sellertray_ai_insight_context(uuid,integer)'::regprocedure);
 v_pattern text:='if[[:space:]]+v_role[[:space:]]+not in[[:space:]]*[(]''owner'',''manager''[)]';
begin
 if not (v_source ~ v_pattern) then
  raise exception 'Expected AI management access guard missing' using errcode='23514';
 end if;
 execute regexp_replace(v_source,v_pattern,
  'if coalesce(v_role,'''') not in (''owner'',''manager'') or not coalesce(public.sellertray_user_has_capability(p_tenant_id,v_user_id,''can_view_reports''),false) or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null)');
end
$migration$;

-- Revalidate before assembling context, under the actual merchant JWT.
create function public.sellertray_ai_insight_context_for_branch(p_tenant_id uuid,p_branch_id uuid,p_days integer)
returns jsonb language plpgsql stable security definer set search_path=''
as $context$
declare v_access jsonb;
begin
 v_access:=public.get_sellertray_ai_insight_access(p_tenant_id,p_branch_id);
 if v_access->>'currentAllowed' is distinct from 'true' then
  raise exception 'AI access is restricted for this Branch. Review Billing or select an available Branch.' using errcode='42501';
 end if;
 return public.sellertray_ai_insight_context(p_tenant_id,p_days)
  || jsonb_build_object('serviceBranchId',p_branch_id,'dataScope','business_management_reports');
end;
$context$;
revoke all on function public.sellertray_ai_insight_context_for_branch(uuid,uuid,integer) from public,anon,service_role;
grant execute on function public.sellertray_ai_insight_context_for_branch(uuid,uuid,integer) to authenticated;
commit;
