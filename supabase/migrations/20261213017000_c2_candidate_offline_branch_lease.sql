begin;
-- Keep the existing response contract. Rehearsal may narrow authority only.
-- The offline lease cannot outlive either commercial deadline or the 24h cap.
do $patch$
declare
 body text:=pg_get_functiondef('public.get_sellertray_current_branch_access(uuid,uuid)'::regprocedure);
 anchor text:='if v_end is not null and v_end<=v_now then v_allowed:=false; end if;';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'v_branch:=public.resolve_sellertray_branch_entitlement')=0
    or strpos(body,'least(v_now+interval ''24 hours''')=0 then
   raise exception 'Unexpected selected Branch access projection';
 end if;
 execute replace(body,anchor,$guard$if sellertray_private.management_candidate_enforced() then
    if v_branch->>'accessMode' is distinct from 'full' then
      v_allowed:=false;
      v_end:=null;
    else
      v_end:=least(v_end,nullif(v_branch->>'entitlementPeriodEnd','')::timestamptz);
    end if;
  end if;
  $guard$||anchor);
end
$patch$;
commit;
