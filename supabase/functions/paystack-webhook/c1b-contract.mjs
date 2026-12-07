import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';

const source = readFileSync(new URL('./index.ts', import.meta.url), 'utf8');

const required = [
  'await processInstallmentProviderEvent({',
  'await applyInstallmentPaymentSuccess(resolution.tenantId, reference, data, resolution, fingerprint)',
  'providerPaidAt(data)',
  'Verified provider payment time is required for installment confirmation',
  "p_provider_event_fingerprint: fingerprint",
  "await rpc<JsonRecord>('reconcile_sellertray_installment_entitlement'",
  "return new Response('Webhook processing failed', { status: 500 })",
  'function providerPaidAt(data: JsonRecord): string | null',
];

for (const value of required) {
  if (!source.includes(value)) {
    throw new Error(`paystack-webhook C1B contract is missing: ${value}`);
  }
}

const forbidden = [
  'const paidAt = asString(data.paid_at) ?? new Date().toISOString();',
  'Reconciliation is deliberately best-effort',
  "console.error('SellerTray installment entitlement reconciliation requires review'",
];

for (const value of forbidden) {
  if (source.includes(value)) {
    throw new Error(`paystack-webhook C1B contract forbids: ${value}`);
  }
}

const providerTimeStart = source.indexOf('function providerPaidAt(data: JsonRecord): string | null');
const providerTimeEnd = source.indexOf('\nfunction toNumber', providerTimeStart);
const providerTimeSource = source.slice(providerTimeStart, providerTimeEnd);
if (providerTimeStart < 0 || providerTimeEnd <= providerTimeStart || providerTimeSource.includes('data.created_at')) {
  throw new Error('paystack-webhook installment payment time must not fall back to transaction creation time');
}

const confirmationIndex = source.indexOf("confirm_sellertray_installment_payment_from_checkout");
const reconciliationIndex = source.indexOf("reconcile_sellertray_installment_entitlement", confirmationIndex);
if (confirmationIndex < 0 || reconciliationIndex <= confirmationIndex) {
  throw new Error('paystack-webhook must confirm the immutable installment payment before reconciliation');
}

console.log('paystack-webhook C1B installment retry/time contract passed');


// Exercise the actual resolver with mocked REST, without Deno startup,
// provider credentials, hosted reads or live callback traffic.
const resolverStart = source.indexOf('async function resolveTenant(');
const resolverEnd = source.indexOf('\nasync function applyEvent(', resolverStart);
assert.ok(resolverStart >= 0 && resolverEnd > resolverStart);
const resolver = stripTypeScriptTypes(source.slice(resolverStart, resolverEnd));
const asString = value => typeof value === 'string' && value ? value : null;
const nestedString = (record, path) => asString(path.reduce((v, k) => v?.[k], record));
const subscriptionRef = data => asString(data.subscription_code) ?? nestedString(data, ['subscription', 'subscription_code']);
const customerRef = data => nestedString(data, ['customer', 'customer_code']) ?? asString(data.customer_code);
const customerEmail = data => nestedString(data, ['customer', 'email']) ?? asString(data.email);
function mockResolver(response) {
  const calls = [];
  const rest = async path => { calls.push(path); return response(path); };
  const resolve = new Function('rest', 'asString', 'nestedString', 'subscriptionRef', 'customerRef', 'customerEmail',
    resolver + '\nreturn resolveTenant;')(rest, asString, nestedString, subscriptionRef, customerRef, customerEmail);
  return { calls, resolve };
}
const missing = mockResolver(() => assert.fail('missing charge reference must not look up a tenant'));
assert.equal(await missing.resolve('charge.success', { subscription_code: 'SUB_existing', customer_code: 'CUS_existing' }), null);
assert.equal(missing.calls.length, 0);
const unmatched = mockResolver(() => []);
assert.equal(await unmatched.resolve('charge.success', { reference: 'unknown-ref', subscription_code: 'SUB_existing' }), null);
assert.equal(unmatched.calls.length, 2);
assert.ok(unmatched.calls.every(path => !path.includes('tenant_subscriptions')));
const checkout = mockResolver(path => path.includes('billing_checkout_sessions') ? [{ tenant_id: 'business-1', reference: 'known-ref', checkout_kind: 'installment' }] : []);
assert.equal((await checkout.resolve('charge.success', { reference: 'known-ref' })).checkoutKind, 'installment');
const usage = mockResolver(path => path.includes('usage_settlements') ? [{ tenant_id: 'business-1', provider_reference: 'usage-ref' }] : []);
assert.equal((await usage.resolve('charge.success', { reference: 'usage-ref' })).usageSettlementReference, 'usage-ref');
const legacy = mockResolver(path => path.includes('tenant_subscriptions') ? [{ tenant_id: 'business-1' }] : []);
assert.equal((await legacy.resolve('subscription.create', { subscription_code: 'SUB_existing' })).tenantId, 'business-1');

const observation = source.indexOf("await rpc<JsonRecord>('record_sellertray_provider_charge_observation_internal'");
const exception = source.indexOf("error: 'provider_charge_requires_reconciliation'");
const genericApply = source.indexOf('await applyEvent(eventType, data, resolution, fingerprint)');
assert.ok(observation >= 0 && exception > observation && genericApply > exception, 'Durable exception evidence must precede acknowledgement and generic application');
assert.ok(source.slice(observation, exception).includes('tenantId: null'), 'Unmatched charge must not infer tenant identity');
console.log('Paystack charge exception routing contract passed (mocked resolver and source ordering)');

const signedRecovery = source.indexOf("is_sellertray_allocated_installment_callback_internal");
assert.ok(signedRecovery > observation && signedRecovery < genericApply, 'Nested-only recovery is restricted to exact stored allocated callback');
assert.ok(source.includes('p_event_fingerprint: fingerprint') && source.includes('!Number.isSafeInteger(providerAmountSubunit)'));
const applyStart = source.indexOf('async function applyInstallmentPaymentSuccess(');
const applyEnd = source.indexOf('async function applyUsageSettlementSuccess(', applyStart);
const applyBody = source.slice(applyStart,applyEnd);
assert.ok(applyBody.indexOf('confirm_sellertray_installment_payment_from_checkout') < applyBody.indexOf('reconcile_sellertray_installment_entitlement'));
assert.ok(applyBody.indexOf('reconcile_sellertray_installment_entitlement') < applyBody.indexOf('await captureReusableAuthorization'));
