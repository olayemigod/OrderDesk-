begin;

-- Policy A. Extend only the append-only historical evidence command.
-- Never change the stock movement, opening stock or adjustment write gate.
do $patch$
declare
 body text:=pg_get_functiondef('public.record_sellertray_inventory_cost_basis_for_actor(uuid,uuid,numeric,text,text,uuid,uuid,uuid)'::regprocedure);
 gate text:=$old$  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$old$;
begin
 if length(body)-length(replace(body,gate,''))<>length(gate)
   or strpos(body,'sellertray_user_can_read_branch')=0
   or strpos(body,'can_adjust_stock')=0 or strpos(body,'can_manage_purchasing')=0
   or strpos(body,'v_m.quantity_delta<=0')=0 then
   raise exception 'Unexpected inventory cost evidence authority';
 end if;
 execute replace(body,gate,$new$  if v_cost::text in ('NaN','Infinity','-Infinity') then
    raise exception 'A finite Stock-UOM cost is required' using errcode='22023';
  end if;
  if not exists(select from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if public.orderdesk_subscription_can_write(p_tenant_id) is not true then
    -- Only the signed-in historical correction path may use this exception.
    -- A backdated business date cannot qualify a newly inserted movement.
    if auth.uid() is distinct from v_user_id then
      raise exception 'Authenticated historical cost operator required' using errcode='42501';
    end if;
    perform 1 from public.tenant_subscriptions s
    join public.tenants t on t.id=s.tenant_id and t.retired_at is null
    where s.tenant_id=p_tenant_id and
      case s.status
        when 'trial' then s.trial_ends_at
        when 'grace' then s.grace_ends_at
        when 'active' then case when public.sellertray_c1b_runtime_period_state(s.tenant_id)
          in ('provisional_expired','full_term_expired') then s.current_period_end end
      end between greatest(v_m.business_at,v_m.created_at) and now()
    for share of s,t;
    if not found then
      raise exception 'SellerTray subscription is read-only' using errcode='42501';
    end if;
  end if;$new$);
end
$patch$;
commit;
