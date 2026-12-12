// Build a disposable SQL replay only. Never write to the checked-out ledger.
import { cpSync, copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';

const source = resolve('.c2-settlement');
const pin = '7f53df91e2419460d090faef84123372b0041b28';
assert.equal(execFileSync('git',['-C',source,'rev-parse','HEAD'],{encoding:'utf8'}).trim(),pin);
const dest = resolve(process.env.RUNNER_TEMP, 'c2-settlement-replay', 'supabase');
assert.ok(!existsSync(dest));
mkdirSync(dest,{recursive:true});
for (const part of ['config.toml','migrations','tests','seed.sql']) {
  if (existsSync('supabase/'+part)) cpSync('supabase/'+part,join(dest,part),{recursive:true});
}
const dir = join(dest,'migrations');
const incoming = join(source,'supabase/migrations');
const versions = '20261102170000 20261102170500 20261102170600 20261102171000 20261103173500 20261103203500 20261103203510 20261103203520 20261103203530 20261103203540 20261103203550 20261103203560 20261104053000 20261104060000 20261104061000 20261104062000 20261104063000 20261104064000 20261104065000 20261104066000 20261104067000'.split(' ');
const aliases = new Map([['20261104053000','20261104053001'],['20261104063000','20261104063001']]);
function file(root, version) {
  const matches = readdirSync(root).filter(x=>x.startsWith(version+'_') && x.endsWith('.sql'));
  assert.equal(matches.length,1,version);
  return join(root,matches[0]);
}
for (const version of versions) {
  const from = file(incoming,version);
  const alias = aliases.get(version) ?? version;
  assert.ok(!readdirSync(dir).some(x=>x.startsWith(alias+'_')),alias);
  copyFileSync(from,join(dir,alias+from.slice(from.lastIndexOf('/'+version)+15)));
}
// These four existing suites ran unmodified on the base candidate. Their
// scoped counterparts exercise the V2 policy context and checkout gates.
for (const name of [
  "c2_branch_addon_commercial_lines.test.sql",
  "c2_branch_order_form_legal_proof.test.sql",
  "c2_installment_policy_template_authority_convergence.test.sql",
  "master_agreement_authority.test.sql",
  "oa2_flexible_commercial_settlement.test.sql",
  "oa2_installment_checkout_convergence.test.sql",
  "order_form_checkout_gate.test.sql"
]) {
  copyFileSync(join(source,'supabase/tests',name),join(dest,'tests',name));
}
function extract(version,name) {
  const sql=readFileSync(file(incoming,version),'utf8');
  const start='create or replace function public.'+name+'(';
  assert.equal(sql.split(start).length,2);
  const end=sql.indexOf('$function$;',sql.indexOf(start));
  assert.ok(end>0);
  return sql.slice(sql.indexOf(start),end+11);
}
function replaceOnce(sql,anchor,change) {
  assert.equal(sql.split(anchor).length,2,anchor);
  return sql.replace(anchor,()=>change);
}
// November recovery replaces the signer and December recovery replaces
// checkout. Reconcile both final definitions after all base migrations.
const signer=extract('20261104053000','confirm_sellertray_agreement_package');
const checkout=extract('20261104065000','reserve_sellertray_installment_checkout');
const command='  perform pg_catalog.pg_advisory_xact_lock(';
const lock='  perform public.lock_sellertray_commercial_order(p_tenant_id,v_order.id);';
const mergedSigner=replaceOnce(signer,command,`  perform public.lock_sellertray_commercial_order(f.tenant_id,f.commercial_order_id)
  from public.sellertray_commercial_order_forms f
  where f.tenant_id=p_tenant_id and f.id=p_order_form_id;
  perform pg_advisory_xact_lock(`);
const mergedCheckout=replaceOnce(checkout,lock,lock+`
  if exists(select 1 from public.sellertray_commercial_purchase_cancellations c
    where c.tenant_id=p_tenant_id and c.commercial_order_id=v_order.id) then
    raise exception 'This SellerTray purchase has been cancelled or replaced and cannot be paid' using errcode='23514';
  end if;`);
writeFileSync(join(dir,'20991231000000_rehearsal_only.sql'),
  ['begin;',mergedSigner,mergedCheckout,
   readFileSync('supabase/audits/c2-settlement-order-kind-rehearsal.sql','utf8'),
   'commit;',''].join('\n'),{flag:'wx'});
console.log('Prepared isolated C2 replay with',versions.length,'pinned migrations');

// Exercise the actual native obligation inside the pinned rollback fixture.
const proof=join(dest,'tests','c2_branch_order_form_legal_proof.test.sql');
const finish='select * from extensions.finish();';
const suite=replaceOnce(readFileSync(proof,'utf8'),'extensions.plan(46)','extensions.plan(48)');
writeFileSync(proof,replaceOnce(suite,finish,`select extensions.throws_ok($sql$
  select public.reconcile_sellertray_installment_entitlement(
    tenant_id,(order_result->'subjects'->0->>'installmentObligationId')::uuid)
  from c2_legal_proof_fixture
$sql$,'23514','Branch settlement requires independent Branch entitlement reconciliation',
 'A native Branch obligation cannot reach legacy Business entitlement reconciliation');
select extensions.ok((select f.legacy_before is not distinct from (select to_jsonb(t) from public.tenant_subscriptions t
  where t.tenant_id=f.tenant_id) from c2_legal_proof_fixture f),
 'Denied Branch reconciliation preserves the Business subscription');
`+finish));

const setup=join(dest,'tests','oa4_setup_readiness_activation.test.sql');
writeFileSync(setup,replaceOnce(readFileSync(setup,'utf8'),finish,`
select extensions.ok((select public.sellertray_branch_requires_commercial_setup(
 tenant_id,branch_id,null) from sellertray_c1b_fixture),
 'A full discount without a confirmed payment does not establish paid setup history');
`+finish));
