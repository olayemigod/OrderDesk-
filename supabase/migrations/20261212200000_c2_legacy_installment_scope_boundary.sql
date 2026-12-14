begin;

-- Compatibility is only for a Business-level installment. A confirmed
-- Branch payment must never enter the legacy tenant entitlement chain.
-- Preserve the existing lock, provider evidence and Master agreement checks.
do $migration$
declare
  body text:=pg_get_functiondef('public.reconcile_sellertray_installment_entitlement(uuid,uuid)'::regprocedure);
  anchor text:=$old$  select io.commercial_order_id into strict v_commercial_order_id
  from public.sellertray_commercial_installment_obligations io
  where io.tenant_id=p_tenant_id
    and io.id=p_installment_obligation_id;$old$;
begin
  if length(body)-length(replace(body,anchor,''))<>length(anchor)
     or strpos(body,'assert_sellertray_allocated_provider_evidence_current_internal')=0
     or strpos(body,'reconcile_sellertray_installment_entitlement_package_core')=0 then
    raise exception 'Unexpected installment reconciliation baseline' using errcode='23514';
  end if;
  execute replace(body,anchor,$new$  declare
    obligation public.sellertray_commercial_installment_obligations%rowtype;
  begin
    select io.* into strict obligation
    from public.sellertray_commercial_installment_obligations io
    where io.tenant_id=p_tenant_id and io.id=p_installment_obligation_id;
    -- Only the older schema lacks this field. Once present even NULL or
    -- unknown future scopes must fail closed. No caller-supplied scope.
    if to_jsonb(obligation) ? 'obligation_scope'
       and (to_jsonb(obligation)->>'obligation_scope') is distinct from 'commercial_order' then
      raise exception 'Branch settlement requires independent Branch entitlement reconciliation'
        using errcode='23514';
    end if;
    v_commercial_order_id:=obligation.commercial_order_id;
  end;$new$);
end
$migration$;

-- Carry the signer check into the standalone candidate as well. Preserve
-- the November order lock and all current package / confirmation logic.
do $migration$
declare
  body text:=pg_get_functiondef('public.confirm_sellertray_agreement_package(uuid,uuid,text,jsonb,uuid,uuid)'::regprocedure);
  anchor text:='  select tm.role into v_role';
begin
  if length(body)-length(replace(body,anchor,''))<>length(anchor)
     or strpos(body,'perform public.lock_sellertray_commercial_order')=0 then
    raise exception 'Unexpected confirmation baseline' using errcode='23514';
  end if;
  execute replace(body,anchor,$new$  -- The authentication identity, not a request-body actor ID, governs signing.
  -- Trusted service-role orchestration still supplies the verified user ID.
  if coalesce(
       nullif(pg_catalog.current_setting('request.jwt.claim.role',true),''),
       nullif(auth.jwt()->>'role',''),
       ''
     ) <> 'service_role'
     and auth.uid() is distinct from p_actor_user_id then
    raise exception 'Authenticated signer must match the current user'
      using errcode='42501';
  end if;

$new$||anchor);
end
$migration$;

commit;
