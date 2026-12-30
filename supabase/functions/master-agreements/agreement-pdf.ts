import { PDFDocument, rgb, type PDFFont, type PDFPage, type PDFPageDrawTextOptions } from 'npm:pdf-lib@1.17.1';
import fontkit from 'npm:@pdf-lib/fontkit@1.1.1';
import { agreementPdfFontBytes } from './agreement-pdf-fonts.ts';
import { extractText, getDocumentProxy } from 'npm:unpdf@1.9.1';

export type MasterSourceDocument = {
  filename: string;
  pdfSha256: string;
  byteSize: number;
  pageCount: number;
  bytes: Uint8Array;
};

export type AgreementPdfInput = {
  artifactKind: 'review_pdf' | 'executed_pdf';
  tenantId: string;
  packageId: string;
  packageFingerprint: string;
  generatedAt: string;
  // Exact standalone review bytes for newly confirmed archives; never re-render them.
  reviewedOrderFormPdf?: Uint8Array;
  masterAgreement: {
    id: string;
    versionCode: string;
    title: string;
    contentBody: string;
    contentSha256: string;
    effectiveFrom: string;
    sourceDocument?: MasterSourceDocument | null;
  };
  orderForm: {
    id: string;
    reference: string;
    title: string;
    templateVersion: string;
    renderedContent: string;
    contentSha256: string;
    commercialSnapshotSha256: string;
    commercialSnapshot: Record<string, unknown>;
    issuedAt: string;
  };
  masterAcceptance?: {
    acceptedLegalName: string;
    acceptedRole: string;
    acceptedAt: string;
    acceptedByUserId: string;
  } | null;
  orderFormConfirmation?: {
    confirmedLegalName: string;
    confirmedRole: string;
    confirmedAt: string;
    confirmedByUserId: string;
  } | null;
};

const A4: [number, number] = [595.28, 841.89];
const NAVY = rgb(16 / 255, 42 / 255, 67 / 255);
const GREEN = rgb(18 / 255, 183 / 255, 106 / 255);
const SLATE = rgb(71 / 255, 84 / 255, 103 / 255);
const LIGHT = rgb(248 / 255, 250 / 255, 252 / 255);
const LINE = rgb(228 / 255, 231 / 255, 236 / 255);

export async function inspectUploadedMasterPdf(bytes: Uint8Array): Promise<{ text: string; pageCount: number; pdfSha256: string }> {
  if (bytes.byteLength < 8 || bytes.byteLength > 8 * 1024 * 1024) {
    throw new Error('Reviewed Master Agreement PDF must be between 1 byte and 8 MB');
  }
  const signature = new TextDecoder().decode(bytes.slice(0, 5));
  if (signature !== '%PDF-') throw new Error('Upload a valid PDF document');

  // Keep the existing defensive runtime option; newer PDF.js typings omit it.
  const documentOptions = {
    maxImageSize: 16_777_216,
    isEvalSupported: false,
  };
  const pdf = await getDocumentProxy(bytes, documentOptions);
  if (pdf.numPages < 1 || pdf.numPages > 200) throw new Error('Reviewed Master Agreement PDF must contain between 1 and 200 pages');

  const extraction = await Promise.race([
    extractText(pdf, { mergePages: true }),
    new Promise<never>((_, reject) => setTimeout(() => reject(new Error('PDF text extraction timed out')), 12_000)),
  ]);
  // Preserve the runtime fallback for older extraction outputs while using the merged API.
  const extractedText = extraction.text as string | string[];
  const raw = typeof extractedText === 'string' ? extractedText : extractedText.join('\n\n');
  const text = normalizeExtractedText(raw);
  if (text.length < 120) {
    throw new Error('The uploaded PDF does not contain enough selectable legal text. Upload a text-based PDF rather than a scanned-image-only document.');
  }
  if (text.length > 200_000) throw new Error('Extracted Master Agreement text exceeds the 200,000 character publication limit');
  return { text, pageCount: pdf.numPages, pdfSha256: await sha256Hex(bytes) };
}

