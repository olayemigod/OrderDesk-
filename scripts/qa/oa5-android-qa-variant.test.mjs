import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const require = createRequire(import.meta.url);
const dynamicConfig = require('../../apps/mobile/app.config.js');
const reusedTestProjectApproved = dynamicConfig.reusedTestProjectApproved;
const reuseUrl = 'https://iukgsukdoowvnhlfmpml.supabase.co';
const approvedReuse = {
  schema_version: 1, state:'verified',
  approved_staging_project_ref:'iukgsukdoowvnhlfmpml',
  reviewed_source_sha:'a'.repeat(40),
  approved_at:'04/11/2026',
  clean_migration_replay_verified:true,
  historical_agreement_evidence_archived:true,
  restore_path_verified:true,
  vercel_preview_dependencies_reconciled:true,
  qa_preview_access_protection_preflight_verified:true,
  test_only_auth_and_provider_config_verified:true,
  qa_edge_functions_deployed_and_verified:true,
  qa_android_build_authorized:true,
};
const approvedSynthetic = {...approvedReuse, approved_staging_project_ref:'s'.repeat(20)};
const original = require('../../apps/mobile/app.json').expo;
const eas = require('../../apps/mobile/eas.json');
const testUrl = 'https://' + 's'.repeat(20) + '.supabase.co';
const testKey = 'sb_publishable_' + 's'.repeat(24);
const dir = mkdtempSync(join(tmpdir(), 'sellertray-qa-config-'));
const firebasePath = join(dir, 'google-services.qa.json');
writeFileSync(firebasePath, JSON.stringify({
  project_info: { project_id: 'sellertray-test', project_number: '362913608913' },
  client: [
    { client_info: {
      mobilesdk_app_id: '1:362913608913:android:622042be355ff1a94b41f0',
      android_client_info: { package_name: 'ng.processedge.sellertray.qa' },
    } },
  ]
}));
process.on('exit', () => rmSync(dir, { recursive:true, force:true }));
const validEnv = () => ({
  SELLERTRAY_APP_VARIANT:'qa-staging',
  EXPO_PUBLIC_SUPABASE_URL:testUrl,
  EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY:testKey,
  SELLERTRAY_QA_GOOGLE_SERVICES_FILE:firebasePath,
});

test('default and production builds preserve original app identity without an opt-in flag', () => {
  assert.deepEqual(dynamicConfig({config:original}, {}), original);
  assert.equal(original.android.package, 'ng.processedge.sellertray');
  assert.equal(original.name, 'SellerTray');
  assert.equal(eas.build.production.env.EXPO_PUBLIC_SUPABASE_URL,
    'https://eujxswjspolugrzlsjnn.supabase.co');
});

test('staging profile exists but has no production API URL or key fallback', () => {
  assert.equal(eas.build['qa-staging'].env.SELLERTRAY_APP_VARIANT, 'qa-staging');
  assert.equal(eas.build['qa-staging'].env.EXPO_PUBLIC_SUPABASE_URL, undefined);
  assert.equal(eas.build['qa-staging'].env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY, undefined);
});

test('QA Android app installs alongside production with distinct app name, scheme and Firebase', () => {
  const qa = dynamicConfig({config:original}, validEnv(), approvedSynthetic);
  assert.equal(qa.android.package, 'ng.processedge.sellertray.qa');
  assert.notEqual(qa.android.package, original.android.package);
  assert.equal(qa.name, 'SellerTray QA');
  assert.equal(qa.slug, original.slug);
  assert.equal(qa.extra.eas.projectId, original.extra.eas.projectId);
  assert.equal(qa.ios.bundleIdentifier, qa.android.package);
  assert.deepEqual(qa.scheme, ['sellertray-qa']);
  assert.deepEqual(qa.android.intentFilters, []);
  assert.equal(qa.android.googleServicesFile, firebasePath);
  assert.equal(original.android.package,'ng.processedge.sellertray');
  assert.equal(original.android.googleServicesFile,'./google-services.json');
});

test('fail closed on an unsupported variant rather than silently produce production app', () => {
  assert.throws(() => dynamicConfig({config:original}, {SELLERTRAY_APP_VARIANT:'qa'}), /Unsupported/);
});

test('QA cannot run against production or the unrebuilt Agreement Package Test project', () => {
  for (const endpoint of [
    'https://eujxswjspolugrzlsjnn.supabase.co',
    'https://iukgsukdoowvnhlfmpml.supabase.co',
    'http://'+'s'.repeat(20)+'.supabase.co',
    'https://app.sellertray.com',
  ]) {
    assert.throws(() => dynamicConfig({config:original}, {...validEnv(),EXPO_PUBLIC_SUPABASE_URL:endpoint}), /attested, non-production/);
  }
});

test('QA requires protected independent publishable key', () => {
  assert.throws(() => dynamicConfig({config:original}, {...validEnv(),EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY:eas.build.production.env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY}, approvedSynthetic), /separate staging publishable key/);
  assert.throws(() => dynamicConfig({config:original}, {...validEnv(),EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY:''}, approvedSynthetic), /separate staging publishable key/);
});

