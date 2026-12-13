begin;

-- A merchandise return posts stock even if there is no monetary payout.
-- Keep the returnable item list readable and both completion flags aligned.
do $patch$
declare
 body text;
 anchor text;
begin
 body:=pg_get_functiondef('public.get_sellertray_pos_returnable_items(uuid,uuid)'::regprocedure);
 anchor:='v_can_complete_return:=public.orderdesk_subscription_can_write(p_tenant_id)';
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then raise exception 'Unexpected return preview'; end if;
 execute replace(body,anchor,anchor||$new$
    and sellertray_private.finance_branch_cutoff(p_tenant_id,v_order.branch_id) is not distinct from 'infinity'::timestamptz$new$);

 body:=pg_get_functiondef('public.return_sellertray_pos_sale(uuid,uuid,uuid,text,jsonb,text,text)'::regprocedure);
 anchor:='if v_existing.order_id<>p_order_id';
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then raise exception 'Unexpected return replay'; end if;
 body:=replace(body,anchor,$new$if sellertray_private.management_candidate_enforced() and (
       v_existing.actor_user_id is distinct from p_actor_user_id
       or public.sellertray_user_can_read_branch(p_tenant_id,v_existing.branch_id,p_actor_user_id) is not true
       or public.sellertray_user_has_capability(p_tenant_id,p_actor_user_id,'can_refund_sale') is not true
     ) then
      raise exception 'Return replay requires the authorised original operator' using errcode='42501';
    end if;
    $new$||anchor);
 anchor:='if v_order.status<>''completed''';
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'sellertray_current_branch_operational_access_internal') not between 1 and strpos(body,anchor)
    or strpos(body,'for update;') not between 1 and strpos(body,anchor) then raise exception 'Unexpected return command'; end if;
 execute replace(body,anchor,'perform sellertray_private.check_stock_branch(p_tenant_id,v_order.branch_id,p_actor_user_id);'
   ||chr(10)||'  '||anchor);
end
$patch$;

-- Apply once at the shared inventory operation after both command and
-- business-reference replay resolution, before any new movement.
do $patch$
declare
 body text:=pg_get_functiondef('public.apply_sellertray_inventory_operation(uuid,uuid,uuid,uuid,text,numeric,text,text,text,text,uuid)'::regprocedure);
 anchor text:='v_movement_id := public.record_sellertray_inventory_movement(';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'sellertray_current_branch_operational_access_internal')=0 then raise exception 'Unexpected stock posting'; end if;
 execute replace(body,anchor,'perform sellertray_private.check_stock_branch(p_tenant_id,p_branch_id,p_actor_user_id);'
   ||chr(10)||'      '||anchor);
end
$patch$;

-- The existing Business cutoff and permissions still apply. For an expired
-- Branch both the business date and server insertion must precede its cutoff.
-- An exact evidence retry does not append anything.
do $patch$
declare
 body text:=pg_get_functiondef('public.record_sellertray_inventory_cost_basis_for_actor(uuid,uuid,numeric,text,text,uuid,uuid,uuid)'::regprocedure);
 anchor text:='select cb.evidence_id into v_head_id';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'return v_existing.id;') not between 1 and strpos(body,anchor)
    or strpos(body,'greatest(v_m.business_at,v_m.created_at)')=0 then raise exception 'Unexpected cost recovery'; end if;
 execute replace(body,anchor,$new$if sellertray_private.management_candidate_enforced() then
    declare
      branch_end timestamptz:=sellertray_private.finance_branch_cutoff(p_tenant_id,v_m.branch_id);
    begin
      if branch_end is null or (branch_end <> 'infinity'::timestamptz and (
        auth.uid() is distinct from v_user_id or v_m.business_at is null or v_m.created_at is null
        or greatest(v_m.business_at,v_m.created_at)>branch_end or branch_end>now()
      )) then
        raise exception 'Branch cost evidence requires a qualifying stock movement' using errcode='42501';
      end if;
    end;
  end if;
  $new$||anchor);
end
$patch$;
commit;
