begin;
-- Recheck scoped authority on replay; preserve current write gates and all ledger effects.
do $migration$
declare
  v_source text:=pg_get_functiondef('public.correct_sellertray_shift_cash_movement(uuid,uuid,uuid,text,text,text,text,numeric,text,text,text,uuid)'::regprocedure);
  v_anchor text:=$anchor$  if found then
    if v_existing.original_movement_id<>p_movement_id or v_existing.command_fingerprint<>v_fingerprint then$anchor$;
begin
  if strpos(v_source,v_anchor)=0
    or length(v_source)-length(replace(v_source,v_anchor,''))<>length(v_anchor) then
    raise exception 'Unexpected cash correction replay baseline' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,$replacement$  if found then
    -- An immutable retry is not a fresh cash mutation, but financial details
    -- still require current historical scope and correction authority.
    if not coalesce(public.sellertray_user_can_read_branch(p_tenant_id,v_existing.branch_id,p_actor_user_id),false)
       or not coalesce(public.sellertray_user_has_capability(p_tenant_id,p_actor_user_id,'can_correct_cash_movement'),false)
       or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null) then
      raise exception 'You do not have permission to review this cash correction' using errcode='42501';
    end if;
    if v_existing.original_movement_id<>p_movement_id or v_existing.command_fingerprint<>v_fingerprint then$replacement$);
end
$migration$;
do $migration$
declare
  v_source text:=pg_get_functiondef('public.correct_sellertray_shift_cash_movement(uuid,uuid,uuid,text,text,text,text,numeric,text,text,uuid,uuid)'::regprocedure);
  v_anchor text:=$anchor$      if found and v_existing_category_id is distinct from p_replacement_expense_category_id then$anchor$;
begin
  if strpos(v_source,v_anchor)=0
    or length(v_source)-length(replace(v_source,v_anchor,''))<>length(v_anchor) then
    raise exception 'Unexpected cash correction replay baseline' using errcode='23514';
  end if;
  execute replace(v_source,v_anchor,$replacement$      if found and (
        not exists(
          select 1 from public.sellertray_shift_cash_movement_corrections c
          where c.tenant_id=p_tenant_id and c.id=v_existing_correction_id
            and public.sellertray_user_can_read_branch(p_tenant_id,c.branch_id,p_actor_user_id)
        )
        or not coalesce(public.sellertray_user_has_capability(p_tenant_id,p_actor_user_id,'can_correct_cash_movement'),false)
        or not exists(select 1 from public.tenants t where t.id=p_tenant_id and t.retired_at is null)
      ) then
        raise exception 'You do not have permission to review this cash correction' using errcode='42501';
      end if;
      if found and v_existing_category_id is distinct from p_replacement_expense_category_id then$replacement$);
end
$migration$;
commit;
