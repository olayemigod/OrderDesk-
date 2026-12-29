import { PDFDocument, StandardFonts } from 'npm:pdf-lib@1.17.1';
import { extractText, getDocumentProxy } from 'npm:unpdf@1.9.1';
import { buildAgreementPackagePdf, sha256Hex, type AgreementPdfInput } from './agreement-pdf.ts';

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

async function fixture(): Promise<AgreementPdfInput> {
  const master = await PDFDocument.create();
  const font = await master.embedFont(StandardFonts.Helvetica);
  master.addPage().drawText('Reviewed Master Agreement source', { font });
  const bytes = await master.save();
  return {
    artifactKind: 'review_pdf',
    tenantId: 'test-merchant',
    packageId: 'test-package',
    packageFingerprint: 'a'.repeat(64),
    generatedAt: '2026-12-29T12:00:00Z',
    masterAgreement: {
      id: 'master-test', versionCode: 'v1.0', title: 'SellerTray Master Agreement',
      contentBody: 'Reviewed Master Agreement source', contentSha256: 'b'.repeat(64),
      effectiveFrom: '2026-12-29T00:00:00Z',
      sourceDocument: { filename: 'master.pdf', pdfSha256: await sha256Hex(bytes), byteSize: bytes.length, pageCount: 1, bytes },
    },
    orderForm: {
      id: 'form-test', reference: 'ST-OF-TEST', title: 'SellerTray Order Form',
      templateVersion: 'v1.0-s9', renderedContent: 'This purchase is governed by the reviewed Master Agreement.',
      contentSha256: 'c'.repeat(64), commercialSnapshotSha256: 'd'.repeat(64),
      issuedAt: '2026-12-29T12:00:00Z',
      commercialSnapshot: {
        merchant: { business_name: 'Synthetic QA Merchant', business_email: 'qa@example.invalid' },
        order_reference: 'ST-FIRST-TEST', ordered_at: '2026-12-29T12:00:00Z', currency: 'NGN',
        total_gross_amount: 15000,
        settlementTerms: { approvedAdjustmentAmount: 0, netAmountDue: 15000 },
        price_snapshots: [
          { description: 'SellerTray Business', currency: 'NGN', quantity: 1, gross_amount: 10000 },
          { description: 'Branch setup · Main Branch', currency: 'NGN', quantity: 1, gross_amount: 5000 },
        ],
      },
    },
    masterAcceptance: { acceptedLegalName: 'QA Owner', acceptedRole: 'owner', acceptedAt: '2026-12-29T11:59:00Z', acceptedByUserId: 'qa-owner' },
    orderFormConfirmation: { confirmedLegalName: 'QA Owner', confirmedRole: 'owner', confirmedAt: '2026-12-29T12:00:00Z', confirmedByUserId: 'qa-owner' },
  };
}

for (const artifactKind of ['review_pdf', 'executed_pdf'] as const) {
  Deno.test(`NGN ${artifactKind} renders exact commercial totals and retained source PDF`, async () => {
    const input = await fixture();
    const bytes = await buildAgreementPackagePdf({ ...input, artifactKind });
    const pdf = await getDocumentProxy(bytes);
    const extracted = await extractText(pdf, { mergePages: true });
    const content = extracted.text.replace(/\s+/g, ' ');
    for (const expected of ['Reviewed Master Agreement source', 'NGN 15,000.00', 'NGN 10,000.00', 'NGN 5,000.00', 'NGN 0.00', 'This purchase is governed by the reviewed Master Agreement.']) {
      assert(content.includes(expected), `Missing PDF evidence: ${expected}`);
    }
    assert(content.includes('Electronic Execution Certificate') === (artifactKind === 'executed_pdf'), 'Execution certificate must only appear after confirmation');
  });
}


