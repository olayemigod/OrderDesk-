begin;
-- Match the existing trial and grace rule for expired installment terms.
-- An active compatibility row alone is never evidence of installment expiry.
do $patch$
declare
 body text:=pg_get_functiondef('public.close_sellertray_cash_shift(uuid,uuid,numeric,text,uuid)'::regprocedure);
 anchor constant text:=$old$sub.status='active' and public.sellertray_c1b_runtime_period_state(p_tenant_id)$old$;
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'sh.opened_at<=sub.grace_ends_at')=0 then
   raise exception 'Unexpected shift recovery authority';
 end if;
 execute replace(body,anchor,'sh.opened_at<=sub.current_period_end and sub.current_period_end<=now() and '||anchor);
end
$patch$;
commit;
