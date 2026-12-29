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
    const content = (typeof extracted.text === 'string' ? extracted.text : extracted.text.join(' ')).replace(/\s+/g, ' ');
    for (const expected of ['Reviewed Master Agreement source', 'NGN 15,000.00', 'NGN 10,000.00', 'NGN 5,000.00', 'NGN 0.00', 'This purchase is governed by the reviewed Master Agreement.']) {
      assert(content.includes(expected), `Missing PDF evidence: ${expected}`);
    }
    assert(content.includes('Electronic Execution Certificate') === (artifactKind === 'executed_pdf'), 'Execution certificate must only appear after confirmation');
  });
}
