begin;

-- Direct payment and discount triggers lock the parent order row. Read the
-- settlement snapshot only after joining both that lock and the gateway's
-- advisory order lock, before acquiring subscription command or Branch locks.
do $patch$
declare
 body text:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
 anchor text:=' summary:=public.inspect_sellertray_branch_settlement_internal(p_tenant_id,p_obligation_id);';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected paid Branch reconciliation baseline';
 end if;
 execute replace(body,anchor,$add$ perform public.lock_sellertray_commercial_order(io.tenant_id,io.commercial_order_id)
 from public.sellertray_commercial_installment_obligations io
 where io.tenant_id=p_tenant_id and io.id=p_obligation_id and io.obligation_scope='branch_subscription';
 perform 1 from public.sellertray_commercial_orders o
 join public.sellertray_commercial_installment_obligations io
   on io.tenant_id=o.tenant_id and io.commercial_order_id=o.id
 where io.tenant_id=p_tenant_id and io.id=p_obligation_id and io.obligation_scope='branch_subscription'
 for update of o;
$add$||anchor);
end
$patch$;

-- A provisional term already has settlement_qualified_at. That alone
-- cannot authorize an upgrade via the generic Branch transition.
create function sellertray_private.protect_paid_branch_evidence()
returns trigger language plpgsql security invoker set search_path=''
as $guard$
begin
 if new.provenance_kind<>'commercial_order' then return new; end if;
 if tg_op='INSERT' then
   if new.lifecycle_status<>'pending' or new.settlement_qualified_at is not null or new.fully_settled_at is not null then
     raise exception 'Native Branch purchases must start pending' using errcode='23514';
   end if;
 elsif new.settlement_qualified_at is distinct from old.settlement_qualified_at
    or new.fully_settled_at is distinct from old.fully_settled_at then
   if current_user not in ('postgres','supabase_admin')
      or (old.settlement_qualified_at is not null and new.settlement_qualified_at is distinct from old.settlement_qualified_at)
      or old.fully_settled_at is not null then
     raise exception 'Branch settlement evidence is protected' using errcode='42501';
   end if;
 end if;
 if new.lifecycle_status='active' and new.fully_settled_at is null then
   raise exception 'Full Branch activation requires full settlement evidence' using errcode='23514';
 end if;
 return new;
end;
$guard$;
revoke all on function sellertray_private.protect_paid_branch_evidence() from public,anon,authenticated,service_role;
create trigger protect_paid_branch_evidence before insert or update on public.sellertray_branch_subscriptions
for each row execute function sellertray_private.protect_paid_branch_evidence();

commit;
