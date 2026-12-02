import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
const read = (name) => readFileSync(new URL(name, import.meta.url), 'utf8');
const ui = read('../src/CommercialSettlementAdministration.tsx');
const review = read('../src/PurchaseRecoveryReview.tsx');
const edge = read('../../../supabase/functions/platform-admin-commercial/index.ts');
test('recovery review remains inside approved settlement workspace and is capability gated', () => {
  assert.ok(ui.includes('selectedOrder.recoveryAvailable && center.capabilities.canManageInstallments'));
  assert.ok(ui.includes('order.collectibleOutstandingAmount'));
  assert.ok(ui.includes("tab === 'payment' && selectedOrder.purchaseDisposition === 'open'"));
  assert.ok(ui.includes("tab === 'adjustments' && selectedOrder.purchaseDisposition === 'open'"));
});
test('review submits unchanged evidence and retry identity, never execution', () => {
  assert.ok(review.includes('expectedAssessment: status.currentAssessment'));
  assert.ok(review.includes("action: 'review_recovery', ...pending.current"));
  assert.ok(review.includes("status.currentAssessment.reviewCode !== 'review_unpaid_purchase'"));
  assert.ok(!review.includes("action: 'cancel_purchase'") && !review.includes("action: 'replace_purchase'"));
  assert.ok(edge.indexOf("identity.aal !== 'aal2'") < edge.indexOf("body.action === 'review_recovery'"));
});
