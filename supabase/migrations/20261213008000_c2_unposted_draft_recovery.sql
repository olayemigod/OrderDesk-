begin;

-- A one-use authorization binds the existing order guard to the exact
-- tombstone approved by the service-only command in this transaction.
create table sellertray_private.draft_deletion_proof(
 transaction_id bigint not null,
 tenant_id uuid not null,
 order_id uuid not null,
 actor_id uuid not null,
 command_hash text not null,
 reason text not null,
 primary key(transaction_id,tenant_id,order_id)
);
alter table sellertray_private.draft_deletion_proof enable row level security;
revoke all on sellertray_private.draft_deletion_proof from public,anon,authenticated,service_role;

do $patch$
declare
 body text:=pg_get_functiondef('public.delete_sellertray_pos_draft(uuid,uuid,uuid,text,text)'::regprocedure);
 replay constant text:='  if v_order.deleted_at is not null then';
 gate constant text:=$gate$  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;$gate$;
 tombstone constant text:=$update$  update public.orders
  set deleted_at=now(),$update$;
 result constant text:=$return$  return jsonb_build_object(
    'orderId',p_order_id,'deleted',true,$return$;
begin
 if strpos(body,replay)=0 or strpos(body,gate)=0 or strpos(body,result)=0
    or strpos(body,tombstone)=0 or strpos(body,'from public.order_financial_documents fd')=0
    or strpos(body,'from public.inventory_movements im')=0 or strpos(body,'from public.order_payments p')=0 then
   raise exception 'Unexpected draft deletion baseline';
 end if;
 body:=replace(body,replay,$auth$  if not exists(
    select from public.tenant_members m join public.tenants t on t.id=m.tenant_id
    where m.tenant_id=p_tenant_id and m.user_id=p_actor_user_id
      and m.role in ('owner','manager') and t.retired_at is null
  ) or public.sellertray_user_can_operate_branch(p_tenant_id,v_order.branch_id,p_actor_user_id) is not true then
    raise exception 'Current Branch management required' using errcode='42501';
  end if;
$auth$||replay);
 body:=replace(body,'if v_order.deletion_command_hash=v_command_hash then',
   'if v_order.deletion_command_hash=v_command_hash and v_order.deleted_by_user_id=p_actor_user_id and v_order.deletion_reason=v_reason then');
 body:=replace(body,gate,$policy$  if public.orderdesk_subscription_can_write(p_tenant_id) is not true then
    perform 1 from public.tenant_subscriptions s
    where s.tenant_id=p_tenant_id and
      case s.status
        when 'trial' then s.trial_ends_at
        when 'grace' then s.grace_ends_at
        when 'active' then case when public.sellertray_c1b_runtime_period_state(p_tenant_id)
          in ('provisional_expired','full_term_expired') then s.current_period_end end
      end between v_order.created_at and now()
    for share of s;
    if not found then
      raise exception 'SellerTray subscription is read-only' using errcode='42501';
    end if;
    insert into sellertray_private.draft_deletion_proof values
      (txid_current(),p_tenant_id,p_order_id,p_actor_user_id,v_command_hash,v_reason);
  end if;$policy$);
 execute replace(body,result,$done$  if exists(select from sellertray_private.draft_deletion_proof where transaction_id=txid_current()
      and tenant_id=p_tenant_id and order_id=p_order_id) then
    raise exception 'Draft recovery authorization was not consumed' using errcode='23514';
  end if;
$done$||result);
end
$patch$;

do $patch$
declare
 body text:=pg_get_functiondef('public.guard_orderdesk_subscription_write()'::regprocedure);
 anchor text:=$anchor$raise exception 'SellerTray subscription is read-only. Renew or reactivate the business to make changes.'$anchor$;
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) or strpos(body,'receivable_projection_proof')=0 then
   raise exception 'Unexpected subscription trigger baseline';
 end if;
 execute replace(body,anchor,$guard$
    if tg_table_schema='public' and tg_table_name='orders' and tg_op='UPDATE'
       and pg_trigger_depth()=1 and current_user in ('postgres','supabase_admin') then
      if old.source='pos' and old.status='draft' and old.payment_status='unpaid'
         and coalesce(old.amount_paid,0)=0 and old.deleted_at is null and new.deleted_at=now()
         and (to_jsonb(new)-array['deleted_at','deleted_by_user_id','deletion_reason','deletion_command_hash','updated_at'])
           = (to_jsonb(old)-array['deleted_at','deleted_by_user_id','deletion_reason','deletion_command_hash','updated_at']) then
        delete from sellertray_private.draft_deletion_proof q
        where q.transaction_id=txid_current() and q.tenant_id=old.tenant_id and q.order_id=old.id
          and q.actor_id=new.deleted_by_user_id and q.command_hash=new.deletion_command_hash
          and q.reason=new.deletion_reason;
        if found then return new; end if;
      end if;
    end if;
    $guard$||anchor);
end
$patch$;
commit;
