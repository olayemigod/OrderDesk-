// Reuse the existing provider event ledger. The HMAC/environment-verified
// transport supplies the fingerprint and checkout-resolved tenant/reference.
// Receipt evidence is not payment confirmation and must never activate access.
const endpoint = '/rest/v1/billing_provider_events';
const pending = 'installment_confirmation_or_reconciliation_pending';

export async function processInstallmentProviderEvent({ rest, fingerprint, tenantId, reference, apply }) {
  const identity = {
    provider: 'paystack',
    event_fingerprint: fingerprint,
    event_type: 'charge.success',
    tenant_id: tenantId,
    provider_reference: reference,
  };
  const query = `${endpoint}?event_fingerprint=eq.${encodeURIComponent(fingerprint)}`;
  const read = async () => {
    const rows = await rest(`${query}&select=id,provider,event_fingerprint,event_type,tenant_id,provider_reference,processed_at,processing_error&limit=1`);
    const row = rows?.[0];
    if (!row || Object.entries(identity).some(([key, value]) => row[key] !== value)) {
      throw new Error('Installment provider event identity could not be verified');
    }
    return row;
  };

  // Do not use merge-duplicates: a late retry must not clear a processed event
  // or rewrite its tenant/reference. No card data, raw payload or secret stored.
  await rest(`${endpoint}?on_conflict=event_fingerprint`, {
    method: 'POST',
    headers: { Prefer: 'resolution=ignore-duplicates,return=minimal' },
    body: JSON.stringify({ ...identity, processed_at: null, processing_error: pending }),
  });
  const receipt = await read();
  if (receipt.processed_at) {
    if (receipt.processing_error) throw new Error('Installment provider event was previously closed with an exception');
    return;
  }

  // A failed apply leaves the durable pending receipt untouched. The caller
  // returns 500 and the existing canonical confirmation/reconciliation RPCs
  // remain responsible for idempotent replay and settlement.
  await apply();

  // Compare-and-set completion. A concurrent successful delivery may have
  // already finalized the same receipt; never reset its processing timestamp.
  await rest(`${query}&id=eq.${encodeURIComponent(receipt.id)}&processed_at=is.null`, {
    method: 'PATCH',
    headers: { Prefer: 'return=minimal' },
    body: JSON.stringify({ processed_at: new Date().toISOString(), processing_error: null }),
  });
  const completed = await read();
  if (!completed.processed_at || completed.processing_error) {
    throw new Error('Installment provider event completion could not be verified');
  }
}
