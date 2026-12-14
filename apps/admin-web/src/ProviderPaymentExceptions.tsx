import { useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson, isRecord } from './supabase';

type Cursor = { beforeRecordedAt: string; beforeFingerprint: string };
type Item = {
  eventFingerprint: string; providerReference: string | null;
  providerTransactionReference: string | null; amountSubunit: number | null;
  currency: string | null; providerPaidAt: string | null; recordedAt: string;
  commercialOrderId: string | null; exceptionCode: string; existingPaymentMatched: boolean; latestVerification: Record<string, unknown> | null;
  allocationId: string | null; checkoutPaymentConfirmed: boolean; reconciliationOutcome: string | null; entitlementState: string | null; callbackProcessedAt: string | null;
};
type Page = { items: Item[]; nextCursor: Cursor | null };
const labels: Record<string,string> = {
  unattributed: 'Business not identified', receipt_missing: 'Processing receipt missing',
  receipt_scope_mismatch: 'Business evidence mismatch', processing_exception: 'Processing needs review',
  processing_pending: 'Processing pending', provider_evidence_conflict: 'Provider evidence conflict — financial review required',
};
function parsePage(raw: unknown, tenantId: string | null): Page {
  if (!isRecord(raw) || raw.readOnly !== true || raw.tenantId !== tenantId || !Array.isArray(raw.items)) throw new Error('Payment exception scope could not be verified.');
  const items = raw.items.map((row): Item => {
    if (!isRecord(row) || typeof row.eventFingerprint !== 'string' || typeof row.recordedAt !== 'string' ||
      typeof row.exceptionCode !== 'string' || (row.amountSubunit !== null && !Number.isSafeInteger(row.amountSubunit))) {
      throw new Error('Invalid payment exception evidence.');
    }
    const optional = (value: unknown) => typeof value === 'string' ? value : null;
    return { eventFingerprint: row.eventFingerprint, recordedAt: row.recordedAt, exceptionCode: row.exceptionCode,
      providerReference: optional(row.providerReference), providerTransactionReference: optional(row.providerTransactionReference),
      amountSubunit: typeof row.amountSubunit === 'number' ? row.amountSubunit : null, currency: optional(row.currency),
      providerPaidAt: optional(row.providerPaidAt), commercialOrderId: optional(row.commercialOrderId), existingPaymentMatched: row.existingPaymentMatched === true, latestVerification: isRecord(row.latestVerification) ? row.latestVerification : null,
      allocationId: optional(row.allocationId), checkoutPaymentConfirmed: row.checkoutPaymentConfirmed === true,
      reconciliationOutcome: optional(row.reconciliationOutcome), entitlementState: optional(row.entitlementState), callbackProcessedAt: optional(row.callbackProcessedAt) };
  });
  let nextCursor: Cursor | null = null;
  if (raw.hasMore === true) {
    if (!isRecord(raw.nextCursor) || typeof raw.nextCursor.beforeRecordedAt !== 'string' || typeof raw.nextCursor.beforeFingerprint !== 'string') {
      throw new Error('Invalid payment exception page cursor.');
    }
    nextCursor = { beforeRecordedAt: raw.nextCursor.beforeRecordedAt, beforeFingerprint: raw.nextCursor.beforeFingerprint };
  }
  return { items, nextCursor };
}
function date(value: string | null) {
  if (!value || !Number.isFinite(Date.parse(value))) return 'Not recorded';
  return new Date(value).toLocaleString('en-NG');
}
export default function ProviderPaymentExceptions({ session, tenantId }: { session: Session; tenantId: string | null }) {
  const [page, setPage] = useState<Page | null>(null);
  const [cursor, setCursor] = useState<Cursor | null>(null);
  const [history, setHistory] = useState<Array<Cursor | null>>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const inFlight = useRef(false);
  const [selected, setSelected] = useState<string | null>(null);
  const [reason, setReason] = useState('');
  const [message, setMessage] = useState('');
  const [verification, setVerification] = useState<{ fingerprint: string; detail: Record<string, unknown> } | null>(null);
  const verificationCommands = useRef(new Map<string, string>());
  async function verifyPayment(fingerprint: string) {
    if (inFlight.current || pending.current || allocationPending()) return;
    const commandId = verificationCommands.current.get(fingerprint) ?? crypto.randomUUID();
    verificationCommands.current.set(fingerprint, commandId);
    inFlight.current = true; setBusy(true); setError(''); setMessage(''); setVerification(null); setAllocationReview(null);
    // Pending evidence invalidates allocation review, even across observations of the same reference.
    setPage(current => current ? { ...current, items: current.items.map(row => ({ ...row, latestVerification: row.latestVerification ? { ...row.latestVerification, isCurrent: false } : null })) } : current);
    try {
      const response = await invokeJson<{ ok?: boolean; eventFingerprint?: string; verification?: unknown }>('platform-admin-commercial', {
        action: 'verify_payment_exception', tenantId, eventFingerprint: fingerprint, commandId,
      }, session);
      if (!response.ok || response.eventFingerprint !== fingerprint || !isRecord(response.verification) ||
          response.verification.financialMutation !== false || typeof response.verification.verificationId !== 'string') throw new Error('Provider verification response could not be established.');
      const saved = response.verification;
      verificationCommands.current.delete(fingerprint);
      setVerification({ fingerprint, detail: saved });
      setPage(current => current ? { ...current, items: current.items.map(row => row.eventFingerprint === fingerprint ? { ...row, latestVerification: saved } : row) } : current);
    } catch (cause) {
      const detail = cause instanceof Error ? cause.message : 'Unable to verify payment observation.';
      if (detail === 'Verification request expired or superseded; start a new check') verificationCommands.current.delete(fingerprint);
      setError(detail);
    }
    finally { inFlight.current = false; setBusy(false); }
  }
  const pending = useRef<{eventFingerprint: string; commandId: string; reason: string} | null>(null);
  const [allocationReview, setAllocationReview] = useState<Item | null>(null);
  const [allocationReason, setAllocationReason] = useState('');
  const allocationCommand = useRef<{eventFingerprint: string; verificationId: string; commandId: string; reason: string} | null>(null);
  const reconciliationCommands = useRef(new Map<string,string>());
  const [retryingAllocation, setRetryingAllocation] = useState<string | null>(null);
  const allocationPending = () => allocationCommand.current !== null || retryingAllocation !== null;
  function applyReconciliation(fingerprint: string, allocationId: string, raw: unknown) {
    const record = isRecord(raw) && raw.allocationId === allocationId ? raw : null;
    const evaluated = record?.outcome === 'evaluated';
    const entitlementState = typeof record?.entitlementState === 'string' ? record.entitlementState : null;
    setPage(current => current ? { ...current, items: current.items.map(row => row.eventFingerprint === fingerprint
      ? { ...row, allocationId, checkoutPaymentConfirmed: true, reconciliationOutcome: evaluated ? 'evaluated' : 'retry_required', entitlementState } : row) } : current);
    setMessage(evaluated
      ? 'Payment confirmed. Subscription prerequisites evaluated; access follows the governed billing state. Refresh settlement to see the updated balance. Provider callback processing remains separate.'
      : 'Payment confirmed. Entitlement reconciliation requires review or retry. Do not allocate the payment again. Refresh settlement to see the updated balance.');
  }
  async function allocatePayment() {
    const row = allocationReview;
    const verificationId = row?.latestVerification?.verificationId;
    if (!row || !tenantId || typeof verificationId !== 'string' || allocationReason.trim().length < 6 || inFlight.current || pending.current) return;
    allocationCommand.current ??= {eventFingerprint: row.eventFingerprint, verificationId, commandId: crypto.randomUUID(), reason: allocationReason.trim()};
    inFlight.current = true; setBusy(true); setError(''); setMessage('');
    try {
      const result = await invokeJson<{ ok?: boolean; allocation?: unknown; reconciliation?: unknown }>('platform-admin-commercial', {
        action: 'allocate_verified_payment', tenantId, ...allocationCommand.current,
      }, session);
      if (!result.ok || !isRecord(result.allocation) || result.allocation.eventFingerprint !== row.eventFingerprint ||
        result.allocation.paymentConfirmed !== true || typeof result.allocation.allocationId !== 'string') throw new Error('Allocation outcome requires review; retry the same command');
      applyReconciliation(row.eventFingerprint, result.allocation.allocationId, result.reconciliation);
      allocationCommand.current = null; setAllocationReview(null); setAllocationReason('');
    } catch (cause) {
      const detail = cause instanceof Error ? cause.message : 'Allocation outcome requires review; retry the same command';
      if (['Fresh latest exact provider verification required','Existing confirmed payment requires matching, not allocation',
        'Payment does not match the reserved installment money and identity','Payment must have an exact linked Business installment checkout',
        'Provider processing receipt requires further review','Provider reference belongs to a usage settlement',
        'Allocation command already belongs to different facts','Installment checkout cannot be confirmed from its current state',
        'Installment checkout provider initialization was not begun','Installment checkout was superseded by newer commercial settlement facts',
        'SellerTray installment is already paid by another provider transaction','Business payment reconciliation capability required'].includes(detail)) {
        allocationCommand.current = null; setAllocationReview(null); setAllocationReason('');
      }
      setError(detail);
    } finally { inFlight.current = false; setBusy(false); }
  }
  async function retryReconciliation(row: Item) {
    if (!tenantId || !row.allocationId || inFlight.current || pending.current || allocationCommand.current) return;
    const allocationId = row.allocationId;
    const commandId = reconciliationCommands.current.get(allocationId) ?? crypto.randomUUID();
    reconciliationCommands.current.set(allocationId, commandId);
    setRetryingAllocation(allocationId);
    inFlight.current = true; setBusy(true); setError(''); setMessage('');
    try {
      const result = await invokeJson<{ ok?: boolean; reconciliation?: unknown }>('platform-admin-commercial', {
        action: 'reconcile_allocated_payment', tenantId, allocationId, commandId,
      }, session);
      if (!result.ok || !isRecord(result.reconciliation) || result.reconciliation.allocationId !== allocationId ||
        result.reconciliation.paymentConfirmed !== true) throw new Error('Reconciliation outcome could not be verified. Retry the same command.');
      applyReconciliation(row.eventFingerprint, allocationId, result.reconciliation);
      reconciliationCommands.current.delete(allocationId);
      setRetryingAllocation(null);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Reconciliation requires retry.');
      // The allocation itself is immutable; a retry uses the same command.
      // Allow refresh/inspection even after a transport failure.
      setRetryingAllocation(null);
    } finally { inFlight.current = false; setBusy(false); }
  }
  async function recordMatch() {
    if (!selected || reason.trim().length < 6 || inFlight.current || allocationPending()) return;
    pending.current ??= { eventFingerprint: selected, commandId: crypto.randomUUID(), reason: reason.trim() };
    inFlight.current = true; setBusy(true); setError(''); setMessage('');
    try {
      const result = await invokeJson<{ ok?: boolean; match?: unknown }>('platform-admin-commercial', {
        action: 'match_existing_payment', tenantId, ...pending.current,
      }, session);
      if (!result.ok || !isRecord(result.match) || result.match.eventFingerprint !== selected ||
          result.match.existingPaymentMatched !== true || result.match.financialMutation !== false) {
        throw new Error('Payment match outcome could not be verified. Retry the same command.');
      }
      pending.current = null; setSelected(null); setReason('');
      setPage(current => current ? { ...current, items: current.items.map(row =>
        row.eventFingerprint === selected ? { ...row, existingPaymentMatched: true } : row) } : current);
      setMessage('Existing confirmed payment matched. No new money or access recorded. Any remaining processing must still be reconciled.');
    } catch (cause) {
      const detail = cause instanceof Error ? cause.message : 'Unable to record existing payment match.';
      if (['No authorized exact confirmed payment match; further reconciliation required',
        'Payment observation already has a recorded match','Payment match command already belongs to different facts'].includes(detail)) pending.current = null;
      setError(detail);
    } finally { inFlight.current = false; setBusy(false); }
  }
  async function load(next: Cursor | null, nextHistory: Array<Cursor | null>) {
    if (inFlight.current || pending.current || allocationPending()) return;
    setAllocationReview(null); setAllocationReason('');
    setSelected(null); setReason(''); setMessage(''); setVerification(null);
    inFlight.current = true; setBusy(true); setError(''); setPage(null);
    try {
      const result = await invokeJson<{ ok?: boolean; exceptions?: unknown }>('platform-admin-commercial', {
        action: 'payment_exceptions', tenantId, limit: 20,
        beforeRecordedAt: next?.beforeRecordedAt ?? null, beforeFingerprint: next?.beforeFingerprint ?? null,
      }, session);
      if (!result.ok) throw new Error('Unable to load payment exceptions.');
      setPage(parsePage(result.exceptions, tenantId)); setCursor(next); setHistory(nextHistory);
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'Unable to load payment exceptions.'); }
    finally { inFlight.current = false; setBusy(false); }
  }
  return <section className="workspace-card">
    <div className="workspace-card-heading"><div><p className="workspace-eyebrow">Payment reconciliation</p>
      <h3>{tenantId ? 'Business payment exceptions' : 'Unassigned payment exceptions'}</h3>
      <p className="workspace-muted">{tenantId ? 'Verified callback evidence for the selected Business.' : 'Callbacks with no verified Business association. Requires platform-wide reconciliation authority.'} This evidence is not a confirmed collection.</p></div>
      <button className="workspace-button subtle compact" type="button" disabled={busy || allocationPending() || pending.current !== null} onClick={() => void load(null, [])}>{busy ? 'Loading…' : page ? 'Refresh exceptions' : 'Inspect exceptions'}</button>
    </div>
    {error ? <div className="workspace-banner error" role="alert">{error}</div> : null}
    {message ? <div className="workspace-banner success" role="status">{message}</div> : null}
    {page ? <>
      <div className="workspace-banner info">Review provider evidence before allocation. Only the original verified installment may be allocated; access remains subject to the existing agreement and setup rules.</div>
      <div className="workspace-table-wrap"><table className="workspace-table"><thead><tr><th>Provider reference</th><th>Reported amount (minor units)</th><th>Payment time</th><th>Review reason</th><th>Purchase</th><th>Review</th></tr></thead><tbody>
        {page.items.map(row => <tr key={row.eventFingerprint}><td><strong>{row.providerReference ?? 'Not recorded'}</strong><small>{row.providerTransactionReference ?? 'No transaction reference'}</small></td>
          <td>{row.amountSubunit === null || !row.currency ? 'Incomplete amount evidence' : row.currency + ' ' + row.amountSubunit.toLocaleString('en-NG')}</td><td>{date(row.providerPaidAt)}<small>Received {date(row.recordedAt)}</small></td>
          <td><span className="workspace-status-pill warn">{labels[row.exceptionCode] ?? 'Further review required'}</span></td><td>{row.commercialOrderId ?? 'Not linked'}</td><td>{row.latestVerification ? <button className="workspace-button text compact" type="button" disabled={busy} onClick={() => setVerification({ fingerprint: row.eventFingerprint, detail: row.latestVerification! })}>View last verification</button> : null}<button className="workspace-button subtle compact" type="button" disabled={busy || allocationPending() || pending.current !== null || !row.providerReference} onClick={() => void verifyPayment(row.eventFingerprint)}>Verify with Paystack</button>{row.allocationId ? <><span className="workspace-status-pill good">Payment confirmed</span><small>{row.reconciliationOutcome === 'evaluated' ? 'Subscription prerequisites evaluated' : 'Reconciliation needs review'}</small><small>{row.exceptionCode === 'provider_evidence_conflict' ? 'Resolve conflicting provider evidence before further entitlement reconciliation.' : row.callbackProcessedAt ? 'Provider callback acknowledged; review remaining evidence.' : 'Awaiting original signed callback replay. Do not allocate again.'}</small><button type="button" className="workspace-button subtle compact" disabled={busy || allocationPending() || pending.current !== null} onClick={() => void retryReconciliation(row)}>Recheck subscription prerequisites</button></> : tenantId && row.commercialOrderId && !row.checkoutPaymentConfirmed && !row.existingPaymentMatched && row.latestVerification?.outcome === 'exact_evidence_match' && row.latestVerification?.isCurrent === true ? <button className="workspace-button subtle compact" type="button" disabled={busy || allocationPending() || pending.current !== null} onClick={() => { setSelected(null); setAllocationReview(row); setAllocationReason(''); setMessage(''); }}>Review allocation</button> : null}{row.existingPaymentMatched ? <span className="workspace-status-pill good">Existing payment matched</span> : row.allocationId ? null : <button className="workspace-button subtle compact" type="button" disabled={busy || allocationPending() || pending.current !== null} onClick={() => { setAllocationReview(null); setSelected(row.eventFingerprint); setReason(''); setMessage(''); }}>Match existing payment</button>}</td></tr>)}
        {!page.items.length ? <tr><td colSpan={6}><div className="workspace-empty"><strong>No matching exceptions</strong><p>No captured exceptions in this scope and page. This is not a provider balance verification.</p></div></td></tr> : null}
      </tbody></table></div>
      {verification ? <div className="workspace-banner info" role="status">
        <strong>Independent provider verification</strong>
        <p>{verification.detail.outcome === 'exact_evidence_match' ? 'Provider reports success and the recorded facts match.' :
          verification.detail.outcome === 'evidence_differs' ? 'Provider reports success but recorded evidence differs.' :
          verification.detail.outcome === 'callback_incomplete' ? 'Provider reports success but original callback evidence is incomplete.' :
          'Provider has not verified a successful payment.'}</p>
        <small>Reference: {String(verification.detail.reference ?? 'Unavailable')} · Status: {String(verification.detail.providerStatus ?? 'Unknown')}
          {typeof verification.detail.amountSubunit === 'number' ? ' · Reported amount: ' + String(verification.detail.currency) + ' ' + verification.detail.amountSubunit.toLocaleString('en-NG') + ' minor units' : ''}
        </small>
        <p>Verified at {date(typeof verification.detail.verifiedAt === 'string' ? verification.detail.verifiedAt : null)}. {verification.detail.isCurrent === true ? 'Current when checked.' : 'Not current for allocation; check again.'} This is saved historical provider evidence, not a settlement or allocation. A new check may return a different status. No payment or access was changed.</p>
      </div> : null}
      {allocationReview ? <div className="workspace-form-stack">
        <strong>Allocate verified payment to original purchase</strong>
        <p className="workspace-muted">Reference: {allocationReview.providerReference} · Purchase: {allocationReview.commercialOrderId} · Amount: {allocationReview.currency} {allocationReview.amountSubunit === null ? 'Unavailable' : (allocationReview.amountSubunit / 100).toLocaleString('en-NG', {minimumFractionDigits:2, maximumFractionDigits:2})}</p>
        <p>This confirms real money through the existing settlement authority. Verification must still be current and the original checkout payable. It does not override subscription prerequisites.</p>
        <label>Allocation reason<textarea value={allocationReason} maxLength={1000} disabled={busy || allocationCommand.current !== null} onChange={event => setAllocationReason(event.target.value)} /></label>
        <div className="workspace-filter-row"><button type="button" className="workspace-button primary" disabled={busy || allocationReason.trim().length < 6} onClick={() => void allocatePayment()}>{busy ? 'Processing…' : allocationCommand.current ? 'Retry same allocation' : 'Confirm allocation'}</button>
        <button type="button" className="workspace-button subtle" disabled={busy || allocationCommand.current !== null} onClick={() => { setAllocationReview(null); setAllocationReason(''); }}>Cancel review</button></div>
      </div> : null}
      {selected ? <div className="workspace-form-stack">
        <p className="workspace-muted">The server will compare this observation against an existing confirmed installment payment. If no exact match exists, it remains unresolved. This does not confirm new money or complete provider processing.</p>
        <label>Review reason<textarea value={reason} maxLength={1000} disabled={busy || allocationPending() || pending.current !== null} onChange={event => setReason(event.target.value)} /></label>
        <div className="workspace-filter-row"><button type="button" className="workspace-button primary" disabled={busy || reason.trim().length < 6} onClick={() => void recordMatch()}>{busy ? 'Checking…' : pending.current ? 'Retry same match' : 'Record exact match'}</button>
        <button type="button" className="workspace-button subtle" disabled={busy || allocationPending() || pending.current !== null} onClick={() => { setSelected(null); setReason(''); }}>Cancel review</button></div>
      </div> : null}
      <div className="workspace-pagination"><span>Page {history.length + 1} · {page.items.length} shown</span><div>
        <button className="workspace-button subtle compact" type="button" disabled={busy || allocationPending() || pending.current !== null || !history.length} onClick={() => void load(history[history.length-1] ?? null,history.slice(0,-1))}>Previous</button>
        <button className="workspace-button subtle compact" type="button" disabled={busy || allocationPending() || pending.current !== null || !page.nextCursor} onClick={() => { if (page.nextCursor) void load(page.nextCursor,[...history,cursor]); }}>Next</button>
      </div></div>
    </> : null}
  </section>;
}
