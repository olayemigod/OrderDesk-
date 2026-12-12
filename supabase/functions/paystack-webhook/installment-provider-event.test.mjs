import test from 'node:test';
import assert from 'node:assert/strict';
import { processInstallmentProviderEvent } from './installment-provider-event.mjs';

function fixture(initial = null) {
  let row = initial;
  let patches = 0;
  const calls = [];
  const rest = async (path, init = {}) => {
    calls.push(init.method ?? 'GET');
    if (init.method === 'POST') {
      assert.equal(init.headers.Prefer, 'resolution=ignore-duplicates,return=minimal');
      row ??= { id: 'receipt-1', ...JSON.parse(init.body) };
      return;
    }
    if (init.method === 'PATCH') {
      assert.match(path, /id=eq\.receipt-1&processed_at=is\.null$/);
      if (row && !row.processed_at) {
        patches++;
        Object.assign(row, JSON.parse(init.body));
      }
      return;
    }
    return row ? [{ ...row }] : [];
  };
  return { rest, calls, row: () => row, patches: () => patches };
}
const identity = { fingerprint: 'signed-fingerprint', tenantId: 'business-1', reference: 'checkout-1' };
const run = (f, apply) => processInstallmentProviderEvent({ ...identity, rest: f.rest, apply });

test('terminal checkout failure leaves a durable unprocessed callback; retry can settle', async () => {
  const f = fixture();
  await assert.rejects(run(f, async () => {
    assert.equal(f.row().provider_reference, identity.reference);
    assert.equal(f.row().processed_at, null);
    throw new Error('checkout is superseded');
  }), /superseded/);
  assert.equal(f.row().processing_error, 'installment_confirmation_or_reconciliation_pending');
  assert.equal(f.patches(), 0);
  await run(f, async () => {});
  assert.ok(f.row().processed_at);
  assert.equal(f.row().processing_error, null);
  assert.equal(f.patches(), 1);
});

test('reconciliation failure remains retryable after payment confirmation', async () => {
  const f = fixture();
  let confirmed = false;
  await assert.rejects(run(f, async () => {
    confirmed = true;
    throw new Error('reconciliation failed');
  }), /reconciliation failed/);
  assert.equal(f.row().processed_at, null);
  await run(f, async () => assert.equal(confirmed, true));
  assert.equal(f.patches(), 1);
});

test('processed replay never reapplies settlement or resets the timestamp', async () => {
  const f = fixture();
  await run(f, async () => {});
  const completedAt = f.row().processed_at;
  await run(f, async () => assert.fail('duplicate settlement'));
  assert.equal(f.row().processed_at, completedAt);
  assert.equal(f.patches(), 1);
});

test('fingerprint collision with different tenant or reference fails closed', async () => {
  for (const field of ['tenant_id', 'provider_reference']) {
    const f = fixture();
    await run(f, async () => { throw new Error('pending'); }).catch(() => {});
    f.row()[field] = 'different';
    await assert.rejects(run(f, async () => assert.fail('wrong subject')), /identity could not be verified/);
    assert.equal(f.patches(), 0);
  }
});

test('concurrent successful callbacks cannot overwrite completion', async () => {
  const f = fixture();
  let entered = 0;
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  const apply = async () => { if (++entered === 2) release(); await gate; };
  await Promise.all([run(f, apply), run(f, apply)]);
  assert.equal(entered, 2); // canonical RPCs independently enforce idempotency
  assert.equal(f.patches(), 1);
  assert.ok(f.row().processed_at);
});

test('missing or unverified ledger evidence prevents applying a payment', async () => {
  await assert.rejects(processInstallmentProviderEvent({
    ...identity, rest: async () => [], apply: async () => assert.fail('missing receipt'),
  }), /identity could not be verified/);
});

test('a completion write that matches no row and remains pending is not acknowledged', async () => {
  const f = fixture();
  await assert.rejects(processInstallmentProviderEvent({
    ...identity,
    rest: (path, init) => init?.method === 'PATCH' ? Promise.resolve() : f.rest(path, init),
    apply: async () => {},
  }), /completion could not be verified/);
});

test('a previously acknowledged exception cannot be treated as successfully processed', async () => {
  const f = fixture();
  await run(f, async () => { throw new Error('pending'); }).catch(() => {});
  f.row().processed_at = new Date().toISOString();
  f.row().processing_error = 'provider_charge_requires_reconciliation';
  await assert.rejects(run(f, async () => assert.fail('closed exception is not payment success')), /previously closed with an exception/);
  assert.equal(f.patches(), 0);
});

test('authorization capture failure after confirmed payment remains pending until complete signed replay', async () => {
  const f = fixture();
  let confirmations = 0, captures = 0;
  let paymentConfirmed = false;
  const apply = async () => {
    if (!paymentConfirmed) { paymentConfirmed = true; confirmations++; }
    if (++captures === 1) throw new Error('authorization capture failed');
  };
  await assert.rejects(run(f, apply), /authorization capture failed/);
  assert.equal(f.row().processed_at, null);
  await run(f, apply);
  assert.equal(confirmations, 1);
  assert.equal(captures, 2);
  assert.ok(f.row().processed_at);
  assert.equal(f.row().processing_error, null);
});
