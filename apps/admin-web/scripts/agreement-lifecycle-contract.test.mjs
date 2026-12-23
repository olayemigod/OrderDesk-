import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import assert from 'node:assert/strict';
import test from 'node:test';

const read = (path) => readFileSync(resolve(import.meta.dirname, '../..', path), 'utf8');
const workspace = read('admin-web/src/AdminWorkspace.tsx');
const selector = read('admin-web/src/MerchantSelector.tsx');
const commercial = read('admin-web/src/CommercialAdminWorkspaces.tsx');
const lifecycle = read('admin-web/src/AgreementLifecycleManagement.tsx');
const masterGateway = read('../supabase/functions/master-agreements/index.ts');
const masterAuthority = read('../supabase/migrations/20261026060117_universal_master_agreement_authority.sql');
const pdfOnlyPublication = read('../supabase/migrations/20261030233000_master_agreement_pdf_only_publication.sql');
const oa5PreactivationRepair = read('../supabase/migrations/20261103181500_oa5_pre_activation_device_setup_and_agreement_history.sql');

test('focused Agreements destination owns universal governance while Merchant selectors stay pure', () => {
  assert.match(workspace, /import AgreementLifecycleManagement/);
  assert.match(workspace, /case 'commercial\/agreements'/);
  assert.match(workspace, /<AgreementLifecycleManagement session=\{session\} tenantId=\{tenantId \?\? ''\}/);
  assert.doesNotMatch(commercial, /import AgreementLifecycleManagement/);
  assert.doesNotMatch(commercial, /<AgreementLifecycleManagement/);
  assert.match(selector, /showCommercialPortfolio === true/);
  assert.doesNotMatch(selector, /showCommercialPortfolio \?\? mode === 'single'/);
});

test('Agreements workspace publishes one reviewed universal PDF and reviews Business acceptance only', () => {
  assert.match(lifecycle, /'master-agreements'/);
  assert.match(lifecycle, /action: 'admin_get'/);
  assert.match(lifecycle, /action: 'admin_publish_pdf'/);
  assert.match(lifecycle, /sourceFileName: sourcePdf\.name/);
  assert.match(lifecycle, /sourcePdfBase64/);
  assert.match(lifecycle, /commandId: crypto\.randomUUID\(\)/);
  assert.match(lifecycle, /accept="application\/pdf,\.pdf"/);
  assert.match(lifecycle, /MAX_MASTER_PDF_BYTES = 8 \* 1024 \* 1024/);
  assert.match(lifecycle, /state\?\.canPublish/);
  assert.match(lifecycle, /All SellerTray Businesses/);
  assert.match(lifecycle, /Merchant-specific commercial terms remain in governed Order Forms/);
  assert.match(lifecycle, /not tied to a commercial order, installment, Branch, Order Form confirmation or payment/);
  assert.doesNotMatch(lifecycle, /action: 'admin_publish'/);
  assert.doesNotMatch(lifecycle, /action: 'admin_issue'/);
  assert.doesNotMatch(lifecycle, /supersedesAgreementId|commercialOrderId|installmentObligationId/);
  assert.doesNotMatch(lifecycle, /accept_sellertray_commercial_agreement/);
});

test('shared Master Agreement authority is platform-wide and retires current-path order agreements', () => {
  assert.match(masterAuthority, /create table public\.sellertray_master_agreement_versions/);
  assert.match(masterAuthority, /create table public\.sellertray_master_agreement_acceptances/);
  assert.match(masterAuthority, /unique \(tenant_id,agreement_version_id\)/);
  assert.match(masterAuthority, /sellertray_master_agreement_accepted_at/);
  assert.match(masterAuthority, /Legacy order-bound agreement acceptance is retired/);
  assert.match(masterAuthority, /Legacy merchant\/order-specific agreement issuance is retired/);
  assert.match(masterAuthority, /prevent_sellertray_master_agreement_version_mutation/);
  assert.match(masterAuthority, /prevent_sellertray_master_agreement_acceptance_mutation/);
});

test('Master Agreement Admin gateway enforces verified reviewed-PDF publication authority', () => {
  assert.match(masterGateway, /action === 'admin_get'/);
  assert.match(masterGateway, /jwtAal\(token\) !== 'aal2'/);
  assert.match(masterGateway, /action === 'admin_publish_pdf'/);
  assert.match(masterGateway, /inspectUploadedMasterPdf/);
  assert.match(masterGateway, /publish_sellertray_master_agreement_pdf_admin/);
  assert.match(masterGateway, /master-sources\/\$\{commandId\}\/source\.pdf/);
  assert.doesNotMatch(masterGateway, /issue_sellertray_commercial_agreement_admin/);
  assert.doesNotMatch(masterGateway, /accept_sellertray_commercial_agreement/);
});