export async function buildAgreementPackagePdf(input: AgreementPdfInput): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const isReview = input.artifactKind === 'review_pdf';
  doc.setTitle(`${isReview ? input.orderForm.title : 'SellerTray Executed Agreement Package'} — ${input.orderForm.reference}`);
  doc.setAuthor('ProcessEdge Solutions Limited');
  doc.setSubject(`SellerTray ${isReview ? 'Order Form' : 'Agreement Package'} ${input.orderForm.reference}`);
  doc.setCreator('SellerTray governed agreement service');
  doc.setProducer('SellerTray governed agreement service');
  doc.setCreationDate(new Date(input.generatedAt));

  doc.registerFontkit(fontkit);
  const regular = await doc.embedFont(await agreementPdfFontBytes('regular'), { subset: true });
  const bold = await doc.embedFont(await agreementPdfFontBytes('bold'), { subset: true });
  const italic = await doc.embedFont(await agreementPdfFontBytes('italic'), { subset: true });

  // Merchant review is only the purchase-specific form, referencing the
  // independently accepted Master version and its immutable source hashes.
  if (isReview) {
    drawOrderForm(doc, regular, bold, input);
    drawIntegrityPage(doc, doc.addPage(A4), regular, bold, input);
  } else {
    if (!input.masterAcceptance || !input.orderFormConfirmation) {
      throw new Error('Executed Agreement Package PDF requires Master acceptance and Order Form confirmation evidence');
    }
    drawCover(doc.addPage(A4), regular, bold, input);
    if (input.masterAgreement.sourceDocument?.bytes?.byteLength) {
      const sourceDoc = await PDFDocument.load(input.masterAgreement.sourceDocument.bytes, { ignoreEncryption: false });
      const pages = await doc.copyPages(sourceDoc, sourceDoc.getPageIndices());
      for (const page of pages) doc.addPage(page);
    } else {
      drawTextSection(doc, regular, bold, 'MASTER AGREEMENT', input.masterAgreement.title, input.masterAgreement.contentBody);
    }
    if (input.reviewedOrderFormPdf) {
      const reviewed = await PDFDocument.load(input.reviewedOrderFormPdf, { ignoreEncryption: false });
      const pages = await doc.copyPages(reviewed, reviewed.getPageIndices());
      for (const page of pages) doc.addPage(page);
    } else {
      // Legacy confirmations retain their original archive semantics.
      drawOrderForm(doc, regular, bold, input);
      drawIntegrityPage(doc, doc.addPage(A4), regular, bold, input);
    }
    drawExecutionCertificate(doc, doc.addPage(A4), regular, bold, italic, input, input.reviewedOrderFormPdf ? await sha256Hex(input.reviewedOrderFormPdf) : undefined);
  }

  return doc.save({ useObjectStreams: true, addDefaultPage: false });
}

export async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return [...new Uint8Array(digest)].map((value) => value.toString(16).padStart(2, '0')).join('');
}

function normalizeExtractedText(value: string): string {
  return value
    .replace(/\u0000/g, '')
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line) => line.replace(/[\t ]+/g, ' ').trimEnd())
    .join('\n')
    .replace(/\n{4,}/g, '\n\n\n')
    .trim();
}

