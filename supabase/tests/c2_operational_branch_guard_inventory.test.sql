begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(3);

-- Inspect the final migrated catalog, including overloaded functions and
-- later replacements. A new direct consumer of a current-only predicate
-- needs a reviewed candidate gate or an explicit compatibility rationale.
create temp view operational_consumers as
 select p.oid::regprocedure::text signature,p.proname,p.prosrc
 from pg_proc p join pg_namespace n on p.pronamespace=n.oid
 where n.nspname='public' and p.prokind='f'
   and p.prosrc ~ 'sellertray_current_branch_(commercial|operational)_access_internal\s*\(';

select extensions.is_empty($audit$
 select signature from operational_consumers
 where prosrc !~ 'sellertray_private[.](check_sale_operation|check_stock_branch|check_stock_cancellation|order_branch_allowed|finance_branch_cutoff|management_candidate_enforced)\s*\('
 and proname not in (
   -- Shared compatibility primitive and comparison must remain independent.
   'sellertray_current_branch_operational_access_internal',
   'sellertray_branch_runtime_cutover_candidate_internal',
   -- Existing unpaid draft cancellation and handling a customer request
   -- do not create a new sale. Keep historical disposition available.
   'void_sellertray_pos_draft','resolve_sellertray_customer_order_change',
   -- Bank initiation delegates to the guarded canonical payment command.
   'initiate_sellertray_pos_bank_transfer')
$audit$,'Every direct current-access consumer has a reviewed Branch policy');
select extensions.ok(
 strpos(pg_get_functiondef('public.initiate_sellertray_pos_bank_transfer(uuid,uuid,uuid,uuid)'::regprocedure),
   'public.create_sellertray_order_payment_for_method(')>0 and
 strpos(pg_get_functiondef('public.create_sellertray_order_payment_for_method(uuid,uuid,uuid,text,text,text,timestamptz)'::regprocedure),
   'sellertray_private.finance_branch_cutoff(')>0,
 'Bank initiation must still reach the shared candidate guard');
select extensions.ok(not sellertray_private.management_candidate_enforced()
 and not has_function_privilege('anon','sellertray_private.order_branch_allowed(uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','sellertray_private.order_branch_allowed(uuid,uuid)','EXECUTE')
 and not has_function_privilege('service_role','sellertray_private.order_branch_allowed(uuid,uuid)','EXECUTE'),
 'Candidate remains disabled and the new predicate is internal');
select * from extensions.finish();
rollback;