test('legacy text-only publication is no longer directly executable by service_role', () => {
  assert.match(pdfOnlyPublication, /revoke execute on function public\.publish_sellertray_master_agreement_admin/);
  assert.match(pdfOnlyPublication, /from service_role/);
  assert.match(pdfOnlyPublication, /grant execute on function public\.publish_sellertray_master_agreement_pdf_admin/);
  assert.match(pdfOnlyPublication, /to service_role/);
});

test('agreement lifecycle does not invent commercial, refund, guarantee or entitlement policy', () => {
  assert.doesNotMatch(lifecycle, /dueAt|past_due|grace|refundAmount|guaranteeStatus|current_period_end|tenant_subscriptions/);
  assert.match(lifecycle, /Published versions are immutable and remain available for legal history/);
  assert.match(lifecycle, /Publish one reviewed, immutable Master Agreement PDF for the entire SellerTray platform/);
  assert.match(lifecycle, /review-only for Master Agreement publication/);
});


test('merchant-context Master history is accepted-only while published platform legal versions remain available', () => {
  assert.match(lifecycle, /acceptedVersionIds/);
  assert.match(lifecycle, /new Set\(state\?\.acceptedVersionIds \?\? \[\]\)/);
  assert.match(lifecycle, /platformVersions\.filter\(\(version\) => acceptedIds\.has\(version\.id\)\)/);
  assert.match(lifecycle, /historyScope === 'merchant'/);
  assert.match(lifecycle, /Accepted Master Agreement versions/);
  assert.match(lifecycle, /Platform versions/);
  assert.match(lifecycle, /'Awaiting acceptance'|Pending current acceptance|pending current acceptance|Pending current/);
  assert.match(lifecycle, /quarantined/);
  assert.match(oa5PreactivationRepair, /get_sellertray_master_agreement_admin/);
  assert.match(oa5PreactivationRepair, /'acceptedVersionIds',case when p_tenant_id is null/);
  assert.match(oa5PreactivationRepair, /sellertray_master_agreement_acceptances a/);
  assert.match(oa5PreactivationRepair, /a\.tenant_id=p_tenant_id/);
  assert.match(oa5PreactivationRepair, /'versions',v_versions/);
});

test('pre-C2 device preparation never broadens commerce subscription write permission', () => {
  for (const command of ['save_sellertray_register', 'save_sellertray_printer', 'save_sellertray_printer_receipt_settings']) {
    assert.match(oa5PreactivationRepair, new RegExp('create or replace function public\\.' + command + '\\(', 'i'));
  }
  assert.match(oa5PreactivationRepair, /sellertray_business_is_preparing\(p_tenant_id\)/);
  assert.match(oa5PreactivationRepair, /t\.retired_at is null/);
  assert.doesNotMatch(oa5PreactivationRepair, /create or replace function public\.orderdesk_subscription_can_write/);
});


test('Master Agreement Admin reads require AAL2 before overview and never call deprecated text publisher', () => {
  const aalGate = masterGateway.indexOf("if (jwtAal(token) !== 'aal2')");
  const adminRead = masterGateway.indexOf("if (action === 'admin_get')");
  assert.ok(aalGate >= 0 && adminRead > aalGate);
  assert.doesNotMatch(masterGateway, /rpc<string>\('publish_sellertray_master_agreement_admin'/);
  assert.match(masterGateway, /access\.canPublish !== true/);
});

test('C2 PDF recovery uses the Order Form pinned required Master instead of today’s version', () => {
  assert.match(masterGateway, /required_master_agreement_version_id/);
  assert.match(masterGateway, /const requiredMasterId = pinnedMasterId \?\? currentMasterId/);
  assert.match(masterGateway, /p_master_agreement_version_id: requiredMasterId/);
  assert.match(masterGateway, /packageRow\.master_agreement_version_id !== pinnedMasterId/);
});


test('Reviewed PDF publication never removes the command-keyed artifact after an ambiguous publication result', () => {
  assert.match(masterGateway, /await uploadSourcePdf\(storagePath, pdfBytes, inspected\.pdfSha256\)/);
  assert.doesNotMatch(masterGateway, /remove\(\[storagePath\]\)/);
});