function drawCover(page: PDFPage, regular: PDFFont, bold: PDFFont, input: AgreementPdfInput) {
  const { width, height } = page.getSize();
  page.drawRectangle({ x: 0, y: height - 16, width, height: 16, color: GREEN });
  page.drawRectangle({ x: 0, y: height - 178, width, height: 162, color: NAVY });
  drawText(page, 'SellerTray', { x: 54, y: height - 82, size: 30, font: bold, color: rgb(1, 1, 1) });
  drawText(page, 'ProcessEdge Solutions Limited', { x: 55, y: height - 107, size: 10, font: regular, color: rgb(.86, .91, .95) });
  drawText(page, input.artifactKind === 'executed_pdf' ? 'EXECUTED AGREEMENT PACKAGE' : 'AGREEMENT PACKAGE', {
    x: 55, y: height - 144, size: 13, font: bold, color: GREEN,
  });

  let y = height - 238;
  drawText(page, input.masterAgreement.title, { x: 55, y, size: 21, font: bold, color: NAVY, maxWidth: width - 110 });
  y -= 44;
  const merchant = record(input.orderForm.commercialSnapshot.merchant);
  const facts = [
    ['Business', stringValue(merchant.business_name) || 'SellerTray Business'],
    ['Order Form', input.orderForm.reference],
    ['Master Agreement', `Version ${input.masterAgreement.versionCode}`],
    ['Package reference', shortHash(input.packageFingerprint, 24)],
    ['Prepared', formatDate(input.generatedAt)],
  ] as const;
  for (const [label, value] of facts) {
    drawText(page, label.toUpperCase(), { x: 55, y, size: 8, font: bold, color: GREEN });
    const lines = wrapText(regular, value, width - 230, 11);
    for (const [i, line] of lines.entries()) drawText(page, line, { x: 175, y: y - 1 - i * 14, size: 11, font: regular, color: SLATE });
    y -= Math.max(31, lines.length * 14 + 14);
  }

  y -= 18;
  page.drawRectangle({ x: 55, y: y - 82, width: width - 110, height: 82, color: LIGHT, borderColor: LINE, borderWidth: 1 });
  drawText(page, 'This document is a rendered copy of governed SellerTray agreement evidence.', {
    x: 70, y: y - 24, size: 10.5, font: bold, color: NAVY, maxWidth: width - 140,
  });
  drawText(page, 'The Agreement Package fingerprint binds the exact Master Agreement version, the exact Order Form and the server-governed commercial snapshot.', {
    x: 70, y: y - 45, size: 9.2, font: regular, color: SLATE, maxWidth: width - 140, lineHeight: 13,
  });
  drawText(page, 'ProcessEdge Solutions Limited · SellerTray', { x: 55, y: 38, size: 8.5, font: regular, color: SLATE });
}

function drawTextSection(doc: PDFDocument, regular: PDFFont, bold: PDFFont, eyebrow: string, title: string, text: string) {
  let page = doc.addPage(A4);
  let y = drawSectionHeader(page, bold, eyebrow, title);
  for (const paragraph of text.split(/\n\s*\n/)) {
    const clean = paragraph.trim();
    if (!clean) continue;
    const result = drawWrappedText(doc, page, regular, clean, 55, y, 485, 10.2, 14.5, SLATE);
    page = result.page;
    y = result.y - 11;
    if (y < 80) {
      page = doc.addPage(A4);
      y = drawSectionHeader(page, bold, eyebrow, `${title} (continued)`);
    }
  }
}

