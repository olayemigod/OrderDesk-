import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const billing = await readFile(path.join(root, 'src/SellerTrayBillingManagement.tsx'), 'utf8');
const initialPurchase = await readFile(path.join(root, 'src/SellerTrayInitialPurchase.tsx'), 'utf8');

const failures = [];
function expect(condition, message) {
  if (!condition) failures.push(message);
}

expect(
  billing.includes("setLoadError('SellerTray billing details could not be loaded. Refresh and try again.')"),
  'billing read failures must use bounded merchant-facing wording',
);
expect(
  billing.includes('loadError ? <div className="error-banner">') && billing.includes('onClick={() => void load()}>Retry</button>'),
  'billing read failures must offer an explicit retry',
);
expect(
  billing.includes('center && centerPayload !== null && center.orders.length === 0 ? <SellerTrayInitialPurchase'),
  'first-purchase controls must render only after a successful zero-order billing read',
);
expect(
  billing.includes('center && center.orders.length === 0 ? <article className="panel empty-state"><strong>No SellerTray purchase yet</strong>'),
  'the no-purchase state must require a successfully loaded billing center',
);
expect(
  !billing.includes('!center?.orders.length ? <article className="panel empty-state">'),
  'a failed billing read must never be interpreted as an empty purchase history',
);
expect(
  !initialPurchase.includes("body: { action: 'center', tenantId }"),
  'initial purchase must not issue a second billing-center request',
);
expect(
  initialPurchase.includes('centerData: unknown') && initialPurchase.includes('parseCenter(centerData)'),
  'initial purchase must reuse the parent billing-center payload',
);
expect(
  initialPurchase.includes("action: 'create_initial_purchase'"),
  'initial purchase must retain the governed create command',
);

const recovery = await readFile(path.join(root, 'src/PurchaseRecoveryRequest.tsx'), 'utf8');
expect(billing.includes('order.collectibleOutstandingAmount') && billing.includes("order.purchaseDisposition !== 'open'") && billing.includes('!closed && paymentReady'), 'cancelled/replaced history cannot be paid or shown as settled');
expect(billing.includes('order.recoveryAvailable ? <PurchaseRecoveryRequest'), 'recovery UI is enabled only by the server recovery projection');
expect(recovery.includes("action: 'request_recovery'") && recovery.includes('pending.current.commandId') && recovery.includes('status.canRequestRecovery'), 'Owner request uses governed API, status and stable retry identity');
expect(!recovery.includes('currentAssessment') && !recovery.includes('p_actor_user_id'), 'merchant does not consume internal evidence or supply actor identity');

expect(billing.includes('pay(order, branch)') && billing.includes('branch.paymentCheckoutAvailable')
  && billing.includes('branch.nextInstallmentScheduleId') && billing.includes('!order.isBranchPurchase'),
  'Native Branch purchases must use the exact server-projected obligation and schedule, never a first-obligation fallback');
expect(billing.includes("rawOrderFormState === 'legacy' && !isBranchPurchase")
  && billing.includes("item.commercialOrderId !== commercialOrderId"),
  'A native purchase or mismatched obligation must never become a legacy checkout');
const workerMigration = await readFile(path.resolve(root, '../../supabase/migrations/20261226030000_c2_agreement_processing_worker.sql'), 'utf8');
const commercialGateway = await readFile(path.resolve(root, '../../supabase/functions/commercial-billing/index.ts'), 'utf8');
expect(!/^\$function\$$/m.test(workerMigration) && !/^as \$$/im.test(workerMigration),
  'Every copied PostgreSQL function definition must retain its terminating semicolon and valid dollar quote');
expect(billing.includes('<SellerTraySelect value={methodDrafts[branch.obligationId]') && !/<\s*select\b/.test(billing),
  'Branch commercial method selector must use the shared SellerTray control');
expect(billing.includes("action: 'select_payment_method'") && billing.includes('window.sessionStorage.setItem(storageKey, commandId)')
  && billing.includes('branch.paymentMethodChangeBlocked') && billing.includes('branch.availablePaymentMethods'),
  'Branch payment selection uses server-published methods and stable command identities');
expect(commercialGateway.includes('select_sellertray_commercial_payment_method_merchant')
  && commercialGateway.includes('p_actor_user_id: userId'),
  'The merchant selection gateway passes only the verified actor to the scoped command');
const branchPreview = await readFile(path.resolve(root, 'src/BranchSubscriptionPreview.tsx'), 'utf8');
expect(commercialGateway.includes("action === 'branch_plan_preview'")
  && commercialGateway.includes('nativeBranchPurchaseEnabled: false')
  && billing.includes('nativeBranchPurchaseEnabled === true')
  && branchPreview.includes("action: 'branch_plan_preview'")
  && branchPreview.includes('result.purchaseEnabled !== false')
  && !branchPreview.includes('create_initial_purchase'),
  'Native Branch comparison remains read-only and not exposed by default before the approved purchase cutover');
expect(branchPreview.includes('record(result.renewal).renewalEnabled !== false')
  && branchPreview.includes('rows(renewal.options)')
  && branchPreview.includes('General plan comparison (not a renewal offer)')
  && branchPreview.includes('subscriber_treatment_required'),
  'Renewal preview distinguishes server-governed offers from general plan comparison');
expect(branchPreview.includes('record(result.usageEvidence).quotaMeasurementVerified !== false')
  && branchPreview.includes('record(result.usageEvidence).enforcementReady !== false')
  && branchPreview.includes('Restrictive change — review required')
  && branchPreview.includes('Recorded AI order activity this term'),
  'Branch usage and proposed plan impacts remain read-only evidence, never inferred quota enforcement');
if (failures.length) {
  console.error('SellerTray billing runtime preflight failed:');
  for (const failure of failures) console.error(`- ${failure}`);
  process.exit(1);
}

console.log('SellerTray billing runtime preflight passed.');
