import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';

const mobileRoot = process.cwd();
const repoRoot = resolve(mobileRoot, '../..');
const failures = [];

function read(path) {
  return readFileSync(path, 'utf8');
}

function requireValue(condition, message) {
  if (!condition) failures.push(message);
}

const migration = read(join(repoRoot, 'supabase/migrations/20261023124500_merchant_onboarding_read_model.sql'));
const handoffMigration = read(join(repoRoot, 'supabase/migrations/20261029204500_mobile_merchant_web_onboarding_handoff.sql'));
const handoffFunction = read(join(repoRoot, 'supabase/functions/merchant-web-handoff/index.ts'));
const oa4 = read(join(repoRoot, 'supabase/migrations/20261024174609_oa4_setup_readiness_activation.sql'));
const sell = read(join(mobileRoot, 'src/redesign/SellWorkspace.tsx'));
const offline = read(join(mobileRoot, 'src/data/offlineSalesRepository.ts'));
requireValue(oa4.includes("'governed_runtime'") && oa4.includes('assert_sellertray_setup_completion_evidence') && oa4.includes('sellertray_business_is_preparing') && sell.includes('confirmOperationalAccess') && offline.includes('assertCachedOperationalAccess'), 'OA4 must enforce one server runtime authority and fail closed for uncached offline selling while permitting bounded preparation');
const repository = read(join(mobileRoot, 'src/data/onboardingRepository.ts'));
const handoffClient = read(join(mobileRoot, 'src/data/merchantWebHandoff.ts'));
const businessesHook = read(join(mobileRoot, 'src/hooks/useBusinesses.ts'));
const hook = read(join(mobileRoot, 'src/hooks/useOnboardingState.ts'));
const businessSetup = read(join(mobileRoot, 'src/components/CreateBusinessView.tsx'));
const card = read(join(mobileRoot, 'src/redesign/OnboardingPreparationCard.tsx'));
const home = read(join(mobileRoot, 'src/redesign/HomeDashboard.tsx'));