function drawOrderForm(doc: PDFDocument, regular: PDFFont, bold: PDFFont, input: AgreementPdfInput) {
  let page = doc.addPage(A4);
  let y = drawSectionHeader(page, bold, 'MERCHANT ORDER FORM', input.orderForm.title || 'SellerTray Order Form');
  const governing = drawWrappedText(doc, page, regular, `Governed by Master Agreement version ${input.masterAgreement.versionCode}. Review this Order Form separately; the Master Agreement is available independently.`, 55, y, 485, 9.5, 13, SLATE);
  page = governing.page; y = governing.y - 12;
  const snapshot = input.orderForm.commercialSnapshot;
  const merchant = record(snapshot.merchant);
  const settlement = record(snapshot.settlementTerms);
  const facts: [string, string][] = [
    ['Order Form reference', input.orderForm.reference],
    ['Template version', input.orderForm.templateVersion],
    ['Business', stringValue(merchant.business_name) || '—'],
    ['Business email', stringValue(merchant.business_email) || '—'],
    ['Business phone', stringValue(merchant.business_phone) || '—'],
    ['Commercial order', stringValue(snapshot.order_reference) || '—'],
    ['Order date', formatDate(stringValue(snapshot.ordered_at))],
    ['Order total', money(numberValue(snapshot.total_gross_amount), stringValue(snapshot.currency) || 'NGN')],
    ['Approved adjustments', money(numberValue(settlement.approvedAdjustmentAmount), stringValue(snapshot.currency) || 'NGN')],
    ['Net amount due', money(numberValue(settlement.netAmountDue), stringValue(snapshot.currency) || 'NGN')],
    ...(settlement.outstandingAmount != null ? [['Outstanding at issue', money(numberValue(settlement.outstandingAmount), stringValue(snapshot.currency) || 'NGN')] as [string, string]] : []),
  ];
  for (const [label, value] of facts) {
    if (y < 92) { page = doc.addPage(A4); y = drawSectionHeader(page, bold, 'MERCHANT ORDER FORM', 'Commercial particulars (continued)'); }
    drawText(page, label, { x: 55, y, size: 8.5, font: bold, color: GREEN });
    const result = drawWrappedText(doc, page, regular, value, 205, y - 1, 335, 10, 13, SLATE);
    page = result.page; y = Math.min(y - 24, result.y - 8);
  }

  const priceLines = array(snapshot.price_snapshots);
  if (priceLines.length) {
    y -= 9;
    drawText(page, 'PURCHASE LINES', { x: 55, y, size: 9, font: bold, color: NAVY });
    y -= 22;
    for (const item of priceLines) {
      const line = record(item);
      const description = stringValue(line.description) || `Line ${stringValue(line.line_no)}`;
      const quantity = numberValue(line.quantity);
      const currency = stringValue(line.currency) || stringValue(snapshot.currency) || 'NGN';
      const amount = money(numberValue(line.gross_amount), currency);
      const cycle = stringValue(line.billing_cycle);
      const branchId = stringValue(line.branch_id);
      const branch = branchId ? array(snapshot.branch_commitments).map(record).find(item => item.branch_id === branchId) : null;
      const branchName = stringValue(branch?.branch_name);
      const rowText = `${description}${branchName ? ' · Branch: ' + branchName : ''}${cycle ? ' · Billing: ' + cycle : ''} · Qty ${quantity} · Gross ${amount}`;
      const tax = line.tax_amount != null && line.net_amount != null
        ? `Net ${money(numberValue(line.net_amount), currency)} · Tax ${money(numberValue(line.tax_amount), currency)}${line.tax_rate_percent != null ? ' (' + numberValue(line.tax_rate_percent) + '%)' : ''}`
        : '';

      const result = drawWrappedText(doc, page, regular, rowText, 65, y, 470, 9.5, 13, SLATE);
      page = result.page; y = result.y - 8;
      if (tax) {
        const taxResult = drawWrappedText(doc, page, regular, tax, 65, y, 470, 9, 12, SLATE);
        page = taxResult.page; y = taxResult.y - 8;
      }
    }
  }

  // Render the immutable purchase snapshot, never live payment data. The C1
  // schedule and C2 per-Branch settlement schedules have different field names.
  ({ page, y } = drawPaymentCommitments(doc, page, regular, bold, y, snapshot));

  y -= 12;
  if (y < 165) {
    page = doc.addPage(A4);
    page.drawRectangle({ x: 0, y: page.getHeight() - 10, width: page.getWidth(), height: 10, color: GREEN });
    drawText(page, 'SellerTray', {x:55,y:page.getHeight()-42,size:15,font:bold,color:NAVY});
    y = page.getHeight() - 68;
  }
  drawText(page, 'ORDER FORM LEGAL WORDING', { x: 55, y, size: 9, font: bold, color: NAVY });
  y -= 24;
  for (const paragraph of input.orderForm.renderedContent.split(/\n\s*\n/)) {
    const clean = paragraph.trim();
    if (!clean) continue;
    const result = drawWrappedText(doc, page, regular, clean, 55, y, 485, 10, 14, SLATE);
    page = result.page; y = result.y - 10;
  }
}

