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


// Execute the actual repository with isolated storage and transport dependencies.
// Node's synchronous module hooks resolve Metro-style extensionless imports.
import { registerHooks } from 'node:module';
const storage = new Map();
globalThis.__sellertrayOutboxTestStorage = storage;
const dataUrl = source => 'data:text/javascript,' + encodeURIComponent(source);
const repositoryUrl = new URL('../src/data/offlineSalesRepository.ts', import.meta.url).href;
const hooks = registerHooks({
  resolve(specifier, context, next) {
    if (context.parentURL === repositoryUrl) {
      const mocks = {
        '@react-native-async-storage/async-storage': 'export default {async getItem(k){return globalThis.__sellertrayOutboxTestStorage.get(k) ?? null}, async setItem(k,v){globalThis.__sellertrayOutboxTestStorage.set(k,v)}}',
        './operationalAccessCache': 'export async function assertCachedOperationalAccess(){}',
        './connectivityError': 'export function isLikelyConnectivityError(e){return e?.message === "network lost"}',
        './commerceRepository': 'export class PosDraftRequestError extends Error {}',
      };
      if (Object.hasOwn(mocks,specifier)) return {url:dataUrl(mocks[specifier]),shortCircuit:true};
    }
    return next(specifier,context);
  },
});
const repo = await import(repositoryUrl);
hooks.deregister();
const key = 'sellertray.offline.pos-sales.v2';
const input = (ref, overrides={}) => ({
  clientReference:ref,actorUserId:'cashier',tenantId:'business',branchId:'branch',branchName:'Branch',
  currency:'NGN',lines:[{catalogItemId:'item',uomId:'unit',quantity:1,expectedSellingPrice:100,sellingPrice:100,expectedConversionFactor:1,productName:'Item',uomName:'Unit'}],
  subtotal:100,taxContext:{revision:0,configurationId:null,taxApplied:false,ratePercent:0,displayTaxBreakdown:false},taxAmount:0,total:100,
  completionIntent:'cash',...overrides,
});
test('outbox recovers interrupted replay and keeps concurrent captures durable', async () => {
  storage.clear();
  await repo.queueOfflinePosSale(input('first'));
  const saved = JSON.parse(storage.get(key));
  saved[0].status='syncing'; saved[0].attempts=1;
  storage.set(key,JSON.stringify(saved));
  let entered, release;
  const started = new Promise(resolve=>{entered=resolve});
  const gate = new Promise(resolve=>{release=resolve});
  let calls=0;
  const replay=repo.syncOfflinePosSales('cashier',async sale=>{
    calls++; assert.equal(sale.clientReference,'first'); assert.equal(sale.attempts,2);
    entered(); await gate; return 'server-order';
  });
  await started;
  try {
    await repo.queueOfflinePosSale(input('second'));
    const duplicate = await repo.syncOfflinePosSales('cashier',async()=>{throw Error('duplicate executor')});
    assert.equal(duplicate.attempted,0);
  } finally { release(); }
  await replay;
  const rows=await repo.loadOfflinePosSales('cashier');
  assert.equal(rows.length,2);
  assert.equal(rows.find(r=>r.clientReference==='first').status,'synced');
  assert.equal(rows.find(r=>r.clientReference==='second').status,'pending');
  assert.equal(calls,1);
});
test('lost response retains original payment intent and reference on retry', async () => {
  storage.clear();
  await repo.queueOfflinePosSale(input('retry'));
  await repo.syncOfflinePosSales('cashier',async()=>{throw Error('network lost')});
  const before=(await repo.loadOfflinePosSales('cashier'))[0];
  assert.equal(before.status,'pending');
  await repo.syncOfflinePosSales('cashier',async sale=>{
    assert.equal(sale.clientReference,before.clientReference);
    assert.equal(sale.completionIntent,before.completionIntent);
    assert.equal(sale.createdAt,before.createdAt);
    return 'same-server-order';
  });
  assert.equal((await repo.loadOfflinePosSales('cashier'))[0].status,'synced');
});
test('local reference reuse across scopes and deletion of attempted draft fail closed', async () => {
  storage.clear();
  await repo.queueOfflinePosSale(input('draft',{completionIntent:'draft'}));
  await assert.rejects(repo.queueOfflinePosSale(input('draft',{branchId:'different'})),/different access scope/);
  await repo.syncOfflinePosSales('cashier',async()=>{throw Error('access denied')});
  await assert.rejects(repo.discardOfflinePosSale('draft','cashier'),/attempted offline sale/);
  assert.equal((await repo.loadOfflinePosSales('cashier'))[0].status,'needs_review');
});


