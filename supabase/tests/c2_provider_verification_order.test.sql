begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(8);

create temp table proof as select gen_random_uuid() actor,repeat('b',64) fingerprint,
 gen_random_uuid()::text ref,gen_random_uuid() first_command,gen_random_uuid() second_command,
 gen_random_uuid() first_result,gen_random_uuid() second_result;
insert into auth.users(id,email,aud,role,created_at,updated_at)
select actor,actor::text||'@example.test','authenticated','authenticated',now(),now() from proof;
insert into public.sellertray_provider_charge_observations(event_fingerprint,provider_reference)
select fingerprint,ref from proof;
insert into public.sellertray_provider_verification_requests(command_id,event_fingerprint,actor_user_id,provider,provider_reference,started_at)
select first_command,fingerprint,actor,'paystack',ref,clock_timestamp()-interval '6 minutes' from proof;
insert into public.sellertray_provider_charge_verifications(id,command_id,event_fingerprint,actor_user_id,evidence)
select first_result,first_command,fingerprint,actor,'{"outcome":"exact_evidence_match"}' from proof;

select extensions.ok((select not public.is_sellertray_provider_verification_current_internal('paystack',ref,first_result,true)
 from proof),'A late result does not restart the five minute allocation window');
select extensions.ok((select public.is_sellertray_provider_verification_current_internal('paystack',ref,first_result,false)
 from proof),'The latest result remains usable for existing evidence checks');
insert into public.sellertray_provider_verification_requests(command_id,event_fingerprint,actor_user_id,provider,provider_reference)
select second_command,fingerprint,actor,'paystack',ref from proof;
select extensions.ok((select not public.is_sellertray_provider_verification_current_internal('paystack',ref,first_result,false)
 from proof),'Pending recheck invalidates earlier evidence before completion');
insert into public.sellertray_provider_charge_verifications(id,command_id,event_fingerprint,actor_user_id,evidence)
select second_result,second_command,fingerprint,actor,'{"outcome":"exact_evidence_match"}' from proof;
select extensions.ok((select public.is_sellertray_provider_verification_current_internal('paystack',ref,second_result,true)
 from proof),'Fresh result belongs to the latest request');
select extensions.ok((select not public.is_sellertray_provider_verification_current_internal('paystack',ref||'-other',second_result,true)
 from proof),'Verification cannot cross references');
select extensions.ok((select not public.is_sellertray_provider_verification_current_internal('paystack',ref,first_result,false)
 from proof),'Superseded result stays ineligible after completion');
select extensions.ok((select count(*)=2 from public.sellertray_provider_charge_verifications v join proof f on f.fingerprint=v.event_fingerprint),
 'Both verification records remain available for audit');
select extensions.ok((select bool_and(
 not has_function_privilege('authenticated',sig,'EXECUTE')
 and not has_function_privilege('anon',sig,'EXECUTE')
 and strpos(pg_get_functiondef(sig),'is_sellertray_provider_verification_current_internal')>0)
 from (values
 ('public.allocate_sellertray_verified_provider_charge_internal(uuid,uuid,text,uuid,uuid,text)'::regprocedure),
 ('public.reconcile_sellertray_allocated_provider_charge_internal(uuid,uuid,uuid,uuid)'::regprocedure),
 ('public.assert_sellertray_allocated_provider_evidence_current_internal(uuid,uuid)'::regprocedure)
 ) as checks(sig)),'Allocation, reconciliation and confirmation enforce current evidence outside public client roles');
select * from extensions.finish();
rollback;
