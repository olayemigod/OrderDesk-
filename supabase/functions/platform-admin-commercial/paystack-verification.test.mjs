import { test } from 'node:test';
import assert from 'node:assert/strict';
import { verifyObservedPaystackCharge } from './paystack-verification.mjs';
const supabaseUrl = 'https://iukgsukdoowvnhlfmpml.supabase.co';
const secretKey = 'sk_test_synthetic_only';
const observation = { provider:'paystack', provider_reference:'sti-qa-123', provider_transaction_reference:'123',
  amount_subunit:10000, currency:'NGN', provider_paid_at:'2026-12-07T12:00:00Z' };
const data = { id:123, reference:observation.provider_reference, domain:'test', status:'success',
  amount:10000, currency:'NGN', paid_at:observation.provider_paid_at, authorization:{ secret:'never returned' } };
function verify(patch={}, options={}) {
  return verifyObservedPaystackCharge({ observation, supabaseUrl, secretKey,
    fetchImpl: async (url, init) => {
      assert.equal(url,'https://api.paystack.co/transaction/verify/sti-qa-123');
      assert.equal(init.method,'GET'); assert.equal(init.redirect,'error');
      return new Response(JSON.stringify({status:true,data:{...data,...patch}}));
    }, ...options });
}
test('exact provider facts are evidence only; no raw authorization returned',async()=>{
  const r=await verify();
  assert.equal(r.outcome,'exact_evidence_match'); assert.equal(r.financialMutation,false);
  assert.equal(r.amountSubunit,10000); assert.equal(r.transactionId,'123');
  assert.equal('authorization' in r,false);
});
test('one kobo, currency, time and ID differences cannot match',async()=>{
  const r=await verify({amount:10001,currency:'USD',id:124,paid_at:'2026-12-07T12:00:01Z'});
  assert.equal(r.outcome,'evidence_differs');
  assert.deepEqual(r.differences,['transaction','amount','currency','payment_time']);
});
test('reference fallback and missing facts do not count as an exact match',async()=>{
  const r=await verify({}, {observation:{...observation,provider_transaction_reference:observation.provider_reference,amount_subunit:null}});
  assert.equal(r.outcome,'callback_incomplete'); assert.deepEqual(r.missing,['transaction','amount']);
});
test('provider success envelope is not the same as successful payment',async()=>{
  const r=await verify({status:'reversed'}); assert.equal(r.outcome,'not_verified_success'); assert.equal(r.financialMutation,false);
});
test('wrong reference or environment fails closed',async()=>{
  for(const patch of [{reference:'another-reference'},{domain:'live'},{domain:null}])
    await assert.rejects(verify(patch),/identity could not be established/);
});
test('wrong key, unknown host and unsafe reference do not call provider',async()=>{
  for(const patch of [{secretKey:'sk_live_synthetic_only'},{supabaseUrl:'https://unknown.supabase.co'},
    {observation:{...observation,provider_reference:'..'}},{observation:{...observation,provider_reference:'../../x'}}])
    await assert.rejects(verify({}, {...patch,fetchImpl:async()=>assert.fail('external call forbidden')}),/not configured|valid stored/);
});
test('unsafe money, unsafe numeric ID, missing paid_at reject; uint64 string stays precise',async()=>{
  for(const patch of [{amount:10000.1},{id:9007199254740992},{paid_at:null},{currency:'ngn'}])
    await assert.rejects(verify(patch),/incomplete or unsafe/);
  const r=await verify({id:'18446744073709551615'});
  assert.equal(r.transactionId,'18446744073709551615');
});
test('provider failures are bounded and do not disclose gateway bodies',async()=>{
  await assert.rejects(verify({}, {fetchImpl:async()=>new Response('secret gateway detail',{status:503})}),/^Error: Provider verification unavailable$/);
});
