begin;
-- Preserve Business compatibility and existing business error messages.
-- Canonicalize the open-shift and nested allocation checks without enabling C2.
-- Allocation replay must pass the same original-order Branch/actor authority
-- as a new allocation, but still replay before the already-paid state check.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.open_sellertray_cash_shift(uuid,uuid,uuid,numeric,uuid)'::regprocedure);
  v_old text:='public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,p_actor_user_id)';
begin
  if strpos(v_source,v_old)=0 or strpos(v_source,'orderdesk_subscription_can_write(')=0
     or length(v_source)-length(replace(v_source,v_old,''))<>length(v_old) then
    raise exception 'Unexpected open-shift authority baseline' using errcode='23514';
  end if;
  execute replace(v_source,v_old,'public.sellertray_current_branch_operational_access_internal(p_tenant_id,p_branch_id,p_actor_user_id)');
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.sellertray_record_pos_payment_allocation(uuid,uuid,uuid,numeric,text,uuid,text)'::regprocedure);
  v_replay text:=$replay$  select * into v_existing
  from public.order_payments p
  where p.tenant_id=p_tenant_id and p.idempotency_key=v_key;
  if found then
    if v_existing.order_id<>p_order_id
       or v_existing.payment_method_id is distinct from p_payment_method_id
       or abs(v_existing.amount-p_amount)>0.005 then
      raise exception 'SellerTray payment command conflicts with an existing allocation' using errcode='23505';
    end if;
    return v_existing.id;
  end if;

$replay$;
  v_guard text:=$guard$  if not public.sellertray_user_can_operate_branch(
    p_tenant_id,v_order.branch_id,p_actor_user_id
  ) then
    raise exception 'You do not have access to take payments in this Branch' using errcode='42501';
  end if;
$guard$;
  v_new_guard text:=$guard$  if not public.sellertray_current_branch_operational_access_internal(
    p_tenant_id,v_order.branch_id,p_actor_user_id
  ) then
    raise exception 'You do not have access to take payments in this Branch' using errcode='42501';
  end if;
$guard$;
begin
  if strpos(v_source,v_replay)=0 or strpos(v_source,v_guard)=0
     or strpos(v_source,'orderdesk_subscription_can_write(')=0
     or length(v_source)-length(replace(v_source,v_replay,''))<>length(v_replay)
     or length(v_source)-length(replace(v_source,v_guard,''))<>length(v_guard)
     or strpos(v_source,v_replay)>=strpos(v_source,v_guard) then
    raise exception 'Unexpected POS allocation authority baseline' using errcode='23514';
  end if;
  v_source:=replace(v_source,v_replay,'');
  v_source:=replace(v_source,v_guard,v_new_guard||v_replay);
  execute v_source;
end
$migration$;
commit;