// Exercise the production cache implementation with controlled wall time,
// storage and server responses. No real authentication or RPC is performed.
const cacheStorage = new Map();
const mockAccess = { actor:'cashier', response:null, failWrite:false };
globalThis.__sellertrayCacheFixture = {storage:cacheStorage, access:mockAccess};
const cacheUrl = new URL('../src/data/operationalAccessCache.ts', import.meta.url).href;
const cacheHooks = registerHooks({
  resolve(specifier, context, next) {
    if (context.parentURL?.split('?')[0] === cacheUrl) {
      const mocks = {
        '@react-native-async-storage/async-storage': 'const f=globalThis.__sellertrayCacheFixture; export default {async getItem(k){return f.storage.get(k) ?? null},async setItem(k,v){if(f.access.failWrite)throw Error("storage failed");f.storage.set(k,v)},async removeItem(k){f.storage.delete(k)}}',
        '../lib/supabase': 'const f=globalThis.__sellertrayCacheFixture; export const supabase={auth:{async getSession(){return {data:{session:{user:{id:f.access.actor}}},error:null}}},async rpc(){return {data:f.access.response,error:null}}}',
        './connectivityError': 'export function isLikelyConnectivityError(){return false}',
      };
      if (Object.hasOwn(mocks,specifier)) return {url:dataUrl(mocks[specifier]),shortCircuit:true};
      if (specifier === './branchAccessProjection' || specifier === './offlineAccessPolicy') {
        return {url:new URL(specifier+'.ts',cacheUrl).href,shortCircuit:true};
      }
    }
    return next(specifier,context);
  },
});
const accessCache = await import(cacheUrl);
const restartedCache = await import(cacheUrl+'?restart=1');
cacheHooks.deregister();
const cacheKey = (b) => 'sellertray.operational-access.v2:a:'+b+':cashier';
const response = (b) => ({...full,tenantId:'a',branchId:b,actorUserId:'cashier',resolvedAt:new Date(observed).toISOString(),validUntil:new Date(observed+3600000).toISOString(),offlineValidUntil:new Date(observed+3600000).toISOString()});
test('observed clock rollback remains denied after app restart until refreshed by the server', async () => {
  const original = Date.now;
  let now = observed;
  Date.now = () => now;
  try {
    cacheStorage.clear(); mockAccess.response=response('clock');
    await accessCache.loadCurrentBranchAccess('a','clock','cashier');
    now += 20000;
    await accessCache.assertCachedOperationalAccess('a','clock','cashier');
    assert.equal(JSON.parse(cacheStorage.get(cacheKey('clock'))).lastObservedAt,now);
    now -= 10000;
    await assert.rejects(restartedCache.assertCachedOperationalAccess('a','clock','cashier'),/Connect to SellerTray/);
    assert.equal(cacheStorage.has(cacheKey('clock')),false);
    now += 11000;
    await assert.rejects(restartedCache.assertCachedOperationalAccess('a','clock','cashier'),/Connect to SellerTray/);
    await restartedCache.loadCurrentBranchAccess('a','clock','cashier');
    await restartedCache.assertCachedOperationalAccess('a','clock','cashier');
  } finally {Date.now=original;}
});
test('cache denial and storage failure cannot authorize new offline capture', async () => {
  const original=Date.now;
  Date.now=()=>observed;
  try {
    cacheStorage.clear(); mockAccess.response=response('denial');
    await accessCache.loadCurrentBranchAccess('a','denial','cashier');
    mockAccess.response={...response('denial'),accessMode:'read_only',effectiveStatus:'expired',offlineValidUntil:null,recoveryAction:'review_billing'};
    await accessCache.loadCurrentBranchAccess('a','denial','cashier');
    await assert.rejects(accessCache.assertCachedOperationalAccess('a','denial','cashier'),/Connect to SellerTray/);
    mockAccess.response=response('storage');
    await accessCache.loadCurrentBranchAccess('a','storage','cashier');
    mockAccess.failWrite=true;
    await assert.rejects(accessCache.assertCachedOperationalAccess('a','storage','cashier'),/Connect to SellerTray/);
    mockAccess.failWrite=false;
    await assert.rejects(accessCache.assertCachedOperationalAccess('a','storage','cashier'),/Connect to SellerTray/);
  } finally {Date.now=original;mockAccess.failWrite=false;}
});


