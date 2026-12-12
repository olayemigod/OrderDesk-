import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parsePage, parseReadiness, blockerMessage } from '../src/branchAccessResponse.ts';

const tenantId = 'business-a', branchId = 'branch-a', resolvedAt = '2026-12-12T12:00:00Z';
const ready = {
  tenantId, branchId, resolvedAt, masterAgreementAccepted: true, settledSetupEvidenceFound: true,
  unresolvedPurchaseCount: 0, unlinkedCheckoutReviewRequired: false, serviceDeliveryReady: true,
  blockerCode: null, termValidationRequired: true, grantAuthorized: false, runtimeCutoverActive: false,
};
const assess = patch => parseReadiness({ ...ready, ...patch }, tenantId, branchId);

test('readiness is advisory and bound to the requested Business and Branch', () => {
  assert.deepEqual(assess({}), ready);
  for (const patch of [
    { tenantId: 'business-b' }, { branchId: 'branch-b' }, { grantAuthorized: true },
    { runtimeCutoverActive: true }, { termValidationRequired: false }, { resolvedAt: 'invalid' },
    { grantAuthorized: undefined }, { serviceDeliveryReady: false }, { blockerCode: 'provider_review' },
  ]) assert.throws(() => assess(patch), /Invalid complimentary/);
});

test('positive assessments cannot contradict service delivery evidence', () => {
  for (const patch of [
    { masterAgreementAccepted: false }, { settledSetupEvidenceFound: false },
    { unresolvedPurchaseCount: 1 }, { unlinkedCheckoutReviewRequired: true },
  ]) assert.throws(() => assess(patch), /Inconsistent readiness/);
});

test('complete evidence cannot override provider or legacy review', () => {
  for (const blockerCode of ['provider_review', 'legacy_access_review', 'future_blocker', 'constructor']) {
    const result = assess({ serviceDeliveryReady: false, blockerCode });
    assert.equal(result.serviceDeliveryReady, false);
    assert.equal(typeof blockerMessage(result.blockerCode), 'string');
  }
  assert.equal(blockerMessage('__proto__'), 'Commercial review required.');
  assert.throws(() => assess({ serviceDeliveryReady: false, blockerCode: ' ' }));
  for (const unresolvedPurchaseCount of [-1, 0.5, 2 ** 53, '0'])
    assert.throws(() => assess({ serviceDeliveryReady: false, blockerCode: 'review_required', unresolvedPurchaseCount }));
});

const row = { branchId, branchName: 'North', branchCode: 'N', branchActive: true,
  currentAvailable: false, subscriptionFound: false, effectiveStatus: 'none', accessMode: 'read_only' };
const page = { tenantId, resolvedAt, runtimeCutoverActive: false, items: [row] };
test('older projections never imply assessment permission', () => {
  assert.equal(parsePage(page, tenantId).items[0].complimentaryAssessmentAvailable, false);
  const scoped = { ...row, complimentaryAssessmentAvailable: true };
  assert.equal(parsePage({ ...page, items: [scoped] }, tenantId).items[0].complimentaryAssessmentAvailable, true);
  for (const items of [[row, row], [{ ...row, branchId: ' ' }], [{ ...scoped, branchActive: false }],
    [{ ...row, complimentary: true, provenanceKind: 'commercial_order' }]])
    assert.throws(() => parsePage({ ...page, items }, tenantId));
});

test('reject mismatched tenant, runtime, page boundary and oversized response', () => {
  assert.equal(parsePage({ ...page, nextAfterBranchId: branchId }, tenantId).nextAfterBranchId, branchId);
  for (const patch of [{ tenantId: 'other' }, { runtimeCutoverActive: true }, { nextAfterBranchId: 'other' },
    { items: Array.from({ length: 21 }, (_, i) => ({ ...row, branchId: String(i) })) }])
    assert.throws(() => parsePage({ ...page, ...patch }, tenantId));
});

test('historical conversion is independent of current coverage and requires dated proof', () => {
  const read = firstPaidConversion => parsePage({ ...page, items: [{ ...row, firstPaidConversion }] }, tenantId)
    .items[0].firstPaidConversion;
  assert.equal(read(undefined), null);
  assert.equal(read(null), null);
  for (const status of ['unavailable', 'unverified'])
    assert.equal(read({ status, convertedAt: null }).status, status);
  assert.equal(read({ status: 'verified', convertedAt: resolvedAt }).convertedAt, resolvedAt);
  for (const invalid of [{ status: 'verified', convertedAt: null }, { status: 'verified', convertedAt: 'bad' },
    { status: 'unavailable', convertedAt: resolvedAt }, { status: 'paid', convertedAt: null }])
    assert.throws(() => read(invalid), /Invalid paid conversion/);
});
