begin;

-- Owner-only entry point for a future scheduled job. No schedule, service
-- grant, caller clock or change to the effective entitlement resolver.
create index sellertray_due_complimentary_terms_idx
 on public.sellertray_branch_subscriptions(entitlement_period_end,id) include (tenant_id)
 where provenance_kind='complimentary' and lifecycle_status='active';

create function sellertray_private.dispatch_due_complimentary_expiry(p_limit integer default 50)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare
 batch record;
 outcome jsonb;
 expired integer:=0;
 skipped integer:=0;
 businesses integer:=0;
begin
 if p_limit is null or p_limit not between 1 and 100 then
   raise exception 'Expiry batch size must be between 1 and 100' using errcode='22023';
 end if;
 -- Limit terms before grouping so the job budget is global. The existing
 -- worker rechecks ownership, status and deadline under its normal locks.
 for batch in
   select due.tenant_id,count(*)::integer as quota
   from (
     select s.tenant_id from public.sellertray_branch_subscriptions s
     where s.provenance_kind='complimentary' and s.lifecycle_status='active'
       and s.entitlement_period_end<=now()
     order by s.entitlement_period_end,s.id limit p_limit
   ) due group by due.tenant_id order by due.tenant_id
 loop
   outcome:=sellertray_private.expire_due_sellertray_complimentary_internal(batch.tenant_id,batch.quota);
   expired:=expired+(outcome->>'expiredCount')::integer;
   skipped:=skipped+(outcome->>'skippedCount')::integer;
   businesses:=businesses+1;
 end loop;
 return jsonb_build_object('businessCount',businesses,'expiredCount',expired,'skippedCount',skipped);
end;
$fn$;
revoke all on function sellertray_private.dispatch_due_complimentary_expiry(integer)
 from public,anon,authenticated,service_role;

commit;
