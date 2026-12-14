begin;

-- One read-only queue over existing signed observations and processing receipts.
-- A null Business selects ONLY unattributed observations, never all Businesses.
-- Receipt completion is transport evidence, not an accounting confirmation.
create index sellertray_provider_charge_observations_queue_idx
on public.sellertray_provider_charge_observations(tenant_id,recorded_at desc,event_fingerprint desc);

create function public.list_sellertray_provider_charge_exceptions_internal(
  p_actor_user_id uuid,p_tenant_id uuid,p_before_recorded_at timestamptz,
  p_before_fingerprint text,p_limit integer
) returns jsonb language plpgsql stable security invoker set search_path=''
as $queue$
declare
  v_rows jsonb;
  v_more boolean;
  v_cursor jsonb;
begin
  if p_actor_user_id is null or not coalesce(public.platform_admin_has_capability(
    p_actor_user_id,'admin.payments.reconcile',p_tenant_id,now()),false) then
    raise exception 'Payment reconciliation capability required' using errcode='42501';
  end if;
  if p_limit is null or p_limit not between 1 and 50
    or (p_before_recorded_at is null)<>(p_before_fingerprint is null)
    or (p_before_fingerprint is not null and p_before_fingerprint !~ '^[a-f0-9]{64}$') then
    raise exception 'Invalid payment exception page' using errcode='22023';
  end if;

  with candidates as (
    select o.*,case
      when o.tenant_id is null then 'unattributed'
      when e.event_fingerprint is null then 'receipt_missing'
      when e.tenant_id is distinct from o.tenant_id then 'receipt_scope_mismatch'
      when e.processing_error is not null then 'processing_exception'
      else 'processing_pending' end as exception_code
    from public.sellertray_provider_charge_observations o
    left join public.billing_provider_events e on e.event_fingerprint=o.event_fingerprint
      and e.provider=o.provider and e.event_type='charge.success'
    where o.tenant_id is not distinct from p_tenant_id
      and (o.tenant_id is null or e.event_fingerprint is null
        or e.tenant_id is distinct from o.tenant_id
        or e.processing_error is not null or e.processed_at is null)
      and (p_before_recorded_at is null or (o.recorded_at,o.event_fingerprint)<
        (p_before_recorded_at,p_before_fingerprint))
    order by o.recorded_at desc,o.event_fingerprint desc limit p_limit+1
  ), page as (
    select * from candidates order by recorded_at desc,event_fingerprint desc limit p_limit
  )
  select coalesce((select jsonb_agg(jsonb_build_object(
    'eventFingerprint',event_fingerprint,'provider',provider,
    'providerReference',provider_reference,'providerTransactionReference',provider_transaction_reference,
    'amountSubunit',amount_subunit,'currency',currency,'providerPaidAt',provider_paid_at,
    'recordedAt',recorded_at,'commercialOrderId',commercial_order_id,
    'checkoutSessionId',checkout_session_id,'exceptionCode',exception_code
  ) order by recorded_at desc,event_fingerprint desc) from page),'[]'::jsonb),
    (select count(*)>p_limit from candidates),
    (select jsonb_build_object('beforeRecordedAt',recorded_at,'beforeFingerprint',event_fingerprint)
      from page order by recorded_at,event_fingerprint limit 1)
  into v_rows,v_more,v_cursor;
  return jsonb_build_object('items',v_rows,'hasMore',v_more,
    'nextCursor',case when v_more then v_cursor else null end,
    'tenantId',p_tenant_id,'readOnly',true);
end;
$queue$;
revoke all on function public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)
from public,anon,authenticated;
grant execute on function public.list_sellertray_provider_charge_exceptions_internal(uuid,uuid,timestamptz,text,integer)
to service_role;

commit;
