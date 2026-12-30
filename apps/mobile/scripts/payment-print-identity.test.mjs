import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { choosePaymentPrintIdentity } from '../../../supabase/functions/printer/payment-print-identity.ts';
import { buildEscPosPrintBytes } from '../src/printing/escPosReceipt.ts';

const tenantId = 'tenant-a';
const orderId = 'order-a';
const invoice = { id: 'invoice-id', currency: 'NGN', amount: 12500, document_reference: 'ST/QFP/INV/000001' };
const payment = { id: 'ebd59a0e-ec1c-4786-9511-879d17099787', currency: 'NGN', amount: 12500, status: 'confirmed', exception_state: 'none', confirmed_at: '2026-12-30T16:02:36Z' };
const receipt = { id: 'receipt-id', tenant_id: tenantId, order_id: orderId, payment_id: payment.id, document_type: 'receipt', status: 'issued',
  document_reference: 'ST/QFP/RCP/000001', currency: 'NGN', amount: 12500, issued_at: '2026-12-30T16:02:37Z' };
const input = { tenantId, orderId, paymentStatus: 'paid', confirmedCount: 1, invoice, payment, receipt };

function assertAcknowledgement(result) {
  assert.equal(result.financialDocumentId, invoice.id);
  assert.equal(result.financialDocumentBasis, 'invoice_payment_evidence');
  assert.equal(result.receiptReference, null);
  assert.equal(result.invoiceReference, invoice.document_reference);
  assert.equal(result.issuedAt, payment.confirmed_at);
}

test('exact single payment links immutable issued receipt rather than invoice and uses issued date', () => {
  const result = choosePaymentPrintIdentity(input);
  assert.deepEqual(result, { financialDocumentId: receipt.id, financialDocumentBasis: 'issued_receipt',
    receiptReference: receipt.document_reference, invoiceReference: invoice.document_reference, issuedAt: receipt.issued_at });
});

test('partial and multiple collections cannot claim the aggregate full-order receipt', () => {
  assertAcknowledgement(choosePaymentPrintIdentity({ ...input, paymentStatus: 'partially_paid', receipt: null }));
  assertAcknowledgement(choosePaymentPrintIdentity({ ...input, confirmedCount: 2 }));
  assertAcknowledgement(choosePaymentPrintIdentity({ ...input, confirmedCount: 2, payment: { ...payment, amount: 4500 } }));
  assertAcknowledgement(choosePaymentPrintIdentity({ ...input, confirmedCount: null }));
});

test('stale, foreign, conflicting and malformed documents cannot borrow receipt identity', () => {
  for (const change of [
    { tenant_id: 'tenant-b' }, { order_id: 'order-b' }, { payment_id: 'other-payment' },
    { document_type: 'invoice' }, { status: 'void' }, { currency: 'USD' }, { amount: 12500.01 },
    { amount: '12500.001' }, { document_reference: '' }, { document_reference: invoice.document_reference },
    { id: invoice.id }, { issued_at: null }, { issued_at: 'invalid' },
  ]) assertAcknowledgement(choosePaymentPrintIdentity({ ...input, receipt: { ...receipt, ...change } }));
  assertAcknowledgement(choosePaymentPrintIdentity({ ...input, paymentStatus: 'verification_required' }));
  assertAcknowledgement(choosePaymentPrintIdentity({ ...input, payment: { ...payment, amount: null } }));
  for (const change of [{ status: 'pending_verification' }, { exception_state: 'disputed' }]) {
    assert.throws(() => choosePaymentPrintIdentity({ ...input, payment: { ...payment, ...change } }), /Confirmed collection/);
  }
});

const baseSnapshot = {
  formatVersion: 1, documentType: 'payment_receipt', businessName: 'QA Business', businessEmail: null, businessPhone: null,
  branchName: 'Main Branch', cashierName: null, orderReference: 'QFP/000001', paymentId: payment.id,
  paymentReference: null, issuedAt: payment.confirmed_at, customerName: 'Walk-in Customer', customerPhone: null,
  currency: 'NGN', amountReceived: 12500, paymentMethod: 'cash', paymentProvider: 'pos_cash', paymentLabel: 'Confirmed',
  fulfillmentLabel: 'Collected',
};

function text(snapshot, width) { return new TextDecoder().decode(buildEscPosPrintBytes(snapshot, width)); }
for (const width of [58, 80]) {
  test(`thermal ${width}mm canonical receipt, partial acknowledgement and unchanged historical rendering`, () => {
    const canonical = text({ ...baseSnapshot, ...choosePaymentPrintIdentity(input) }, width);
    assert.match(canonical, /PAYMENT RECEIPT/);
    assert.match(canonical, /Receipt: ST\/QFP\/RCP\/000001/);
    assert.match(canonical, /Payment ID: PAY-EBD59A0E/);
    assert.doesNotMatch(canonical, /PAYMENT ACKNOWLEDGEMENT/);
    const acknowledgement = text({ ...baseSnapshot, ...choosePaymentPrintIdentity({ ...input, confirmedCount: 2 }) }, width);
    assert.match(acknowledgement, /PAYMENT ACKNOWLEDGEMENT/);
    assert.match(acknowledgement, /Invoice: ST\/QFP\/INV\/000001/);
    assert.doesNotMatch(acknowledgement, /ST\/QFP\/RCP|PAYMENT RECEIPT|PAY-EBD59A0E/);
    // Long payment IDs are preserved across wrapped lines rather than shortened.
    assert.ok(acknowledgement.replace(/[\s\x00-\x1f]/g, '').includes(payment.id));
    const old = text(baseSnapshot, width);
    assert.match(old, /PAYMENT RECEIPT/);
    assert.match(old, /Payment ID: PAY-EBD59A0E/);
    assert.doesNotMatch(old, /Receipt: ST\/QFP|Invoice: ST\/QFP|PAYMENT ACKNOWLEDGEMENT/);
  });
}

test('server queries exact scope and stores chosen audit ID; immutable historical replay happens before new resolution', () => {
  const repo = readFileSync(new URL('../../../supabase/functions/printer/index.ts', import.meta.url), 'utf8');
  assert.match(repo, /eq\('tenant_id', tenantId\)\.eq\('order_id', orderId\)\.eq\('payment_id', paymentId\)/);
  assert.match(repo, /eq\('document_type', 'receipt'\)\.eq\('status', 'issued'\)/);
  assert.match(repo, /financial_document_id: financialDocumentId/);
  assert.ok(repo.indexOf('if (existing.job)') < repo.indexOf('const identity = choosePaymentPrintIdentity('));
  assert.match(repo, /printJobState\(existing.job, true\)/);
  const client = readFileSync(new URL('../src/data/printerRepository.ts', import.meta.url), 'utf8');
  assert.match(client, /contentSnapshot.financialDocumentId !== value.financialDocumentId/);
  assert.match(client, /basis === 'invoice_payment_evidence' && row.receiptReference !== null/);
});
