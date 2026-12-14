import { useRef, useState } from 'react';
import { supabase } from './supabase';
import { SellerTraySelect, SellerTrayTextarea } from './SellerTrayElements';

type RecoveryStatus = {
  canRequestRecovery: boolean;
  purchaseDisposition: string;
  request: { requestId: string; requestedAction: string; requestedAt: string; reason: string } | null;
  review: { outcome: string; reviewedAt: string } | null;
};

function outcomeLabel(outcome: string | undefined) {
  switch (outcome) {
    case 'declined': return 'Request declined';
    case 'further_review_required': return 'Further review required';
    case 'unpaid_candidate': return 'Reviewed — awaiting separate decision';
    default: return 'Awaiting ProcessEdge review';
  }
}

export default function PurchaseRecoveryRequest({ tenantId, commercialOrderId }: { tenantId: string; commercialOrderId: string }) {
  const [status, setStatus] = useState<RecoveryStatus | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [action, setAction] = useState<'cancel' | 'replace'>('replace');
  const [reason, setReason] = useState('');
  const pending = useRef<{ signature: string; commandId: string } | null>(null);
  const inFlight = useRef(false);

  async function invoke(body: Record<string, unknown>) {
    const result = await supabase.functions.invoke('commercial-billing', { body: { ...body, tenantId, commercialOrderId } });
    if (result.error) {
      const context = (result.error as { context?: unknown }).context;
      if (context instanceof Response) {
        const payload = await context.json().catch(() => null);
        if (typeof payload?.error === 'string') throw new Error(payload.error);
      }
      throw new Error('SellerTray recovery could not be reached. Refresh status or retry the same request.');
    }
    if (result.data?.ok !== true) throw new Error('SellerTray recovery response was unavailable.');
    return result.data;
  }

  async function refresh() {
    if (inFlight.current) return;
    inFlight.current = true; setBusy(true); setError('');
    try { setStatus((await invoke({ action: 'recovery_status' })).recovery as RecoveryStatus); }
    catch (cause) { setError(cause instanceof Error ? cause.message : 'Unable to load purchase recovery.'); }
    finally { inFlight.current = false; setBusy(false); }
  }

  async function submit() {
    const cleaned = reason.trim();
    if (inFlight.current || !status?.canRequestRecovery || status.purchaseDisposition === 'replaced' || cleaned.length < 6 || cleaned.length > 1000) return;
    if (status.purchaseDisposition === 'cancelled' && action !== 'replace') return;
    const signature = JSON.stringify([action, cleaned]);
    if (pending.current && pending.current.signature !== signature) {
      setError('Retry the original request unchanged, or refresh its status before starting another request.'); return;
    }
    pending.current ??= { signature, commandId: crypto.randomUUID() };
    inFlight.current = true; setBusy(true); setError(''); setMessage('');
    try {
      await invoke({ action: 'request_recovery', requestedAction: action, reason: cleaned, commandId: pending.current.commandId });
      pending.current = null; setReason('');
      setMessage('Request recorded for ProcessEdge review. Your purchase and access have not changed.');
      setStatus(null);
      setStatus((await invoke({ action: 'recovery_status' })).recovery as RecoveryStatus);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Unable to submit recovery request.');
    } finally { inFlight.current = false; setBusy(false); }
  }

  return <div className="page-stack">
    <div className="section-heading"><div><h3>Purchase recovery</h3><p className="muted">Request help with an incomplete or unsuitable SellerTray purchase. A request does not cancel the purchase or restore access.</p></div>
      <button type="button" disabled={busy} onClick={() => void refresh()}>{status ? 'Refresh request status' : 'View recovery options'}</button></div>
    {error ? <p role="alert" className="error-banner">{error}</p> : null}
    {message ? <p role="status" className="success-banner">{message}</p> : null}
    {status ? <>
      {status.request ? <div className="access-card"><span><strong>{status.request.requestedAction === 'replace' ? 'Replacement request' : 'Cancellation request'}</strong><small>{outcomeLabel(status.review?.outcome)} · {status.request.reason}</small></span></div> : <p className="muted">No recovery request recorded.</p>}
      {status.canRequestRecovery && status.purchaseDisposition !== 'replaced' && (!status.request || status.review?.outcome === 'declined' || (status.purchaseDisposition === 'cancelled' && status.request.requestedAction === 'cancel') || pending.current) ? <>
        <label>Recovery action<SellerTraySelect value={action} disabled={busy || pending.current !== null} onChange={(event) => setAction(event.target.value === 'cancel' ? 'cancel' : 'replace')}><option value="replace">Request replacement</option>{status.purchaseDisposition === 'open' ? <option value="cancel">Request cancellation</option> : null}</SellerTraySelect></label>
        <label>Reason<SellerTrayTextarea value={reason} maxLength={1000} disabled={busy || pending.current !== null} onChange={(event) => setReason(event.target.value)} /></label>
        <button type="button" className="primary-button" disabled={busy || reason.trim().length < 6} onClick={() => void submit()}>{busy ? 'Submitting…' : pending.current ? 'Retry same request' : 'Submit recovery request'}</button>
      </> : null}
    </> : null}
  </div>;
}
