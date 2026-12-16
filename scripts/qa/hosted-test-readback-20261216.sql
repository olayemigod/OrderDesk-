-- Test iukgsukdoowvnhlfmpml only. Compare both hashes and 5294 objects against docs/qa/hosted-test-method-b-20261216.md.
BEGIN READ ONLY;
SET LOCAL statement_timeout='12s';
WITH RECURSIVE app AS (
 SELECT oid FROM pg_namespace WHERE nspname IN ('public','sellertray_private')
), roots(classid,objid) AS (
 SELECT 'pg_class'::regclass::oid,oid FROM pg_class WHERE relnamespace IN (SELECT oid FROM app) AND relkind IN ('r','p')
 UNION SELECT 'pg_proc'::regclass::oid,oid FROM pg_proc WHERE pronamespace IN (SELECT oid FROM app)
), closure(classid,objid) AS (
 SELECT classid,objid FROM roots
 UNION
 SELECT d.classid,d.objid FROM pg_depend d JOIN closure c ON d.refclassid=c.classid AND d.refobjid=c.objid
), described AS (
 SELECT c.*,i.type,i.schema,i.identity,
 CASE
 WHEN i.schema IN ('public','sellertray_private') THEN 'application'
 WHEN i.schema='pg_toast' AND i.type IN ('index','toast table') THEN 'toast'
 WHEN c.classid='pg_attrdef'::regclass AND EXISTS(
 SELECT 1 FROM pg_attrdef a JOIN pg_class r ON r.oid=a.adrelid WHERE a.oid=c.objid AND r.relnamespace IN (SELECT oid FROM app)) THEN 'application_default'
 WHEN c.classid='pg_policy'::regclass AND EXISTS(
 SELECT 1 FROM pg_policy p JOIN pg_class r ON r.oid=p.polrelid WHERE p.oid=c.objid AND r.relnamespace IN (SELECT oid FROM app)) THEN 'application_policy'
 WHEN c.classid='pg_trigger'::regclass AND EXISTS(
 SELECT 1 FROM pg_trigger t JOIN pg_class r ON r.oid=t.tgrelid WHERE t.oid=c.objid AND r.relnamespace IN (SELECT oid FROM app)) THEN 'application_trigger'
 WHEN c.classid='pg_trigger'::regclass AND EXISTS(
 SELECT 1 FROM pg_trigger t JOIN pg_constraint k ON k.oid=t.tgconstraint JOIN pg_class ch ON ch.oid=k.conrelid JOIN pg_class pr ON pr.oid=t.tgrelid JOIN pg_namespace n ON n.oid=pr.relnamespace
 WHERE t.oid=c.objid AND t.tgisinternal AND k.contype='f' AND ch.relnamespace IN(SELECT oid FROM app) AND n.nspname='auth') THEN 'auth_fk_internal_trigger'
 WHEN c.classid='pg_policy'::regclass AND EXISTS(
 SELECT 1 FROM pg_policy p JOIN pg_class r ON r.oid=p.polrelid JOIN pg_namespace n ON n.oid=r.relnamespace
 WHERE p.oid=c.objid AND n.nspname='storage' AND r.relname='objects' AND p.polname IN ('SellerTray catalogue image upload','SellerTray catalogue image update','SellerTray catalogue image delete')) THEN 'reviewed_storage_policy'
 WHEN c.classid='pg_publication_rel'::regclass AND EXISTS(
 SELECT 1 FROM pg_publication_rel pr JOIN pg_publication p ON p.oid=pr.prpubid JOIN pg_class r ON r.oid=pr.prrelid
 WHERE pr.oid=c.objid AND p.pubname='supabase_realtime' AND r.relnamespace IN(SELECT oid FROM app)) THEN 'reviewed_realtime_member'
 ELSE 'unclassified' END category
 FROM closure c CROSS JOIN LATERAL pg_identify_object(c.classid,c.objid,0) i
), oa5_closure as (select * from described) select count(*) n, count(*) filter(where category='unclassified') unknown,(SELECT encode(sha256(convert_to(jsonb_agg(jsonb_build_array(classid,objid,type,schema,identity,category) ORDER BY classid,objid)::text,'UTF8')),'hex') FROM oa5_closure) as digest,(SELECT encode(sha256(convert_to(jsonb_agg(to_jsonb(m) ORDER BY version)::text,'UTF8')),'hex')      FROM supabase_migrations.schema_migrations m) as ledger,not ((SELECT count(*) FROM cron.job)<>4
 OR EXISTS(SELECT 1 FROM (VALUES
   (1::bigint,'sellertray-prepare-usage-settlements','15 1 * * *','19adca9347f95ae6df6caaf31f45b2c7a2a102375aaa44227456ddea992ebaac'),
   (2::bigint,'sellertray-whatsapp-notification-retry','* * * * *','5271a0ecf65418ef0943a49e187a79c7c66733f2418e5c4c067342f5073fc3be'),
   (3::bigint,'sellertray-merchant-push-retry','* * * * *','9415cef3fdd4acc626406791c201d275fb49fe3ac89d0f4dbee3218fb49aeb37'),
   (4::bigint,'sellertray-agreement-package-retry','* * * * *','280ed1badf510aceee14117efad11d008fa0b4eaf589d9721650970077c5bc36')
 ) AS expected(id,name,schedule,digest)
 WHERE NOT EXISTS(SELECT 1 FROM cron.job j WHERE j.jobid=expected.id
  AND j.jobname=expected.name AND j.schedule=expected.schedule AND j.username='postgres'
  AND encode(sha256(convert_to(j.command,'UTF8')),'hex')=expected.digest))
 OR EXISTS(SELECT 1 FROM cron.job WHERE active)
 OR EXISTS(SELECT 1 FROM cron.job_run_details WHERE end_time IS NULL)
 OR EXISTS(SELECT 1 FROM net.http_request_queue)
 OR EXISTS(SELECT 1 FROM sellertray_private.runtime_config)) scheduler_safe,not (EXISTS(SELECT 1 FROM oa5_closure x JOIN pg_depend d ON d.classid=x.classid AND d.objid=x.objid WHERE d.deptype='e')  OR EXISTS(SELECT 1 FROM oa5_closure x JOIN pg_depend d ON d.classid=x.classid AND d.objid=x.objid WHERE d.deptype='i' AND NOT EXISTS(SELECT 1 FROM oa5_closure c WHERE c.classid=d.refclassid AND c.objid=d.refobjid))) dependency_safe from oa5_closure;
ROLLBACK;