async function extractedPdf(input: AgreementPdfInput): Promise<string> {
  const bytes = await buildAgreementPackagePdf(input);
  const pdf = await getDocumentProxy(bytes);
  const result = await extractText(pdf, { mergePages: true });
  return result.text.normalize('NFC').replace(/\s+/g, ' ');
}
for (const artifactKind of ['review_pdf', 'executed_pdf'] as const) {
  Deno.test(`C1 ${artifactKind} discloses exact installment terms, yearly billing, tax and legal names`, async () => {
    const input = await fixture();
    input.artifactKind = artifactKind;
    const snapshot = input.orderForm.commercialSnapshot;
    snapshot.merchant = { business_name: 'Ọ̀nà Sample Trading Ltd', business_email: 'qa@example.invalid' };
    snapshot.settlementTerms = { approvedAdjustmentAmount: 0, netAmountDue: 15000, outstandingAmount: 15000 };
    snapshot.price_snapshots = [
      { description: 'SellerTray Business', currency: 'NGN', billing_cycle: 'yearly', quantity: 1, gross_amount: 10000, net_amount: 9302.30, tax_amount: 697.70, tax_rate_percent: 7.5 },
      { description: 'Branch setup · Main Branch', currency: 'NGN', quantity: 1, gross_amount: 5000, net_amount: 4651.16, tax_amount: 348.84, tax_rate_percent: 7.5 }
    ];
    snapshot.installment = { structure_code: 'two_installment_70_30', currency: 'NGN', obligated_amount: 15000, schedule: [
      { sequence_no: 1, percentage: 70, amount_due: 10500, due_at: null },
      { sequence_no: 2, percentage: 30, amount_due: 4500, due_at: null }
    ] };
    input.masterAcceptance!.acceptedLegalName = 'Adéṣọlá Test';
    input.orderFormConfirmation!.confirmedLegalName = 'Adéṣọlá Test';
    const content = await extractedPdf(input);
    for (const expected of ['Ọ̀nà Sample Trading Ltd', 'Billing: yearly', 'NGN 9,302.30', 'NGN 697.70', 'NGN 348.84', 'Installment 1 · 70% · NGN 10,500.00', 'Installment 2 · 30% · NGN 4,500.00', 'No fixed calendar date recorded', 'NGN 15,000.00', 'Reviewed Master Agreement source']) {
      assert(content.includes(expected.normalize('NFC')), `Missing C1 PDF evidence: ${expected}`);
    }
    assert(content.includes('Adéṣọlá Test') === (artifactKind === 'executed_pdf'), 'Signer appears only on executed artifact');
  });
  Deno.test(`C2 ${artifactKind} discloses each branch schedule without mixing obligations`, async () => {
    const input = await fixture();
    input.artifactKind = artifactKind;
    input.orderForm.commercialSnapshot.branch_commitments = [
      { branch_name: 'Main Branch', billing_cycle: 'yearly', setup_required: true, installment_template_code: '70_30', installment_template_version: 1,
        settlement:{ currency:'NGN', grossAmount:10000, approvedAdjustmentAmount:0, netAmountDue:10000, outstandingAmount:10000, schedule:[
          { sequenceNo:1, percentage:70, amountDue:7000, contractAmountDue:7000, dueAt:null },
          { sequenceNo:2, percentage:30, amountDue:3000, contractAmountDue:3000, dueAt:'2027-01-31T12:00:00Z' }
        ] } },
      { branch_name:'East Branch', billing_cycle:'monthly', setup_required:false, installment_template_code:'fixed', installment_template_version:2,
        settlement:{ currency:'NGN', grossAmount:5000, approvedAdjustmentAmount:100, netAmountDue:4900, outstandingAmount:4900, schedule:[
          { sequenceNo:1, percentage:null, amountDue:4900, contractAmountDue:5000, dueAt:null }
        ] } }
    ];
    const content = await extractedPdf(input);
    for(const expected of ['BRANCH: Main Branch','Billing cycle: yearly','Installment 1 · 70% · NGN 7,000.00','Installment 2 · 30% · NGN 3,000.00','31 January 2027','BRANCH: East Branch','Billing cycle: monthly','Installment 1 · NGN 4,900.00','Original contractual amount: NGN 5,000.00']) {
      assert(content.includes(expected), `Missing C2 PDF evidence: ${expected}`);
    }
    assert(content.indexOf('BRANCH: Main Branch') < content.indexOf('NGN 7,000.00') && content.indexOf('NGN 7,000.00') < content.indexOf('BRANCH: East Branch') && content.indexOf('BRANCH: East Branch') < content.indexOf('NGN 4,900.00', content.indexOf('BRANCH: East Branch')), 'Branch schedules must stay grouped');
  });
}
Deno.test('unsupported legal-name character and missing schedule fail closed', async () => {
  const unsupported = await fixture();
  unsupported.orderForm.commercialSnapshot.merchant = { business_name: 'Merchant 🦄' };
  try { await buildAgreementPackagePdf(unsupported); throw Error('unexpected success'); }
  catch (error) { assert(String(error).includes('unsupported character'), 'Must reject rather than silently change the legal name'); }
  const incomplete = await fixture();
  incomplete.orderForm.commercialSnapshot.installment = { currency: 'NGN', obligated_amount: 15000, schedule: [] };
  try { await buildAgreementPackagePdf(incomplete); throw Error('unexpected success'); }
  catch (error) { assert(String(error).includes('cannot omit the recorded installment schedule'), 'Missing contractual schedule must fail closed'); }
});

import { currentReviewEvidence, revisionedPdfPath } from './agreement-review-pdf.ts';
Deno.test('confirmation evidence binds the new immutable PDF revision, package and exact PDF hash', () => {
  const tenant = 'tenant'; const pkg = 'package'; const fingerprint = 'a'.repeat(64);
  const current = { id: 'artifact', storage_path: revisionedPdfPath(tenant,pkg,'review_pdf'), package_fingerprint:fingerprint, pdf_sha256:'b'.repeat(64) };
  const evidence = currentReviewEvidence(current,tenant,pkg,fingerprint);
  assert(evidence.reviewed_pdf_artifact_id === 'artifact' && evidence.reviewed_pdf_sha256 === 'b'.repeat(64), 'Exact artifact evidence must be bound');
  for(const rejected of [null, {...current,storage_path:tenant+'/'+pkg+'/review_pdf.pdf'}, {...current,storage_path:revisionedPdfPath(tenant,'other-package','review_pdf')}, {...current,package_fingerprint:'c'.repeat(64)}, {...current,pdf_sha256:'invalid'}]) {
    try { currentReviewEvidence(rejected,tenant,pkg,fingerprint); throw Error('unexpected success'); }
    catch(error) { assert(String(error).includes('Review the corrected current Order Form PDF'), 'Reject missing, old, wrong package or invalid hash evidence'); }
  }
});
