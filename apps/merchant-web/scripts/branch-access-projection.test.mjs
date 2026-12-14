import { strict as assert } from 'node:assert';
import { test } from 'node:test';
import { parseBranchAccess, remainingAccessMs } from '../src/branchAccessProjection.ts';

const start = '2026-12-01T08:00:00.000Z';
const limit = '2026-12-01T08:00:01.000Z';
const full = { version:1,tenantId:'shop',branchId:'counter',actorUserId:'operator',
  resolvedAt:start,validUntil:limit,offlineValidUntil:limit,runtimeAuthority:'business_compatibility',
  runtimeCutoverActive:false,effectiveStatus:'available',accessMode:'full',recoveryAction:null,
  branchSubscription:{found:false,effectiveStatus:'none',accessMode:'unresolved',periodEnd:null} };
const parse = value => parseBranchAccess(value,'shop','counter','operator');
test('a late or mismatched Branch response cannot renew access', () => {
  assert.throws(()=>parse({...full,actorUserId:'someone-else'}));
  assert.throws(()=>parse({...full,effectiveStatus:'expired'}));
  assert.throws(()=>parse({...full,validUntil:start}));
  assert.equal(remainingAccessMs(parse(full),100,1099),1);
  assert.throws(()=>remainingAccessMs(parse(full),100,1100));
  assert.throws(()=>remainingAccessMs(parse(full),100,99));
});
test('read-only recovery and legacy access without a term remain displayable', () => {
  const recovery = parse({...full,accessMode:'read_only',effectiveStatus:'expired',validUntil:start,
    offlineValidUntil:null,recoveryAction:'review_billing'});
  assert.equal(remainingAccessMs(recovery,100,1100),null);
  assert.equal(remainingAccessMs(parse({...full,validUntil:null}),100,1100),null);
});
