begin;

-- Policy C: read-only conflict check before any grant request can proceed.
-- No new term or entitlement authority is exposed. The future grant command
-- must repeat these checks while holding the canonical Branch/order locks.
create function sellertray_private.assert_sellertray_complimentary_term_available_internal(
  p_tenant_id uuid,p_branch_id uuid,p_starts_at timestamptz,p_ends_at timestamptz
)
returns void
language plpgsql
stable
security invoker
set search_path=''
as $function$
begin
  if p_tenant_id is null or p_branch_id is null or p_starts_at is null or p_ends_at is null
     or not pg_catalog.isfinite(p_starts_at) or not pg_catalog.isfinite(p_ends_at)
     or p_ends_at<=p_starts_at then
    raise exception 'Valid complimentary Branch and period are required' using errcode='22023';
  end if;
  -- An unresolved canonical commitment must enter governed recovery first.
  -- Protect the expected full window of an existing provisional/suspended
  -- commitment, not only the shorter currently operational period.
  if exists(
    select 1 from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id
      and s.lifecycle_status='pending'
  ) then
    raise exception 'Resolve the existing pending Branch subscription before requesting complimentary access' using errcode='23514';
  end if;
  if exists(
    select 1 from public.sellertray_branch_subscriptions s
    where s.tenant_id=p_tenant_id and s.branch_id=p_branch_id
      and s.lifecycle_status in ('active','provisional','suspended')
      and s.entitlement_period_start is not null and s.entitlement_period_end is not null
      and tstzrange(s.entitlement_period_start,coalesce(s.expected_full_term_end,s.entitlement_period_end),'[)')
          && tstzrange(p_starts_at,p_ends_at,'[)')
  ) then
    raise exception 'Complimentary access cannot overlap an existing Branch subscription commitment' using errcode='23P01';
  end if;
end;
$function$;
revoke all on function sellertray_private.assert_sellertray_complimentary_term_available_internal(uuid,uuid,timestamptz,timestamptz)
  from public,anon,authenticated,service_role;

do $migration$
declare
  v_body text:=pg_get_functiondef('sellertray_private.validate_sellertray_complimentary_request_internal(uuid,uuid,uuid,text,text,text,timestamptz,integer)'::regprocedure);
  v_anchor text:=$anchor$  return jsonb_build_object(
    'tenantId',p_tenant_id,'branchId',p_branch_id,$anchor$;
begin
  if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor) then
    raise exception 'Unexpected complimentary request validator baseline' using errcode='23514';
  end if;
  execute replace(v_body,v_anchor,$addition$  perform sellertray_private.assert_sellertray_complimentary_term_available_internal(
    p_tenant_id,p_branch_id,v_starts_at,v_ends_at
  );

$addition$||v_anchor);
end
$migration$;
commit;
