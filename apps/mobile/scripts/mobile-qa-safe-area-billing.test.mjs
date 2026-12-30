import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { parseCommercialBillingResponse, canViewCommercialBilling } from '../src/domain/commercialBillingPresentation.ts';

const tenantId = 'test-tenant';
const baseOrder = {
  commercialOrderId: 'order1',
  orderReference: 'QA-ORDER-1',
  currency: 'NGN',
  orderKind: null,
  purchaseRecovery: { purchaseDisposition: 'open', collectibleOutstandingAmount: 4500 },
  billingState: { entitlementState: 'provisional', provisionalUntil: '2027-02-28T15:09:42Z' },
};
function payload(orders, role = 'owner', id = tenantId) { return { ok: true, center: { tenantId: id, actorRole: role, orders } }; }

test('legacy Test commercial contract exposes exact outstanding and explicit provisional dates', () => {
  assert.deepEqual(parseCommercialBillingResponse(payload([baseOrder]), tenantId, 'owner'), [{
    key: 'order1', orderReference: 'QA-ORDER-1', scopeLabel: 'Business purchase', currency: 'NGN',
    outstandingAmount: 4500, provisionalUntil: '2027-02-28T15:09:42Z',
  }]);
  const manager = parseCommercialBillingResponse(payload([baseOrder], 'manager'), tenantId, 'manager');
  assert.equal(manager[0].outstandingAmount, 4500);
});

test('partial balance alone does not infer provisional access and cancellation stays historical', () => {
  let open = { ...baseOrder, billingState: { entitlementState: 'pending_setup', provisionalUntil: '2027-02-28T15:09:42Z' } };
  assert.equal(parseCommercialBillingResponse(payload([open]), tenantId, 'owner')[0].provisionalUntil, null);
  assert.deepEqual(parseCommercialBillingResponse(payload([{ ...baseOrder, purchaseRecovery: { purchaseDisposition: 'cancelled', collectibleOutstandingAmount: 4500 } }]), tenantId, 'owner'), []);
  assert.deepEqual(parseCommercialBillingResponse(payload([{ ...baseOrder, purchaseRecovery: { purchaseDisposition: 'replaced', collectibleOutstandingAmount: 4500 } }]), tenantId, 'owner'), []);
});

test('native Branch billing remains separately attributable with no inferred operational period', () => {
  const branchOrder = { ...baseOrder, orderKind: 'branch_commercial_v2', branchObligations: [
    { installmentObligationId: 'branch-obligation-1', branchName: 'HQ', currency: 'NGN', outstandingAmount: 2000 },
    { installmentObligationId: 'branch-obligation-2', branchName: 'EAST', currency: 'NGN', outstandingAmount: 2500 },
  ] };
  const result = parseCommercialBillingResponse(payload([branchOrder]), tenantId, 'owner');
  assert.deepEqual(result.map(x => [x.scopeLabel, x.outstandingAmount, x.provisionalUntil]), [['HQ', 2000, null], ['EAST', 2500, null]]);
  assert.throws(() => parseCommercialBillingResponse(payload([{ ...branchOrder, branchObligations: branchOrder.branchObligations.map(x=>({...x, installmentObligationId: 'duplicate'})) }]), tenantId, 'owner'), /Duplicate/);
});

test('rejects forged tenant, role, invalid amounts and unverified response', () => {
  assert.equal(canViewCommercialBilling('staff'), false);
  assert.equal(canViewCommercialBilling('owner'), true);
  assert.throws(() => parseCommercialBillingResponse(payload([baseOrder]), tenantId, 'staff'), /restricted/);
  assert.throws(() => parseCommercialBillingResponse(payload([baseOrder], 'manager'), tenantId, 'owner'), /context/);
  assert.throws(() => parseCommercialBillingResponse(payload([baseOrder], 'owner', 'another-tenant'), tenantId, 'owner'), /context/);
  assert.throws(() => parseCommercialBillingResponse(payload([{ ...baseOrder, purchaseRecovery: { purchaseDisposition: 'open', collectibleOutstandingAmount: null } }]), tenantId, 'owner'), /amount/);
  assert.throws(() => parseCommercialBillingResponse(payload([{ ...baseOrder, billingState: { entitlementState: 'provisional', provisionalUntil: '' } }]), tenantId, 'owner'), /period/);
  assert.throws(() => parseCommercialBillingResponse({ ok: false }, tenantId, 'owner'), /response/);
});

test('app and native modal each use device safe area rather than Android fixed padding', () => {
  const read = (relative) => readFileSync(new URL(relative, import.meta.url), 'utf8');
  const app = read('../App.tsx');
  const shell = read('../src/redesign/MobileShell.tsx');
  const field = read('../src/components/SellerTraySelectField.tsx');
  assert.match(app, /<SafeAreaProvider initialMetrics=\{initialWindowMetrics\}>/);
  assert.match(shell, /import \{ SafeAreaView \} from 'react-native-safe-area-context'/);
  assert.match(shell, /<SafeAreaView edges=\{\["top", "right", "bottom", "left"\]\}/);
  assert.doesNotMatch(shell, /StatusBar\.currentHeight|Platform\.OS/);
  assert.match(field, /<Modal visible=\{open\}[^\n]*\n\s*<SafeAreaProvider>\s*<SafeAreaView edges=\{\["top", "right", "bottom", "left"\]\}/);
  assert.match(field, /options: \{ maxHeight: 280, flexShrink: 1, minHeight: 0 \}/);
  assert.match(field, /createButton/);
  const manifest = JSON.parse(read('../package.json'));
  const lockfile = JSON.parse(read('../package-lock.json'));
  assert.equal(manifest.dependencies['react-native-safe-area-context'], '5.11.1');
  assert.equal(lockfile.packages[''].dependencies['react-native-safe-area-context'], '5.11.1');
  assert.equal(lockfile.packages['node_modules/react-native-safe-area-context'].version, '5.11.1');
});

test('mobile billing calls only existing read-only center and preserves subscription authority', () => {
  const read = (relative) => readFileSync(new URL(relative, import.meta.url), 'utf8');
  const summary = read('../src/components/CommercialBillingSummary.tsx');
  assert.match(summary, /action: 'center', tenantId/);
  assert.match(summary, /if \(!allowed\) return;/);
  assert.match(summary, /currentRequest = false/);
  assert.doesNotMatch(summary, /checkout|select_payment_method|create_initial_purchase|request_recovery|Linking\.openURL|get_orderdesk_subscription_access/);
  const settings = read('../src/components/SettingsHub.tsx');
  assert.match(settings, /CommercialBillingSummary key=\{business\.id \+ ':' \+ business\.role\}/);
  assert.match(settings, /<SubscriptionStatusCard/);
});
