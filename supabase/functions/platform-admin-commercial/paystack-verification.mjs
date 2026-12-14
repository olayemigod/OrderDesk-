import { paystackWebhookModeForProject, paystackWebhookDomainMatches } from '../paystack-webhook/environment-guard.mjs';

// Independent provider lookup; NEVER a settlement or entitlement command.
// Only a previously stored, authorized observation supplies the reference.
export async function verifyObservedPaystackCharge({ observation, supabaseUrl, secretKey, fetchImpl = fetch }) {
  const mode = paystackWebhookModeForProject(supabaseUrl, secretKey);
  if (!mode) throw new Error('Payment verification environment not configured');
  const reference = observation?.provider_reference;
  if (observation?.provider !== 'paystack' || typeof reference !== 'string' ||
      !/^[A-Za-z0-9.=\-]{1,200}$/.test(reference) || reference === '.' || reference === '..') {
    throw new Error('A valid stored provider reference is required');
  }
  let payload;
  try {
    const response = await fetchImpl('https://api.paystack.co/transaction/verify/' + encodeURIComponent(reference), {
      method: 'GET', headers: { authorization: 'Bearer ' + secretKey, accept: 'application/json' },
      redirect: 'error', signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) throw new Error('Provider request failed');
    payload = await response.json();
  } catch {
    // Do not forward raw gateway bodies, authorization information or secrets.
    throw new Error('Provider verification unavailable');
  }
  const data = payload?.data;
  if (payload?.status !== true || !data || data.reference !== reference ||
      !paystackWebhookDomainMatches(mode, 'charge.success', data.domain)) {
    throw new Error('Provider verification identity could not be established');
  }
  if (data.status !== 'success') {
    const known = ['failed','abandoned','pending','ongoing','processing','queued','reversed'];
    return { outcome: 'not_verified_success', providerStatus: known.includes(data.status) ? data.status : 'unknown',
      reference, financialMutation: false };
  }
  // Paystack IDs are uint64; refuse lossy JS numbers rather than invent an ID.
  const transactionId = typeof data.id === 'number' && Number.isSafeInteger(data.id) && data.id > 0
    ? String(data.id) : typeof data.id === 'string' && /^[1-9][0-9]{0,19}$/.test(data.id)
      && BigInt(data.id) <= 18446744073709551615n ? data.id : null;
  const paidAt = typeof data.paid_at === 'string' && Number.isFinite(Date.parse(data.paid_at))
    ? new Date(data.paid_at).toISOString() : null;
  if (!transactionId || !Number.isSafeInteger(data.amount) || data.amount <= 0 ||
      typeof data.currency !== 'string' || !/^[A-Z]{3}$/.test(data.currency) || !paidAt) {
    throw new Error('Provider returned incomplete or unsafe payment evidence');
  }
  const missing = [];
  const differences = [];
  // Old signed callbacks may have used the reference as a fallback ID.
  const recordedId = observation.provider_transaction_reference;
  if (!recordedId || recordedId === reference) missing.push('transaction');
  else if (recordedId !== transactionId) differences.push('transaction');
  if (observation.amount_subunit == null) missing.push('amount');
  else if (Number(observation.amount_subunit) !== data.amount) differences.push('amount');
  if (!observation.currency) missing.push('currency');
  else if (observation.currency !== data.currency) differences.push('currency');
  if (!observation.provider_paid_at) missing.push('payment_time');
  else if (Date.parse(observation.provider_paid_at) !== Date.parse(paidAt)) differences.push('payment_time');
  return {
    outcome: differences.length ? 'evidence_differs' : missing.length ? 'callback_incomplete' : 'exact_evidence_match',
    providerStatus: 'success', reference, transactionId, amountSubunit: data.amount, currency: data.currency,
    paidAt, missing, differences, financialMutation: false,
  };
}