function drawPaymentCommitments(doc: PDFDocument, page: PDFPage, regular: PDFFont, bold: PDFFont, y: number, snapshot: Record<string, unknown>): { page: PDFPage; y: number } {
  const currency = stringValue(snapshot.currency) || 'NGN';
  const installment = record(snapshot.installment);
  const commitments = array(snapshot.branch_commitments);
  if (!Object.keys(installment).length && !commitments.length) return { page, y };

  function heading(label: string) {
    if (y < 120) { page = doc.addPage(A4); y = drawSectionHeader(page, bold, 'MERCHANT ORDER FORM', 'Payment terms (continued)'); }
    drawText(page, label, { x: 55, y, size: 9, font: bold, color: NAVY });
    y -= 21;
  }
  function row(value: string) {
    const result = drawWrappedText(doc, page, regular, value, 65, y, 470, 9.5, 13, SLATE);
    page = result.page; y = result.y - 8;
  }
  function schedule(lines: unknown[], scheduleCurrency: string, legacy: boolean) {
    if (!lines.length) throw new Error('Agreement PDF cannot omit the recorded installment schedule');
    for (const raw of lines) {
      const line = record(raw);
      const number = legacy ? line.sequence_no : line.sequenceNo;
      const due = legacy ? line.amount_due : line.amountDue;
      const date = legacy ? line.due_at : line.dueAt;
      if (number == null || due == null || !Number.isFinite(Number(due))) throw new Error('Agreement PDF installment evidence is incomplete');
      const percentage = line.percentage != null ? ` · ${numberValue(line.percentage)}%` : '';
      const dueDate = date == null ? 'No fixed calendar date recorded' : formatDate(stringValue(date));
      row(`Installment ${numberValue(number)}${percentage} · ${money(numberValue(due), scheduleCurrency)} · ${dueDate}`);
      if (!legacy && line.contractAmountDue != null && numberValue(line.contractAmountDue) !== numberValue(due)) {
        row(`Original contractual amount: ${money(numberValue(line.contractAmountDue), scheduleCurrency)}`);
      }
    }
  }

  y -= 12;
  heading('PAYMENT TERMS AND INSTALLMENT SCHEDULE');
  if (Object.keys(installment).length) {
    const code = stringValue(installment.structure_code);
    const obligationCurrency = stringValue(installment.currency) || currency;
    if (code) row(`Payment structure: ${code === 'two_installment_70_30' ? 'Two installments (70% / 30%)' : code.replace(/_/g, ' ')}`);
    if (installment.obligated_amount != null) row(`Original obligation: ${money(numberValue(installment.obligated_amount), obligationCurrency)}`);
    schedule(array(installment.schedule), obligationCurrency, true);
  }
  for (const raw of commitments) {
    const branch = record(raw);
    const settlement = record(branch.settlement);
    const cycle = stringValue(branch.billing_cycle);
    const branchCurrency = stringValue(settlement.currency) || currency;
    heading(`BRANCH: ${stringValue(branch.branch_name) || stringValue(branch.branch_id)}`);
    if (cycle) row(`Billing cycle: ${cycle}`);
    if (typeof branch.setup_required === 'boolean') row(`Setup required: ${branch.setup_required ? 'Yes' : 'No'}`);
    const template = stringValue(branch.installment_template_code);
    const version = branch.installment_template_version;
    if (template) row(`Installment terms: ${template}${version == null ? '' : ' · Version ' + String(version)}`);
    for (const [label, key] of [['Gross commitment', 'grossAmount'], ['Approved adjustments', 'approvedAdjustmentAmount'], ['Net amount due', 'netAmountDue'], ['Outstanding at issue', 'outstandingAmount']] as const) {
      if (settlement[key] != null) row(`${label}: ${money(numberValue(settlement[key]), branchCurrency)}`);
    }
    schedule(array(settlement.schedule), branchCurrency, false);
  }
  return { page, y };
}

