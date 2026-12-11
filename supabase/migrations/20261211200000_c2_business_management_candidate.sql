begin;
-- Approved Policy B: expose commercial eligibility as a target-only read fact.
-- Existing summary already resolves exact independent Branch terms and enforces
-- Owner/Manager read access. Do not grant a capability or activate runtime.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.get_sellertray_business_branch_subscription_summary(uuid,timestamptz)'::regprocedure);
  v_anchor text:=$anchor$    'entitledBranchCount',v_entitled,$anchor$;
begin
  if strpos(v_source,v_anchor)=0
    or length(v_source)-length(replace(v_source,v_anchor,''))<>length(v_anchor)
    or strpos(v_source,'''runtimeCutoverActive'',false')=0
    or strpos(v_source,'resolve_sellertray_branch_entitlement(')=0
    or strpos(v_source,'v_member_role not in (''owner'',''manager'')')=0 then
    raise exception 'Unexpected Business entitlement summary baseline' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,v_anchor||$addition$
    'candidateManagementCommercialEligible',(
      v_entitled>0 and exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null)
    ),
    'candidateManagementAuthority','commercial_prerequisite_only',
$addition$);
end
$migration$;
commit;
