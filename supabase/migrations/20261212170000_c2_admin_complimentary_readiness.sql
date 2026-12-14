begin;

-- Read-only Admin preflight. The existing Edge transport verifies the user's
-- identity and AAL2 before calling this service-only RPC. Do not expose grant
-- execution, accept a claimed assurance level, or create entitlement evidence.
create function public.assess_sellertray_admin_complimentary_readiness_internal(
 p_actor_user_id uuid,p_tenant_id uuid,p_branch_id uuid
) returns jsonb language plpgsql stable security definer set search_path=''
as $function$
declare
 v_evidence jsonb;
 v_blocker text;
begin
 if p_actor_user_id is null or p_tenant_id is null or p_branch_id is null
   or not exists(select 1 from public.platform_admins a where a.user_id=p_actor_user_id and a.role='admin')
   or not coalesce(public.platform_admin_has_capability(p_actor_user_id,'admin.merchants.read',p_tenant_id,now()),false)
   or not coalesce(public.platform_admin_has_capability(p_actor_user_id,'admin.complimentary.grant',p_tenant_id,now()),false)
   or not exists(select 1 from public.branches b join public.tenants t on t.id=b.tenant_id
     where b.tenant_id=p_tenant_id and b.id=p_branch_id and b.is_active and t.retired_at is null) then
   raise exception 'Scoped complimentary assessment capability required' using errcode='42501';
 end if;
 v_evidence:=sellertray_private.assess_sellertray_complimentary_prerequisites_internal(p_tenant_id,p_branch_id);
 begin
   perform sellertray_private.assert_sellertray_complimentary_activation_evidence_internal(p_tenant_id,p_branch_id);
 exception when check_violation then
   v_blocker:=case sqlerrm
     when 'Existing or suspended legacy Business access requires resolution' then 'legacy_access_review'
     when 'Unresolved provider charge evidence requires review' then 'provider_review'
     when 'Complimentary service delivery prerequisites are incomplete' then 'service_delivery_incomplete'
     else 'review_required' end;
 end;
 return jsonb_build_object('tenantId',p_tenant_id,'branchId',p_branch_id,
   'resolvedAt',now(),'masterAgreementAccepted',v_evidence->'masterAgreementAccepted',
   'settledSetupEvidenceFound',v_evidence->'settledSetupEvidenceFound',
   'unresolvedPurchaseCount',v_evidence->'unresolvedPurchaseCount',
   'unlinkedCheckoutReviewRequired',v_evidence->'unlinkedCheckoutReviewRequired',
   'serviceDeliveryReady',v_blocker is null,'blockerCode',v_blocker,
   'termValidationRequired',true,'grantAuthorized',false,'runtimeCutoverActive',false);
end;
$function$;
revoke all on function public.assess_sellertray_admin_complimentary_readiness_internal(uuid,uuid,uuid)
 from public,anon,authenticated;
grant execute on function public.assess_sellertray_admin_complimentary_readiness_internal(uuid,uuid,uuid) to service_role;

do $migration$
declare
 v_body text:=pg_get_functiondef('public.list_sellertray_admin_branch_access_internal(uuid,uuid,uuid,integer)'::regprocedure);
 v_anchor text:=$anchor$    'complimentary',coalesce(entitlement->'complimentary','false'::jsonb),$anchor$;
begin
 if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor) then
   raise exception 'Unexpected Admin Branch inspection provenance baseline' using errcode='23514';
 end if;
 execute replace(v_body,v_anchor,v_anchor||$addition$
    'complimentaryAssessmentAvailable',is_active
      and exists(select 1 from public.platform_admins a where a.user_id=p_actor_user_id and a.role='admin')
      and coalesce(public.platform_admin_has_capability(p_actor_user_id,'admin.complimentary.grant',p_tenant_id,v_now),false),
$addition$);
end
$migration$;
commit;
