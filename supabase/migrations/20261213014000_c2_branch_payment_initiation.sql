begin;
-- The stored order determines scope even when a WhatsApp route changes.
-- The same check applies at the service boundary just before gateway contact.
create or replace function public.sellertray_whatsapp_order_payment_available_internal(p_tenant_id uuid,p_order_id uuid)
returns boolean language sql stable security definer set search_path=''
as $access$
 select coalesce((
  select public.sellertray_current_branch_commercial_access_internal(o.tenant_id,o.branch_id)
    and sellertray_private.finance_branch_cutoff(o.tenant_id,o.branch_id)='infinity'::timestamptz
  from public.orders o where o.tenant_id=p_tenant_id and o.id=p_order_id and o.deleted_at is null
 ),false);
$access$;

create or replace function public.sellertray_remote_checkout_initialization_allowed_internal(p_payment_id uuid)
returns boolean language sql stable security definer set search_path=''
as $access$
 select coalesce((
  select case when p.idempotency_key like 'wa:%' then
    public.sellertray_whatsapp_order_payment_available_internal(p.tenant_id,p.order_id)
    and exists(select 1 from public.orders o
      cross join lateral public.sellertray_branch_customer_payment_methods(o.tenant_id,o.branch_id) m
      where o.tenant_id=p.tenant_id and o.id=p.order_id and m.id=p.payment_method_id)
   else not sellertray_private.management_candidate_enforced() or exists(
     select 1 from public.orders o where o.tenant_id=p.tenant_id and o.id=p.order_id
       and o.deleted_at is null
       and sellertray_private.finance_branch_cutoff(o.tenant_id,o.branch_id)='infinity'::timestamptz)
   end
  from public.order_payments p where p.id=p_payment_id
 ),false);
$access$;

-- The canonical command returns an exact replay before this boundary.
-- Retain existing WhatsApp error and method checks. Verification, reconciliation
-- and settlement of already issued payments do not initiate another payment.
do $patch$
declare
 body text:=pg_get_functiondef('public.create_sellertray_order_payment_for_method(uuid,uuid,uuid,text,text,text,timestamptz)'::regprocedure);
 anchor text:='if v_idempotency_key like ''wa:%'' then';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
   or strpos(body,'return v_existing.id;') not between 1 and strpos(body,anchor) then
   raise exception 'Unexpected payment replay boundary';
 end if;
 execute replace(body,anchor,$check$if coalesce(v_idempotency_key,'') not like 'wa:%'
    and sellertray_private.finance_branch_cutoff(p_tenant_id,v_order.branch_id) is distinct from 'infinity'::timestamptz then
    raise exception 'Active Branch access required for new payments' using errcode='42501';
  end if;
  $check$||anchor);
end
$patch$;
commit;
