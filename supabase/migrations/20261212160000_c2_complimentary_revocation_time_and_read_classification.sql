begin;

-- Preserve the existing strict chronological event trigger. PostgreSQL now()
-- is frozen for the entire transaction, so separate grant/revoke statements
-- inside one transaction otherwise share the same effective timestamp.
-- Only complimentary revocation uses the server statement time, and exact
-- retries continue using the original persisted effective timestamp.
do $migration$
declare
 v_body text;
 v_anchor text;
begin
 v_body:=pg_get_functiondef('sellertray_private.cancel_sellertray_pending_complimentary_internal(uuid,uuid,uuid,text)'::regprocedure);
 v_anchor:=$anchor$'cancelled',coalesce(v_effective_at,now()),null,null,$anchor$;
 if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor) then
   raise exception 'Unexpected complimentary revocation wrapper baseline' using errcode='23514';
 end if;
 execute replace(v_body,v_anchor,$patch$'cancelled',coalesce(v_effective_at,statement_timestamp()),null,null,$patch$);
 v_body:=pg_get_functiondef('public.transition_sellertray_branch_subscription(uuid,uuid,text,timestamptz,timestamptz,timestamptz,uuid,text,text,uuid)'::regprocedure);
 v_anchor:=$anchor$      if p_effective_at is distinct from now() then
        raise exception 'Complimentary revocation must use current server time'$anchor$;
 if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor) then
   raise exception 'Unexpected complimentary revocation temporal baseline' using errcode='23514';
 end if;
 execute replace(v_body,v_anchor,$patch$      if p_effective_at is distinct from statement_timestamp() then
        raise exception 'Complimentary revocation must use current server time'$patch$);
end
$migration$;

-- Distinguish effective complimentary coverage from other entitlement.
-- Legacy compatibility/non-complimentary coverage is not proof of payment.
-- Add only non-monetary counts to the existing governed Business read model.
do $migration$
declare
 v_body text:=pg_get_functiondef('public.get_sellertray_business_branch_subscription_summary(uuid,timestamptz)'::regprocedure);
 v_anchor text:=$anchor$    'entitledBranchCount',v_entitled,$anchor$;
begin
 if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor)
   or strpos(v_body,'''runtimeCutoverActive'',false')=0 then
   raise exception 'Unexpected Business subscription summary baseline' using errcode='23514';
 end if;
 execute replace(v_body,v_anchor,v_anchor||$addition$
    'complimentaryEntitledBranchCount',(select count(*)::integer from jsonb_array_elements(v_branches) b
      where b#>>'{subscription,accessMode}'='full' and b#>>'{subscription,complimentary}'='true'),
    'nonComplimentaryEntitledBranchCount',(select count(*)::integer from jsonb_array_elements(v_branches) b
      where b#>>'{subscription,accessMode}'='full' and b#>>'{subscription,complimentary}' is distinct from 'true'),
$addition$);
end
$migration$;

-- Extend the existing capability-scoped Admin Branch inspection, not a second
-- query or mutation API. Explicit null provenance means no canonical term.
do $migration$
declare
 v_body text:=pg_get_functiondef('public.list_sellertray_admin_branch_access_internal(uuid,uuid,uuid,integer)'::regprocedure);
 v_anchor text:=$anchor$    'subscriptionFound',entitlement->'subscriptionFound',$anchor$;
begin
 if strpos(v_body,v_anchor)=0 or length(v_body)-length(replace(v_body,v_anchor,''))<>length(v_anchor)
   or strpos(v_body,'''admin.merchants.read''')=0 then
   raise exception 'Unexpected Admin Branch inspection baseline' using errcode='23514';
 end if;
 execute replace(v_body,v_anchor,v_anchor||$addition$
    'provenanceKind',entitlement->'provenanceKind',
    'complimentary',coalesce(entitlement->'complimentary','false'::jsonb),
$addition$);
end
$migration$;
commit;
