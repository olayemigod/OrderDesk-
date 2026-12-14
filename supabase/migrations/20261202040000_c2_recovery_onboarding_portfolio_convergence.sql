begin;

-- Follow explicit immutable successor lineage, not an arbitrary newest order.
-- The original onboarding selection and all existing legal, setup and runtime
-- calculations stay intact. Only a governed replacement changes its subject.
do $migration$
declare
  v_source text;
  v_anchor text:=$anchor$  if v_order.id is not null then
    select ps.plan_code,ps.billing_cycle$anchor$;
begin
  v_source:=pg_get_functiondef('public.get_sellertray_onboarding_state_core_legacy_order_agreement(uuid)'::regprocedure);
  if position(v_anchor in v_source)=0 then
    raise exception 'Onboarding purchase selection changed; reconcile recovery migration' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,$patch$  if v_order.id is not null then
    with recursive lineage(id,depth) as (
      select v_order.id,0
      union all
      select l.replacement_order_id,s.depth+1
      from lineage s
      join public.sellertray_commercial_purchase_replacements l
        on l.tenant_id=p_tenant_id and l.original_order_id=s.id
    )
    select o.* into strict v_order
    from lineage s
    join public.sellertray_commercial_orders o on o.tenant_id=p_tenant_id and o.id=s.id
    order by s.depth desc limit 1;
  end if;

  if v_order.id is not null then
    select ps.plan_code,ps.billing_cycle$patch$);
end
$migration$;

-- A cancelled purchase with no successor is not a new first purchase and is
-- not a paid purchase. Retain the historic balance, but expose a recovery
-- destination and zero collectible balance to all onboarding consumers.
do $migration$
declare
  v_source text;
  v_anchor text:='  v_state := public.get_sellertray_onboarding_state_core_master_agreement_v1(p_tenant_id);';
begin
  v_source:=pg_get_functiondef('public.get_sellertray_onboarding_state_core(uuid)'::regprocedure);
  if position(v_anchor in v_source)=0 or position('  v_state jsonb;' in v_source)=0 then
    raise exception 'Onboarding wrapper changed; reconcile recovery migration' using errcode='23514';
  end if;
  v_source:=replace(v_source,'  v_state jsonb;',E'  v_state jsonb;\n  v_purchase_recovery jsonb;');
  execute replace(v_source,v_anchor,v_anchor||$patch$

  if v_state#>>'{commercialOrder,id}' is not null then
    v_purchase_recovery:=public.get_sellertray_commercial_purchase_disposition_internal(
      p_tenant_id,(v_state#>>'{commercialOrder,id}')::uuid)-'historicalSettlement';
    v_state:=v_state||jsonb_build_object('purchaseRecovery',v_purchase_recovery);
    if v_purchase_recovery->>'purchaseDisposition' in ('cancelled','replaced') then
      return v_state||jsonb_build_object(
        'currentStage','settlement',
        'blockers',jsonb_build_array(jsonb_build_object(
          'code','commercial_purchase_recovery_required',
          'message','This purchase is no longer payable. Review your purchase recovery options in Billing.',
          'surface','merchant_web')),
        'nextAction',jsonb_build_object('code','review_purchase_recovery',
          'label','Review purchase recovery','surface','merchant_web'),
        'settlement',(v_state->'settlement')||jsonb_build_object(
          'historicalOutstandingAmount',v_state#>'{settlement,outstandingAmount}',
          'outstandingAmount',v_purchase_recovery->'collectibleOutstandingAmount',
          'qualifyingSettlementSatisfied',false,'fullySettled',false)
      );
    end if;
  end if;
$patch$);
end
$migration$;

-- Mobile already consumes the next-action label and uses a Business-bound
-- server handoff. Extend the existing destination map instead of building a
-- second onboarding flow or a native cancellation mutation.
do $migration$
declare
  v_source text;
  v_anchor text:=$anchor$when 'pay_outstanding' then 'sellertray_billing'$anchor$;
begin
  v_source:=pg_get_functiondef('public.get_sellertray_merchant_web_handoff_target(uuid)'::regprocedure);
  if position(v_anchor in v_source)=0 then
    raise exception 'Merchant Web onboarding handoff map changed' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,v_anchor||E'\n    when ''review_purchase_recovery'' then ''sellertray_billing''');
end
$migration$;

-- Remove closed obligations from collection queues before pagination. Keep
-- them in All with their original paid/obligated amounts and a separate
-- historical outstanding balance; never report cancellation as settlement.
do $migration$
declare
  v_source text;
  v_anchor text;
begin
  v_source:=pg_get_functiondef('public.platform_admin_commercial_installment_portfolio(uuid,text,text,timestamptz,uuid,integer)'::regprocedure);
  v_anchor:=$anchor$      io.created_at,
      t.name merchant_name,$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Installment portfolio base changed' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$      io.created_at,
      case when l.replacement_order_id is not null then 'replaced'
           when c.id is not null then 'cancelled' else 'open' end purchase_disposition,
      l.replacement_order_id,
      t.name merchant_name,$patch$);
  v_anchor:=$anchor$    join (select * from public.tenants where retired_at is null) t on t.id=io.tenant_id$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Installment portfolio tenant join changed' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,v_anchor||$patch$
    left join public.sellertray_commercial_purchase_cancellations c
      on c.tenant_id=io.tenant_id and c.commercial_order_id=io.commercial_order_id
    left join public.sellertray_commercial_purchase_replacements l
      on l.tenant_id=io.tenant_id and l.original_order_id=io.commercial_order_id$patch$);
  v_anchor:=$anchor$        when b.installment_count>0 and b.paid_count=b.installment_count then 'settled'$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Installment portfolio state changed' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$        when b.purchase_disposition<>'open' then b.purchase_disposition
$patch$||v_anchor);
  v_anchor:=$anchor$      and case v_filter$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Installment portfolio filter changed' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$      and (v_filter='all' or e.purchase_disposition='open')
$patch$||v_anchor);
  v_anchor:=$anchor$'outstandingAmount',greatest(p.obligated_amount-p.paid_amount,0),$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Installment portfolio amounts changed' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$'historicalOutstandingAmount',greatest(p.obligated_amount-p.paid_amount,0),
        'outstandingAmount',case when p.purchase_disposition='open' then greatest(p.obligated_amount-p.paid_amount,0) else 0 end,
        'purchaseDisposition',p.purchase_disposition,
        'replacementOrderId',p.replacement_order_id,$patch$);
  v_anchor:=$anchor$'nextSequenceNo',p.next_sequence_no,
        'nextAmountDue',p.next_amount_due,$anchor$;
  if position(v_anchor in v_source)=0 then raise exception 'Installment portfolio next payment changed' using errcode='23514'; end if;
  v_source:=replace(v_source,v_anchor,$patch$'nextSequenceNo',case when p.purchase_disposition='open' then p.next_sequence_no else null end,
        'nextAmountDue',case when p.purchase_disposition='open' then p.next_amount_due else null end,$patch$);
  execute v_source;
end
$migration$;

commit;
