-- Forward-only producer queue and bounded callable Agreement Package retry. No scheduler or provider activity.

begin;

create or replace function public.enqueue_sellertray_agreement_package(p_tenant_id uuid,p_commercial_order_id uuid,p_installment_obligation_id uuid,p_actor_user_id uuid)
returns void language plpgsql security definer set search_path='' as $queue$
begin
  insert into public.sellertray_agreement_package_processing(
    tenant_id,commercial_order_id,installment_obligation_id,subject_kind,subject_id,
    order_form_family,orchestration_actor_user_id,status,attempt_count,last_result_code,
    last_attempt_at,next_retry_at,updated_at
  ) values (
    p_tenant_id,p_commercial_order_id,p_installment_obligation_id,
    case when p_installment_obligation_id is null then 'commercial_order' else 'installment_obligation' end,
    coalesce(p_installment_obligation_id,p_commercial_order_id),
    case when p_installment_obligation_id is null then 'subscription_order' else 'installment_agreement' end,
    p_actor_user_id,'retryable',0,'queued',null,now(),now()
  ) on conflict (tenant_id,subject_kind,subject_id) do nothing;
end;
$queue$;

CREATE OR REPLACE FUNCTION public.create_sellertray_c2_branch_commercial_order(p_tenant_id uuid, p_currency text, p_branch_commitments jsonb, p_order_reference text, p_command_id uuid, p_actor_kind text, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_currency text:=upper(btrim(coalesce(p_currency,'')));
  v_reference text:=btrim(coalesce(p_order_reference,''));
  v_actor_kind text:=lower(btrim(coalesce(p_actor_kind,'')));
  v_ordered_at timestamptz:=now();
  v_canonical jsonb;
  v_fingerprint text;
  v_existing public.sellertray_commercial_orders%rowtype;
  v_order_id uuid;
  v_total numeric(18,2):=0;
  v_line_no integer:=1;
  v_seen_branches uuid[]:='{}'::uuid[];
  v_item jsonb;
  v_branch_id uuid;
  v_plan_version_id uuid;
  v_cycle text;
  v_setup_required boolean;
  v_supersedes uuid;
  v_subscription_price_id uuid;
  v_setup_price_id uuid;
  v_addon_price_id uuid;
  v_addon_version_id uuid;
  v_addon_cycle text;
  v_addon_definition_id uuid;
  v_addon_item jsonb;
  v_addon_version public.sellertray_addon_versions%rowtype;
  v_addon_price public.sellertray_commercial_price_versions%rowtype;
  v_seen_addon_definitions uuid[];
  v_addon_line_id uuid;
  v_addon_lines jsonb;
  v_subscription_price public.sellertray_commercial_price_versions%rowtype;
  v_setup_price public.sellertray_commercial_price_versions%rowtype;
  v_subscription_line_id uuid;
  v_setup_line_id uuid;
  v_obligation_id uuid;
  v_obligation public.sellertray_commercial_installment_obligations%rowtype;
  v_policy jsonb;
  v_template_id uuid;
  v_requested_template_id uuid;
  v_template public.sellertray_installment_schedule_templates%rowtype;
  v_template_line record;
  v_schedule_count integer;
  v_allocated numeric(18,2);
  v_amount numeric(18,2);
  v_results jsonb:='[]'::jsonb;
begin
  if p_tenant_id is null or p_command_id is null or p_actor_user_id is null
     or v_actor_kind not in ('system','merchant','platform_admin')
     or v_currency!~'^[A-Z]{3}$' or char_length(v_reference) not between 1 and 128
     or jsonb_typeof(p_branch_commitments)<>'array' or jsonb_array_length(p_branch_commitments)=0 then
    raise exception 'Valid Business, currency, Branch commitments, order reference, command and actor are required' using errcode='22023';
  end if;
  if not exists(select 1 from public.tenants t where t.id=p_tenant_id) then
    raise exception 'Business not found' using errcode='P0002';
  end if;

  select jsonb_agg(x.value order by x.value->>'branchId') into v_canonical
  from jsonb_array_elements(p_branch_commitments) x(value);
  v_fingerprint:=encode(extensions.digest(convert_to(jsonb_build_object(
    'tenantId',p_tenant_id,'currency',v_currency,'orderReference',v_reference,
    'branchCommitments',v_canonical,'actorKind',v_actor_kind,'actorUserId',p_actor_user_id
  )::text,'UTF8'),'sha256'),'hex');

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sellertray-c2-commercial-order|'||p_tenant_id::text||'|'||p_command_id::text,0));
  select o.* into v_existing
  from public.sellertray_commercial_orders o
  where o.tenant_id=p_tenant_id and o.creation_command_id=p_command_id;
  if found then
    if v_existing.order_kind='branch_commercial_v2'
       and v_existing.creation_request_fingerprint=v_fingerprint then
      select coalesce(jsonb_agg(jsonb_build_object(
        'subjectId',s.id,'branchId',s.branch_id,'planProfileVersionId',s.plan_profile_version_id,
        'billingCycle',s.billing_cycle,'branchSubscriptionLineId',s.branch_subscription_line_id,
        'branchSetupLineId',s.branch_setup_line_id,'installmentObligationId',s.installment_obligation_id,
        'installmentTemplateId',s.installment_template_id,'setupRequired',s.setup_required,
        'supersedesBranchSubscriptionId',s.supersedes_branch_subscription_id,
        'addonLines',coalesce((
          select jsonb_agg(jsonb_build_object(
            'addonVersionId',l.addon_version_id,
            'billingCycle',l.billing_cycle,
            'addonLineId',l.id
          ) order by l.line_no)
          from public.sellertray_commercial_order_price_snapshots l
          where l.tenant_id=s.tenant_id
            and l.commercial_order_id=s.commercial_order_id
            and l.branch_id=s.branch_id and l.line_type='branch_addon'
        ),'[]'::jsonb)
      ) order by s.branch_id),'[]'::jsonb) into v_results
      from public.sellertray_branch_commercial_order_subjects s
      where s.tenant_id=p_tenant_id and s.commercial_order_id=v_existing.id;
      return jsonb_build_object(
        'commercialOrderId',v_existing.id,'orderReference',v_existing.order_reference,
        'currency',v_existing.currency,'totalGrossAmount',v_existing.total_gross_amount,
        'subjects',v_results,'idempotentReplay',true
      );
    end if;
    raise exception 'Commercial V2 order command is already used for different facts' using errcode='23505';
  end if;
  if exists(select 1 from public.sellertray_commercial_orders o where o.order_reference=v_reference) then
    raise exception 'Commercial order reference is already used' using errcode='23505';
  end if;

  for v_item in select value from jsonb_array_elements(v_canonical) loop
    begin
      v_branch_id:=(v_item->>'branchId')::uuid;
      v_plan_version_id:=(v_item->>'planProfileVersionId')::uuid;
      v_requested_template_id:=nullif(v_item->>'installmentTemplateId','')::uuid;
      v_supersedes:=nullif(v_item->>'supersedesBranchSubscriptionId','')::uuid;
    exception when invalid_text_representation then
      raise exception 'Branch commitment contains an invalid identifier' using errcode='22023';
    end;
    v_cycle:=lower(btrim(coalesce(v_item->>'billingCycle','')));
    v_setup_required:=coalesce((v_item->>'setupRequired')::boolean,false);
    if v_branch_id=any(v_seen_branches) then raise exception 'Commercial order cannot contain the same Branch twice' using errcode='23514'; end if;
    v_seen_branches:=array_append(v_seen_branches,v_branch_id);
    perform public.assert_sellertray_branch_subscription_subject(p_tenant_id,v_branch_id,v_plan_version_id,v_cycle,v_ordered_at);
    if v_supersedes is not null and not exists(
      select 1 from public.sellertray_branch_subscriptions s
      where s.tenant_id=p_tenant_id and s.id=v_supersedes and s.branch_id=v_branch_id
    ) then raise exception 'Replacement Branch Subscription must belong to the same Branch' using errcode='23514'; end if;

    v_subscription_price_id:=public.resolve_sellertray_commercial_v2_price_version(
      p_tenant_id,'subscription',v_plan_version_id,null,v_cycle,v_currency,v_ordered_at
    );
    if v_subscription_price_id is null then raise exception 'No governed Branch subscription price is effective for this commitment' using errcode='23514'; end if;
    select p.* into strict v_subscription_price from public.sellertray_commercial_price_versions p where p.id=v_subscription_price_id;
    v_total:=v_total+v_subscription_price.gross_amount;
    if v_setup_required then
      v_setup_price_id:=public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'branch_setup',null,null,null,v_currency,v_ordered_at);
      if v_setup_price_id is null then raise exception 'No governed Branch setup price is effective for this commitment' using errcode='23514'; end if;
      select p.* into strict v_setup_price from public.sellertray_commercial_price_versions p where p.id=v_setup_price_id;
      v_total:=v_total+v_setup_price.gross_amount;
    end if;
    if jsonb_typeof(coalesce(v_item->'addonSelections','[]'::jsonb))<>'array' then
      raise exception 'Branch add-on selections must be an array' using errcode='22023';
    end if;
    v_seen_addon_definitions:='{}'::uuid[];
    for v_addon_item in
      select a.value from jsonb_array_elements(coalesce(v_item->'addonSelections','[]'::jsonb)) a(value)
    loop
      if jsonb_typeof(v_addon_item)<>'object' then
        raise exception 'Each add-on selection must be an object' using errcode='22023';
      end if;
      begin
        v_addon_version_id:=(v_addon_item->>'addonVersionId')::uuid;
      exception when invalid_text_representation then
        raise exception 'Add-on version identifier is invalid' using errcode='22023';
      end;
      v_addon_cycle:=lower(btrim(coalesce(v_addon_item->>'billingCycle','')));
      if v_addon_version_id is null or v_addon_cycle not in (v_cycle,'one_time') then
        raise exception 'Add-on selection requires a version and the Branch cycle or one-time billing'
          using errcode='23514';
      end if;
      select av.* into v_addon_version
      from public.sellertray_addon_versions av
      join public.sellertray_addon_definitions ad on ad.id=av.addon_definition_id
      where av.id=v_addon_version_id and av.status='published'
        and ad.status='active' and av.effective_from<=v_ordered_at
        and (av.effective_until is null or av.effective_until>v_ordered_at)
        and v_addon_cycle=any(av.allowed_billing_cycles);
      if not found then
        raise exception 'Selected add-on is not published and effective for this cycle'
          using errcode='23514';
      end if;
      v_addon_definition_id:=v_addon_version.addon_definition_id;
      if v_addon_definition_id=any(v_seen_addon_definitions) then
        raise exception 'A Branch cannot buy overlapping versions of the same add-on'
          using errcode='23514';
      end if;
      v_seen_addon_definitions:=array_append(v_seen_addon_definitions,v_addon_definition_id);
      v_addon_price_id:=public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'addon',null,v_addon_version_id,v_addon_cycle,v_currency,v_ordered_at
      );
      if v_addon_price_id is null then
        raise exception 'No governed add-on price is effective for the selected Branch add-on'
          using errcode='23514';
      end if;
      select p.* into strict v_addon_price
      from public.sellertray_commercial_price_versions p where p.id=v_addon_price_id;
      v_total:=v_total+v_addon_price.gross_amount;
    end loop;
  end loop;

  insert into public.sellertray_commercial_orders(
    tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id,
    order_kind,creation_command_id,creation_request_fingerprint
  ) values(
    p_tenant_id,v_reference,v_currency,v_total,v_ordered_at,p_actor_user_id,
    'branch_commercial_v2',p_command_id,v_fingerprint
  ) returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(v_canonical) loop
    v_branch_id:=(v_item->>'branchId')::uuid;
    v_plan_version_id:=(v_item->>'planProfileVersionId')::uuid;
    v_cycle:=lower(btrim(v_item->>'billingCycle'));
    v_setup_required:=coalesce((v_item->>'setupRequired')::boolean,false);
    v_requested_template_id:=nullif(v_item->>'installmentTemplateId','')::uuid;
    v_supersedes:=nullif(v_item->>'supersedesBranchSubscriptionId','')::uuid;

    v_subscription_price_id:=public.resolve_sellertray_commercial_v2_price_version(
      p_tenant_id,'subscription',v_plan_version_id,null,v_cycle,v_currency,v_ordered_at
    );
    insert into public.sellertray_commercial_order_price_snapshots(
      tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
      description_snapshot,quantity,currency,unit_gross_amount,gross_amount
    ) values(
      p_tenant_id,v_order_id,v_line_no,'branch_subscription',v_subscription_price_id,v_branch_id,
      '',1,v_currency,0,0
    ) returning id into v_subscription_line_id;
    v_line_no:=v_line_no+1;

    v_setup_line_id:=null;
    if v_setup_required then
      v_setup_price_id:=public.resolve_sellertray_commercial_v2_price_version(p_tenant_id,'branch_setup',null,null,null,v_currency,v_ordered_at);
      insert into public.sellertray_commercial_order_price_snapshots(
        tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
        description_snapshot,quantity,currency,unit_gross_amount,gross_amount
      ) select p_tenant_id,v_order_id,v_line_no,'branch_setup',v_setup_price_id,b.id,
               format('Branch setup · %s',b.name),1,v_currency,0,0
        from public.branches b where b.tenant_id=p_tenant_id and b.id=v_branch_id
      returning id into v_setup_line_id;
      v_line_no:=v_line_no+1;
    end if;


    v_addon_lines:='[]'::jsonb;
    for v_addon_item in
      select a.value from jsonb_array_elements(coalesce(v_item->'addonSelections','[]'::jsonb)) a(value)
    loop
      v_addon_version_id:=(v_addon_item->>'addonVersionId')::uuid;
      v_addon_cycle:=lower(btrim(v_addon_item->>'billingCycle'));
      v_addon_price_id:=public.resolve_sellertray_commercial_v2_price_version(
        p_tenant_id,'addon',null,v_addon_version_id,v_addon_cycle,v_currency,v_ordered_at
      );
      insert into public.sellertray_commercial_order_price_snapshots(
        tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
        description_snapshot,quantity,currency,unit_gross_amount,gross_amount
      ) values(
        p_tenant_id,v_order_id,v_line_no,'branch_addon',v_addon_price_id,v_branch_id,
        '',1,v_currency,0,0
      ) returning id into v_addon_line_id;
      v_addon_lines:=v_addon_lines||jsonb_build_array(jsonb_build_object(
        'addonVersionId',v_addon_version_id,'billingCycle',v_addon_cycle,
        'addonLineId',v_addon_line_id
      ));
      v_line_no:=v_line_no+1;
    end loop;

    v_policy:=public.resolve_sellertray_installment_policy_v2(
      p_tenant_id,v_order_id,v_plan_version_id,v_cycle,v_ordered_at
    );
    -- The configured default is always the fallback; no template code is semantic.
    -- An alternative is allowed only when explicitly published on this policy version.
    v_template_id:=coalesce(v_requested_template_id,nullif(v_policy->>'defaultTemplateId','')::uuid);
    if not public.sellertray_c2_installment_template_allowed(v_policy,v_template_id) then
      raise exception 'Selected installment structure is not authorised by the effective Commercial V2 policy'
        using errcode='23514';
    end if;
    if v_template_id is null then raise exception 'Installment policy does not resolve a usable schedule template' using errcode='23514'; end if;
    select t.* into strict v_template from public.sellertray_installment_schedule_templates t where t.id=v_template_id;
    if v_template.status<>'published' or v_template.effective_from>v_ordered_at
       or (v_template.effective_until is not null and v_template.effective_until<=v_ordered_at) then
      raise exception 'Installment schedule template is not effective for this commitment' using errcode='23514';
    end if;

    insert into public.sellertray_commercial_installment_obligations(
      tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id,
      obligation_scope,commercial_order_line_id,branch_id
    ) values(
      p_tenant_id,v_order_id,v_template.template_code,v_currency,1,p_actor_user_id,
      'branch_subscription',v_subscription_line_id,v_branch_id
    ) returning * into v_obligation;
    v_obligation_id:=v_obligation.id;

    select count(*)::integer into v_schedule_count
    from public.sellertray_installment_schedule_template_lines l where l.template_id=v_template_id;
    if v_schedule_count=0 then raise exception 'Installment schedule template has no allocation lines' using errcode='23514'; end if;
    v_allocated:=0;
    for v_template_line in
      select l.*,row_number() over(order by l.sequence_no) as row_no
      from public.sellertray_installment_schedule_template_lines l
      where l.template_id=v_template_id order by l.sequence_no
    loop
      if v_template_line.percentage is not null then
        if v_template_line.row_no=v_schedule_count then
          v_amount:=v_obligation.obligated_amount-v_allocated;
        else
          v_amount:=round((v_obligation.obligated_amount*v_template_line.percentage/100)::numeric,2);
        end if;
        insert into public.sellertray_commercial_installment_schedule(
          tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at,allocation_mode,fixed_amount_snapshot
        ) values(
          p_tenant_id,v_obligation_id,v_template_line.sequence_no,v_template_line.percentage,v_amount,
          case when v_template_line.due_offset_days is null then null else v_ordered_at+make_interval(days=>v_template_line.due_offset_days) end,
          'percentage',null
        );
      else
        v_amount:=v_template_line.fixed_amount;
        insert into public.sellertray_commercial_installment_schedule(
          tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at,allocation_mode,fixed_amount_snapshot
        ) values(
          p_tenant_id,v_obligation_id,v_template_line.sequence_no,null,v_amount,
          case when v_template_line.due_offset_days is null then null else v_ordered_at+make_interval(days=>v_template_line.due_offset_days) end,
          'fixed',v_template_line.fixed_amount
        );
      end if;
      v_allocated:=v_allocated+v_amount;
    end loop;
    if abs(v_allocated-v_obligation.obligated_amount)>=0.005 then
      raise exception 'Selected installment template does not reconcile to this Branch obligation amount' using errcode='23514';
    end if;

    insert into public.sellertray_installment_contract_snapshots(
      tenant_id,commercial_order_id,installment_obligation_id,policy_version_id,
      template_id,template_code,template_version,provisional_entitlement_months,
      qualifying_settlement_sequence,snapshotted_at
    ) values(
      p_tenant_id,v_order_id,v_obligation_id,nullif(v_policy->>'policyVersionId','')::uuid,
      v_template.id,v_template.template_code,v_template.version,v_template.provisional_entitlement_months,
      v_template.qualifying_settlement_sequence,v_ordered_at
    );

    insert into public.sellertray_branch_commercial_order_subjects(
      tenant_id,commercial_order_id,branch_id,branch_subscription_line_id,branch_setup_line_id,
      plan_profile_version_id,billing_cycle,installment_obligation_id,installment_template_id,
      installment_policy_version_id,setup_required,supersedes_branch_subscription_id
    ) values(
      p_tenant_id,v_order_id,v_branch_id,v_subscription_line_id,v_setup_line_id,
      v_plan_version_id,v_cycle,v_obligation_id,v_template.id,nullif(v_policy->>'policyVersionId','')::uuid,
      v_setup_required,v_supersedes
    );

    v_results:=v_results||jsonb_build_array(jsonb_build_object(
      'branchId',v_branch_id,'planProfileVersionId',v_plan_version_id,'billingCycle',v_cycle,
      'branchSubscriptionLineId',v_subscription_line_id,'branchSetupLineId',v_setup_line_id,
      'installmentObligationId',v_obligation_id,'installmentTemplateId',v_template.id,
      'installmentTemplateCode',v_template.template_code,'setupRequired',v_setup_required,
      'addonLines',v_addon_lines,
      'supersedesBranchSubscriptionId',v_supersedes
    ));
  end loop;

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values(p_actor_user_id,p_tenant_id,'sellertray_create_c2_branch_commercial_order',jsonb_build_object(
    'commercialOrderId',v_order_id,'orderReference',v_reference,'currency',v_currency,
    'totalGrossAmount',v_total,'commandId',p_command_id,'actorKind',v_actor_kind,
    'branchSubjectCount',jsonb_array_length(v_results),
    'addonLineCount',(select count(*) from public.sellertray_commercial_order_price_snapshots l
      where l.tenant_id=p_tenant_id and l.commercial_order_id=v_order_id
        and l.line_type='branch_addon')
  ));

  perform public.enqueue_sellertray_agreement_package(p_tenant_id,v_order_id,null,p_actor_user_id);

  return jsonb_build_object(
    'commercialOrderId',v_order_id,'orderReference',v_reference,'currency',v_currency,
    'totalGrossAmount',v_total,'subjects',v_results,'idempotentReplay',false
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.get_sellertray_commercial_billing_center(p_tenant_id uuid, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_orders jsonb;
  v_available_plans jsonb;
  v_branches jsonb;
  v_can_purchase_initial boolean;
  v_onboarding_state jsonb;
begin
  if p_tenant_id is null or p_actor_user_id is null then
    raise exception 'Business and user are required' using errcode='22023';
  end if;

  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id=p_tenant_id and tm.user_id=p_actor_user_id;
  if coalesce(v_role,'') not in ('owner','manager') then
    raise exception 'Merchant billing access requires an Owner or Manager' using errcode='42501';
  end if;

  select coalesce(jsonb_agg(
    s.detail || jsonb_build_object('orderKind',o.order_kind,
      'agreementProcessingStatus',(
        select p.status from public.sellertray_agreement_package_processing p
        where p.tenant_id=o.tenant_id and p.commercial_order_id=o.id
          and p.installment_obligation_id is not distinct from
            nullif(s.detail->>'installmentObligationId','')::uuid
        order by p.updated_at desc,p.id desc limit 1),
      'installmentObligationCount',(
        select count(*) from public.sellertray_commercial_installment_obligations io
        where io.tenant_id=o.tenant_id and io.commercial_order_id=o.id))
    order by o.ordered_at desc,o.id desc
  ),'[]'::jsonb)
  into v_orders
  from public.sellertray_commercial_orders o
  cross join lateral (select public.get_sellertray_commercial_settlement_detail_internal(p_tenant_id,o.id) as detail) s
  where o.tenant_id=p_tenant_id;

  v_onboarding_state:=public.get_sellertray_onboarding_state_core(p_tenant_id);

  v_can_purchase_initial := v_role='owner'
    and jsonb_array_length(v_orders)=0
    and public.sellertray_business_is_preparing(p_tenant_id)
    and coalesce(v_onboarding_state #>> '{nextAction,code}','')='select_plan'
    and coalesce(v_onboarding_state #>> '{nextAction,surface}','')='merchant_web';

  select coalesce(jsonb_agg(option_row order by option_row->>'name'),'[]'::jsonb)
  into v_available_plans
  from (
    select jsonb_build_object(
      'code',sp.code,
      'name',sp.name,
      'billingCycle','yearly',
      'currency',pv.currency,
      'subscriptionGrossAmount',pv.gross_amount,
      'subscriptionPriceVersionId',pv.id,
      'subscriptionPriceScope',pv.price_scope,
      'branchSetupGrossAmount',setup.gross_amount,
      'branchSetupPriceVersionId',setup.id,
      'branchSetupPriceScope',setup.price_scope
    ) option_row
    from public.subscription_plans sp
    join lateral (
      select cp.*
      from public.sellertray_commercial_price_versions cp
      where cp.id=public.resolve_sellertray_commercial_price_version_for_tenant(
        p_tenant_id,'subscription',sp.code,'yearly',sp.currency,now()
      )
    ) pv on true
    join lateral (
      select cp.*
      from public.sellertray_commercial_price_versions cp
      where cp.id=public.resolve_sellertray_commercial_price_version_for_tenant(
        p_tenant_id,'branch_setup',null,null,pv.currency,now()
      )
    ) setup on true
    where sp.is_active
  ) options;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',b.id,'code',b.code,'name',b.name,'isDefault',b.is_default
  ) order by b.is_default desc,b.name,b.id),'[]'::jsonb)
  into v_branches
  from public.branches b
  where b.tenant_id=p_tenant_id and b.is_active;

  return jsonb_build_object(
    'tenantId',p_tenant_id,
    'actorRole',v_role,
    'canPay',v_role='owner',
    'canPurchaseInitial',v_can_purchase_initial,
    'initialPurchaseActionCode',v_onboarding_state #>> '{nextAction,code}',
    'initialPurchaseActionSurface',v_onboarding_state #>> '{nextAction,surface}',
    'availablePlans',v_available_plans,
    'activeBranches',v_branches,
    'supportedInstallmentStructures',jsonb_build_array('two_installment_70_30','three_installment_60_20_20'),
    'orders',v_orders,
    'generatedAt',now()
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.create_sellertray_initial_installment_purchase_core(p_tenant_id uuid, p_plan_code text, p_currency text, p_branch_ids uuid[], p_structure_code text, p_order_reference text, p_reason text, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_plan_code text := btrim(coalesce(p_plan_code,''));
  v_currency text := upper(btrim(coalesce(p_currency,'')));
  v_structure text := btrim(coalesce(p_structure_code,''));
  v_reference text := btrim(coalesce(p_order_reference,''));
  v_reason text := btrim(coalesce(p_reason,''));
  v_order_id uuid;
  v_obligation_id uuid;
  v_subscription_price_id uuid;
  v_setup_price_id uuid;
  v_subscription_price public.sellertray_commercial_price_versions%rowtype;
  v_setup_price public.sellertray_commercial_price_versions%rowtype;
  v_order public.sellertray_commercial_orders%rowtype;
  v_ordered_at timestamptz := now();
  v_branch_count integer;
  v_line_no integer := 2;
  v_total numeric(18,2);
  v_first numeric(18,2);
  v_second numeric(18,2);
  v_third numeric(18,2);
  v_branch record;
begin
  if p_tenant_id is null or not exists (select 1 from public.tenants t where t.id=p_tenant_id) then
    raise exception 'Business not found' using errcode='P0002';
  end if;
  if char_length(v_reference) not between 1 and 128 then
    raise exception 'Commercial order reference is required' using errcode='22023';
  end if;
  if char_length(v_reason) not between 6 and 1000 then
    raise exception 'Commercial creation reason must be between 6 and 1000 characters' using errcode='22023';
  end if;
  if v_structure not in ('two_installment_70_30','three_installment_60_20_20') then
    raise exception 'Unsupported installment structure' using errcode='22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'Valid commercial currency is required' using errcode='22023';
  end if;
  if not exists (select 1 from public.subscription_plans p where p.code=v_plan_code and p.is_active) then
    raise exception 'Active SellerTray plan not found' using errcode='P0002';
  end if;

  -- C1B is intentionally a pre-C2 bridge. This internal compatibility state is
  -- not a merchant-facing free-trial product and must disappear only in C2.
  if not exists (
    select 1 from public.tenant_subscriptions s
    where s.tenant_id=p_tenant_id and s.status='trial'
  ) then
    raise exception 'Business is not in the pre-C2 runtime compatibility state required for an initial installment purchase'
      using errcode='23514';
  end if;

  if p_branch_ids is null or cardinality(p_branch_ids)=0 then
    raise exception 'Select at least one active Branch for the initial purchase' using errcode='22023';
  end if;
  if cardinality(p_branch_ids)<>(select count(distinct x) from unnest(p_branch_ids) x) then
    raise exception 'Branch selection contains duplicates' using errcode='22023';
  end if;
  select count(*) into v_branch_count
  from public.branches b
  where b.tenant_id=p_tenant_id and b.is_active and b.id=any(p_branch_ids);
  if v_branch_count<>cardinality(p_branch_ids) then
    raise exception 'Every selected Branch must be active and belong to this business' using errcode='23514';
  end if;

  -- Natural command identity: the immutable commercial order reference. A retry
  -- returns the same order only when its governed subject matches this request.
  select o.* into v_order
  from public.sellertray_commercial_orders o
  where o.order_reference=v_reference;
  if found then
    if v_order.tenant_id<>p_tenant_id or v_order.currency<>v_currency then
      raise exception 'Commercial order reference is already used for different facts' using errcode='23505';
    end if;
    select io.id into strict v_obligation_id
    from public.sellertray_commercial_installment_obligations io
    where io.tenant_id=p_tenant_id and io.commercial_order_id=v_order.id and io.structure_code=v_structure;
    if not exists (
      select 1
      from public.sellertray_commercial_order_price_snapshots ps
      where ps.tenant_id=p_tenant_id and ps.commercial_order_id=v_order.id
        and ps.line_type='subscription' and ps.plan_code=v_plan_code and ps.billing_cycle='yearly'
    ) or (
      select coalesce(array_agg(ps.branch_id order by ps.branch_id),'{}'::uuid[])
      from public.sellertray_commercial_order_price_snapshots ps
      where ps.tenant_id=p_tenant_id and ps.commercial_order_id=v_order.id and ps.line_type='branch_setup'
    ) is distinct from (
      select array_agg(x order by x) from unnest(p_branch_ids) x
    ) then
      raise exception 'Commercial order reference is already used for different facts' using errcode='23505';
    end if;
    return jsonb_build_object(
      'commercialOrderId',v_order.id,
      'installmentObligationId',v_obligation_id,
      'orderReference',v_order.order_reference,
      'currency',v_order.currency,
      'totalGrossAmount',v_order.total_gross_amount,
      'idempotentReplay',true
    );
  end if;

  if exists (
    select 1
    from public.sellertray_commercial_orders o
    join public.sellertray_commercial_order_price_snapshots ps
      on ps.tenant_id=o.tenant_id and ps.commercial_order_id=o.id and ps.line_type='subscription'
    where o.tenant_id=p_tenant_id
  ) then
    raise exception 'Business already has a governed subscription commercial order; initial purchase cannot be duplicated'
      using errcode='23505';
  end if;

  v_subscription_price_id := public.resolve_sellertray_commercial_price_version(
    'subscription',v_plan_code,'yearly',v_currency,v_ordered_at
  );
  v_setup_price_id := public.resolve_sellertray_commercial_price_version(
    'branch_setup',null,null,v_currency,v_ordered_at
  );
  if v_subscription_price_id is null then
    raise exception 'No governed yearly subscription price is effective for this purchase' using errcode='23514';
  end if;
  if v_setup_price_id is null then
    raise exception 'No governed Branch setup price is effective for this purchase' using errcode='23514';
  end if;

  select p.* into strict v_subscription_price from public.sellertray_commercial_price_versions p where p.id=v_subscription_price_id;
  select p.* into strict v_setup_price from public.sellertray_commercial_price_versions p where p.id=v_setup_price_id;
  v_total := v_subscription_price.gross_amount + (v_setup_price.gross_amount*v_branch_count);

  insert into public.sellertray_commercial_orders(
    tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id
  ) values (
    p_tenant_id,v_reference,v_currency,v_total,v_ordered_at,p_actor_user_id
  ) returning id into v_order_id;

  insert into public.sellertray_commercial_order_price_snapshots(
    tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,
    description_snapshot,quantity,currency,unit_gross_amount,gross_amount
  ) values (
    p_tenant_id,v_order_id,1,'subscription',v_subscription_price_id,
    '',1,v_currency,0,0
  );

  for v_branch in
    select b.id,b.code,b.name
    from public.branches b
    where b.tenant_id=p_tenant_id and b.is_active and b.id=any(p_branch_ids)
    order by b.name,b.id
  loop
    insert into public.sellertray_commercial_order_price_snapshots(
      tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
      description_snapshot,quantity,currency,unit_gross_amount,gross_amount
    ) values (
      p_tenant_id,v_order_id,v_line_no,'branch_setup',v_setup_price_id,v_branch.id,
      format('Branch setup · %s',v_branch.name),1,v_currency,0,0
    );
    v_line_no := v_line_no+1;
  end loop;

  insert into public.sellertray_commercial_installment_obligations(
    tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id
  ) values (
    p_tenant_id,v_order_id,v_structure,v_currency,v_total,p_actor_user_id
  ) returning id into v_obligation_id;

  if v_structure='two_installment_70_30' then
    v_first := round((v_total*0.70)::numeric,2);
    v_second := v_total-v_first;
    insert into public.sellertray_commercial_installment_schedule(
      tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at
    ) values
      (p_tenant_id,v_obligation_id,1,70,v_first,null),
      (p_tenant_id,v_obligation_id,2,30,v_second,null);
  else
    v_first := round((v_total*0.60)::numeric,2);
    v_second := round((v_total*0.20)::numeric,2);
    v_third := v_total-v_first-v_second;
    insert into public.sellertray_commercial_installment_schedule(
      tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at
    ) values
      (p_tenant_id,v_obligation_id,1,60,v_first,null),
      (p_tenant_id,v_obligation_id,2,20,v_second,null),
      (p_tenant_id,v_obligation_id,3,20,v_third,null);
  end if;

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values (p_actor_user_id,p_tenant_id,'sellertray_create_initial_installment_purchase',jsonb_build_object(
    'commercialOrderId',v_order_id,'installmentObligationId',v_obligation_id,
    'orderReference',v_reference,'planCode',v_plan_code,'currency',v_currency,
    'branchIds',to_jsonb(p_branch_ids),'structureCode',v_structure,'totalGrossAmount',v_total,
    'reason',v_reason
  ));

  perform public.enqueue_sellertray_agreement_package(p_tenant_id,v_order_id,v_obligation_id,p_actor_user_id);

  return jsonb_build_object(
    'commercialOrderId',v_order_id,
    'installmentObligationId',v_obligation_id,
    'orderReference',v_reference,
    'currency',v_currency,
    'totalGrossAmount',v_total,
    'idempotentReplay',false
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.create_sellertray_initial_installment_purchase_admin_impl(p_tenant_id uuid, p_plan_code text, p_currency text, p_branch_ids uuid[], p_structure_code text, p_order_reference text, p_reason text, p_actor_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_plan_code text := btrim(coalesce(p_plan_code,''));
  v_currency text := upper(btrim(coalesce(p_currency,'')));
  v_structure text := btrim(coalesce(p_structure_code,''));
  v_reference text := btrim(coalesce(p_order_reference,''));
  v_reason text := btrim(coalesce(p_reason,''));
  v_order_id uuid;
  v_obligation_id uuid;
  v_subscription_price_id uuid;
  v_setup_price_id uuid;
  v_subscription_price public.sellertray_commercial_price_versions%rowtype;
  v_setup_price public.sellertray_commercial_price_versions%rowtype;
  v_order public.sellertray_commercial_orders%rowtype;
  v_ordered_at timestamptz := now();
  v_branch_count integer;
  v_line_no integer := 2;
  v_total numeric(18,2);
  v_first numeric(18,2);
  v_second numeric(18,2);
  v_third numeric(18,2);
  v_branch record;
begin
  select pa.role into v_role from public.platform_admins pa where pa.user_id=p_actor_user_id;
  if v_role<>'admin' then raise exception 'Platform admin role required for this action' using errcode='42501'; end if;
  if p_tenant_id is null or not exists (select 1 from public.tenants t where t.id=p_tenant_id) then
    raise exception 'Business not found' using errcode='P0002';
  end if;
  if char_length(v_reference) not between 1 and 128 then
    raise exception 'Commercial order reference is required' using errcode='22023';
  end if;
  if char_length(v_reason) not between 6 and 1000 then
    raise exception 'Commercial creation reason must be between 6 and 1000 characters' using errcode='22023';
  end if;
  if v_structure not in ('two_installment_70_30','three_installment_60_20_20') then
    raise exception 'Unsupported installment structure' using errcode='22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'Valid commercial currency is required' using errcode='22023';
  end if;
  if not exists (select 1 from public.subscription_plans p where p.code=v_plan_code and p.is_active) then
    raise exception 'Active SellerTray plan not found' using errcode='P0002';
  end if;

  -- C1B is intentionally a pre-C2 bridge. This internal compatibility state is
  -- not a merchant-facing free-trial product and must disappear only in C2.
  if not exists (
    select 1 from public.tenant_subscriptions s
    where s.tenant_id=p_tenant_id and s.status='trial'
  ) then
    raise exception 'Business is not in the pre-C2 runtime compatibility state required for an initial installment purchase'
      using errcode='23514';
  end if;

  if p_branch_ids is null or cardinality(p_branch_ids)=0 then
    raise exception 'Select at least one active Branch for the initial purchase' using errcode='22023';
  end if;
  if cardinality(p_branch_ids)<>(select count(distinct x) from unnest(p_branch_ids) x) then
    raise exception 'Branch selection contains duplicates' using errcode='22023';
  end if;
  select count(*) into v_branch_count
  from public.branches b
  where b.tenant_id=p_tenant_id and b.is_active and b.id=any(p_branch_ids);
  if v_branch_count<>cardinality(p_branch_ids) then
    raise exception 'Every selected Branch must be active and belong to this business' using errcode='23514';
  end if;

  -- Natural command identity: the immutable commercial order reference. A retry
  -- returns the same order only when its governed subject matches this request.
  select o.* into v_order
  from public.sellertray_commercial_orders o
  where o.order_reference=v_reference;
  if found then
    if v_order.tenant_id<>p_tenant_id or v_order.currency<>v_currency then
      raise exception 'Commercial order reference is already used for different facts' using errcode='23505';
    end if;
    select io.id into strict v_obligation_id
    from public.sellertray_commercial_installment_obligations io
    where io.tenant_id=p_tenant_id and io.commercial_order_id=v_order.id and io.structure_code=v_structure;
    if not exists (
      select 1
      from public.sellertray_commercial_order_price_snapshots ps
      where ps.tenant_id=p_tenant_id and ps.commercial_order_id=v_order.id
        and ps.line_type='subscription' and ps.plan_code=v_plan_code and ps.billing_cycle='yearly'
    ) or (
      select coalesce(array_agg(ps.branch_id order by ps.branch_id),'{}'::uuid[])
      from public.sellertray_commercial_order_price_snapshots ps
      where ps.tenant_id=p_tenant_id and ps.commercial_order_id=v_order.id and ps.line_type='branch_setup'
    ) is distinct from (
      select array_agg(x order by x) from unnest(p_branch_ids) x
    ) then
      raise exception 'Commercial order reference is already used for different facts' using errcode='23505';
    end if;
    return jsonb_build_object(
      'commercialOrderId',v_order.id,
      'installmentObligationId',v_obligation_id,
      'orderReference',v_order.order_reference,
      'currency',v_order.currency,
      'totalGrossAmount',v_order.total_gross_amount,
      'idempotentReplay',true
    );
  end if;

  if exists (
    select 1
    from public.sellertray_commercial_orders o
    join public.sellertray_commercial_order_price_snapshots ps
      on ps.tenant_id=o.tenant_id and ps.commercial_order_id=o.id and ps.line_type='subscription'
    where o.tenant_id=p_tenant_id
  ) then
    raise exception 'Business already has a governed subscription commercial order; initial purchase cannot be duplicated'
      using errcode='23505';
  end if;

  v_subscription_price_id := public.resolve_sellertray_commercial_price_version(
    'subscription',v_plan_code,'yearly',v_currency,v_ordered_at
  );
  v_setup_price_id := public.resolve_sellertray_commercial_price_version(
    'branch_setup',null,null,v_currency,v_ordered_at
  );
  if v_subscription_price_id is null then
    raise exception 'No governed yearly subscription price is effective for this purchase' using errcode='23514';
  end if;
  if v_setup_price_id is null then
    raise exception 'No governed Branch setup price is effective for this purchase' using errcode='23514';
  end if;

  select p.* into strict v_subscription_price from public.sellertray_commercial_price_versions p where p.id=v_subscription_price_id;
  select p.* into strict v_setup_price from public.sellertray_commercial_price_versions p where p.id=v_setup_price_id;
  v_total := v_subscription_price.gross_amount + (v_setup_price.gross_amount*v_branch_count);

  insert into public.sellertray_commercial_orders(
    tenant_id,order_reference,currency,total_gross_amount,ordered_at,created_by_user_id
  ) values (
    p_tenant_id,v_reference,v_currency,v_total,v_ordered_at,p_actor_user_id
  ) returning id into v_order_id;

  insert into public.sellertray_commercial_order_price_snapshots(
    tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,
    description_snapshot,quantity,currency,unit_gross_amount,gross_amount
  ) values (
    p_tenant_id,v_order_id,1,'subscription',v_subscription_price_id,
    '',1,v_currency,0,0
  );

  for v_branch in
    select b.id,b.code,b.name
    from public.branches b
    where b.tenant_id=p_tenant_id and b.is_active and b.id=any(p_branch_ids)
    order by b.name,b.id
  loop
    insert into public.sellertray_commercial_order_price_snapshots(
      tenant_id,commercial_order_id,line_no,line_type,source_price_version_id,branch_id,
      description_snapshot,quantity,currency,unit_gross_amount,gross_amount
    ) values (
      p_tenant_id,v_order_id,v_line_no,'branch_setup',v_setup_price_id,v_branch.id,
      format('Branch setup · %s',v_branch.name),1,v_currency,0,0
    );
    v_line_no := v_line_no+1;
  end loop;

  insert into public.sellertray_commercial_installment_obligations(
    tenant_id,commercial_order_id,structure_code,currency,obligated_amount,created_by_user_id
  ) values (
    p_tenant_id,v_order_id,v_structure,v_currency,v_total,p_actor_user_id
  ) returning id into v_obligation_id;

  if v_structure='two_installment_70_30' then
    v_first := round((v_total*0.70)::numeric,2);
    v_second := v_total-v_first;
    insert into public.sellertray_commercial_installment_schedule(
      tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at
    ) values
      (p_tenant_id,v_obligation_id,1,70,v_first,null),
      (p_tenant_id,v_obligation_id,2,30,v_second,null);
  else
    v_first := round((v_total*0.60)::numeric,2);
    v_second := round((v_total*0.20)::numeric,2);
    v_third := v_total-v_first-v_second;
    insert into public.sellertray_commercial_installment_schedule(
      tenant_id,installment_obligation_id,sequence_no,percentage,amount_due,due_at
    ) values
      (p_tenant_id,v_obligation_id,1,60,v_first,null),
      (p_tenant_id,v_obligation_id,2,20,v_second,null),
      (p_tenant_id,v_obligation_id,3,20,v_third,null);
  end if;

  insert into public.platform_admin_audit(actor_user_id,tenant_id,action,detail)
  values (p_actor_user_id,p_tenant_id,'sellertray_create_initial_installment_purchase',jsonb_build_object(
    'commercialOrderId',v_order_id,'installmentObligationId',v_obligation_id,
    'orderReference',v_reference,'planCode',v_plan_code,'currency',v_currency,
    'branchIds',to_jsonb(p_branch_ids),'structureCode',v_structure,'totalGrossAmount',v_total,
    'reason',v_reason
  ));

  perform public.enqueue_sellertray_agreement_package(p_tenant_id,v_order_id,v_obligation_id,p_actor_user_id);

  return jsonb_build_object(
    'commercialOrderId',v_order_id,
    'installmentObligationId',v_obligation_id,
    'orderReference',v_reference,
    'currency',v_currency,
    'totalGrossAmount',v_total,
    'idempotentReplay',false
  );
end;
$function$
;

create or replace function public.process_sellertray_agreement_package_retries(p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $worker$
declare
  v_limit integer := least(25,greatest(1,coalesce(p_limit,25)));
  v_candidate record;
  v_current public.sellertray_agreement_package_processing%rowtype;
  v_result jsonb;
  v_attempted integer := 0;
  v_resolved integer := 0;
  v_retryable integer := 0;
  v_manual integer := 0;
begin
  -- This callable worker has no cron entry or automatic schedule.
  for v_candidate in
    select p.id,p.tenant_id,p.commercial_order_id
    from public.sellertray_agreement_package_processing p
    where p.status='retryable' and p.next_retry_at<=now()
    order by p.next_retry_at,p.id
    limit v_limit
  loop
    -- All agreement writers lock the order before locking the processing row.
    perform public.lock_sellertray_commercial_order(v_candidate.tenant_id,v_candidate.commercial_order_id);
    select p.* into v_current
    from public.sellertray_agreement_package_processing p
    where p.id=v_candidate.id for update;
    if not found or v_current.status<>'retryable' or v_current.next_retry_at>now() then
      continue;
    end if;
    if exists (select 1 from public.sellertray_commercial_purchase_cancellations c
      where c.tenant_id=v_current.tenant_id and c.commercial_order_id=v_current.commercial_order_id) then
      update public.sellertray_agreement_package_processing
      set status='manual_attention',next_retry_at=null,last_result_code='purchase_cancelled',
          last_error_detail='The purchase was cancelled; automatic retry stopped',updated_at=now()
      where id=v_current.id;
      v_manual:=v_manual+1;
      continue;
    end if;
    v_result:=public.ensure_sellertray_agreement_package_managed(
      v_current.tenant_id,v_current.commercial_order_id,
      v_current.installment_obligation_id,v_current.orchestration_actor_user_id
    );
    v_attempted:=v_attempted+1;
    case v_result->>'processingStatus'
      when 'resolved' then v_resolved:=v_resolved+1;
      when 'retryable' then v_retryable:=v_retryable+1;
      else v_manual:=v_manual+1;
    end case;
  end loop;
  return jsonb_build_object('attempted',v_attempted,'resolved',v_resolved,
    'retryable',v_retryable,'manualAttention',v_manual);
end;
$worker$;

revoke all on function public.enqueue_sellertray_agreement_package(uuid,uuid,uuid,uuid) from public,anon,authenticated;

grant execute on function public.enqueue_sellertray_agreement_package(uuid,uuid,uuid,uuid) to service_role;

revoke all on function public.process_sellertray_agreement_package_retries(integer) from public,anon,authenticated;

grant execute on function public.process_sellertray_agreement_package_retries(integer) to service_role;

commit;
