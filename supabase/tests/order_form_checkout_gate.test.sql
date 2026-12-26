begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(10);

-- The original checkout implementation queried agreement tables inline.
-- The C2 candidate delegates to a shared service-only readiness bridge.
-- Retain all original invariants, checking the actual called implementation.
create temp view checkout_gate_source as
select lower(pg_get_functiondef('public.reserve_sellertray_installment_checkout(uuid,uuid,uuid,uuid,text)'::regprocedure)) reservation,
 lower(pg_get_functiondef('public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)'::regprocedure)) bridge,
 lower(pg_get_functiondef('sellertray_private.get_agreement_subject_readiness_internal(uuid,uuid,uuid)'::regprocedure)) readiness;

select extensions.ok(
 to_regprocedure('public.reserve_sellertray_installment_checkout(uuid,uuid,uuid,uuid,text)') is not null,
 'installment checkout reservation authority exists');
select extensions.ok(
 position('public.get_sellertray_agreement_subject_readiness_service' in reservation)>0
 and position('sellertray_private.get_agreement_subject_readiness_internal' in bridge)>0
 and position('sellertray_commercial_order_forms' in readiness)>0
 and position('f.installment_obligation_id is not distinct from v_subject' in readiness)>0,
 'checkout resolves the exact purchase Order Form through the shared authority')
from checkout_gate_source;
select extensions.ok(
 position('sellertray_order_form_confirmations' in readiness)>0
 and position('c.order_form_id=v_form.id' in readiness)>0
 and position('v_state:=''confirmed''' in readiness)>0
 and position('not in (''confirmed'',''legacy'')' in reservation)>0,
 'checkout requires the exact current Order Form confirmation for governed purchases')
from checkout_gate_source;
select extensions.ok(
 position('sellertray_agreement_package_processing' in readiness)>0
 and position('v_state:=''preparing''' in readiness)>0
 and position('sellertray is preparing the order form for this purchase' in reservation)>0,
 'checkout fails closed while Order Form orchestration is in progress')
from checkout_gate_source;
select extensions.ok(
 position('v_kind is distinct from ''branch_commercial_v2''' in readiness)>0
 and position('v_processing_status is null' in readiness)>0
 and position('f.installment_obligation_id is null' in readiness)>0,
 'nullable pre-C2 orders retain historical whole-order compatibility only without an exact processing subject')
from checkout_gate_source;
select extensions.ok(
 position('review and confirm this sellertray order form before payment' in reservation)>0,
 'unconfirmed governed purchase has a merchant-facing payment block')
from checkout_gate_source;
select extensions.ok(
 position('command_id=p_command_id' in replace(reservation,' ',''))>0
 and position('public.get_sellertray_agreement_subject_readiness_service' in reservation)>0
 and position('command_id=p_command_id' in replace(reservation,' ','')) <
 position('public.get_sellertray_agreement_subject_readiness_service' in replace(reservation,' ','')),
 'exact checkout command replay is evaluated before the new Order Form gate')
from checkout_gate_source;
select extensions.ok(
 position('s.status in (''preparing'',''initialized'',''paid'')' in reservation)>0
 and position('s.status in (''preparing'',''initialized'',''paid'')' in reservation) <
 position('public.get_sellertray_agreement_subject_readiness_service' in reservation),
 'existing active checkout sessions remain reusable before the new Order Form gate')
from checkout_gate_source;
select extensions.ok(
 position('when v_kind=''branch_commercial_v2'' then null else p_obligation_id' in readiness)>0
 and position('elsif v_kind=''branch_commercial_v2'' or v_processing_status is not null' in readiness)>0
 and position('if v_order.order_kind=''branch_commercial_v2'' then' in reservation)>0
 and position('sellertray order form must be issued and confirmed before branch subscription payment' in reservation)>0,
 'new Branch purchases require a confirmed whole-order Form; no legacy fallback')
from checkout_gate_source;
select extensions.ok(
 has_function_privilege('service_role','public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.get_sellertray_agreement_subject_readiness_service(uuid,uuid,uuid)','EXECUTE')
 and not has_schema_privilege('service_role','sellertray_private','USAGE'),
 'checkout readiness bridge preserves private schema and browser isolation');

select * from extensions.finish();
rollback;
