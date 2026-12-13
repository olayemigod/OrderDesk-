import { strict as assert } from 'node:assert';
import { test } from 'node:test';
import { isCachedOperationalAccessAllowed as allowed } from '../src/data/offlineAccessPolicy.ts';

test('missing, denied or malformed cached access cannot enable offline selling', () => {
  assert.equal(allowed(null), false);
  assert.equal(allowed({ canWrite: false, validUntil: null }), false);
  assert.equal(allowed({ canWrite: true, validUntil: 'bad-date' }), false);
  assert.equal(allowed({ canWrite: true }), false);
});
test('cached entitlement expires at the authoritative boundary', () => {
  const end = '2026-10-24T12:00:00Z';
  assert.equal(allowed({ canWrite: true, validUntil: end }, Date.parse(end) - 1), true);
  assert.equal(allowed({ canWrite: true, validUntil: end }, Date.parse(end)), false);
  assert.equal(allowed({ canWrite: true, validUntil: end }, Date.parse(end) + 1), false);
});
test('legacy active access retains its existing unbounded compatibility semantics', () => {
  assert.equal(allowed({ canWrite: true, validUntil: null }), true);
});

import { isCachedBranchAccessAllowed as branchAllowed } from '../src/data/offlineAccessPolicy.ts';
const observed = Date.parse('2026-12-09T09:00:00Z');
const grant = {version:2,tenantId:'a',branchId:'b',actorUserId:'cashier',canWrite:true,
 resolvedAt:new Date(observed).toISOString(),offlineValidUntil:new Date(observed+3600000).toISOString(),
 localRequestStartedAt:observed-1000,localReceivedAt:observed+1000};
test('branch grant is bounded by server deadline including request latency', () => {
 assert.equal(branchAllowed(grant,'a','b','cashier',observed+3598999),true);
 assert.equal(branchAllowed(grant,'a','b','cashier',observed+3599000),false);
});
test('other tenant, branch, cashier, legacy grant and rollback fail closed', () => {
 assert.equal(branchAllowed(grant,'other','b','cashier',observed+2000),false);
 assert.equal(branchAllowed(grant,'a','other','cashier',observed+2000),false);
 assert.equal(branchAllowed(grant,'a','b','other',observed+2000),false);
 assert.equal(branchAllowed({canWrite:true,validUntil:null},'a','b','cashier',observed+2000),false);
 assert.equal(branchAllowed(grant,'a','b','cashier',observed),false);
});
test('denial, malformed or excessive lease cannot enable local sale', () => {
 for(const value of [{...grant,canWrite:false},{...grant,offlineValidUntil:null},{...grant,offlineValidUntil:'invalid'},
  {...grant,offlineValidUntil:new Date(observed+86400001).toISOString()},{...grant,version:3}]) {
   assert.equal(branchAllowed(value,'a','b','cashier',observed+2000),false);
 }
});

import { parseBranchAccess, remainingAccessMs } from '../src/data/branchAccessProjection.ts';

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
test('an offline lease cannot exceed commercial expiry or one day', () => {
  assert.throws(()=>parse({...full,offlineValidUntil:'2026-12-01T08:00:01.001Z'}));
  assert.throws(()=>parse({...full,validUntil:null,offlineValidUntil:'2026-12-02T08:00:00.001Z'}));
  assert.throws(()=>parse({...full,offlineValidUntil:start}));
});

test('switching Branches does not transfer a valid offline lease to an expired or missing Branch', () => {
  const now = observed + 2000;
  const expired = {...grant, branchId:'expired', offlineValidUntil:new Date(observed+1000).toISOString()};
  assert.equal(branchAllowed(grant,'a','b','cashier',now),true);
  assert.equal(branchAllowed(grant,'a','expired','cashier',now),false);
  assert.equal(branchAllowed(expired,'a','expired','cashier',now),false);
  assert.equal(branchAllowed(null,'a','missing','cashier',now),false);
  assert.equal(branchAllowed(grant,'a','b','cashier',now),true);
});
test('a fresh denial cannot authorize new local sales even before the previous lease deadline', () => {
  const now = observed + 2000;
  const denied = {...grant,canWrite:false,offlineValidUntil:null};
  assert.equal(branchAllowed(grant,'a','b','cashier',now),true);
  assert.equal(branchAllowed(denied,'a','b','cashier',now),false);
});
test('short commercial terms use the same exact expiry boundary regardless of lease duration', () => {
  for (const duration of [3000, 3600000, 86400000]) {
    const lease = {...grant,offlineValidUntil:new Date(observed+duration).toISOString()};
    const boundary = grant.localRequestStartedAt + duration;
    assert.equal(branchAllowed(lease,'a','b','cashier',boundary-1),true);
    assert.equal(branchAllowed(lease,'a','b','cashier',boundary),false);
  }
});
test('read-only suspended or cancelled Branch responses cannot carry an offline selling lease', () => {
  for (const effectiveStatus of ['expired','suspended','cancelled','restricted','inactive','preparation']) {
    const response = {...full,effectiveStatus,accessMode:'read_only',offlineValidUntil:null};
    assert.equal(parse(response).accessMode,'read_only');
    assert.throws(()=>parse({...response,offlineValidUntil:limit}));
  }
});
