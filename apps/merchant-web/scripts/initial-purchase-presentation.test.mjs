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

import {projectMerchantOnboarding,guardCommercialRoute} from '../src/merchantOnboardingGuidance.ts';
const newMerchant={tenantId:'qfp',commercialOrder:null,agreement:{required:true,accepted:false},nextAction:{code:'review_master_agreement',surface:'merchant_web'}};
test('new owner goes to Agreements before direct Billing or Setup actions',()=>{
  const gate=projectMerchantOnboarding(newMerchant,'qfp');
  assert.equal(gate.requireAgreementFirst,true);
  assert.equal(guardCommercialRoute('sellertray_billing',gate),'agreements');
  assert.equal(guardCommercialRoute('setup',gate),'agreements');
  assert.equal(guardCommercialRoute('overview',gate),'overview');
  const accepted=projectMerchantOnboarding({...newMerchant,agreement:{required:true,accepted:true},nextAction:{code:'select_plan',surface:'merchant_web'}},'qfp');
  assert.equal(accepted.requireAgreementFirst,false);
  assert.equal(guardCommercialRoute('sellertray_billing',accepted),'sellertray_billing');
});
test('historical purchases and unknown/cross-business statuses do not invent an initial-purchase gate',()=>{
  const historical=projectMerchantOnboarding({...newMerchant,commercialOrder:{id:'prior'}},'qfp');
  assert.equal(historical.requireAgreementFirst,false);
  assert.equal(guardCommercialRoute('sellertray_billing',historical),'sellertray_billing');
  assert.equal(projectMerchantOnboarding(newMerchant,'other-business'),null);
  assert.equal(projectMerchantOnboarding({},'qfp'),null);
  const unpublished=projectMerchantOnboarding({...newMerchant,nextAction:{code:'await_master_agreement_publication',surface:'admin_web'}},'qfp');
  assert.equal(unpublished.requireAgreementFirst,true);
});
test('Merchant shell refreshes the scoped server state and guards restored and explicit routes',()=>{
  const shell=readFileSync(new URL('../src/MerchantApp.tsx',import.meta.url),'utf8');
  assert.match(shell,/supabase\.rpc\('get_sellertray_onboarding_state'/);
  assert.match(shell,/onboardingScopeRef\.current !== scope \|\| requestId !== onboardingRequest\.current/);
  assert.match(shell,/guardCommercialRoute\(page, onboardingGuidance\)/);
  assert.match(shell,/guardCommercialRoute\(next, guidance\)/);
  assert.match(shell,/Review Master Agreement/);
  assert.match(shell,/const guidance = await loadOnboarding\(businessId, scope\)/);
  assert.match(shell,/navigate\('sellertray_billing', guidance\)/);
});