test('QA fails without its dedicated Firebase configuration', () => {
  assert.throws(() => dynamicConfig({config:original}, {...validEnv(),SELLERTRAY_QA_GOOGLE_SERVICES_FILE:''}, approvedSynthetic), /separate protected Firebase/);
  assert.throws(() => dynamicConfig({config:original}, {...validEnv(),SELLERTRAY_QA_GOOGLE_SERVICES_FILE:'./google-services.json'}, approvedSynthetic), /separate protected Firebase/);
  assert.throws(() => dynamicConfig({config:original}, {...validEnv(),SELLERTRAY_QA_GOOGLE_SERVICES_FILE:'/nonexistent/test-only.json'}, approvedSynthetic), /Firebase file is missing/);
});

test('QA rejects a Firebase configuration registered to a production Android package', () => {
  const bad = join(dir, 'production-firebase-placeholder.json');
  writeFileSync(bad, JSON.stringify({
    project_info: {project_id:'sellertray-test',project_number:'362913608913'},
    client:[{client_info:{android_client_info:{package_name:'ng.processedge.sellertray'}}}],
  }));
  assert.throws(() => dynamicConfig({config:original}, {...validEnv(),SELLERTRAY_QA_GOOGLE_SERVICES_FILE:bad}, approvedSynthetic), /Firebase package identity/);
});

test('QA rejects wrong Firebase project, sender, or Android App ID even with matching QA package', () => {
  const valid = JSON.parse(readFileSync(firebasePath, 'utf8'));
  const scenarios = [
    { name:'production-project', modify: (f) => { f.project_info.project_id = 'sellertray-d4b18'; }, error:/Firebase project identity/ },
    { name:'wrong-project-number', modify: (f) => { f.project_info.project_number = '999999999999'; }, error:/Firebase project identity/ },
    { name:'wrong-app-id', modify: (f) => { f.client[0].client_info.mobilesdk_app_id = '1:362913608913:android:wrong'; }, error:/Firebase App ID/ },
    { name:'missing-project', modify: (f) => { delete f.project_info; }, error:/Firebase project identity/ },
  ];
  for (const scenario of scenarios) {
    const file = join(dir, scenario.name+'.json');
    const altered = structuredClone(valid);
    scenario.modify(altered);
    writeFileSync(file, JSON.stringify(altered));
    assert.throws(() => dynamicConfig({config:original}, {
      ...validEnv(), SELLERTRAY_QA_GOOGLE_SERVICES_FILE:file,
    }, approvedSynthetic), scenario.error, scenario.name);
  }
});

test('QA fails when production source application ID drifts instead of modifying another package', () => {
  assert.throws(() => dynamicConfig({config:{...original,android:{...original.android,package:'com.example.other'}}},validEnv()), /base app identity/);
});

test('historical Agreement Test project is reusable only after independent hosted attestation', () => {
  assert.equal(reusedTestProjectApproved(null,reuseUrl),false);
  assert.equal(reusedTestProjectApproved({...approvedReuse,state:'blocked'},reuseUrl),false);
  assert.equal(reusedTestProjectApproved({...approvedReuse,restore_path_verified:false},reuseUrl),false);
  assert.equal(reusedTestProjectApproved({...approvedReuse,reviewed_source_sha:null},reuseUrl),false);
  assert.equal(reusedTestProjectApproved({...approvedReuse,approved_at:'not-a-date'},reuseUrl),false);
  assert.equal(reusedTestProjectApproved({...approvedReuse,approved_staging_project_ref:'eujxswjspolugrzlsjnn'},reuseUrl),false);
  assert.equal(reusedTestProjectApproved(approvedReuse,'https://eujxswjspolugrzlsjnn.supabase.co'),false);
  assert.equal(reusedTestProjectApproved(approvedReuse,reuseUrl),true);
});

test('verified web staging does not authorize a QA Android build', () => {
  const attestation = require('../../docs/qa/oa5-staging-backend-attestation.json');
  assert.equal(reusedTestProjectApproved(attestation,reuseUrl),true);
  assert.equal(attestation.qa_android_build_authorized,false);
  assert.throws(() => dynamicConfig({config:original},{...validEnv(),EXPO_PUBLIC_SUPABASE_URL:reuseUrl}),/attested/);
  const missing={...approvedReuse}; delete missing.qa_android_build_authorized;
  assert.throws(() => dynamicConfig({config:original},{...validEnv(),EXPO_PUBLIC_SUPABASE_URL:reuseUrl},missing),/attested/);
});

test('unapproved arbitrary QA backend fails closed despite independent Firebase and publishable key', () => {
  assert.throws(() => dynamicConfig({config:original}, validEnv()),/attested, non-production/);
  assert.throws(() => dynamicConfig({config:original}, validEnv(), approvedReuse),/attested, non-production/);
  assert.throws(() => dynamicConfig({config:original}, {
    ...validEnv(), SELLERTRAY_OA5_STAGING_ATTESTED:'true',
  }),/attested, non-production/);
});

test('the same reused Test project is build-eligible only with matching reviewed evidence', () => {
  const accepted = dynamicConfig({config:original},
    {...validEnv(), EXPO_PUBLIC_SUPABASE_URL:reuseUrl}, approvedReuse);
  assert.equal(accepted.android.package, 'ng.processedge.sellertray.qa');
  assert.equal(accepted.name, 'SellerTray QA');
});

test('Test QA native backend identity cannot be approved before web Preview access preflight', () => {
  const denied={...approvedReuse,qa_preview_access_protection_preflight_verified:false};
  assert.equal(reusedTestProjectApproved(denied,'https://iukgsukdoowvnhlfmpml.supabase.co'),false);
});
