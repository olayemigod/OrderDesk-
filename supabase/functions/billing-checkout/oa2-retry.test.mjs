import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';

import { paystackWebhookModeForProject } from '../paystack-webhook/environment-guard.mjs';
const source = stripTypeScriptTypes(readFileSync(new URL('./index.ts', import.meta.url), 'utf8').replace(
  "import { paystackWebhookModeForProject } from '../paystack-webhook/environment-guard.mjs';", ''
));
const env = (name) => name === 'SUPABASE_URL' ? 'https://iukgsukdoowvnhlfmpml.supabase.co'
  : name === 'PAYSTACK_SECRET_KEY' ? 'sk_test_fixture_only' : 'fixture-only';
const input = { tenantId: 'fixture-business', installmentScheduleId: 'fixture-schedule', commandId: 'fixture-command', userId: 'fixture-owner', email: 'owner@example.com' };

function checkout(reservationStatus, initializationStatus = 'in_progress') {
  const calls = [];
  const reservation = { sessionId: 'fixture-session', status: reservationStatus, reference: 'fixture-reference', installmentScheduleId: input.installmentScheduleId, amount: 560, currency: 'NGN', planCode: 'business', needsProviderInitialization: true };
  const context = vm.createContext({
    Response, Request, Headers, URL, TextEncoder, TextDecoder, crypto, console, performance,
    paystackWebhookModeForProject,
    Deno: { env: { get: env }, serve: () => {} },
    fetch: async (url) => {
      calls.push(url);
      if (url.endsWith('/rpc/reserve_sellertray_installment_checkout')) return Response.json(reservation);
      if (url.endsWith('/rpc/begin_sellertray_installment_checkout_initialization')) {
        return Response.json({ started: false, status: initializationStatus, reference: 'fixture-reference' });
      }
      throw new Error(`Unexpected outbound request: ${url}`);
    },
  });
  vm.runInContext(source, context);
  return { run: () => vm.runInContext('startInstallmentCheckout', context)(input), calls };
}

for (const status of ['failed', 'superseded', 'expired']) {
  test(`${status} reservation retires its command before any provider request`, async () => {
    const fixture = checkout(status);
    const response = await fixture.run();
    const body = await response.json();
    assert.equal(response.status, 200);
    assert.equal(body.status, 'retry_required');
    assert.equal(body.needsNewCommand, true);
    assert.equal(fixture.calls.length, 1);
  });
  test(`${status} initialization result safely requires a fresh explicit attempt`, async () => {
    const fixture = checkout('preparing', status);
    const body = await (await fixture.run()).json();
    assert.equal(body.status, 'retry_required');
    assert.equal(body.needsNewCommand, true);
    assert.equal(fixture.calls.length, 2);
  });
}

test('ambiguous initialization preserves the existing command and does not call the provider', async () => {
  const fixture = checkout('preparing');
  const response = await fixture.run();
  const body = await response.json();
  assert.equal(response.status, 409);
  assert.equal(body.status, 'preparing');
  assert.notEqual(body.needsNewCommand, true);
  assert.equal(fixture.calls.length, 2);
});

test('already paid reservation never starts another provider initialization', async () => {
  const fixture = checkout('paid');
  const body = await (await fixture.run()).json();
  assert.equal(body.status, 'paid');
  assert.equal(fixture.calls.length, 1);
});

for (const status of [401, 403, 500]) {
  test(`unverified identity (${status}) fails closed before tenant or provider access`, async () => {
    let handler;
    const calls = [];
    const context = vm.createContext({
      Response, Request, Headers, URL, TextEncoder, TextDecoder, crypto, console, performance,
      paystackWebhookModeForProject,
    Deno: { env: { get: env }, serve: (value) => { handler = value; } },
      fetch: async (url) => { calls.push(url); return new Response('{}', { status }); },
    });
    vm.runInContext(source, context);
    const response = await handler(new Request('https://fixture/checkout', {
      method: 'POST', headers: { authorization: 'Bearer forged.claims.signature' }, body: '{}',
    }));
    assert.equal(response.status, 401);
    assert.deepEqual(calls, ['https://iukgsukdoowvnhlfmpml.supabase.co/auth/v1/user']);
  });
}

test('identity comes only from the authenticated user response', async () => {
  const context = vm.createContext({
    Response, Request, Headers, URL, TextEncoder, TextDecoder, crypto, console, performance,
    paystackWebhookModeForProject,
    Deno: { env: { get: env }, serve: () => {} },
    fetch: async () => Response.json({ id: '11111111-1111-4111-8111-111111111111', email: 'Owner@Example.com' }),
  });
  vm.runInContext(source, context);
  const identity = await vm.runInContext('getVerifiedIdentity', context)('Bearer verified-token');
  assert.equal(identity.userId, '11111111-1111-4111-8111-111111111111');
  assert.equal(identity.email, 'owner@example.com');
});

for (const [backend, key] of [
  ['https://iukgsukdoowvnhlfmpml.supabase.co', 'sk_live_fixture_only'],
  ['https://eujxswjspolugrzlsjnn.supabase.co', 'sk_test_fixture_only'],
  ['https://unknown.supabase.co', 'sk_test_fixture_only'],
]) {
  test('mismatched checkout environment rejects before identity, ledger or provider access: ' + backend, async () => {
    let handler;
    const context = vm.createContext({
      Response, Request, Headers, URL, TextEncoder, TextDecoder, crypto, console, performance,
      paystackWebhookModeForProject,
      Deno: { env: { get: name => name === 'SUPABASE_URL' ? backend : name === 'PAYSTACK_SECRET_KEY' ? key : 'fixture-only' }, serve: value => { handler = value; } },
      fetch: async () => { assert.fail('Unexpected outbound request'); },
    });
    vm.runInContext(source, context);
    const result = await handler(new Request('https://fixture/checkout', { method: 'POST', body: '{}' }));
    assert.equal(result.status, 503);
  });
}