function drawIntegrityPage(doc: PDFDocument, page: PDFPage, regular: PDFFont, bold: PDFFont, input: AgreementPdfInput) {
  const y0 = drawSectionHeader(page, bold, 'VERIFICATION', 'Agreement Package integrity');
  let y = y0;
  const source = input.masterAgreement.sourceDocument;
  const rows: [string, string][] = [
    ['Agreement Package ID', input.packageId],
    ['Package fingerprint', input.packageFingerprint],
    ['Master version', input.masterAgreement.versionCode],
    ...(input.masterAcceptance ? [['Master accepted at', formatDate(input.masterAcceptance.acceptedAt)] as [string, string]] : []),
    ['Master content SHA-256', input.masterAgreement.contentSha256],
    ...(source ? [
      ['Reviewed source PDF', source.filename],
      ['Reviewed source PDF SHA-256', source.pdfSha256],
    ] as [string, string][] : []),
    ['Order Form reference', input.orderForm.reference],
    ['Order Form SHA-256', input.orderForm.contentSha256],
    ['Commercial snapshot SHA-256', input.orderForm.commercialSnapshotSha256],
  ];
  for (const [label, value] of rows) {
    drawText(page, label.toUpperCase(), { x: 55, y, size: 7.7, font: bold, color: GREEN });
    const result = drawWrappedText(doc, page, regular, value, 55, y - 18, 485, 9, 12.5, SLATE);
    y = result.y - 13;
  }
  page.drawRectangle({ x: 55, y: 82, width: 485, height: 86, color: LIGHT, borderColor: LINE, borderWidth: 1 });
  drawText(page, 'Verification reference', { x: 70, y: 139, size: 8.5, font: bold, color: GREEN });
  drawText(page, `ST-AGR-${shortHash(input.packageFingerprint, 20).toUpperCase()}`, { x: 70, y: 117, size: 14, font: bold, color: NAVY });
  drawText(page, 'SellerTray validates this package from immutable server evidence, not from the appearance of this PDF alone.', {
    x: 70, y: 95, size: 8.5, font: regular, color: SLATE, maxWidth: 455,
  });
}

function drawExecutionCertificate(doc: PDFDocument, page: PDFPage, regular: PDFFont, bold: PDFFont, italic: PDFFont, input: AgreementPdfInput, reviewedPdfSha256?: string) {
  const acceptance = input.masterAcceptance!;
  const confirmation = input.orderFormConfirmation!;
  let y = drawSectionHeader(page, bold, 'ELECTRONIC EXECUTION', 'Electronic Execution Certificate');
  drawText(page, 'This certificate records authenticated SellerTray execution evidence for this Agreement Package.', {
    x: 55, y, size: 10.5, font: regular, color: SLATE, maxWidth: 485,
  });
  y -= 44;
  const rows: [string, string][] = [
    ['Business representative', confirmation.confirmedLegalName],
    ['Merchant authority', roleLabel(confirmation.confirmedRole)],
    ['Master Agreement accepted', formatDate(acceptance.acceptedAt)],
    ['Order Form confirmed', formatDate(confirmation.confirmedAt)],
    ['Master acceptance actor', acceptance.acceptedByUserId],
    ['Order Form confirmation actor', confirmation.confirmedByUserId],
    ['Package fingerprint', input.packageFingerprint],
    ...(reviewedPdfSha256 ? [['Reviewed Order Form SHA-256', reviewedPdfSha256] as [string, string]] : []),
    ['Verification reference', `ST-AGR-${shortHash(input.packageFingerprint, 20).toUpperCase()}`],
  ];
  for (const [label, value] of rows) {
    drawText(page, label, { x: 55, y, size: 8.5, font: bold, color: GREEN });
    const result = drawWrappedText(doc, page, regular, value, 205, y, 335, 9.5, 13, SLATE);
    y = Math.min(y - 28, result.y - 8);
  }

  y -= 22;
  page.drawRectangle({ x: 55, y: y - 104, width: 485, height: 104, color: LIGHT, borderColor: LINE, borderWidth: 1 });
  drawText(page, confirmation.confirmedLegalName, { x: 74, y: y - 39, size: 18, font: italic, color: NAVY, maxWidth: 440 });
  page.drawLine({ start: { x: 74, y: y - 58 }, end: { x: 315, y: y - 58 }, thickness: 1, color: SLATE });
  drawText(page, 'Authenticated electronic signature', { x: 74, y: y - 76, size: 8.5, font: regular, color: SLATE });
  drawText(page, formatDate(confirmation.confirmedAt), { x: 74, y: y - 91, size: 8.5, font: regular, color: SLATE });

  drawText(page, 'The typed signature is presentation. Legal evidence is the authenticated identity, merchant authority, immutable hashes, package fingerprint, command evidence and server timestamps.', {
    x: 55, y: 52, size: 8.2, font: regular, color: SLATE, maxWidth: 485, lineHeight: 11,
  });
}

