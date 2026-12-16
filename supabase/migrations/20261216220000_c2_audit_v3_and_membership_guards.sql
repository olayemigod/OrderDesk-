-- Audit V3, final definitions from SHA256 a3408b90d22104d1f6cbf20c6b50cb823ecfdfd98a4bc1d139d44039d407f2fa
-- Preserve existing owners, ACLs, trigger binding and client contracts.
BEGIN;
DO $guard$
BEGIN
  IF EXISTS (
    SELECT 1 FROM (VALUES
    ('public.get_sellertray_business_expense_management_list(uuid,uuid,text,text,integer,integer)', true),
    ('public.get_sellertray_cash_shift_management_detail(uuid,uuid)', true),
    ('public.get_sellertray_cash_shift_management_list(uuid,uuid,uuid,text,text,date,date,integer,integer)', true),
    ('public.get_sellertray_device_management_overview(uuid,uuid)', true),
    ('public.get_sellertray_report_management(uuid,date,date,uuid,text,text)', true),
    ('public.get_sellertray_whatsapp_management_route(uuid)', true),
    ('public.sellertray_keep_order_item_one_off(uuid,uuid,numeric,text)', true),
    ('public.sellertray_list_commercial_actions(uuid,integer)', true),
    ('public.sellertray_save_operational_policy(uuid,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean,text)', true),
    ('public.sellertray_save_pos_policy(uuid,boolean,boolean,boolean,boolean,text)', true),
    ('public.set_sellertray_whatsapp_branch(uuid,uuid)', true),
    ('public.save_sellertray_register(uuid,uuid,uuid,text,text,boolean,boolean)', true),
    ('public.audit_sellertray_order_item_commercial_change()', true),
    ('public.sellertray_add_catalogue_order_item(uuid,uuid,uuid,numeric)', true),
    ('public.sellertray_match_order_item_to_catalogue(uuid,uuid,uuid,boolean)', true),
    ('public.sellertray_create_catalogue_from_order_item(uuid,uuid,text,numeric,text,text,boolean)', true)
    ) AS expected(signature, definer)
    LEFT JOIN pg_catalog.pg_proc p ON p.oid=pg_catalog.to_regprocedure(expected.signature)
    WHERE p.oid IS NULL OR p.prosecdef IS DISTINCT FROM expected.definer
  ) THEN
    RAISE EXCEPTION 'Audit V3 requires the reviewed routine signatures and security modes';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.get_sellertray_business_expense_management_list(p_tenant_id uuid, p_branch_id uuid DEFAULT NULL::uuid, p_funding_source text DEFAULT 'all'::text, p_search text DEFAULT NULL::text, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_source text := lower(btrim(coalesce(p_funding_source,'all')));
  v_search text := nullif(btrim(coalesce(p_search,'')),'');
  v_limit integer := least(greatest(coalesce(p_limit,50),1),100);
  v_offset integer := greatest(coalesce(p_offset,0),0);
  v_result jsonb;
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode='42501';
  end if;
  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;
  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Business Expense management is available to Owners and Managers' using errcode='42501';
  end if;
  if v_source not in ('all','cash','bank') then
    raise exception 'Unsupported funding source' using errcode='22023';
  end if;
  if p_branch_id is not null
     and not public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,v_user_id) then
    raise exception 'You do not have access to this Branch' using errcode='42501';
  end if;

  with scoped as (
    select
      e.id,e.branch_id,b.name as branch_name,e.funding_source,e.payment_method_id,
      case when e.payment_method_id is null then null
        else concat_ws(' · ',pm.display_name,pm.bank_name,pm.bank_account_number) end as bank_account,
      e.cash_shift_id,e.expense_category,e.amount as original_amount,e.currency,e.reference,e.reason,
      e.actor_user_id,e.created_at,
      em.id as effective_movement_id,
      em.amount as effective_cash_amount,
      em.reference as effective_reference,
      em.reason as effective_reason,
      em.expense_category as effective_category,
      case when e.funding_source='bank' then e.amount
           when em.id is not null then em.amount
           else 0 end::numeric(18,2) as effective_amount,
      case when e.funding_source='bank' or em.id is not null then 'effective' else 'removed' end as status
    from public.sellertray_business_expenses e
    join public.branches b
      on b.tenant_id=e.tenant_id and b.id=e.branch_id
    left join public.merchant_payment_methods pm
      on pm.tenant_id=e.tenant_id and pm.id=e.payment_method_id
    left join lateral (
      select m.*
      from public.sellertray_cash_movement_classifications c
      join public.sellertray_shift_cash_movements m
        on m.tenant_id=c.tenant_id
       and m.id=c.movement_id
       and m.superseded_at is null
      where c.tenant_id=e.tenant_id and c.business_expense_id=e.id
      order by m.created_at desc,m.id desc
      limit 1
    ) em on true
    where e.tenant_id=p_tenant_id
      and public.sellertray_user_can_read_branch(p_tenant_id,e.branch_id,v_user_id)
      and (p_branch_id is null or e.branch_id=p_branch_id)
      and (v_source='all' or e.funding_source=v_source)
      and (
        v_search is null
        or e.reference ilike '%'||v_search||'%'
        or e.reason ilike '%'||v_search||'%'
        or e.expense_category ilike '%'||v_search||'%'
      )
  ), paged as (
    select * from scoped
    order by created_at desc,id desc
    limit v_limit offset v_offset
  )
  select jsonb_build_object(
    'items',coalesce((select jsonb_agg(jsonb_build_object(
      'expenseId',x.id,
      'branchId',x.branch_id,
      'branchName',x.branch_name,
      'fundingSource',x.funding_source,
      'paymentMethodId',x.payment_method_id,
      'bankAccount',x.bank_account,
      'cashShiftId',x.cash_shift_id,
      'expenseCategory',coalesce(x.effective_category,x.expense_category),
      'originalAmount',x.original_amount,
      'amount',x.effective_amount,
      'currency',x.currency,
      'reference',coalesce(x.effective_reference,x.reference),
      'reason',coalesce(x.effective_reason,x.reason),
      'actorUserId',x.actor_user_id,
      'status',x.status,
      'cashMovementId',x.effective_movement_id,
      'createdAt',x.created_at
    ) order by x.created_at desc,x.id desc) from paged x),'[]'::jsonb),
    'totalCount',(select count(*) from scoped),
    'totalAmount',coalesce((select sum(effective_amount) from scoped),0),
    'currency',(select case when count(distinct currency)=1 then min(currency) else null end from scoped),
    'limit',v_limit,
    'offset',v_offset
  ) into v_result;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_cash_shift_management_detail(p_tenant_id uuid, p_shift_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_shift public.sellertray_cash_shifts%rowtype;
  v_totals record;
  v_branch_name text;
  v_register_name text;
  v_cashier_name text;
  v_movements jsonb;
  v_corrections jsonb;
  v_payment_summary jsonb;
  v_transactions jsonb;
  v_can_correct boolean := false;
  v_can_review boolean := false;
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode = '42501';
  end if;

  select tm.role
    into v_role
  from public.tenant_members tm
  where tm.tenant_id = p_tenant_id
    and tm.user_id = v_user_id;

  if coalesce(v_role,'') not in ('owner','manager')
     or public.sellertray_user_has_capability(p_tenant_id, v_user_id, 'can_view_reports') is not true then
    raise exception 'Merchant Web cash management is available to Owners and Managers' using errcode = '42501';
  end if;

  select *
    into v_shift
  from public.sellertray_cash_shifts s
  where s.tenant_id = p_tenant_id
    and s.id = p_shift_id;

  if not found then
    raise exception 'Cashier shift not found' using errcode = 'P0002';
  end if;

  if not public.sellertray_user_can_read_branch(p_tenant_id, v_shift.branch_id, v_user_id) then
    raise exception 'You do not have access to this cashier shift' using errcode = '42501';
  end if;

  select b.name, r.name
    into v_branch_name, v_register_name
  from public.branches b
  join public.sellertray_registers r
    on r.tenant_id = b.tenant_id
   and r.branch_id = b.id
  where b.tenant_id = p_tenant_id
    and b.id = v_shift.branch_id
    and r.id = v_shift.register_id;

  select left(
    coalesce(
      nullif(
        btrim(
          regexp_replace(
            coalesce(
              u.raw_user_meta_data ->> 'full_name',
              u.raw_user_meta_data ->> 'name',
              u.email,
              'Cashier'
            ),
            '\s+',
            ' ',
            'g'
          )
        ),
        ''
      ),
      'Cashier'
    ),
    120
  )
    into v_cashier_name
  from auth.users u
  where u.id = v_shift.opened_by_user_id;

  v_cashier_name := coalesce(v_cashier_name, 'Cashier');

  select *
    into v_totals
  from public.sellertray_cash_shift_totals(p_tenant_id, p_shift_id);

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'movementId', m.id,
        'movementType', m.movement_type,
        'amount', m.amount,
        'currency', m.currency,
        'reference', m.reference,
        'reason', m.reason,
        'expenseCategory', m.expense_category,
        'actorUserId', m.actor_user_id,
        'actorName', left(
          coalesce(
            nullif(
              btrim(
                regexp_replace(
                  coalesce(
                    au.raw_user_meta_data ->> 'full_name',
                    au.raw_user_meta_data ->> 'name',
                    au.email,
                    'Team member'
                  ),
                  '\s+',
                  ' ',
                  'g'
                )
              ),
              ''
            ),
            'Team member'
          ),
          120
        ),
        'createdAt', m.created_at,
        'replacementForCorrectionId', rc.id,
        'correctionReason', rc.reason
      )
      order by m.created_at desc, m.id desc
    ),
    '[]'::jsonb
  )
    into v_movements
  from public.sellertray_shift_cash_movements m
  left join auth.users au on au.id = m.actor_user_id
  left join public.sellertray_shift_cash_movement_corrections rc
    on rc.tenant_id = m.tenant_id
   and rc.replacement_movement_id = m.id
  where m.tenant_id = p_tenant_id
    and m.shift_id = p_shift_id
    and m.superseded_at is null;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'correctionId', c.id,
        'correctionKind', c.correction_kind,
        'reason', c.reason,
        'actorUserId', c.actor_user_id,
        'actorName', left(
          coalesce(
            nullif(
              btrim(
                regexp_replace(
                  coalesce(
                    au.raw_user_meta_data ->> 'full_name',
                    au.raw_user_meta_data ->> 'name',
                    au.email,
                    'Team member'
                  ),
                  '\s+',
                  ' ',
                  'g'
                )
              ),
              ''
            ),
            'Team member'
          ),
          120
        ),
        'originalMovementId', c.original_movement_id,
        'replacementMovementId', c.replacement_movement_id,
        'createdAt', c.created_at
      )
      order by c.created_at desc, c.id desc
    ),
    '[]'::jsonb
  )
    into v_corrections
  from public.sellertray_shift_cash_movement_corrections c
  left join auth.users au on au.id = c.actor_user_id
  where c.tenant_id = p_tenant_id
    and c.shift_id = p_shift_id;

  v_payment_summary := public.get_sellertray_shift_payment_summary(p_tenant_id, p_shift_id);

  select coalesce(
    jsonb_agg(t.payload order by t.business_at desc, t.order_id desc),
    '[]'::jsonb
  )
    into v_transactions
  from (
    select
      p.order_id,
      p.business_at,
      jsonb_build_object(
        'orderId', o.id,
        'reference', coalesce(nullif(o.public_order_id, ''), upper(left(o.id::text, 8))),
        'customerName', coalesce(nullif(c.display_name, ''), 'Walk-in customer'),
        'source', coalesce(nullif(o.source, ''), 'pos'),
        'status', coalesce(nullif(o.status, ''), 'unknown'),
        'paymentStatus', coalesce(nullif(o.payment_status, ''), 'unknown'),
        'paymentMethods', p.payment_methods,
        'subtotalAmount', coalesce(o.subtotal_amount, o.total_amount, 0),
        'taxAmount', coalesce(o.tax_amount, 0),
        'totalAmount', coalesce(o.gross_amount, o.total_amount, 0),
        'amountPaid', coalesce(o.amount_paid, p.captured_amount, 0),
        'capturedInShift', p.captured_amount,
        'outstandingAmount', greatest(
          coalesce(o.gross_amount, o.total_amount, 0) - coalesce(o.amount_paid, p.captured_amount, 0),
          0
        ),
        'currency', coalesce(nullif(o.currency, ''), v_shift.currency),
        'operatorName', coalesce(nullif(o.pos_operator_name, ''), v_cashier_name),
        'businessAt', p.business_at,
        'createdAt', o.created_at
      ) as payload
    from (
      select
        sp.order_id,
        max(sp.business_at) as business_at,
        coalesce(sum(sp.amount), 0) as captured_amount,
        string_agg(
          distinct coalesce(
            nullif(sp.display_name, ''),
            initcap(replace(coalesce(sp.method_type, sp.method_key, 'payment'), '_', ' '))
          ),
          ', '
          order by coalesce(
            nullif(sp.display_name, ''),
            initcap(replace(coalesce(sp.method_type, sp.method_key, 'payment'), '_', ' '))
          )
        ) as payment_methods
      from public.sellertray_shift_payments sp
      where sp.tenant_id = p_tenant_id
        and sp.shift_id = p_shift_id
      group by sp.order_id
    ) p
    join public.orders o
      on o.tenant_id = p_tenant_id
     and o.id = p.order_id
    left join public.customers c
      on c.tenant_id = o.tenant_id
     and c.id = o.customer_id
  ) t;

  v_can_correct := v_shift.status = 'open'
    and public.orderdesk_subscription_can_write(p_tenant_id)
    and public.sellertray_user_can_operate_branch(p_tenant_id, v_shift.branch_id, v_user_id)
    and public.sellertray_user_has_capability(p_tenant_id, v_user_id, 'can_correct_cash_movement');

  v_can_review := v_shift.status = 'closed'
    and public.orderdesk_subscription_can_write(p_tenant_id)
    and public.sellertray_user_can_operate_branch(p_tenant_id, v_shift.branch_id, v_user_id)
    and public.sellertray_user_has_capability(p_tenant_id, v_user_id, 'can_review_shift');

  if sellertray_private.management_candidate_enforced() then
    v_can_correct:=v_can_correct and sellertray_private.order_branch_allowed(p_tenant_id,v_shift.branch_id);
    v_can_review:=v_shift.status='closed'
      and sellertray_private.can_review_closed_shift(p_tenant_id,v_shift.branch_id,v_user_id);
  end if;
  return jsonb_build_object(
    'shiftId', v_shift.id,
    'branchId', v_shift.branch_id,
    'branchName', v_branch_name,
    'registerId', v_shift.register_id,
    'registerName', v_register_name,
    'status', v_shift.status,
    'currency', v_shift.currency,
    'cashierUserId', v_shift.opened_by_user_id,
    'cashierName', v_cashier_name,
    'openingCash', v_totals.opening_cash,
    'cashSales', v_totals.cash_sales,
    'cashRefunds', v_totals.cash_refunds,
    'cashIn', v_totals.cash_in,
    'cashOut', v_totals.cash_out,
    'expenses', v_totals.expenses,
    'expectedCash', case when v_shift.status = 'open' then v_totals.expected_cash else v_shift.expected_cash end,
    'declaredCash', v_shift.declared_cash,
    'variance', v_shift.variance,
    'closeNote', v_shift.close_note,
    'reviewDecision', v_shift.review_decision,
    'reviewNote', v_shift.review_note,
    'openedAt', v_shift.opened_at,
    'closedAt', v_shift.closed_at,
    'reviewedAt', v_shift.reviewed_at,
    'movements', v_movements,
    'corrections', v_corrections,
    'paymentSummary', v_payment_summary,
    'transactions', v_transactions,
    'canCorrect', v_can_correct,
    'canReview', v_can_review
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_cash_shift_management_list(p_tenant_id uuid, p_branch_id uuid DEFAULT NULL::uuid, p_cashier_id uuid DEFAULT NULL::uuid, p_status text DEFAULT 'all'::text, p_variance_state text DEFAULT 'all'::text, p_date_from date DEFAULT NULL::date, p_date_to date DEFAULT NULL::date, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid:=auth.uid();
  v_role text;
  v_status text:=lower(btrim(coalesce(p_status,'all')));
  v_variance text:=lower(btrim(coalesce(p_variance_state,'all')));
  v_limit integer:=greatest(1,least(coalesce(p_limit,50),100));
  v_offset integer:=greatest(coalesce(p_offset,0),0);
  v_timezone text;
  v_start_at timestamptz;
  v_end_at timestamptz;
  v_result jsonb;
begin
  if v_user_id is null then raise exception 'SellerTray authentication required' using errcode='42501'; end if;
  select tm.role into v_role from public.tenant_members tm where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;
  if coalesce(v_role,'') not in ('owner','manager') or public.sellertray_user_has_capability(p_tenant_id,v_user_id,'can_view_reports') is not true then
    raise exception 'Merchant Web cash management is available to Owners and Managers' using errcode='42501';
  end if;
  if v_status not in ('all','open','closed','reviewed') then raise exception 'Unsupported cashier shift status' using errcode='22023'; end if;
  if v_variance not in ('all','balanced','variance','pending_review') then raise exception 'Unsupported cashier variance view' using errcode='22023'; end if;
  if p_date_from is not null and p_date_to is not null and p_date_from>p_date_to then raise exception 'Cashier shift date range is invalid' using errcode='22023'; end if;
  if p_branch_id is not null then
    if not exists(select 1 from public.branches b where b.tenant_id=p_tenant_id and b.id=p_branch_id) then raise exception 'Branch not found' using errcode='P0002'; end if;
    if not public.sellertray_user_can_read_branch(p_tenant_id,p_branch_id,v_user_id) then raise exception 'You do not have access to cashier shifts in this Branch' using errcode='42501'; end if;
  end if;
  if p_cashier_id is not null and not exists(select 1 from public.tenant_members tm where tm.tenant_id=p_tenant_id and tm.user_id=p_cashier_id) then raise exception 'Cashier not found' using errcode='P0002'; end if;
  select coalesce(nullif(t.timezone,''),'Africa/Lagos') into v_timezone from public.tenants t where t.id=p_tenant_id;
  if v_timezone is null then raise exception 'Business not found' using errcode='P0002'; end if;
  if p_date_from is not null then v_start_at:=p_date_from::timestamp at time zone v_timezone; end if;
  if p_date_to is not null then v_end_at:=(p_date_to+1)::timestamp at time zone v_timezone; end if;

  with scoped as materialized (
    select s.id as shift_id,s.branch_id,b.name as branch_name,s.register_id,r.name as register_name,s.status,s.currency,
      s.opening_cash,t.cash_sales,t.cash_refunds,t.cash_in,t.cash_out,t.expenses,
      case when s.status='open' then t.expected_cash else s.expected_cash end as expected_cash,
      s.declared_cash,s.variance,s.review_decision,s.opened_by_user_id,
      left(coalesce(nullif(btrim(regexp_replace(coalesce(u.raw_user_meta_data->>'full_name',u.raw_user_meta_data->>'name',u.email,'Cashier'),'\s+',' ','g')),''),'Cashier'),120) as cashier_name,
      s.opened_at,s.closed_at,s.reviewed_at
    from public.sellertray_cash_shifts s
    join public.branches b on b.tenant_id=s.tenant_id and b.id=s.branch_id
    join public.sellertray_registers r on r.tenant_id=s.tenant_id and r.id=s.register_id
    left join auth.users u on u.id=s.opened_by_user_id
    cross join lateral public.sellertray_cash_shift_totals(s.tenant_id,s.id) t
    where s.tenant_id=p_tenant_id
      and public.sellertray_user_can_read_branch(p_tenant_id,s.branch_id,v_user_id)
      and (p_branch_id is null or s.branch_id=p_branch_id)
      and (p_cashier_id is null or s.opened_by_user_id=p_cashier_id)
      and (v_status='all' or s.status=v_status)
      and (v_start_at is null or s.opened_at>=v_start_at)
      and (v_end_at is null or s.opened_at<v_end_at)
      and (v_variance='all'
        or (v_variance='balanced' and s.status in ('closed','reviewed') and abs(coalesce(s.variance,0))<0.01)
        or (v_variance='variance' and s.status in ('closed','reviewed') and abs(coalesce(s.variance,0))>=0.01)
        or (v_variance='pending_review' and s.status='closed'))
  ), paged as (
    select * from scoped order by opened_at desc,shift_id desc limit v_limit offset v_offset
  ), cashiers as (
    select distinct s.opened_by_user_id,
      left(coalesce(nullif(btrim(regexp_replace(coalesce(u.raw_user_meta_data->>'full_name',u.raw_user_meta_data->>'name',u.email,'Cashier'),'\s+',' ','g')),''),'Cashier'),120) as cashier_name
    from public.sellertray_cash_shifts s left join auth.users u on u.id=s.opened_by_user_id
    where s.tenant_id=p_tenant_id and public.sellertray_user_can_read_branch(p_tenant_id,s.branch_id,v_user_id)
  )
  select jsonb_build_object(
    'items',coalesce((select jsonb_agg(jsonb_build_object(
      'shiftId',x.shift_id,'branchId',x.branch_id,'branchName',x.branch_name,'registerId',x.register_id,'registerName',x.register_name,
      'status',x.status,'currency',x.currency,'cashierUserId',x.opened_by_user_id,'cashierName',x.cashier_name,
      'openingCash',x.opening_cash,'cashSales',x.cash_sales,'cashRefunds',x.cash_refunds,'cashIn',x.cash_in,'cashOut',x.cash_out,'expenses',x.expenses,
      'expectedCash',x.expected_cash,'declaredCash',x.declared_cash,'variance',x.variance,'reviewDecision',x.review_decision,
      'openedAt',x.opened_at,'closedAt',x.closed_at,'reviewedAt',x.reviewed_at
    ) order by x.opened_at desc,x.shift_id desc) from paged x),'[]'::jsonb),
    'totalCount',(select count(*) from scoped),
    'openCount',(select count(*) from scoped where status='open'),
    'pendingReviewCount',(select count(*) from scoped where status='closed'),
    'varianceCount',(select count(*) from scoped where status in ('closed','reviewed') and abs(coalesce(variance,0))>=0.01),
    'expectedCash',coalesce((select sum(expected_cash) from scoped),0),
    'declaredCash',coalesce((select sum(declared_cash) from scoped),0),
    'varianceAmount',coalesce((select sum(variance) from scoped),0),
    'currency',(select case when count(distinct currency)=1 then min(currency) else null end from scoped),
    'cashiers',coalesce((select jsonb_agg(jsonb_build_object('userId',c.opened_by_user_id,'name',c.cashier_name) order by c.cashier_name,c.opened_by_user_id) from cashiers c),'[]'::jsonb),
    'limit',v_limit,'offset',v_offset
  ) into v_result;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_device_management_overview(p_tenant_id uuid, p_branch_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_registers jsonb;
  v_printers jsonb;
  v_jobs jsonb;
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode='42501';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;
  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Only business management can review devices' using errcode='42501';
  end if;
  if (public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,v_user_id)
    or public.sellertray_can_prepare_purchased_branch_devices(p_tenant_id,p_branch_id,v_user_id)) is not true then
    raise exception 'You do not have access to devices in this Branch' using errcode='42501';
  end if;
  if public.sellertray_user_has_capability(p_tenant_id,v_user_id,'can_manage_devices') is not true then
    raise exception 'You do not have permission to manage devices' using errcode='42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,
    'code',r.code,
    'name',r.name,
    'isDefault',r.is_default,
    'isActive',r.is_active
  ) order by r.is_active desc,r.is_default desc,r.name,r.id),'[]'::jsonb)
  into v_registers
  from public.sellertray_registers r
  where r.tenant_id=p_tenant_id and r.branch_id=p_branch_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,
    'registerId',p.register_id,
    'registerName',r.name,
    'displayName',p.display_name,
    'transport',p.transport,
    'hardwareIdentifier',p.hardware_identifier,
    'paperWidthMm',p.paper_width_mm,
    'isDefault',p.is_default,
    'isActive',p.is_active,
    'updatedAt',p.updated_at
  ) order by p.is_active desc,p.is_default desc,p.display_name,p.id),'[]'::jsonb)
  into v_printers
  from public.sellertray_printers p
  join public.sellertray_registers r
    on r.tenant_id=p.tenant_id and r.id=p.register_id
  where p.tenant_id=p_tenant_id and p.branch_id=p_branch_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'jobId',x.id,
    'jobType',x.job_type,
    'status',x.status,
    'printerName',x.printer_name,
    'registerName',x.register_name,
    'orderReference',x.public_order_id,
    'requestedAt',x.requested_at,
    'completedAt',x.completed_at,
    'failedAt',x.failed_at,
    'failureMessage',x.failure_message
  ) order by x.requested_at desc,x.id),'[]'::jsonb)
  into v_jobs
  from (
    select j.id,j.job_type,j.status,j.printer_name,r.name as register_name,
           o.public_order_id,j.requested_at,j.completed_at,j.failed_at,j.failure_message
    from public.sellertray_print_jobs j
    join public.sellertray_registers r
      on r.tenant_id=j.tenant_id and r.id=j.register_id
    left join public.orders o
      on o.tenant_id=j.tenant_id and o.id=j.order_id
    where j.tenant_id=p_tenant_id and j.branch_id=p_branch_id
    order by j.requested_at desc,j.id
    limit 50
  ) x;

  return jsonb_build_object(
    'branchId',p_branch_id,
    'registers',v_registers,
    'printers',v_printers,
    'recentJobs',v_jobs
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_report_management(p_tenant_id uuid, p_date_from date DEFAULT NULL::date, p_date_to date DEFAULT NULL::date, p_branch_id uuid DEFAULT NULL::uuid, p_source text DEFAULT NULL::text, p_payment_method text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_timezone text;
  v_currency text;
  v_date_to date;
  v_date_from date;
  v_start_at timestamptz;
  v_end_at timestamptz;
  v_source text := nullif(lower(btrim(coalesce(p_source,''))),'');
  v_payment_method text := nullif(lower(btrim(coalesce(p_payment_method,''))),'');
  v_summary jsonb;
  v_attention jsonb;
  v_branches jsonb;
  v_trend jsonb;
  v_channels jsonb;
  v_methods jsonb;
  v_customers jsonb;
  v_products jsonb;
  v_categories jsonb;
  v_staff jsonb;
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode='42501';
  end if;
  if p_tenant_id is null then
    raise exception 'Business is required' using errcode='22023';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;

  if coalesce(v_role,'') not in ('owner','manager')
     or public.sellertray_user_has_capability(p_tenant_id,v_user_id,'can_view_reports') is not true then
    raise exception 'Merchant Web reports are available to Owners and Managers' using errcode='42501';
  end if;

  select coalesce(nullif(t.timezone,''),'Africa/Lagos'),upper(t.currency)
  into v_timezone,v_currency
  from public.tenants t
  where t.id=p_tenant_id;

  if v_timezone is null then
    raise exception 'Business not found' using errcode='P0002';
  end if;

  v_date_to := coalesce(p_date_to,(now() at time zone v_timezone)::date);
  v_date_from := coalesce(p_date_from,v_date_to-29);
  if v_date_from>v_date_to then
    raise exception 'Report date range is invalid' using errcode='22023';
  end if;
  if (v_date_to-v_date_from)>365 then
    raise exception 'Report date range cannot exceed 366 days' using errcode='22023';
  end if;

  v_start_at := v_date_from::timestamp at time zone v_timezone;
  v_end_at := (v_date_to+1)::timestamp at time zone v_timezone;

  if v_source='all' then v_source:=null; end if;
  if v_source is not null and v_source not in ('pos','whatsapp','manual') then
    raise exception 'Unsupported sales channel' using errcode='22023';
  end if;
  if v_payment_method='all' then v_payment_method:=null; end if;
  if v_payment_method is not null and char_length(v_payment_method)>80 then
    raise exception 'Payment method filter is invalid' using errcode='22023';
  end if;

  if p_branch_id is not null then
    if not exists(
      select 1 from public.branches b
      where b.tenant_id=p_tenant_id and b.id=p_branch_id
    ) then
      raise exception 'Branch not found' using errcode='P0002';
    end if;
    if not public.sellertray_user_can_read_report_branch(p_tenant_id,p_branch_id,v_user_id) then
      raise exception 'You do not have access to reports for this Branch' using errcode='42501';
    end if;
  end if;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id
      and o.deleted_at is null
      and o.status='completed'
      and o.created_at>=v_start_at
      and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (
        v_payment_method is null
        or exists(
          select 1 from public.order_payments op
          where op.tenant_id=o.tenant_id
            and op.order_id=o.id
            and lower(op.method_type)=v_payment_method
        )
      )
  )
  select jsonb_build_object(
    'salesCount',count(*)::integer,
    'salesValue',coalesce(sum(coalesce(total_amount,0)),0),
    'collectedValue',coalesce(sum(coalesce(amount_paid,0)),0),
    'returnedValue',coalesce(sum(coalesce(returned_amount,0)),0),
    'averageSale',case when count(*)>0 then coalesce(sum(coalesce(total_amount,0)),0)/count(*) else 0 end,
    'whatsappSales',count(*) filter (where source='whatsapp')::integer
  ) into v_summary
  from sales_scope;

  with accessible_branches as materialized (
    select b.id
    from public.branches b
    where b.tenant_id=p_tenant_id
      and public.sellertray_user_can_read_report_branch(p_tenant_id,b.id,v_user_id)
      and (p_branch_id is null or b.id=p_branch_id)
  ),
  payment_attention as (
    select
      count(*) filter (where op.status='pending_verification')::integer as verification_required,
      count(*) filter (where op.status='failed' or op.exception_state<>'none')::integer as payment_issues
    from public.order_payments op
    join public.orders o on o.tenant_id=op.tenant_id and o.id=op.order_id
    join accessible_branches ab on ab.id=o.branch_id
    where op.tenant_id=p_tenant_id
      and o.deleted_at is null
      and o.status<>'draft'
      and o.status not in ('rejected','cancelled')
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or lower(op.method_type)=v_payment_method)
  ),
  order_attention as (
    select
      count(*) filter (
        where o.status not in ('completed','rejected','cancelled')
          and o.payment_status in ('unpaid','pending','verification_required','payment_issue')
      )::integer as awaiting_payment,
      count(*) filter (where o.status='ready' and o.fulfillment_status='unassigned')::integer as awaiting_fulfillment
    from public.orders o
    join accessible_branches ab on ab.id=o.branch_id
    where o.tenant_id=p_tenant_id
      and o.deleted_at is null
      and o.status<>'draft'
      and (v_source is null or o.source=v_source)
  ),
  cash_attention as (
    select
      count(*) filter (where cs.status='open')::integer as open_shifts,
      count(distinct cs.branch_id) filter (
        where cs.status='closed' and abs(coalesce(cs.variance,0))>=0.01
      )::integer as cash_variance_branches
    from public.sellertray_cash_shifts cs
    join accessible_branches ab on ab.id=cs.branch_id
    where cs.tenant_id=p_tenant_id
  ),
  transfer_attention as (
    select count(*)::integer as open_transfers
    from public.stock_transfers st
    where st.tenant_id=p_tenant_id
      and st.status in ('draft','dispatched')
      and (
        (p_branch_id is not null and (st.source_branch_id=p_branch_id or st.destination_branch_id=p_branch_id))
        or (
          p_branch_id is null
          and (
            public.sellertray_user_can_read_report_branch(p_tenant_id,st.source_branch_id,v_user_id)
            or public.sellertray_user_can_read_report_branch(p_tenant_id,st.destination_branch_id,v_user_id)
          )
        )
      )
  ),
  stock_attention as (
    select
      count(*) filter (
        where q.quantity_on_hand>0
          and q.quantity_on_hand<=coalesce(bip.low_stock_threshold,0)
      )::integer as low_stock_items,
      count(*) filter (where q.quantity_on_hand<=0)::integer as out_of_stock_items
    from accessible_branches ab
    cross join lateral public.get_sellertray_branch_stock_as_of(p_tenant_id,ab.id,now()) q
    left join public.branch_inventory_policies bip
      on bip.tenant_id=p_tenant_id
     and bip.branch_id=ab.id
     and bip.catalog_item_id=q.catalog_item_id
  )
  select jsonb_build_object(
    'verificationRequired',pa.verification_required,
    'paymentIssues',pa.payment_issues,
    'awaitingPayment',oa.awaiting_payment,
    'awaitingFulfillment',oa.awaiting_fulfillment,
    'openShifts',ca.open_shifts,
    'cashVarianceBranches',ca.cash_variance_branches,
    'lowStockItems',sa.low_stock_items,
    'outOfStockItems',sa.out_of_stock_items,
    'openTransfers',ta.open_transfers,
    'total',
      pa.verification_required+pa.payment_issues+oa.awaiting_fulfillment+
      ca.open_shifts+ca.cash_variance_branches+sa.low_stock_items+
      sa.out_of_stock_items+ta.open_transfers
  ) into v_attention
  from payment_attention pa,order_attention oa,cash_attention ca,transfer_attention ta,stock_attention sa;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id
      and o.deleted_at is null
      and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op
        where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  ),
  shift_stats as (
    select cs.branch_id,
      count(*) filter (where cs.status in ('closed','reviewed'))::integer as closed_shifts,
      coalesce(sum(cs.variance) filter (where cs.status in ('closed','reviewed')),0)::numeric as cash_variance
    from public.sellertray_cash_shifts cs
    where cs.tenant_id=p_tenant_id
      and cs.opened_at>=v_start_at and cs.opened_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,cs.branch_id,v_user_id)
      and (p_branch_id is null or cs.branch_id=p_branch_id)
    group by cs.branch_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'branchId',b.id,
    'branchCode',b.code,
    'branchName',b.name,
    'isActive',b.is_active,
    'salesCount',coalesce(x.sales_count,0),
    'salesValue',coalesce(x.sales_value,0),
    'collectedValue',coalesce(x.collected_value,0),
    'returnedValue',coalesce(x.returned_value,0),
    'whatsappSales',coalesce(x.whatsapp_sales,0),
    'closedShifts',coalesce(s.closed_shifts,0),
    'cashVariance',coalesce(s.cash_variance,0)
  ) order by coalesce(x.sales_value,0) desc,coalesce(x.sales_count,0) desc,b.name),'[]'::jsonb)
  into v_branches
  from public.branches b
  left join (
    select o.branch_id,
      count(*)::integer as sales_count,
      coalesce(sum(coalesce(o.total_amount,0)),0)::numeric as sales_value,
      coalesce(sum(coalesce(o.amount_paid,0)),0)::numeric as collected_value,
      coalesce(sum(coalesce(o.returned_amount,0)),0)::numeric as returned_value,
      count(*) filter (where o.source='whatsapp')::integer as whatsapp_sales
    from sales_scope o
    group by o.branch_id
  ) x on x.branch_id=b.id
  left join shift_stats s on s.branch_id=b.id
  where b.tenant_id=p_tenant_id
    and public.sellertray_user_can_read_report_branch(p_tenant_id,b.id,v_user_id)
    and (p_branch_id is null or b.id=p_branch_id);

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'date',x.business_date,
    'salesCount',x.sales_count,
    'salesValue',x.sales_value,
    'collectedValue',x.collected_value,
    'returnedValue',x.returned_value
  ) order by x.business_date),'[]'::jsonb)
  into v_trend
  from (
    select (o.created_at at time zone v_timezone)::date as business_date,
      count(*)::integer as sales_count,
      coalesce(sum(coalesce(o.total_amount,0)),0)::numeric as sales_value,
      coalesce(sum(coalesce(o.amount_paid,0)),0)::numeric as collected_value,
      coalesce(sum(coalesce(o.returned_amount,0)),0)::numeric as returned_value
    from sales_scope o
    group by (o.created_at at time zone v_timezone)::date
  ) x;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'channel',x.source,
    'salesCount',x.sales_count,
    'salesValue',x.sales_value,
    'collectedValue',x.collected_value
  ) order by x.sales_value desc,x.sales_count desc,x.source),'[]'::jsonb)
  into v_channels
  from (
    select o.source,count(*)::integer as sales_count,
      coalesce(sum(coalesce(o.total_amount,0)),0)::numeric as sales_value,
      coalesce(sum(coalesce(o.amount_paid,0)),0)::numeric as collected_value
    from sales_scope o group by o.source
  ) x;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'method',x.method_type,
    'attempts',x.attempts,
    'confirmed',x.confirmed,
    'confirmedValue',x.confirmed_value,
    'pendingVerification',x.pending_verification,
    'failed',x.failed
  ) order by x.confirmed_value desc,x.attempts desc,x.method_type),'[]'::jsonb)
  into v_methods
  from (
    select op.method_type,
      count(*)::integer as attempts,
      count(*) filter (where op.status='confirmed')::integer as confirmed,
      coalesce(sum(op.amount) filter (where op.status='confirmed'),0)::numeric as confirmed_value,
      count(*) filter (where op.status='pending_verification')::integer as pending_verification,
      count(*) filter (where op.status='failed')::integer as failed
    from public.order_payments op
    join sales_scope o on o.tenant_id=op.tenant_id and o.id=op.order_id
    where v_payment_method is null or lower(op.method_type)=v_payment_method
    group by op.method_type
  ) x;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'customerId',x.customer_id,
    'customerName',x.customer_name,
    'salesCount',x.sales_count,
    'salesValue',x.sales_value,
    'collectedValue',x.collected_value,
    'lastSaleAt',x.last_sale_at
  ) order by x.sales_value desc,x.sales_count desc,x.last_sale_at desc),'[]'::jsonb)
  into v_customers
  from (
    select o.customer_id,
      coalesce(nullif(btrim(c.display_name),''),nullif(btrim(c.phone),''),'Walk-in customer') as customer_name,
      count(*)::integer as sales_count,
      coalesce(sum(coalesce(o.total_amount,0)),0)::numeric as sales_value,
      coalesce(sum(coalesce(o.amount_paid,0)),0)::numeric as collected_value,
      max(o.created_at) as last_sale_at
    from sales_scope o
    left join public.customers c on c.tenant_id=o.tenant_id and c.id=o.customer_id
    where o.customer_id is not null
    group by o.customer_id,c.display_name,c.phone
    order by sales_value desc,sales_count desc,last_sale_at desc
    limit 20
  ) x;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'catalogItemId',x.catalog_item_id,
    'name',x.item_name,
    'stockUom',x.stock_uom,
    'stockQuantity',x.stock_quantity,
    'salesValue',x.sales_value
  ) order by x.sales_value desc,x.stock_quantity desc,x.item_name),'[]'::jsonb)
  into v_products
  from (
    select oi.catalog_item_id,
      oi.item_name,
      coalesce(ci.stock_uom,'unit') as stock_uom,
      sum(coalesce(oi.stock_quantity,oi.quantity))::numeric as stock_quantity,
      sum(coalesce(oi.line_total,oi.quantity*coalesce(oi.unit_price,0),0))::numeric as sales_value
    from public.order_items oi
    join sales_scope o on o.tenant_id=oi.tenant_id and o.id=oi.order_id
    left join public.catalog_items ci on ci.tenant_id=oi.tenant_id and ci.id=oi.catalog_item_id
    group by oi.catalog_item_id,oi.item_name,ci.stock_uom
    order by sales_value desc,stock_quantity desc,item_name
    limit 20
  ) x;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'category',x.category,
    'salesCount',x.sales_count,
    'salesValue',x.sales_value
  ) order by x.sales_value desc,x.sales_count desc,x.category),'[]'::jsonb)
  into v_categories
  from (
    select coalesce(nullif(btrim(ci.category),''),'Uncategorised') as category,
      count(distinct o.id)::integer as sales_count,
      sum(coalesce(oi.line_total,oi.quantity*coalesce(oi.unit_price,0),0))::numeric as sales_value
    from public.order_items oi
    join sales_scope o on o.tenant_id=oi.tenant_id and o.id=oi.order_id
    left join public.catalog_items ci on ci.tenant_id=oi.tenant_id and ci.id=oi.catalog_item_id
    group by coalesce(nullif(btrim(ci.category),''),'Uncategorised')
  ) x;

  with sales_scope as materialized (
    select o.*
    from public.orders o
    where o.tenant_id=p_tenant_id and o.deleted_at is null and o.status='completed'
      and o.created_at>=v_start_at and o.created_at<v_end_at
      and public.sellertray_user_can_read_report_branch(p_tenant_id,o.branch_id,v_user_id)
      and (p_branch_id is null or o.branch_id=p_branch_id)
      and (v_source is null or o.source=v_source)
      and (v_payment_method is null or exists(
        select 1 from public.order_payments op where op.tenant_id=o.tenant_id and op.order_id=o.id and lower(op.method_type)=v_payment_method
      ))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'staffUserId',x.pos_operator_user_id,
    'staffName',x.pos_operator_name,
    'salesCount',x.sales_count,
    'salesValue',x.sales_value,
    'collectedValue',x.collected_value
  ) order by x.sales_value desc,x.sales_count desc,x.pos_operator_name),'[]'::jsonb)
  into v_staff
  from (
    select o.pos_operator_user_id,o.pos_operator_name,
      count(*)::integer as sales_count,
      coalesce(sum(coalesce(o.total_amount,0)),0)::numeric as sales_value,
      coalesce(sum(coalesce(o.amount_paid,0)),0)::numeric as collected_value
    from sales_scope o
    where o.pos_operator_user_id is not null
    group by o.pos_operator_user_id,o.pos_operator_name
  ) x;

  return jsonb_build_object(
    'dateFrom',v_date_from,
    'dateTo',v_date_to,
    'timezone',v_timezone,
    'currency',v_currency,
    'filters',jsonb_build_object(
      'branchId',p_branch_id,
      'source',v_source,
      'paymentMethod',v_payment_method
    ),
    'summary',v_summary,
    'attention',v_attention,
    'branchPerformance',v_branches,
    'salesTrend',v_trend,
    'channels',v_channels,
    'paymentMethods',v_methods,
    'topCustomers',v_customers,
    'topProducts',v_products,
    'categoryPerformance',v_categories,
    'staffPerformance',v_staff
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_sellertray_whatsapp_management_route(p_tenant_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := (select auth.uid());
  v_role text;
  v_connection public.tenant_whatsapp_connections%rowtype;
  v_branch_name text;
  v_branch_code text;
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode='42501';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;

  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Only business Owners and Managers can review WhatsApp routing' using errcode='42501';
  end if;

  select * into v_connection
  from public.tenant_whatsapp_connections c
  where c.tenant_id=p_tenant_id
  limit 1;

  if not found then return null; end if;

  select b.name,b.code into v_branch_name,v_branch_code
  from public.branches b
  where b.tenant_id=p_tenant_id and b.id=v_connection.branch_id;

  return jsonb_build_object(
    'connectionId',v_connection.id,
    'connectionStatus',v_connection.connection_status,
    'branchId',v_connection.branch_id,
    'branchName',v_branch_name,
    'branchCode',v_branch_code,
    'displayPhoneNumber',v_connection.display_phone_number,
    'verifiedName',v_connection.verified_name,
    'connectedAt',v_connection.connected_at,
    'lastVerifiedAt',v_connection.last_verified_at,
    'updatedAt',v_connection.updated_at
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.sellertray_keep_order_item_one_off(p_tenant_id uuid, p_order_item_id uuid, p_price numeric, p_name text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order_id uuid;
  v_order_status text;
  v_original text;
  v_final_name text;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;

  select oi.order_id,o.status,
         coalesce(nullif(btrim(oi.original_item_name),''),oi.item_name),
         coalesce(nullif(btrim(p_name),''),oi.item_name)
    into v_order_id,v_order_status,v_original,v_final_name
  from public.order_items oi
  join public.orders o on o.id=oi.order_id and o.tenant_id=oi.tenant_id
  where oi.id=p_order_item_id and oi.tenant_id=p_tenant_id
  for update of oi;
  if v_order_id is null then
    raise exception 'Order item not found' using errcode='22023';
  end if;

  if not public.sellertray_user_can_manage_order_operation(p_tenant_id,v_order_id,v_user_id) then
    raise exception 'You do not have permission to manage this order' using errcode='42501';
  end if;
  if public.orderdesk_subscription_can_write(p_tenant_id) is not true then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;
  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Only an Owner or Manager can approve a one-off selling price' using errcode='42501';
  end if;

  if p_price is null or p_price<0 then
    raise exception 'A valid selling price is required' using errcode='22023';
  end if;
  if v_order_status not in ('draft','needs_review') then
    raise exception 'One-off resolution is only available before order acceptance' using errcode='23514';
  end if;

  perform set_config('sellertray.audit_actor_user_id',v_user_id::text,true);

  update public.order_items
  set catalog_item_id=null,
      item_name=v_final_name,
      unit_price=p_price,
      selected_uom='Each',
      conversion_factor=1,
      match_source='one_off',
      match_confidence=1
  where id=p_order_item_id and tenant_id=p_tenant_id;

  update public.order_item_catalogue_candidates
  set status='one_off',
      resolution_catalog_item_id=null,
      learned_alias=null,
      reviewed_by=v_user_id,
      reviewed_at=now(),
      updated_at=now()
  where tenant_id=p_tenant_id and order_item_id=p_order_item_id;

  perform public.refresh_sellertray_order_review_reasons(v_order_id);

    -- The shared trigger records order_item_kept_one_off and subsequent commercial revisions.

end;
$function$;

CREATE OR REPLACE FUNCTION public.sellertray_list_commercial_actions(p_tenant_id uuid, p_limit integer DEFAULT 100)
 RETURNS TABLE(id uuid, created_at timestamp with time zone, action_type text, risk_class text, requested_by text, actor_user_id uuid, actor_name text, interpretation_source text, interpretation_confidence numeric, policy_result text, action_status text, customer_name text, order_ref text, channel text, financial_impact numeric, currency text, before_state jsonb, after_state jsonb, metadata jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
begin
  if v_user_id is null then raise exception 'Authentication required'; end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;

  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Owner or Manager access is required for commercial audit';
  end if;

  return query
  select
    a.id,a.created_at,a.action_type,a.risk_class,a.requested_by,a.actor_user_id,
    case
      when a.actor_user_id is null then initcap(replace(a.requested_by,'_',' '))
      else coalesce(
        nullif(btrim(au.raw_user_meta_data->>'full_name'),''),
        nullif(btrim(au.raw_user_meta_data->>'name'),''),
        nullif(btrim(au.email),''),
        initcap(replace(a.requested_by,'_',' '))
      )
    end as actor_name,
    a.interpretation_source,a.interpretation_confidence,
    a.policy_result,a.action_status,
    coalesce(nullif(btrim(c.display_name),''),c.phone,c.wa_id,'Customer'),
    o.public_order_id,a.channel,a.financial_impact,a.currency,
    a.before_state,a.after_state,a.metadata
  from public.commercial_action_ledger a
  left join public.customers c on c.id=a.customer_id and c.tenant_id=a.tenant_id
  left join public.orders o on o.id=a.target_order_id and o.tenant_id=a.tenant_id
  left join auth.users au on au.id=a.actor_user_id
  where a.tenant_id=p_tenant_id
  order by a.created_at desc
  limit greatest(1,least(coalesce(p_limit,100),500));
end;
$function$;

CREATE OR REPLACE FUNCTION public.sellertray_save_operational_policy(p_tenant_id uuid, p_payment_gate text, p_allow_cod_dispatch_unpaid boolean, p_require_cod_payment_before_completion boolean, p_allow_pickup_ready_unpaid boolean, p_require_pickup_payment_before_completion boolean, p_require_delivery_provider boolean, p_require_delivery_reference boolean, p_require_customer_delivery_confirmation boolean, p_whatsapp_push_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_can_write boolean;
begin
  if v_user_id is null then raise exception 'Authentication required'; end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id = p_tenant_id and tm.user_id = v_user_id;

  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Only an Owner or Manager can change operational policy';
  end if;

  perform sellertray_private.check_shared_management(p_tenant_id,auth.uid(),false);
  select public.orderdesk_subscription_can_write(p_tenant_id) into v_can_write;
  if v_can_write is not true then
    raise exception 'SellerTray subscription is read-only. Renew or reactivate the business to make changes.';
  end if;

  if p_payment_gate is null or p_payment_gate not in ('none','before_processing','before_ready','before_fulfillment') then
    raise exception 'Invalid payment gate';
  end if;
  if p_whatsapp_push_mode is null or p_whatsapp_push_mode not in ('actionable_only','all_messages','orders_payments_only') then
    raise exception 'Invalid WhatsApp push mode';
  end if;

  insert into public.merchant_operational_policies (
    tenant_id,payment_gate,allow_cod_dispatch_unpaid,require_cod_payment_before_completion,
    allow_pickup_ready_unpaid,require_pickup_payment_before_completion,
    require_delivery_provider,require_delivery_reference,require_customer_delivery_confirmation,
    whatsapp_push_mode,updated_by_user_id,updated_at
  )
  values (
    p_tenant_id,p_payment_gate,p_allow_cod_dispatch_unpaid,p_require_cod_payment_before_completion,
    p_allow_pickup_ready_unpaid,p_require_pickup_payment_before_completion,
    p_require_delivery_provider,p_require_delivery_reference,p_require_customer_delivery_confirmation,
    p_whatsapp_push_mode,v_user_id,now()
  )
  on conflict (tenant_id) do update
  set payment_gate = excluded.payment_gate,
      allow_cod_dispatch_unpaid = excluded.allow_cod_dispatch_unpaid,
      require_cod_payment_before_completion = excluded.require_cod_payment_before_completion,
      allow_pickup_ready_unpaid = excluded.allow_pickup_ready_unpaid,
      require_pickup_payment_before_completion = excluded.require_pickup_payment_before_completion,
      require_delivery_provider = excluded.require_delivery_provider,
      require_delivery_reference = excluded.require_delivery_reference,
      require_customer_delivery_confirmation = excluded.require_customer_delivery_confirmation,
      whatsapp_push_mode = excluded.whatsapp_push_mode,
      updated_by_user_id = excluded.updated_by_user_id,
      updated_at = now();

  return public.sellertray_get_operational_policy(p_tenant_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.sellertray_save_pos_policy(p_tenant_id uuid, p_allow_price_override boolean, p_allow_split_payments boolean, p_allow_partial_payments boolean, p_allow_pay_later boolean, p_manual_confirmation_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid:=auth.uid();
  v_role text;
  v_mode text:=lower(btrim(coalesce(p_manual_confirmation_mode,'')));
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode='42501';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;
  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Only an Owner or Manager can change POS policy' using errcode='42501';
  end if;
  perform sellertray_private.check_shared_management(p_tenant_id,auth.uid(),false);
  if public.orderdesk_subscription_can_write(p_tenant_id) is not true then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if v_mode not in ('branch_operator','payment_manager') then
    raise exception 'Choose who can confirm manual payments' using errcode='22023';
  end if;

  insert into public.merchant_operational_policies(
    tenant_id,allow_pos_price_override,allow_pos_split_payments,
    allow_pos_partial_payments,allow_pos_pay_later,pos_manual_confirmation_mode,
    updated_by_user_id,updated_at
  ) values(
    p_tenant_id,coalesce(p_allow_price_override,true),coalesce(p_allow_split_payments,true),
    coalesce(p_allow_partial_payments,false),coalesce(p_allow_pay_later,false),v_mode,
    v_user_id,now()
  )
  on conflict(tenant_id) do update
    set allow_pos_price_override=excluded.allow_pos_price_override,
        allow_pos_split_payments=excluded.allow_pos_split_payments,
        allow_pos_partial_payments=excluded.allow_pos_partial_payments,
        allow_pos_pay_later=excluded.allow_pos_pay_later,
        pos_manual_confirmation_mode=excluded.pos_manual_confirmation_mode,
        updated_by_user_id=excluded.updated_by_user_id,
        updated_at=now();

  return public.sellertray_get_pos_policy(p_tenant_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.set_sellertray_whatsapp_branch(p_tenant_id uuid, p_branch_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_connection public.tenant_whatsapp_connections%rowtype;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id = p_tenant_id
    and tm.user_id = v_user_id;

  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Only business management can change the WhatsApp receiving Branch'
      using errcode='42501';
  end if;

  perform sellertray_private.check_shared_management(p_tenant_id,auth.uid(),false);
  if public.orderdesk_subscription_can_write(p_tenant_id) is not true then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;

  if not exists (
    select 1
    from public.branches b
    where b.tenant_id = p_tenant_id
      and b.id = p_branch_id
      and b.is_active = true
  ) then
    raise exception 'Selected WhatsApp receiving Branch is unavailable'
      using errcode='23514';
  end if;

  update public.tenant_whatsapp_connections c
  set branch_id = p_branch_id,
      updated_by_user_id = v_user_id,
      updated_at = now()
  where c.tenant_id = p_tenant_id
  returning c.* into v_connection;

  if not found then
    raise exception 'Connect WhatsApp before choosing a receiving Branch'
      using errcode='23514';
  end if;

  return jsonb_build_object(
    'connectionId', v_connection.id,
    'tenantId', v_connection.tenant_id,
    'branchId', v_connection.branch_id,
    'connectionStatus', v_connection.connection_status
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_sellertray_register(p_tenant_id uuid, p_register_id uuid, p_branch_id uuid, p_code text, p_name text, p_is_default boolean, p_is_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_code text := upper(nullif(btrim(coalesce(p_code,'')),''));
  v_name text := nullif(btrim(coalesce(p_name,'')),'');
  v_register public.sellertray_registers%rowtype;
  v_existing_default uuid;
  v_make_default boolean;
begin
  if v_user_id is null then
    raise exception 'SellerTray authentication required' using errcode='42501';
  end if;
  if p_tenant_id is null or p_branch_id is null or v_code is null or v_name is null
     or p_is_default is null or p_is_active is null then
    raise exception 'Business, Branch, register code, register name and status are required' using errcode='22023';
  end if;
  if char_length(v_code)>40 or char_length(v_name)>120 then
    raise exception 'Register details are too long' using errcode='22023';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;
  if coalesce(v_role,'') not in ('owner','manager') and public.sellertray_setup_installer_device_allowed(p_tenant_id,p_branch_id,v_user_id,false) is not true then
    raise exception 'Only business management can manage registers' using errcode='42501';
  end if;
  perform sellertray_private.check_branch_configuration(p_tenant_id,p_branch_id,v_user_id,true,false);
  if public.orderdesk_subscription_can_write(p_tenant_id) is not true
    and (
      public.sellertray_business_is_preparing(p_tenant_id)
      and exists (
        select 1 from public.tenants t
        where t.id=p_tenant_id and t.retired_at is null
      )
    ) is not true then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if (public.sellertray_user_can_operate_branch(p_tenant_id,p_branch_id,v_user_id)
    or public.sellertray_can_prepare_purchased_branch_devices(p_tenant_id,p_branch_id,v_user_id) or public.sellertray_setup_installer_device_allowed(p_tenant_id,p_branch_id,v_user_id,false)) is not true then
    raise exception 'You do not have access to manage devices in this Branch' using errcode='42501';
  end if;
  if public.sellertray_user_has_capability(p_tenant_id,v_user_id,'can_manage_devices') is not true and public.sellertray_setup_installer_device_allowed(p_tenant_id,p_branch_id,v_user_id,false) is not true then
    raise exception 'You do not have permission to manage devices' using errcode='42501';
  end if;
  if not exists(
    select 1 from public.branches b
    where b.tenant_id=p_tenant_id and b.id=p_branch_id
      and (b.is_active=true
        or public.sellertray_can_prepare_purchased_branch_devices(p_tenant_id,p_branch_id,v_user_id)
        or public.sellertray_setup_installer_device_allowed(p_tenant_id,p_branch_id,v_user_id,false))
  ) then
    raise exception 'Selected Branch is unavailable' using errcode='23514';
  end if;
  if p_is_default and not p_is_active then
    raise exception 'Default register must remain active' using errcode='23514';
  end if;

  select r.id into v_existing_default
  from public.sellertray_registers r
  where r.tenant_id=p_tenant_id and r.branch_id=p_branch_id and r.is_default=true
  limit 1;

  if p_register_id is null then
    v_make_default := p_is_default or v_existing_default is null;
    insert into public.sellertray_registers(
      tenant_id,branch_id,code,name,is_default,is_active,created_at,updated_at
    ) values(
      p_tenant_id,p_branch_id,v_code,v_name,false,
      case when v_make_default then true else p_is_active end,now(),now()
    ) returning * into v_register;
  else
    select * into v_register
    from public.sellertray_registers r
    where r.tenant_id=p_tenant_id and r.id=p_register_id
    for update;
    if not found then
      raise exception 'Register not found' using errcode='P0002';
    end if;
    if v_register.branch_id<>p_branch_id then
      raise exception 'Register Branch cannot be changed after creation' using errcode='23514';
    end if;
    if v_register.is_default and (not p_is_default or not p_is_active) then
      raise exception 'Choose another default register before changing this register' using errcode='23514';
    end if;
    v_make_default := p_is_default;
    update public.sellertray_registers
    set code=v_code,
        name=v_name,
        is_active=p_is_active,
        updated_at=now()
    where tenant_id=p_tenant_id and id=p_register_id
    returning * into v_register;
  end if;

  if v_make_default then
    update public.sellertray_registers
    set is_default=false,updated_at=now()
    where tenant_id=p_tenant_id and branch_id=p_branch_id
      and id<>v_register.id and is_default=true;
    update public.sellertray_registers
    set is_default=true,is_active=true,updated_at=now()
    where tenant_id=p_tenant_id and id=v_register.id
    returning * into v_register;
  else
    update public.sellertray_registers
    set is_default=false,updated_at=now()
    where tenant_id=p_tenant_id and id=v_register.id
    returning * into v_register;
  end if;

  return jsonb_build_object(
    'registerId',v_register.id,
    'branchId',v_register.branch_id,
    'code',v_register.code,
    'name',v_register.name,
    'isDefault',v_register.is_default,
    'isActive',v_register.is_active
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.audit_sellertray_order_item_commercial_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.sellertray_current_audit_actor();
  v_tenant_id uuid;
  v_order_id uuid;
  v_customer_id uuid;
  v_currency text;
  v_requested_by text;
  v_action_type text;
  v_action_key text;
  v_risk text := 'medium';
  v_before jsonb := '{}'::jsonb;
  v_after jsonb := '{}'::jsonb;
  v_financial_impact numeric;
  v_catalogue_created_now boolean := false;
begin
  v_tenant_id := coalesce(new.tenant_id,old.tenant_id);
  v_order_id := coalesce(new.order_id,old.order_id);

  if v_actor is null and tg_op in ('INSERT','DELETE') then
    return coalesce(new,old);
  end if;

  select o.customer_id,o.currency
  into v_customer_id,v_currency
  from public.orders o
  where o.id=v_order_id and o.tenant_id=v_tenant_id;

  v_requested_by := public.sellertray_commercial_actor_kind(v_tenant_id,v_actor);

  if tg_op='INSERT' then
    v_action_type := case when new.match_source='merchant_match' and new.catalog_item_id is not null then 'catalogue_item_added_to_order' else 'order_item_added' end;
    v_action_key := 'order-item:add:'||new.id::text;
    v_after := jsonb_build_object(
      'order_item_id',new.id,
      'catalog_item_id',new.catalog_item_id,
      'item_name',new.item_name,
      'original_item_name',new.original_item_name,
      'quantity',new.quantity,
      'selected_uom',new.selected_uom,
      'conversion_factor',new.conversion_factor,
      'stock_quantity',new.stock_quantity,
      'unit_price',new.unit_price,
      'match_source',new.match_source,
      'match_confidence',new.match_confidence
    );
    if new.unit_price is not null then
      v_financial_impact := new.quantity * new.unit_price;
    end if;

  elsif tg_op='DELETE' then
    v_action_type := 'order_item_removed';
    v_action_key := 'order-item:remove:'||old.id::text;
    v_before := jsonb_build_object(
      'order_item_id',old.id,
      'catalog_item_id',old.catalog_item_id,
      'item_name',old.item_name,
      'original_item_name',old.original_item_name,
      'quantity',old.quantity,
      'selected_uom',old.selected_uom,
      'conversion_factor',old.conversion_factor,
      'stock_quantity',old.stock_quantity,
      'unit_price',old.unit_price,
      'match_source',old.match_source,
      'match_confidence',old.match_confidence
    );
    if old.unit_price is not null then
      v_financial_impact := -(old.quantity * old.unit_price);
    end if;

  else
    if row(
      old.catalog_item_id,
      old.item_name,
      old.quantity,
      old.selected_uom,
      old.conversion_factor,
      old.stock_quantity,
      old.unit_price,
      old.match_source,
      old.match_confidence
    ) is not distinct from row(
      new.catalog_item_id,
      new.item_name,
      new.quantity,
      new.selected_uom,
      new.conversion_factor,
      new.stock_quantity,
      new.unit_price,
      new.match_source,
      new.match_confidence
    ) then
      return new;
    end if;

    if new.match_source='merchant_match' and new.catalog_item_id is not null
       and (old.catalog_item_id is distinct from new.catalog_item_id or old.match_source is distinct from new.match_source) then
      v_action_type := 'order_item_matched_to_catalogue';
      v_action_key := 'catalogue-match:'||new.id::text||':'||pg_catalog.gen_random_uuid()::text;
    elsif old.match_source is distinct from 'one_off' and new.match_source='one_off' then
      v_action_type := 'order_item_kept_one_off';
      v_action_key := 'catalogue-one-off:'||new.id::text||':'||pg_catalog.gen_random_uuid()::text;
    else
      v_action_type := 'order_item_updated';
      v_action_key := 'order-item:update:' || NEW.id::text || ':' || pg_catalog.gen_random_uuid()::text;
    end if;

    v_before := jsonb_build_object(
      'order_item_id',old.id,
      'catalog_item_id',old.catalog_item_id,
      'item_name',old.item_name,
      'original_item_name',old.original_item_name,
      'quantity',old.quantity,
      'selected_uom',old.selected_uom,
      'conversion_factor',old.conversion_factor,
      'stock_quantity',old.stock_quantity,
      'unit_price',old.unit_price,
      'match_source',old.match_source,
      'match_confidence',old.match_confidence
    );
    v_after := jsonb_build_object(
      'order_item_id',new.id,
      'catalog_item_id',new.catalog_item_id,
      'item_name',new.item_name,
      'original_item_name',new.original_item_name,
      'quantity',new.quantity,
      'selected_uom',new.selected_uom,
      'conversion_factor',new.conversion_factor,
      'stock_quantity',new.stock_quantity,
      'unit_price',new.unit_price,
      'match_source',new.match_source,
      'match_confidence',new.match_confidence
    );
    v_financial_impact :=
      coalesce(new.quantity * new.unit_price,0) -
      coalesce(old.quantity * old.unit_price,0);
  end if;

  insert into public.commercial_action_ledger(
    tenant_id,action_key,channel,customer_id,target_order_id,
    action_type,risk_class,requested_by,actor_user_id,
    policy_result,action_status,financial_impact,currency,
    before_state,after_state,metadata,applied_at
  ) values(
    v_tenant_id,v_action_key,'merchant_app',v_customer_id,v_order_id,
    v_action_type,v_risk,v_requested_by,v_actor,
    'allowed','applied',v_financial_impact,v_currency,
    v_before,v_after,
    jsonb_build_object(
      'order_item_id',coalesce(new.id,old.id),
       'unit_price',v_after->'unit_price',
       'event_kind','item_transition',
       'catalog_item_id',v_after->'catalog_item_id',
       'catalogue_name',v_after->'item_name',
       'quantity',v_after->'quantity',
       'previous_name',v_before->'item_name',
       'previous_catalog_item_id',v_before->'catalog_item_id',
       'previous_unit_price',v_before->'unit_price',
       'new_name',v_after->'item_name',
       'new_unit_price',v_after->'unit_price',
       'final_name',v_after->'item_name',
       'selected_uom',v_after->'selected_uom',
       'conversion_factor',v_after->'conversion_factor',
       'actor_user_id',v_actor,
       'actor_role',(
         select tm.role
         from public.tenant_members tm
         where tm.tenant_id=v_tenant_id
           and tm.user_id=v_actor
       ),

      'customer_wording',coalesce(
        new.original_item_name,
        old.original_item_name,
        new.item_name,
        old.item_name
      )
    ),
    now()
  )
  on conflict(tenant_id,action_key) do nothing;

  return coalesce(new,old);
end;
$function$;

CREATE OR REPLACE FUNCTION public.sellertray_add_catalogue_order_item(p_tenant_id uuid, p_order_id uuid, p_catalog_item_id uuid, p_quantity numeric DEFAULT 1)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.orders%rowtype;
  v_item public.catalog_items%rowtype;
  v_order_item_id uuid;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if p_quantity is null or p_quantity<=0 or p_quantity>9999 then
    raise exception 'Enter a valid quantity' using errcode='22023';
  end if;

  select * into v_order
  from public.orders o
  where o.id=p_order_id and o.tenant_id=p_tenant_id
  for update;
  if not found then
    raise exception 'Order not found' using errcode='22023';
  end if;

  if not public.sellertray_user_can_manage_order_operation(p_tenant_id,p_order_id,v_user_id) then
    raise exception 'You do not have permission to manage this order' using errcode='42501';
  end if;
  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if v_order.status not in ('draft','needs_review','accepted') then
    raise exception 'Products can only be changed before fulfilment starts' using errcode='23514';
  end if;

  select * into v_item
  from public.catalog_items ci
  where ci.id=p_catalog_item_id
    and ci.tenant_id=p_tenant_id
    and ci.is_active=true;
  if not found then
    raise exception 'Active catalogue item not found' using errcode='22023';
  end if;
  if v_item.price_ngn is null then
    raise exception 'Catalogue item needs a selling price before it can be ordered' using errcode='23514';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;

  perform set_config('sellertray.audit_actor_user_id',v_user_id::text,true);

  insert into public.order_items(
    tenant_id,order_id,catalog_item_id,item_name,original_item_name,
    quantity,unit_price,selected_uom,conversion_factor,match_source,match_confidence
  ) values (
    p_tenant_id,p_order_id,p_catalog_item_id,v_item.name,null,
    p_quantity,v_item.price_ngn,v_item.stock_uom,1,'merchant_match',1
  ) returning id into v_order_item_id;

  perform public.refresh_sellertray_order_review_reasons(p_order_id);

  return v_order_item_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.sellertray_match_order_item_to_catalogue(p_tenant_id uuid, p_order_item_id uuid, p_catalog_item_id uuid, p_learn_alias boolean DEFAULT true)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order_id uuid;
  v_order_status text;
  v_customer_id uuid;
  v_original text;
  v_previous_name text;
  v_previous_catalog_item_id uuid;
  v_previous_price numeric;
  v_item_name text;
  v_price numeric;
  v_stock_uom text;
  v_alias text;
  v_alias_learned boolean := false;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;

  select oi.order_id,o.status,o.customer_id,
         coalesce(nullif(btrim(oi.original_item_name),''),oi.item_name),
         oi.item_name,oi.catalog_item_id,oi.unit_price
    into v_order_id,v_order_status,v_customer_id,v_original,
         v_previous_name,v_previous_catalog_item_id,v_previous_price
  from public.order_items oi
  join public.orders o on o.id=oi.order_id and o.tenant_id=oi.tenant_id
  where oi.id=p_order_item_id and oi.tenant_id=p_tenant_id
  for update of oi;
  if v_order_id is null then
    raise exception 'Order item not found' using errcode='22023';
  end if;

  if not public.sellertray_user_can_manage_order_operation(p_tenant_id,v_order_id,v_user_id) then
    raise exception 'You do not have permission to manage this order' using errcode='42501';
  end if;
  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if v_order_status not in ('draft','needs_review','accepted') then
    raise exception 'Product correction is only available before fulfilment starts' using errcode='23514';
  end if;

  select ci.name,ci.price_ngn,ci.stock_uom
    into v_item_name,v_price,v_stock_uom
  from public.catalog_items ci
  where ci.id=p_catalog_item_id
    and ci.tenant_id=p_tenant_id
    and ci.is_active=true;
  if v_item_name is null then
    raise exception 'Active catalogue item not found' using errcode='22023';
  end if;
  if v_price is null then
    raise exception 'Catalogue item needs a selling price before it can resolve this order' using errcode='23514';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=v_user_id;

  perform set_config('sellertray.audit_actor_user_id',v_user_id::text,true);

  update public.order_items
  set catalog_item_id=p_catalog_item_id,
      item_name=v_item_name,
      unit_price=v_price,
      selected_uom=v_stock_uom,
      conversion_factor=1,
      match_source='merchant_match',
      match_confidence=1
  where id=p_order_item_id and tenant_id=p_tenant_id;

  v_alias := nullif(btrim(v_original),'');
  if coalesce(p_learn_alias,true)
     and public.sellertray_user_can_manage_products(p_tenant_id,v_user_id)
     and v_alias is not null
     and lower(v_alias)<>lower(btrim(v_item_name))
     and not exists(
       select 1 from public.catalog_item_aliases a
       where a.tenant_id=p_tenant_id
         and lower(btrim(a.alias))=lower(v_alias)
     )
  then
    insert into public.catalog_item_aliases(tenant_id,catalog_item_id,alias)
    values(p_tenant_id,p_catalog_item_id,v_alias);
    v_alias_learned := true;
  end if;

  update public.order_item_catalogue_candidates
  set status='matched_existing',
      resolution_catalog_item_id=p_catalog_item_id,
      learned_alias=case when v_alias_learned then v_alias when resolution_catalog_item_id=p_catalog_item_id then learned_alias else null end,
      reviewed_by=v_user_id,
      reviewed_at=now(),
      updated_at=now()
  where tenant_id=p_tenant_id and order_item_id=p_order_item_id;

  perform public.refresh_sellertray_order_review_reasons(v_order_id);

  if v_alias_learned then
  insert into public.commercial_action_ledger(
    tenant_id,action_key,channel,customer_id,target_order_id,
    action_type,risk_class,requested_by,actor_user_id,policy_result,action_status,metadata,applied_at
  ) values (
    p_tenant_id,
    'catalogue-alias:'||pg_catalog.gen_random_uuid()::text,
    'merchant_app',v_customer_id,v_order_id,
    'catalogue_alias_learned','medium',
    case when v_role='staff' then 'staff' else 'merchant' end,v_user_id,
    'allowed','applied',
    jsonb_build_object(
      'event_kind','alias_learning',
      'order_item_id',p_order_item_id,
      'catalog_item_id',p_catalog_item_id,
      'customer_wording',v_original,
      'previous_name',v_previous_name,
      'previous_catalog_item_id',v_previous_catalog_item_id,
      'previous_unit_price',v_previous_price,
      'new_name',v_item_name,
      'new_unit_price',v_price,
      'selected_uom',v_stock_uom,
      'conversion_factor',1,
      'learned_alias',case when v_alias_learned then v_alias else null end,
      'actor_role',v_role,
      'actor_user_id',v_user_id
    ),
    now()
  ) on conflict(tenant_id,action_key) do nothing;
  end if;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.sellertray_create_catalogue_from_order_item(p_tenant_id uuid, p_order_item_id uuid, p_name text, p_price numeric, p_sku text DEFAULT NULL::text, p_category text DEFAULT NULL::text, p_learn_alias boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_order_id uuid;
  v_order_status text;
  v_original text;
  v_item_id uuid;
  v_stock_uom text;
  v_alias text;
  v_aliases jsonb := '[]'::jsonb;
  v_alias_learned boolean := false;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if nullif(btrim(p_name),'') is null then
    raise exception 'Product name is required' using errcode='22023';
  end if;
  if p_price is null or p_price<0 then
    raise exception 'A valid selling price is required' using errcode='22023';
  end if;

  select oi.order_id,o.status,
         coalesce(nullif(btrim(oi.original_item_name),''),oi.item_name)
    into v_order_id,v_order_status,v_original
  from public.order_items oi
  join public.orders o on o.id=oi.order_id and o.tenant_id=oi.tenant_id
  where oi.id=p_order_item_id and oi.tenant_id=p_tenant_id
  for update of oi;
  if v_order_id is null then
    raise exception 'Order item not found' using errcode='22023';
  end if;

  if not public.sellertray_user_can_manage_order_operation(p_tenant_id,v_order_id,v_user_id) then
    raise exception 'You do not have permission to manage this order' using errcode='42501';
  end if;
  if not public.sellertray_user_can_manage_products(p_tenant_id,v_user_id) then
    raise exception 'You do not have permission to manage products' using errcode='42501';
  end if;
  if not public.orderdesk_subscription_can_write(p_tenant_id) then
    raise exception 'SellerTray subscription is read-only' using errcode='42501';
  end if;
  if v_order_status not in ('draft','needs_review') then
    raise exception 'Catalogue resolution is only available before order acceptance' using errcode='23514';
  end if;

  v_alias := nullif(btrim(v_original),'');
  if coalesce(p_learn_alias,true)
     and v_alias is not null
     and lower(v_alias)<>lower(btrim(p_name))
     and not exists(
       select 1 from public.catalog_item_aliases a
       where a.tenant_id=p_tenant_id
         and lower(btrim(a.alias))=lower(v_alias)
     )
  then
    v_aliases := jsonb_build_array(v_alias);
    v_alias_learned := true;
  end if;

  v_item_id := public.save_sellertray_catalogue_item(
    p_tenant_id,null,btrim(p_name),p_sku,p_category,null,p_price,v_aliases
  );

  select ci.stock_uom into v_stock_uom
  from public.catalog_items ci
  where ci.tenant_id=p_tenant_id and ci.id=v_item_id;
  if v_stock_uom is null then
    raise exception 'Created product is missing its Stock UOM' using errcode='23514';
  end if;

  perform set_config('sellertray.audit_actor_user_id',v_user_id::text,true);

  update public.order_items
  set catalog_item_id=v_item_id,
      item_name=btrim(p_name),
      unit_price=p_price,
      selected_uom=v_stock_uom,
      conversion_factor=1,
      match_source='merchant_match',
      match_confidence=1
  where id=p_order_item_id and tenant_id=p_tenant_id;

  update public.order_item_catalogue_candidates
  set status='created_product',
      resolution_catalog_item_id=v_item_id,
      learned_alias=case when v_alias_learned then v_alias else null end,
      reviewed_by=v_user_id,
      reviewed_at=now(),
      updated_at=now()
  where tenant_id=p_tenant_id and order_item_id=p_order_item_id;

  perform public.refresh_sellertray_order_review_reasons(v_order_id);

  insert into public.commercial_action_ledger(
    tenant_id,action_key,channel,customer_id,target_order_id,
    action_type,risk_class,requested_by,actor_user_id,policy_result,action_status,metadata,applied_at
  )
  select
    p_tenant_id,
    'catalogue-create:'||p_order_item_id::text||':'||v_item_id::text,
    'merchant_app',o.customer_id,v_order_id,
    'catalogue_item_created_from_order','medium','merchant',v_user_id,
    'allowed','applied',
    jsonb_build_object(
      'event_kind','product_creation',
      'order_item_id',p_order_item_id,
      'catalog_item_id',v_item_id,
      'customer_wording',v_original,
      'catalogue_name',btrim(p_name),
      'selected_uom',v_stock_uom,
      'conversion_factor',1,
      'learned_alias',case when v_alias_learned then v_alias else null end,
      'actor_user_id',v_user_id
    ),
    now()
  from public.orders o
  where o.id=v_order_id
  on conflict(tenant_id,action_key) do nothing;

  return v_item_id;
end;
$function$
;
COMMIT;