import { offlineIntentLabel, canDiscardOfflineSale } from '../src/data/offlineSyncPresentation.ts';
const captured = (methodType, amount, confirmNow=true) => ({methodSnapshot:{methodType},amount,confirmNow});
const presentation = (allocations, overrides={}) => ({completionIntent:'payment',total:100,paymentPlan:{payLater:false,allocations},...overrides});
test('offline sync labels distinguish captured payment intent from authoritative settlement', () => {
  assert.equal(offlineIntentLabel({completionIntent:'draft'}),'Held draft · not completed');
  assert.equal(offlineIntentLabel({completionIntent:'cash'}),'Cash recorded offline');
  assert.match(offlineIntentLabel({completionIntent:'bank'}),/Bank transfer evidence recorded/);
  assert.equal(offlineIntentLabel(presentation([captured('cash',100)])),'Payment · Cash');
  assert.equal(offlineIntentLabel(presentation([captured('card_terminal',100,false)])),'Payment · Card / terminal · check payment verification');
  assert.equal(offlineIntentLabel(presentation([captured('bank_transfer',100,false)])),'Payment · Bank transfer · check payment verification');
  assert.equal(offlineIntentLabel(presentation([captured('cash',60),captured('bank_transfer',40,false)])),'Split payment · Cash + Bank transfer · check payment verification');
  assert.equal(offlineIntentLabel(presentation([captured('cash',50)])),'Partial payment · Cash');
  assert.equal(offlineIntentLabel(presentation([captured('cash',20),captured('bank_transfer',30,false)])),'Partial split payment · Cash + Bank transfer · check payment verification');
  assert.equal(offlineIntentLabel(presentation([],{paymentPlan:{payLater:true,allocations:[]}})),'Pay later · full balance recorded as outstanding');
  assert.equal(offlineIntentLabel(presentation([],{paymentPlan:null})),'Payment details need review');
  assert.equal(offlineIntentLabel(presentation([captured('cash',10000000)],{total:10000000})),'Payment · Cash');
});
test('sync screen discard policy protects payment intent and all attempted sales', () => {
  for(const completionIntent of ['cash','bank','payment']) {
    for(const status of ['pending','syncing','failed','needs_review','synced']) {
      assert.equal(canDiscardOfflineSale({completionIntent,status,attempts:0}),false);
    }
  }
  assert.equal(canDiscardOfflineSale({completionIntent:'draft',status:'pending',attempts:0}),true);
  for(const status of ['pending','syncing','failed','needs_review','synced']) {
    assert.equal(canDiscardOfflineSale({completionIntent:'draft',status,attempts:1}),false);
  }
  assert.equal(canDiscardOfflineSale({completionIntent:'draft',status:'syncing',attempts:0}),false);
  assert.equal(canDiscardOfflineSale({completionIntent:'draft',status:'synced',attempts:0}),false);
});


import { offlinePaymentReplayConflict } from '../src/data/offlinePaymentReplay.ts';
const capturedAllocation = (paymentMethodId, methodType, amount, confirmNow) =>
  ({paymentMethodId,amount,confirmNow,methodSnapshot:{methodType}});
const serverAllocation = (paymentId, allocation, status) =>
  ({paymentId,paymentMethodId:allocation.paymentMethodId,methodType:allocation.methodSnapshot.methodType,amount:allocation.amount,status});
