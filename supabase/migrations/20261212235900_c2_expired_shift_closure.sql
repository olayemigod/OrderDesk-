begin;

-- Policy A. Preserve the compatibility gate everywhere except the existing
-- close command. A suspended, cancelled or missing subscription cannot use
-- the expiry exception. No client-supplied Branch, cutoff or recovery flag.
do $patch$
declare
 body text:=pg_get_functiondef('public.close_sellertray_cash_shift(uuid,uuid,numeric,text,uuid)'::regprocedure);
 gate text:=$old$  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$old$;
begin
 if length(body)-length(replace(body,gate,''))<>length(gate)
   or strpos(body,'can_close_shift')=0 or strpos(body,'v_shift.opened_by_user_id')=0
   or strpos(body,'sellertray_user_can_operate_branch')=0 then
   raise exception 'Unexpected shift closure baseline';
 end if;
 execute replace(body,gate,$new$  if not exists(select from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if not coalesce(public.orderdesk_subscription_can_write(p_tenant_id),false) then
    perform 1 from public.tenant_subscriptions sub
    join public.sellertray_cash_shifts sh on sh.tenant_id=sub.tenant_id and sh.id=p_shift_id
    where sub.tenant_id=p_tenant_id and sh.status in ('open','closed','reviewed')
      and public.sellertray_user_can_operate_branch(p_tenant_id,sh.branch_id,p_actor_user_id)
      and (
        (sub.status='trial' and sh.opened_at<=sub.trial_ends_at and sub.trial_ends_at<=now())
        or (sub.status='grace' and sh.opened_at<=sub.grace_ends_at and sub.grace_ends_at<=now())
        or (sub.status='active' and public.sellertray_c1b_runtime_period_state(p_tenant_id)
            in ('provisional_expired','full_term_expired'))
      )
    for share of sub;
    if not found then
      raise exception 'SellerTray subscription is read-only' using errcode='42501';
    end if;
  end if;$new$);
end
$patch$;
commit;