function drawSectionHeader(page: PDFPage, bold: PDFFont, eyebrow: string, title: string): number {
  const { height, width } = page.getSize();
  page.drawRectangle({ x: 0, y: height - 10, width, height: 10, color: GREEN });
  drawText(page, 'SellerTray', { x: 55, y: height - 52, size: 15, font: bold, color: NAVY });
  drawText(page, eyebrow, { x: 55, y: height - 88, size: 8.5, font: bold, color: GREEN });
  drawText(page, title, { x: 55, y: height - 116, size: 18, font: bold, color: NAVY, maxWidth: width - 110 });
  page.drawLine({ start: { x: 55, y: height - 138 }, end: { x: width - 55, y: height - 138 }, thickness: 1, color: LINE });
  return height - 166;
}

// PDF-lib's custom fonts can otherwise render unsupported characters as .notdef.
const fontCharacterSets = new WeakMap<PDFFont, Set<number>>();
function assertDrawableText(font: PDFFont, value: string) {
  let characters = fontCharacterSets.get(font);
  if (!characters) { characters = new Set(font.getCharacterSet()); fontCharacterSets.set(font, characters); }
  for (const character of value) {
    const point = character.codePointAt(0)!;
    if (character !== '\n' && character !== '\r' && character !== '\t' && !characters.has(point)) {
      throw new Error('Agreement PDF contains an unsupported character. Contact SellerTray support to preserve the exact legal text.');
    }
  }
}
function drawText(page: PDFPage, value: string, options: PDFPageDrawTextOptions & { font: PDFFont }) {
  assertDrawableText(options.font, value);
  page.drawText(value, options);
}

function drawWrappedText(doc: PDFDocument, page: PDFPage, font: PDFFont, text: string, x: number, y: number, maxWidth: number, size: number, lineHeight: number, color: ReturnType<typeof rgb>): { page: PDFPage; y: number } {
  let currentPage = page;
  let currentY = y;
  assertDrawableText(font, text);
  const lines = wrapText(font, text, maxWidth, size);
  for (const line of lines) {
    if (currentY < 62) {
      currentPage = doc.addPage(A4);
      currentY = currentPage.getHeight() - 62;
    }
    drawText(currentPage, line, { x, y: currentY, size, font, color });
    currentY -= lineHeight;
  }
  return { page: currentPage, y: currentY };
}

function wrapText(font: PDFFont, text: string, maxWidth: number, size: number): string[] {
  const output: string[] = [];
  for (const rawLine of text.replace(/\r/g, '').split('\n')) {
    const line = rawLine.trim();
    if (!line) { output.push(''); continue; }
    const words = line.split(/\s+/);
    let current = '';
    for (const word of words) {
      const candidate = current ? `${current} ${word}` : word;
      if (font.widthOfTextAtSize(candidate, size) <= maxWidth) {
        current = candidate;
        continue;
      }
      if (current) output.push(current);
      current = '';
      for (const character of word) {
        if (current && font.widthOfTextAtSize(current + character, size) > maxWidth) {
          output.push(current);
          current = '';
        }
        current += character;
      }
    }
    if (current) output.push(current);
  }
  return output;
}

function record(value: unknown): Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Record<string, unknown> : {};
}
function array(value: unknown): unknown[] { return Array.isArray(value) ? value : []; }
function stringValue(value: unknown): string { return typeof value === 'string' ? value : ''; }
function numberValue(value: unknown): number { const parsed = typeof value === 'number' ? value : Number(value); return Number.isFinite(parsed) ? parsed : 0; }
function shortHash(value: string, length: number) { return value.replace(/[^0-9a-f]/gi, '').slice(0, length); }
function roleLabel(value: string) { return value === 'owner' ? 'Business Owner' : value === 'manager' ? 'Authorised Manager' : value; }
function formatDate(value: string) {
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? '—' : new Intl.DateTimeFormat('en-NG', { dateStyle: 'long', timeStyle: 'short', timeZone: 'Africa/Lagos' }).format(date);
}
function money(value: number, currency: string) {
  // ISO currency codes preserve the exact currency and amount across locales.
  try { return new Intl.NumberFormat('en-NG', { style: 'currency', currency, currencyDisplay: 'code', maximumFractionDigits: 2 }).format(value); }
  catch { return `${currency} ${value.toFixed(2)}`; }
}