const checkoutReply = (payments, overrides={}) => ({
  orderId:'sale-1',status:'awaiting_payment_confirmation',paymentStatus:'verification_required',
  fulfillmentStatus:'pending',amountPaid:0,outstandingAmount:100,paymentTerms:'immediate',
  payments,inventoryMovementCount:0,idempotentReplay:false,...overrides,
});
test('offline replay accepts later bank or card confirmation only from exact command acknowledgement', () => {
  for (const method of ['bank_transfer','card_terminal']) {
    const allocation=capturedAllocation('method',method,100,false);
    const pending=checkoutReply([serverAllocation('p1',allocation,'pending_verification')]);
    assert.equal(offlinePaymentReplayConflict('sale-1',100,false,[allocation],pending),null);
    const settled=checkoutReply([serverAllocation('p1',allocation,'confirmed')],{
      idempotentReplay:true,status:'completed',paymentStatus:'paid',fulfillmentStatus:'collected',
      amountPaid:100,outstandingAmount:0,inventoryMovementCount:1,
    });
    assert.equal(offlinePaymentReplayConflict('sale-1',100,false,[allocation],settled),null);
    assert.match(offlinePaymentReplayConflict('sale-1',100,false,[allocation],{...settled,idempotentReplay:false}),/verification status/);
    assert.match(offlinePaymentReplayConflict('sale-1',100,false,[allocation],{...settled,orderId:'other'}),/inconsistent sale/);
    assert.match(offlinePaymentReplayConflict('sale-1',100,false,[allocation],{...settled,inventoryMovementCount:0}),/completion policy/);
  }
});
test('offline split replay retains each allocation, amount and distinct payment identity', () => {
  const cash=capturedAllocation(null,'cash',40,true);
  const bank=capturedAllocation('bank','bank_transfer',60,false);
  const payments=[serverAllocation('p1',cash,'confirmed'),serverAllocation('p2',bank,'confirmed')];
  const result=checkoutReply(payments,{idempotentReplay:true,status:'completed',paymentStatus:'paid',amountPaid:100,outstandingAmount:0,inventoryMovementCount:1});
  assert.equal(offlinePaymentReplayConflict('sale-1',100,false,[cash,bank],result),null);
  assert.match(offlinePaymentReplayConflict('sale-1',100,false,[cash,bank],{...result,payments:[payments[0],{...payments[1],paymentId:'p1'}]}),/duplicated/);
  assert.match(offlinePaymentReplayConflict('sale-1',100,false,[cash,bank],{...result,payments:[{...payments[0],amount:30},{...payments[1],amount:70}]}),/amount/);
  assert.match(offlinePaymentReplayConflict('sale-1',100,false,[cash,bank],{...result,amountPaid:90}),/confirmed amount/);
});
test('offline partial and pay later replay retain governed outstanding balance and stock policy', () => {
  const cash=capturedAllocation(null,'cash',30,true);
  const partial=checkoutReply([serverAllocation('p1',cash,'confirmed')],{idempotentReplay:true,status:'completed',paymentStatus:'unpaid',amountPaid:30,outstandingAmount:70,paymentTerms:'partial',inventoryMovementCount:1});
  assert.equal(offlinePaymentReplayConflict('sale-1',100,false,[cash],partial),null);
  assert.match(offlinePaymentReplayConflict('sale-1',100,false,[cash],{...partial,outstandingAmount:0}),/outstanding balance/);
  assert.match(offlinePaymentReplayConflict('sale-1',100,false,[cash],{...partial,paymentTerms:'immediate'}),/captured payment terms/);
  assert.match(offlinePaymentReplayConflict('sale-1',100,false,[cash],{...partial,paymentStatus:'paid'}),/paid status/);
  const later=checkoutReply([],{idempotentReplay:true,status:'completed',paymentStatus:'unpaid',paymentTerms:'pay_later',inventoryMovementCount:1});
  assert.equal(offlinePaymentReplayConflict('sale-1',100,true,[],later),null);
  assert.match(offlinePaymentReplayConflict('sale-1',100,true,[],{...later,payments:[serverAllocation('p1',cash,'confirmed')]}),/duplicated/);
});
test('offline replay matches repeated method allocations one to one without consuming required confirmation', () => {
  const pending=capturedAllocation('card','card_terminal',50,false);
  const confirmed=capturedAllocation('card','card_terminal',50,true);
  const result=checkoutReply([serverAllocation('p1',confirmed,'confirmed'),serverAllocation('p2',pending,'pending_verification')],{idempotentReplay:true,amountPaid:50,outstandingAmount:50});
  assert.equal(offlinePaymentReplayConflict('sale-1',100,false,[pending,confirmed],result),null);
});
