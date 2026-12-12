begin;

-- Private wake-ups only. The original order, payment and term remain
-- authoritative. No hosted schedule or externally callable worker is installed.
create table sellertray_private.prepaid_branch_renewals(
 tenant_id uuid not null,
 branch_id uuid not null,
 predecessor_id uuid not null,
 successor_id uuid primary key,
 obligation_id uuid not null unique,
 due_at timestamptz not null,
 recorded_at timestamptz not null default clock_timestamp()
);
create index prepaid_branch_renewals_due on sellertray_private.prepaid_branch_renewals(tenant_id,due_at);
create index prepaid_branch_renewals_prior on sellertray_private.prepaid_branch_renewals(predecessor_id);
alter table sellertray_private.prepaid_branch_renewals enable row level security;
revoke all on sellertray_private.prepaid_branch_renewals from public,anon,authenticated,service_role;
create trigger freeze_prepaid_renewal before update or delete on sellertray_private.prepaid_branch_renewals
 for each row execute function public.prevent_sellertray_commercial_history_mutation();

-- Run after agreement, provider, payment and setup validation. Preserve
-- existing command-before-Branch lock order, then recheck the predecessor.
do $patch$
declare
 body text:=pg_get_functiondef('sellertray_private.reconcile_paid_branch_internal(uuid,uuid)'::regprocedure);
 pos integer:=strpos(body,' first_at:=coalesce(term.activated_at,checked_at);');
 locks integer:=strpos(body,' cmd:=md5(');
 boundary integer:=strpos(body,' -- Reserve the whole anniversary');
 effective text:='    checked_at,period_end,full_end,cmd,';
begin
 if pos=0 or locks<=pos or boundary<=locks or strpos(body,effective)=0 then
   raise exception 'Unexpected Branch reconciliation authority';
 end if;
 body:=left(body,pos-1)||substr(body,locks,boundary-locks)||$gate$
 first_at:=coalesce(term.activated_at,checked_at);
 if term.lifecycle_status='pending' and term.supersedes_branch_subscription_id is not null then
   declare
     prior public.sellertray_branch_subscriptions%rowtype;
     queued_at timestamptz;
   begin
     select s.* into strict prior from public.sellertray_branch_subscriptions s
      where s.id=term.supersedes_branch_subscription_id and s.tenant_id=p_tenant_id
        and s.branch_id=term.branch_id for share;
     select q.due_at into queued_at from sellertray_private.prepaid_branch_renewals q
      where q.successor_id=term.id and q.predecessor_id=prior.id;
     if queued_at is not null and (prior.lifecycle_status not in ('active','expired')
        or prior.entitlement_period_end is distinct from queued_at or target<>'active') then
       return summary||jsonb_build_object('outcome','renewal_review');
     end if;
     if prior.entitlement_period_end>checked_at and prior.lifecycle_status='active'
       and prior.entitlement_period_start<=checked_at and prior.provenance_kind='commercial_order'
       and prior.fully_settled_at is not null and target='active' and not term.setup_required
       and prior.plan_profile_version_id=term.plan_profile_version_id and prior.billing_cycle=term.billing_cycle then
       if exists(select from sellertray_private.prepaid_branch_renewals q
          join public.sellertray_branch_subscriptions other on other.id=q.successor_id
          where q.predecessor_id=prior.id and q.successor_id<>term.id and other.lifecycle_status<>'cancelled') then
         return summary||jsonb_build_object('outcome','renewal_review');
       end if;
       insert into sellertray_private.prepaid_branch_renewals
         (tenant_id,branch_id,predecessor_id,successor_id,obligation_id,due_at)
       values(p_tenant_id,term.branch_id,prior.id,term.id,p_obligation_id,prior.entitlement_period_end)
       on conflict(successor_id) do nothing;
       return summary||jsonb_build_object('outcome','renewal_pending','dueAt',prior.entitlement_period_end);
     end if;
     if queued_at is not null then
       if queued_at>checked_at then return summary||jsonb_build_object('outcome','renewal_review'); end if;
       first_at:=queued_at;
     end if;
   end;
 end if;
$gate$||substr(body,pos+length(' first_at:=coalesce(term.activated_at,checked_at);'),
 locks-pos-length(' first_at:=coalesce(term.activated_at,checked_at);'))||substr(body,boundary);
 execute replace(body,effective,'    case when term.lifecycle_status=''pending'' then first_at else checked_at end,period_end,full_end,cmd,');
end
$patch$;

-- Each due wake-up runs once. Subsequent repairs use the same audited
-- setup recovery command. Never trust the wake-up as settlement evidence.
create function sellertray_private.process_due_branch_renewals_internal(p_tenant_id uuid,p_limit integer default 50)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare
 item record;
 result jsonb;
 failure text;
 processed integer:=0;
 activated integer:=0;
begin
 if p_tenant_id is null or p_limit is null or p_limit not between 1 and 100 then
   raise exception 'Business and bounded batch size required' using errcode='22023';
 end if;
 for item in
   select q.* from sellertray_private.prepaid_branch_renewals q
   join public.sellertray_branch_subscriptions s on s.id=q.successor_id and s.tenant_id=q.tenant_id
    and s.branch_id=q.branch_id and s.installment_obligation_id=q.obligation_id
    and s.supersedes_branch_subscription_id=q.predecessor_id and s.lifecycle_status='pending'
   where q.tenant_id=p_tenant_id and q.due_at<=statement_timestamp()
     and not exists(select from sellertray_private.branch_settlement_receipts r
       where r.source_kind='renewal_due' and r.source_id=q.successor_id)
   order by q.due_at,q.successor_id limit p_limit for update of q skip locked
 loop
   result:=null;
   failure:=null;
   begin
     result:=sellertray_private.reconcile_paid_branch_internal(item.tenant_id,item.obligation_id);
   exception when serialization_failure or deadlock_detected then raise;
   when others then failure:=sqlstate;
   end;
   insert into sellertray_private.branch_settlement_receipts
    (source_kind,source_id,tenant_id,obligation_id,outcome,failure_code)
   values('renewal_due',item.successor_id,item.tenant_id,item.obligation_id,coalesce(result->>'outcome','review_required'),failure);
   processed:=processed+1;
   if result->>'outcome'='transitioned' then activated:=activated+1; end if;
 end loop;
 return jsonb_build_object('processed',processed,'activated',activated,'runtimeCutoverActive',false);
end;
$fn$;
revoke all on function sellertray_private.process_due_branch_renewals_internal(uuid,integer)
 from public,anon,authenticated,service_role;
commit;
