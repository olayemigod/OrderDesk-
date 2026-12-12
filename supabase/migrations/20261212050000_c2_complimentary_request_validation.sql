begin;

-- Policy C request validation only. No grant, entitlement record, payment,
-- activation, or public/admin endpoint is introduced. Keep owner-only until
-- the governed grant/revocation commands and all prerequisites are implemented.
create function sellertray_private.validate_sellertray_complimentary_request_internal(
  p_tenant_id uuid,
  p_branch_id uuid,
  p_plan_profile_version_id uuid,
  p_billing_cycle text,
  p_purpose text,
  p_reason text,
  p_starts_at timestamptz default null,
  p_duration_days integer default 30
)
returns jsonb
language plpgsql
stable
security invoker
set search_path=''
as $function$
declare
  v_purpose text:=lower(btrim(coalesce(p_purpose,'')));
  v_reason text:=btrim(coalesce(p_reason,''));
  v_starts_at timestamptz:=coalesce(p_starts_at,now());
  v_days integer:=coalesce(p_duration_days,30);
  v_ends_at timestamptz;
begin
  if p_tenant_id is null or p_branch_id is null or p_plan_profile_version_id is null
     or p_billing_cycle is null or p_billing_cycle not in ('monthly','yearly') then
    raise exception 'Business, Branch, Plan Profile Version and billing cycle are required' using errcode='22023';
  end if;
  if v_purpose not in ('testing','demonstration','promotion','commercial_concession')
     or char_length(v_reason) not between 6 and 1000 then
    raise exception 'A valid complimentary purpose and reason are required' using errcode='22023';
  end if;
  if v_days not between 1 and 90 then
    raise exception 'Complimentary access duration must be between 1 and 90 days' using errcode='22023';
  end if;
  if not pg_catalog.isfinite(v_starts_at) or v_starts_at<now() then
    raise exception 'Complimentary access must have a finite, non-retroactive start' using errcode='22023';
  end if;
  v_ends_at:=v_starts_at+v_days*interval '24 hours';

  if not exists(
    select 1 from public.branches b join public.tenants t on t.id=b.tenant_id
    where b.tenant_id=p_tenant_id and b.id=p_branch_id and b.is_active and t.retired_at is null
  ) then
    raise exception 'Active SellerTray Business and Branch are required' using errcode='42501';
  end if;

  -- A new request may not pick a retired version even though the canonical
  -- subject validator also supports historical committed terms.
  if not exists(
    select 1 from public.sellertray_plan_profile_versions v
    join public.sellertray_plan_profiles p on p.id=v.plan_profile_id
    where v.id=p_plan_profile_version_id and v.status='published' and p.status='active'
      and v.effective_from<=now()
      and (v.effective_until is null or v.effective_until>v_starts_at)
  ) then
    raise exception 'A currently published Plan Profile Version is required' using errcode='23514';
  end if;
  perform public.assert_sellertray_branch_subscription_subject(
    p_tenant_id,p_branch_id,p_plan_profile_version_id,p_billing_cycle,now()
  );

  return jsonb_build_object(
    'tenantId',p_tenant_id,'branchId',p_branch_id,
    'planProfileVersionId',p_plan_profile_version_id,'billingCycle',p_billing_cycle,
    'purpose',v_purpose,'reason',v_reason,'startsAt',v_starts_at,'endsAt',v_ends_at,
    'durationDays',v_days,'provenanceKind','complimentary',
    'automaticRenewal',false,'grantAuthorized',false,'runtimeCutoverActive',false
  );
end;
$function$;
revoke all on function sellertray_private.validate_sellertray_complimentary_request_internal(uuid,uuid,uuid,text,text,text,timestamptz,integer)
  from public,anon,authenticated,service_role;

commit;
