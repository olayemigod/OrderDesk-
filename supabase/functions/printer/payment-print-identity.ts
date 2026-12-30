type Row = Record<string, unknown>;

type PaymentPrintIdentity = {
  financialDocumentId: string;
  financialDocumentBasis: 'issued_receipt' | 'invoice_payment_evidence';
  receiptReference: string | null;
  invoiceReference: string;
  issuedAt: string;
};

function nonempty(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0;
}

function exactKobo(value: unknown): number | null {
  if (typeof value !== 'number' && typeof value !== 'string') return null;
  if (typeof value === 'string' && !/^\d+(\.\d{1,2})?$/.test(value)) return null;
  const amount = Number(value);
  const minor = Math.round(amount * 100);
  return Number.isFinite(amount) && amount > 0 && Number.isSafeInteger(minor)
    && Math.abs(amount * 100 - minor) < 0.000001 ? minor : null;
}

// A financial receipt row is the immutable ORDER receipt, issued only at
// full settlement. It may identify the final payment but still carry the
// aggregate invoice amount. Never attach it to an individual collection
// unless one confirmed payment exactly matches the issued document.
export function choosePaymentPrintIdentity(input: {
  tenantId: string;
  orderId: string;
  paymentStatus: unknown;
  confirmedCount: number | null;
  invoice: Row;
  payment: Row;
  receipt: Row | null;
}): PaymentPrintIdentity {
  const { tenantId, orderId, paymentStatus, confirmedCount, invoice, payment, receipt } = input;
  const invoiceReference = invoice.document_reference;
  const invoiceId = invoice.id;
  const paymentIssuedAt = payment.confirmed_at ?? payment.created_at;
  if (!nonempty(invoiceReference) || !nonempty(invoiceId) || !nonempty(paymentIssuedAt)
      || !nonempty(payment.id) || payment.status !== 'confirmed' || payment.exception_state !== 'none') {
    throw new Error('Confirmed collection and issued invoice evidence are required.');
  }

  const invoiceMinor = exactKobo(invoice.amount);
  const paymentMinor = exactKobo(payment.amount);
  if (receipt && paymentStatus === 'paid' && confirmedCount === 1
      && receipt.tenant_id === tenantId && receipt.order_id === orderId && receipt.payment_id === payment.id
      && receipt.document_type === 'receipt' && receipt.status === 'issued'
      && nonempty(receipt.id) && nonempty(receipt.document_reference) && nonempty(receipt.issued_at)
      && Number.isFinite(Date.parse(receipt.issued_at))
      && receipt.id !== invoiceId && receipt.document_reference !== invoiceReference
      && nonempty(payment.currency) && receipt.currency === payment.currency && invoice.currency === payment.currency
      && paymentMinor !== null && invoiceMinor === paymentMinor && exactKobo(receipt.amount) === paymentMinor) {
    return { financialDocumentId: receipt.id, financialDocumentBasis: 'issued_receipt',
      receiptReference: receipt.document_reference, invoiceReference, issuedAt: receipt.issued_at };
  }

  // Existing print-job schema requires a financial-doc anchor. For a partial
  // or multi-payment collection use the invoice as contextual evidence only,
  // never claim the aggregate receipt reference or fabricate a new receipt.
  return { financialDocumentId: invoiceId, financialDocumentBasis: 'invoice_payment_evidence',
    receiptReference: null, invoiceReference, issuedAt: paymentIssuedAt };
}
