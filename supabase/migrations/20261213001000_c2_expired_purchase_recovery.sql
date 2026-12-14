begin;

-- The callers already lock the persisted PO and require current Owner or
-- Manager authority. Never take a Branch, cutoff or scope from the client.
create function sellertray_private.purchase_expiry_recovery_allowed(
 p_order public.sellertray_purchase_orders,p_actor uuid,p_action text
) returns boolean language plpgsql security invoker set search_path='' as $fn$
declare
 cutoff timestamptz;
begin
 if p_actor is null or p_actor is distinct from auth.uid()
   or public.sellertray_purchase_management_role(p_order.tenant_id,p_actor) is not true
   or public.sellertray_user_can_read_branch(p_order.tenant_id,p_order.branch_id,p_actor) is not true then
   return false;
 end if;
 select case
   when s.status='trial' then s.trial_ends_at
   when s.status='grace' then s.grace_ends_at
   when s.status='active' and public.sellertray_c1b_runtime_period_state(s.tenant_id)
     in ('provisional_expired','full_term_expired') then s.current_period_end
 end into cutoff
 from public.tenant_subscriptions s join public.tenants t on t.id=s.tenant_id
 where s.tenant_id=p_order.tenant_id and t.retired_at is null for share of s,t;
 if cutoff is null or cutoff>now() or p_order.created_at is null or p_order.created_at>cutoff then
   return false;
 end if;
 if p_action='cancel' and p_order.status in ('draft','cancelled') then
   return p_order.ordered_at is null or p_order.ordered_at<=cutoff;
 end if;
 return p_action in ('payment','reversal','cancel')
    and p_order.ordered_at is not null and p_order.ordered_at<=cutoff
    and p_order.status in ('ordered','partially_received','received','cancelled');
end;
$fn$;
revoke all on function sellertray_private.purchase_expiry_recovery_allowed(public.sellertray_purchase_orders,uuid,text)
 from public,anon,authenticated,service_role;

-- Retain each canonical command's validation, original payment, reversal,
-- receipt, cancellation and replay safeguards. Only relocate its write gate.
do $patch$
declare
 spec record;
 body text;
 gate text:=$pattern$if not public[.]orderdesk_subscription_can_write[(]p_tenant_id[)] then[[:space:]]+raise exception 'SellerTray subscription is read-only' using errcode='42501';[[:space:]]+end if;$pattern$;
 anchor text:=$anchor$if not found then raise exception 'Purchase order not found' using errcode='P0002'; end if;$anchor$;
begin
 for spec in select * from (values
   ('public.record_sellertray_supplier_payment(uuid,uuid,text,text,numeric,timestamptz,text)','payment'),
   ('public.reverse_sellertray_supplier_payment(uuid,uuid,text)','reversal'),
   ('public.cancel_sellertray_purchase_order(uuid,uuid,text)','cancel')
 ) as commands(signature,action)
 loop
   body:=pg_get_functiondef(spec.signature::regprocedure);
   if (select count(*) from regexp_matches(body,gate,'g'))<>1
     or length(body)-length(replace(body,anchor,''))<>length(anchor)
     or strpos(body,'sellertray_purchase_management_role')=0
     or strpos(body,'for update;')=0 then
     raise exception 'Unexpected purchase command baseline %',spec.signature;
   end if;
   body:=regexp_replace(body,gate,'');
   execute replace(body,anchor,anchor||format($guard$
  if not exists(select from public.tenants t where t.id=p_tenant_id and t.retired_at is null)
     or (public.orderdesk_subscription_can_write(p_tenant_id) is not true
         and sellertray_private.purchase_expiry_recovery_allowed(v_po,v_user_id,%L) is not true) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$guard$,spec.action));
 end loop;
end
$patch$;
commit;