requireValue(
  migration.includes('get_sellertray_onboarding_state_core') &&
    migration.includes('get_sellertray_onboarding_state_admin') &&
    migration.includes("'informational_only_until_oa4'"),
  'OA1 must keep one shared server onboarding projection with merchant/Admin wrappers and an explicit non-blocking phase marker',
);
requireValue(
  migration.includes("grant execute on function public.get_sellertray_onboarding_state(uuid)\n  to authenticated") &&
    migration.includes('revoke all on function public.get_sellertray_onboarding_state_core(uuid)\n  from public,anon,authenticated') &&
    migration.includes("if v_role is null or v_role not in ('owner','manager')") &&
    migration.includes("if v_role is null or v_role not in ('admin','support')"),
  'Onboarding wrappers must reject missing identities explicitly and clients must not execute the internal core directly',
);
requireValue(
  migration.includes("'approvedAdjustmentAmount',v_approved_adjustment_amount") &&
    migration.includes("'directPaymentAmount',0") &&
    migration.includes("v_approved_adjustment_amount numeric(18,2) := 0"),
  'OA1 must not manufacture discount/direct-payment facts before OA2 authority is implemented',
);
requireValue(
  repository.includes("supabase.rpc('get_sellertray_onboarding_state'") &&
    !repository.includes('get_sellertray_onboarding_state_core') &&
    !repository.includes('get_sellertray_onboarding_state_admin'),
  'Mobile must consume only the merchant-facing onboarding read wrapper',
);
requireValue(
  businessesHook.includes('orderdesk.activeBusinessRoleHint') &&
    businessesHook.includes('nextActiveBusiness.role') &&
    hook.includes('orderdesk.activeBusinessRoleHint') &&
    hook.includes("role === 'owner' || role === 'manager'") &&
    hook.includes('isPermissionDenied'),
  'Mobile onboarding commercial detail must suppress staff reads locally while retaining the server Owner/Manager authority check',
);
requireValue(
  hook.includes("AppState.addEventListener('change'") &&
    hook.includes("nextState === 'active'") &&
    hook.includes('void refresh()'),
  'Mobile onboarding status must refresh when the app returns to the foreground so external Merchant Web progress is reflected',
);
requireValue(
  businessSetup.includes('What happens next') &&
    businessSetup.includes('title="Agreements"') &&
    businessSetup.includes('title="Billing"') &&
    businessSetup.includes('title="Setup & Activation"') &&
    !businessSetup.includes('title="Business profile"') &&
    !businessSetup.includes('Catalogue & payments') &&
    !businessSetup.includes('WhatsApp connection') &&
    !businessSetup.includes('Step 1 of 3') &&
    !businessSetup.includes('33%'),
  'Business creation must remain a prerequisite and preview Agreements -> Billing -> Setup & Activation without the retired catalogue/WhatsApp onboarding workflow',
);
requireValue(
  card.includes('Preparation') &&
    card.includes('Current selling access remains available') &&
    card.includes('Continue this step in Merchant Web') &&
    card.includes('Continue in Merchant Web') &&
    card.includes('Linking.openURL'),
  'The Mobile onboarding surface must explain preparation mode and provide a usable Merchant Web continuation for server-owned commercial steps',
);
requireValue(
  handoffClient.includes("supabase.functions.invoke('merchant-web-handoff'") &&
    !handoffClient.includes('sellertray-merchant.vercel.app') &&
    handoffClient.includes('merchantWebOriginForBackend(process.env.EXPO_PUBLIC_SUPABASE_URL)') &&
    handoffClient.includes('url.origin === merchantWebOrigin') &&
    handoffClient.includes('^#st_handoff=[A-Za-z0-9_-]{40,128},
  'Mobile Merchant Web continuation must use the governed handoff service and fail closed to the canonical Merchant Web origin for the configured backend',
);
requireValue(
  handoffMigration.includes('sellertray_merchant_web_handoffs') &&
    handoffMigration.includes("'review_master_agreement' then 'agreements'") &&
    handoffMigration.includes("'pay_outstanding' then 'sellertray_billing'") &&
    handoffMigration.includes("'review_setup_appointments' then 'setup'") &&
    handoffMigration.includes("'surface','merchant_web'") &&
    handoffFunction.includes('token_hash: tokenHash') &&
    !handoffFunction.includes('access_token='),
  'Merchant Web continuation must remain Business-bound, server-routed and one-time without placing SellerTray session tokens in the URL',
);
requireValue(
  home.includes('<OnboardingPreparationCard') &&
    home.includes('onPress={onNewSale}') &&
    !home.includes('onboarding.state.activation.operationallyActive && onNewSale'),
  'OA1 Mobile must show onboarding preparation without turning onboarding into a Sell gate',
);

if (failures.length > 0) {
  console.error('SellerTray onboarding preflight failed:');
  for (const failure of failures) console.error('- ' + failure);
  process.exit(1);
}

console.log('SellerTray onboarding preflight passed.');
),
  'Mobile Merchant Web continuation must use the governed handoff service and fail closed to the canonical Merchant Web production origin',
);
requireValue(
  handoffMigration.includes('sellertray_merchant_web_handoffs') &&
    handoffMigration.includes("'review_master_agreement' then 'agreements'") &&
    handoffMigration.includes("'pay_outstanding' then 'sellertray_billing'") &&
    handoffMigration.includes("'review_setup_appointments' then 'setup'") &&
    handoffMigration.includes("'surface','merchant_web'") &&
    handoffFunction.includes('token_hash: tokenHash') &&
    !handoffFunction.includes('access_token='),
  'Merchant Web continuation must remain Business-bound, server-routed and one-time without placing SellerTray session tokens in the URL',
);
requireValue(
  home.includes('<OnboardingPreparationCard') &&
    home.includes('onPress={onNewSale}') &&
    !home.includes('onboarding.state.activation.operationallyActive && onNewSale'),
  'OA1 Mobile must show onboarding preparation without turning onboarding into a Sell gate',
);

if (failures.length > 0) {
  console.error('SellerTray onboarding preflight failed:');
  for (const failure of failures) console.error('- ' + failure);
  process.exit(1);
}

console.log('SellerTray onboarding preflight passed.');
