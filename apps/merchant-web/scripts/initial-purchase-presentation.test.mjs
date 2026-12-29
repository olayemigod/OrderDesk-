import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {initialPurchasePresentation as project} from '../src/initialPurchasePresentation.ts';

const owner={actorRole:'owner',initialPurchaseActionSurface:'merchant_web'};
test('actual unaccepted QFP owner sees a review action, not a false completed step',()=>{
  const state=project({...owner,canPurchaseInitial:false,initialPurchaseActionCode:'review_master_agreement'});
  assert.equal(state.reviewRequired,true);
  assert.equal(state.canPurchase,false);
  assert.equal(state.agreementLabel,'Agreements · Review required');
  assert.match(state.blockedReason,/Review and accept/);
  assert.doesNotMatch(state.blockedReason,/Only the Business Owner/);
});
test('actual server select-plan grant is required for purchase',()=>{
  const ready=project({...owner,canPurchaseInitial:true,initialPurchaseActionCode:'select_plan'});
  assert.equal(ready.canPurchase,true);
  assert.equal(ready.agreementLabel,'Agreements ✓');
  const denied=project({...owner,canPurchaseInitial:false,initialPurchaseActionCode:'select_plan'});
  assert.equal(denied.canPurchase,false);
  assert.doesNotMatch(denied.blockedReason,/Only the Business Owner/);
});
test('unknown, conflicting and restricted states cannot grant purchase',()=>{
  assert.equal(project(null).agreementLabel,'Agreements');
  assert.equal(project({...owner,canPurchaseInitial:true,initialPurchaseActionCode:'review_master_agreement'}).canPurchase,false);
  assert.equal(project({...owner,canPurchaseInitial:true,initialPurchaseActionCode:'select_plan',initialPurchaseActionSurface:'mobile'}).canPurchase,false);
  assert.equal(project({...owner,actorRole:'manager',canPurchaseInitial:true,initialPurchaseActionCode:'select_plan'}).canPurchase,false);
  assert.equal(project({actorRole:'owner',canPurchaseInitial:false}).canPurchase,false);
  assert.equal(project({actorRole:'owner',canPurchaseInitial:true}).canPurchase,true);
});
test('the billing page and first-purchase controls use the same server projection and existing Agreements route',()=>{
  const billing=readFileSync(new URL('../src/SellerTrayBillingManagement.tsx',import.meta.url),'utf8');
  const form=readFileSync(new URL('../src/SellerTrayInitialPurchase.tsx',import.meta.url),'utf8');
  assert.match(billing,/initialPurchasePresentation\(centerPayload\)/);
  assert.match(billing,/initialPresentation\.reviewRequired \? .*onClick=\{onReviewOrderForm\}>Review Master Agreement/);
  assert.doesNotMatch(billing,/value="Agreements ✓"/);
  assert.match(form,/initialPurchasePresentation\(centerData\)/);
  assert.match(form,/presentation\.reviewRequired \? .*onClick=\{onContinueToOrderForm\}>Review Master Agreement/);
  assert.match(form,/if \(!presentation\.canPurchase \|\| !plan/);
  assert.match(form,/action: 'create_initial_purchase'/);
  assert.doesNotMatch(form,/>Business Owner only</);
});
