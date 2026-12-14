begin;

-- Transaction-scoped one-use proof for the nested payment projection only.
-- A failed confirmation rolls back the proof along with the allocation.
create table sellertray_private.receivable_projection_proof(
 transaction_id bigint not null,
 tenant_id uuid not null,
 order_id uuid not null,
 payment_id uuid not null,
 actor_id uuid not null,
 primary key(transaction_id,tenant_id,order_id)
);
alter table sellertray_private.receivable_projection_proof enable row level security;
revoke all on sellertray_private.receivable_projection_proof from public,anon,authenticated,service_role;

do $patch$
declare
 body text:=pg_get_functiondef('public.confirm_sellertray_offline_payment(uuid,uuid,text)'::regprocedure);
 anchor text:='  perform public.transition_sellertray_order_payment(';
 after_transition text:='  perform public.record_sellertray_payment_event(';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
   or length(body)-length(replace(body,after_transition,''))<>length(after_transition)
   or strpos(body,'expired_receivable_allowed')=0 then
   raise exception 'Unexpected bank confirmation path';
 end if;
 body:=replace(body,anchor,$before$
  if public.orderdesk_subscription_can_write(v_payment.tenant_id) is not true then
    if sellertray_private.expired_receivable_allowed(v_order,v_payment,p_actor_user_id) is not true
       or v_payment.exception_state is distinct from 'none' then
      raise exception 'Payment requires review' using errcode='42501';
    end if;
    insert into sellertray_private.receivable_projection_proof values
      (txid_current(),v_payment.tenant_id,v_order.id,v_payment.id,p_actor_user_id);
  end if;
$before$||anchor);
 execute replace(body,after_transition,$after$
  if exists(select from sellertray_private.receivable_projection_proof
       where transaction_id=txid_current() and tenant_id=v_payment.tenant_id and order_id=v_order.id) then
    raise exception 'Expected verified receivable balance update' using errcode='23514';
  end if;
$after$||after_transition);
end
$patch$;

-- Retain the existing guard on every other table and operation. Check the
-- actual confirmed allocation and reject even one unrelated column change.
do $patch$
declare
 body text:=pg_get_functiondef('public.guard_orderdesk_subscription_write()'::regprocedure);
 anchor text:=$anchor$raise exception 'SellerTray subscription is read-only. Renew or reactivate the business to make changes.'$anchor$;
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected subscription trigger baseline';
 end if;
 execute replace(body,anchor,$projection$
    if tg_table_schema='public' and tg_table_name='orders' and tg_op='UPDATE'
       and pg_trigger_depth()=2 and current_user in ('postgres','supabase_admin') then
      if (to_jsonb(new)-array['payment_status','amount_paid','payment_confirmed_at','updated_at'])
          = (to_jsonb(old)-array['payment_status','amount_paid','payment_confirmed_at','updated_at'])
         and new.amount_paid>coalesce(old.amount_paid,0)
         and new.amount_paid<=old.total_amount-coalesce(old.returned_amount,0)
         and new.payment_status in ('pending','verification_required','paid') then
        delete from sellertray_private.receivable_projection_proof q using public.order_payments p
         where q.transaction_id=txid_current() and q.tenant_id=old.tenant_id and q.order_id=old.id
           and p.tenant_id=q.tenant_id and p.order_id=q.order_id and p.id=q.payment_id
           and p.confirmed_by_user_id=q.actor_id and p.confirmation_source='staff'
           and p.status='confirmed' and p.exception_state='none' and p.method_type='bank_transfer'
           and p.confirmed_at=new.payment_confirmed_at and p.amount=new.amount_paid-coalesce(old.amount_paid,0);
        if found then return new; end if;
      end if;
    end if;
    $projection$||anchor);
end
$patch$;
commit;
