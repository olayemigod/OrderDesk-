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
test('review submits unchanged evidence and execution has separate command identity', () => {
  assert.ok(review.includes('expectedAssessment: status.currentAssessment'));
  assert.ok(review.includes("action: 'review_recovery', ...pending.current"));
  assert.ok(review.includes("status.currentAssessment.reviewCode !== 'review_unpaid_purchase'"));
  assert.ok(review.includes("action: 'execute_purchase_recovery', ...command"));
  assert.ok(review.includes('executionPending.current ??=') && review.includes('!confirmExecution'));
  assert.ok(edge.indexOf("identity.aal !== 'aal2'") < edge.indexOf("body.action === 'execute_purchase_recovery'"));
  assert.ok(edge.includes("rpc<JsonRecord>('execute_sellertray_admin_purchase_recovery_internal'"));
  assert.ok(edge.indexOf("identity.aal !== 'aal2'") < edge.indexOf("body.action === 'review_recovery'"));
});

test('Branch access stays in scoped read-only Admin readiness workspace behind AAL2',()=>{
 const access=read('../src/AdminBranchAccess.tsx');
 const workspaces=read('../src/CommercialAdminWorkspaces.tsx');
 assert.ok(workspaces.includes('<AdminBranchAccess'));
 const gate=edge.indexOf("identity.aal !== 'aal2'");
 assert.ok(gate>=0 && gate<edge.indexOf("body.action === 'branch_access'"));
 assert.ok(edge.includes("rpc<JsonRecord>('list_sellertray_admin_branch_access_internal'"));
 const parser=read('../src/branchAccessResponse.ts');
 assert.ok(parser.includes("root.tenantId !== tenantId")&&parser.includes("root.runtimeCutoverActive !== false"));
 assert.ok(access.includes('Staff permissions are checked separately'));
});
test('provider verification delegates both preflight and persistence authorization to the governed recorder',()=>{
 const route=edge.slice(edge.indexOf("body.action === 'verify_payment_exception'"),edge.indexOf("body.action === 'allocate_verified_payment'"));
 assert.ok(route.indexOf("rpc<JsonRecord>('begin_sellertray_provider_verification_internal'")<route.indexOf('await verifyObservedPaystackCharge'));
 assert.ok(route.indexOf('await verifyObservedPaystackCharge')<route.indexOf("rpc<JsonRecord>('complete_sellertray_provider_verification_internal'"));
 assert.ok(route.includes('p_request_id: requestId')&&route.includes("reservation.state === 'completed'"));
 assert.ok(!route.includes("rpc<boolean>('platform_admin_has_capability'"));
});

test('Complimentary readiness is read-only, scoped and explicitly distinguished from grant authorization',()=>{
 const access=read('../src/AdminBranchAccess.tsx');
 const gate=edge.indexOf("identity.aal !== 'aal2'");
 assert.ok(gate>=0 && gate<edge.indexOf("body.action === 'complimentary_readiness'"));
 assert.ok(edge.includes("rpc<JsonRecord>('assess_sellertray_admin_complimentary_readiness_internal'"));
 assert.ok(access.includes("parseReadiness(response.assessment,tenantId,branchId)"));
 assert.ok(access.includes("row.complimentaryAssessmentAvailable?<ComplimentaryReadiness"));
 assert.ok(access.includes('Plan, duration and overlapping terms still require validation. No access granted.'));
 assert.ok(!edge.includes("rpc<JsonRecord>('grant_sellertray_complimentary_internal'"));
});

test('Branch access retries the requested page and resets on identity changes', () => {
  const access = read('../src/AdminBranchAccess.tsx');
  const start = access.indexOf('async function load(after:string|null)');
  const cursor = access.indexOf('setCursor(after)', start);
  const request = access.indexOf('await invokeJson', start);
  assert.ok(start >= 0 && cursor > start && cursor < request);
  assert.ok(access.includes('onClick={()=>void load(cursor)}>Retry'));
  assert.ok(access.includes('useLayoutEffect(()=>{void load(null);return()=>{++sequence.current;};},[tenantId,session.user.id,session.access_token])'));
});

test('Complimentary changes retain the authenticated JWT and a stable command on retry',()=>{
  const panel=read('../src/ComplimentaryAction.tsx');
  const start=edge.indexOf("body.action === 'complimentary_command'");
  const route=edge.slice(start,edge.indexOf("body.action === 'complimentary_readiness'"));
  assert.ok(start>edge.indexOf("identity.aal !== 'aal2'"));
  assert.match(route,/apikey: SERVICE_ROLE_KEY, authorization,/);
  assert.ok(route.includes('body.confirmed !== true') && route.includes('p_subscription_id'));
  assert.ok(!route.includes('p_actor') && !route.includes('...body'));
  assert.ok(panel.includes('setCommand(crypto.randomUUID())') && panel.includes('Retry same request'));
  assert.ok(panel.includes('result.commandId !== commandId') && panel.includes('result.branchId !== branchId'));
  assert.ok(panel.includes('result.branchSubscriptionId !== term?.id'));
});

test('Complimentary drafts can be corrected before submission and stay scoped to the administrator and Business', () => {
  const panel = read('../src/ComplimentaryAction.tsx');
  const workspace = read('../src/CommercialAdminWorkspaces.tsx');
  assert.ok(workspace.includes('<AdminBranchAccess key={JSON.stringify([tenantId,session.user.id])}'));
  assert.ok(panel.includes('workspace-field-grid two'));
  assert.match(panel, /commandId && !busy && !error && <button[^>]*onClick=\{\(\) => setCommand\(''\)\}>Edit details/);
  assert.equal(panel.split("setCommand('')").length, 2);
});
