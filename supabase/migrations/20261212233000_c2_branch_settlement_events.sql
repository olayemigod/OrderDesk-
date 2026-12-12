begin;

-- A small first instalment must not release a setup-bearing term before
-- the same Branch has covered its snapshotted setup fee.
do $patch$
declare
 body text:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
 anchor text:=' if term.setup_required then';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected Branch setup gate';
 end if;
 execute replace(body,anchor,anchor||$gate$
   if not exists(
     select from public.sellertray_branch_commercial_order_subjects b
     join public.sellertray_commercial_order_price_snapshots l
       on l.tenant_id=b.tenant_id and l.commercial_order_id=b.commercial_order_id
       and l.branch_id=b.branch_id and l.id=b.branch_setup_line_id and l.line_type='branch_setup'
     where b.tenant_id=p_tenant_id and b.commercial_order_id=term.commercial_order_id
       and b.branch_id=term.branch_id and b.installment_obligation_id=p_obligation_id
       and l.currency=settlement->>'currency' and l.gross_amount<=(settlement->>'totalConfirmedPaymentAmount')::numeric
   ) then return summary||jsonb_build_object('outcome','setup_payment_required'); end if;
$gate$);
end
$patch$;

-- Append-only processing receipts. A failed access check must never erase
-- confirmed money. Store only identifiers, outcome and SQLSTATE for review.
create table sellertray_private.branch_settlement_receipts (
 source_kind text not null,
 source_id uuid not null,
 tenant_id uuid not null,
 obligation_id uuid not null,
 outcome text not null,
 failure_code text,
 processed_at timestamptz not null default clock_timestamp(),
 primary key(source_kind,source_id)
);
alter table sellertray_private.branch_settlement_receipts enable row level security;
revoke all on sellertray_private.branch_settlement_receipts from public,anon,authenticated,service_role;
create trigger freeze_branch_settlement_receipts before update or delete on sellertray_private.branch_settlement_receipts
 for each row execute function public.prevent_sellertray_commercial_history_mutation();

create function sellertray_private.on_branch_settlement_fact()
returns trigger language plpgsql security definer set search_path='' as $fn$
declare
 obligation uuid;
 result jsonb;
 failure text;
begin
 if tg_table_schema<>'public' or tg_op<>'INSERT' then
   raise exception 'Unexpected settlement source' using errcode='42501';
 end if;
 if tg_table_name='sellertray_commercial_branch_setup_readiness' then
   select b.installment_obligation_id into obligation
   from public.sellertray_branch_commercial_order_subjects b
   where b.tenant_id=new.tenant_id and b.commercial_order_id=new.commercial_order_id
     and b.branch_id=new.branch_id and b.setup_required;
 elsif tg_table_name in ('sellertray_commercial_installment_payment_confirmations',
                         'sellertray_commercial_direct_payment_confirmations') then
   select b.installment_obligation_id into obligation
   from public.sellertray_branch_commercial_order_subjects b
   where b.tenant_id=new.tenant_id and b.commercial_order_id=new.commercial_order_id
     and b.installment_obligation_id=new.installment_obligation_id;
 else
   raise exception 'Unexpected settlement source' using errcode='42501';
 end if;
 -- Legacy Business settlements have no native subject.
 if obligation is null then return null; end if;
 begin
   result:=sellertray_private.reconcile_paid_branch_internal(new.tenant_id,obligation);
 exception when serialization_failure or deadlock_detected then
   raise;
 when others then
   failure:=sqlstate;
 end;
 insert into sellertray_private.branch_settlement_receipts
   (source_kind,source_id,tenant_id,obligation_id,outcome,failure_code)
 values(tg_table_name,new.id,new.tenant_id,obligation,coalesce(result->>'outcome','review_required'),failure);
 return null;
end;
$fn$;
revoke all on function sellertray_private.on_branch_settlement_fact() from public,anon,authenticated,service_role;

-- Wait for checkout allocations and appointment completion evidence written
-- later in the same transaction. No mutation of legacy subscription access.
create constraint trigger c2_after_gateway_confirmation after insert on public.sellertray_commercial_installment_payment_confirmations
 deferrable initially deferred for each row execute function sellertray_private.on_branch_settlement_fact();
create constraint trigger c2_after_direct_confirmation after insert on public.sellertray_commercial_direct_payment_confirmations
 deferrable initially deferred for each row execute function sellertray_private.on_branch_settlement_fact();
create constraint trigger c2_after_branch_readiness after insert on public.sellertray_commercial_branch_setup_readiness
 deferrable initially deferred for each row execute function sellertray_private.on_branch_settlement_fact();
commit;
