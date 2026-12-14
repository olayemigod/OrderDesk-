begin;
-- Preserve the existing reconstructed functions, including retirement filters,
-- grants, actor checks and OA5B wrapper. Fail on migration-order drift.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.platform_admin_business_summary_pre_oa5b(uuid,integer)'::regprocedure);
  v_anchor text;
begin
  v_anchor:=$anchor$  ), money as ($anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_business_summary_pre_oa5b' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$    union select dp.currency from public.sellertray_commercial_direct_payment_confirmations dp
    join public.tenants rt_dp on rt_dp.id=dp.tenant_id and rt_dp.retired_at is null
  ), money as ($patch$);
  v_anchor:=$anchor$o.ordered_at<p.end_at),0) commercial_order_value$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_business_summary_pre_oa5b' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$o.ordered_at<p.end_at
        and not exists(select 1 from public.sellertray_commercial_purchase_cancellations cx where cx.tenant_id=o.tenant_id and cx.commercial_order_id=o.id)),0) commercial_order_value,
      coalesce((select sum(o.total_gross_amount) from public.sellertray_commercial_orders o
        join public.tenants rt_closed on rt_closed.id=o.tenant_id and rt_closed.retired_at is null
        where o.currency=c.currency and o.ordered_at>=p.start_at and o.ordered_at<p.end_at
        and exists(select 1 from public.sellertray_commercial_purchase_cancellations cx where cx.tenant_id=o.tenant_id and cx.commercial_order_id=o.id)),0) closed_order_value,
      coalesce((select sum(dp.amount) from public.sellertray_commercial_direct_payment_confirmations dp
        join public.tenants rt_direct on rt_direct.id=dp.tenant_id and rt_direct.retired_at is null
        where dp.currency=c.currency and dp.paid_at>=p.start_at and dp.paid_at<p.end_at),0) direct_collections$patch$);
  v_anchor:=$anchor$    select o.currency,sum(greatest(o.obligated_amount-coalesce(p.paid,0),0)) balance
    from public.sellertray_commercial_installment_obligations o
    join public.tenants rt_obligation on rt_obligation.id=o.tenant_id and rt_obligation.retired_at is null
    left join (select installment_obligation_id,sum(amount) paid from public.sellertray_commercial_installment_payment_confirmations where paid_at<v_now group by installment_obligation_id) p on p.installment_obligation_id=o.id
    group by o.currency$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_business_summary_pre_oa5b' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$    select o.currency,sum((public.get_sellertray_commercial_purchase_disposition_internal(o.tenant_id,o.commercial_order_id)->>'collectibleOutstandingAmount')::numeric) balance
    from public.sellertray_commercial_installment_obligations o
    join public.tenants rt_obligation on rt_obligation.id=o.tenant_id and rt_obligation.retired_at is null
    group by o.currency$patch$);
  v_anchor:=$anchor$Confirmed installment payments only; legacy subscription collections excluded.$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_business_summary_pre_oa5b' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$Confirmed gateway installment and direct commercial collections are shown separately by payment date. Legacy subscription and usage collections are excluded.$patch$);
  v_anchor:=$anchor$'activation','Governed installment activations only; legacy activation history unavailable.',$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_business_summary_pre_oa5b' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$'activation','Governed installment activations only; legacy activation history unavailable.',
      'commercialOrderValue','Gross purchase value by original order date, using current disposition for both comparison periods. Cancelled and replaced purchase value is separately retained; neither amount is recognised revenue.',
      'outstanding','Current collectible installment balances from canonical settlement and purchase disposition, including approved discounts and confirmed direct and gateway payments; not a historical balance as of the selected period.',$patch$);
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.platform_admin_business_attention(uuid)'::regprocedure);
  v_anchor text;
begin
  v_anchor:=$anchor$where s.line_type='branch_setup' and not exists($anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_business_attention' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$where s.line_type='branch_setup' and not exists(select 1 from public.sellertray_commercial_purchase_cancellations c where c.tenant_id=s.tenant_id and c.commercial_order_id=s.commercial_order_id) and not exists($patch$);
  execute v_source;
end
$migration$;

do $migration$
declare
  v_source text:=pg_get_functiondef('public.platform_admin_commercial_installment_portfolio(uuid,text,text,timestamptz,uuid,integer)'::regprocedure);
  v_anchor text;
begin
  v_anchor:=$anchor$coalesce(pay.paid_count,0)::integer paid_count,
      coalesce(pay.paid_amount,0)::numeric paid_amount,$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$coalesce((select count(*) from jsonb_array_elements(settlement.state->'schedule') line where (line->>'settled')::boolean),0)::integer paid_count,
      (settlement.state->>'totalConfirmedPaymentAmount')::numeric paid_amount,
      (settlement.state->>'approvedAdjustmentAmount')::numeric adjustment_amount,
      (settlement.state->>'outstandingAmount')::numeric historical_outstanding,$patch$);
  v_anchor:=$anchor$      nxt.sequence_no next_sequence_no,
      nxt.amount_due next_amount_due,$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$      (select (line->>'sequenceNo')::integer from jsonb_array_elements(settlement.state->'schedule') line where line->>'scheduleId'=settlement.state->>'nextInstallmentScheduleId') next_sequence_no,
      (settlement.state->>'nextPayableAmount')::numeric next_amount_due,$patch$);
  v_anchor:=$anchor$    left join lateral (
      select s.plan_code$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$    cross join lateral (select public.get_sellertray_commercial_settlement_state(io.tenant_id,io.commercial_order_id) state) settlement
    left join lateral (
      select s.plan_code$patch$);
  v_anchor:=$anchor$when b.installment_count>0 and b.paid_count=b.installment_count then 'settled'
        when b.paid_count=0 then 'awaiting_first_payment'
        when b.paid_count<b.installment_count then 'in_progress'$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$when b.historical_outstanding<0.005 then 'settled'
        when b.paid_amount=0 and b.adjustment_amount=0 then 'awaiting_first_payment'
        when b.historical_outstanding>=0.005 then 'in_progress'$patch$);
  v_anchor:=$anchor$when 'open' then e.installment_count=0 or e.paid_count<e.installment_count
        when 'awaiting_first_payment' then e.installment_count>0 and e.paid_count=0
        when 'in_progress' then e.paid_count>0 and e.paid_count<e.installment_count
        when 'settled' then e.installment_count>0 and e.paid_count=e.installment_count$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$when 'open' then e.historical_outstanding>=0.005
        when 'awaiting_first_payment' then e.portfolio_state='awaiting_first_payment'
        when 'in_progress' then e.portfolio_state='in_progress'
        when 'settled' then e.portfolio_state='settled'$patch$);
  v_anchor:=$anchor$'historicalOutstandingAmount',greatest(p.obligated_amount-p.paid_amount,0),
        'outstandingAmount',case when p.purchase_disposition='open' then greatest(p.obligated_amount-p.paid_amount,0) else 0 end,$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$'historicalOutstandingAmount',p.historical_outstanding,
        'outstandingAmount',case when p.purchase_disposition='open' then p.historical_outstanding else 0 end,
        'approvedAdjustmentAmount',p.adjustment_amount,$patch$);
  v_anchor:=$anchor$'nextAmountDue',case when p.purchase_disposition='open' then p.next_amount_due else null end,$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Commercial report source changed: public.platform_admin_commercial_installment_portfolio' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$'nextAmountDue',case when p.purchase_disposition='open' and p.next_sequence_no is not null then p.next_amount_due else null end,$patch$);
  execute v_source;
end
$migration$;

commit;
