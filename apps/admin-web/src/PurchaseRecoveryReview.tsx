import { useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson } from './supabase';

type Outcome = 'declined' | 'further_review_required' | 'unpaid_candidate';
type Assessment = Record<string, unknown>;
type Recovery = {
  purchaseDisposition: string;
  request: { requestId: string; requestedAction: string; reason: string; requestedAt: string } | null;
  review: { outcome: Outcome; reason: string; reviewedAt: string } | null;
  currentAssessment: Assessment;
};
const labels: Record<string, string> = {
  review_unpaid_purchase: 'Unpaid purchase candidate',
  verify_provider_payment_history: 'Verify provider payment history',
  review_entitlement_history: 'Review entitlement history',
  review_settled_purchase: 'Review settled purchase',
  review_partial_payment: 'Review partial payment',
  review_contract_or_setup_history: 'Review contract, adjustment or setup history',
  settlement_evidence_incomplete: 'Settlement evidence incomplete',
};

export default function PurchaseRecoveryReview({ session, tenantId, commercialOrderId }: { session: Session; tenantId: string; commercialOrderId: string }) {
  const [status, setStatus] = useState<Recovery | null>(null);
  const [outcome, setOutcome] = useState<Outcome>('further_review_required');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const pending = useRef<{ commandId: string; requestId: string; outcome: Outcome; reason: string; expectedAssessment: Assessment } | null>(null);
  const inFlight = useRef(false);
  async function invoke(body: Record<string, unknown>) {
    return invokeJson<{ ok: boolean; recovery?: Recovery }>('platform-admin-commercial', { ...body, tenantId, commercialOrderId }, session);
  }
  async function refresh() {
    if (inFlight.current) return;
    inFlight.current = true; setBusy(true); setError('');
    try {
      const data = await invoke({ action: 'recovery_status' });
      if (!data.ok || !data.recovery) throw new Error('Recovery status unavailable.');
      setStatus(data.recovery);
      if (!pending.current) setOutcome('further_review_required');
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'Unable to inspect recovery.'); }
    finally { inFlight.current = false; setBusy(false); }
  }
  async function review() {
    if (inFlight.current || !status?.request || !status.currentAssessment || status.purchaseDisposition === 'replaced' || reason.trim().length < 6) return;
    if (!pending.current && outcome === 'unpaid_candidate' && status.currentAssessment.reviewCode !== 'review_unpaid_purchase') return;
    pending.current ??= { commandId: crypto.randomUUID(), requestId: status.request.requestId, outcome, reason: reason.trim(), expectedAssessment: status.currentAssessment };
    inFlight.current = true; setBusy(true); setError(''); setMessage('');
    try {
      const data = await invoke({ action: 'review_recovery', ...pending.current });
      if (!data.ok) throw new Error('Review response unavailable.');
      pending.current = null; setReason('');
      setMessage('Review recorded. No cancellation, replacement, payment or entitlement has been executed.');
      setStatus(null);
      const refreshed = await invoke({ action: 'recovery_status' });
      if (refreshed.ok && refreshed.recovery) setStatus(refreshed.recovery);
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : 'Unable to record review.';
      if (message === 'Commercial recovery evidence changed; refresh the assessment before reviewing' || message === 'Commercial purchase requires further evidence review') {
        pending.current = null; setStatus(null);
      }
      setError(message);
    } finally { inFlight.current = false; setBusy(false); }
  }
  const assessment = status?.currentAssessment;
  return <section className="workspace-card workspace-form-stack">
    <div className="workspace-card-heading"><div><p className="workspace-eyebrow">Commercial recovery</p><h3>Purchase recovery review</h3><p className="workspace-muted">Review Owner intent against current settlement and commitment evidence. Review does not execute a commercial change.</p></div><button className="workspace-button subtle compact" disabled={busy} onClick={() => void refresh()} type="button">{status ? 'Refresh evidence' : 'Inspect recovery'}</button></div>
    {error ? <div role="alert" className="workspace-banner error">{error}</div> : null}
    {message ? <div role="status" className="workspace-banner success">{message}</div> : null}
    {status ? <>
      {status.request ? <div><strong>{status.request.requestedAction === 'replace' ? 'Replacement request' : 'Cancellation request'}</strong><p>{status.request.reason}</p><p className="workspace-muted">{status.review ? status.review.outcome.replaceAll('_', ' ') + ' · ' + status.review.reason : 'Awaiting review'}</p></div> : <p className="workspace-muted">No Owner request recorded.</p>}
      {assessment ? <div className="workspace-stat-grid">
        <Evidence label="Assessment" value={labels[String(assessment.reviewCode)] ?? 'Unknown — further review required'} />
        <Evidence label="Provider verification" value={assessment.providerVerificationRequired === false ? 'Not indicated' : 'Required'} />
        <Evidence label="Confirmed contract" value={assessment.hasConfirmedContractEvidence === false ? 'None recorded' : 'Review required'} />
        <Evidence label="Setup evidence" value={assessment.hasSetupEvidence === false ? 'None recorded' : 'Review required'} />
        <Evidence label="Entitlement evidence" value={assessment.hasEntitlementEvidence === false ? 'None recorded' : 'Review required'} />
      </div> : null}
      {status.request && assessment && status.purchaseDisposition !== 'replaced' ? <>
        <label>Review outcome<select disabled={busy || pending.current !== null} value={outcome} onChange={(event) => setOutcome(event.target.value as Outcome)}><option value="further_review_required">Further review required</option><option value="declined">Decline request</option>{assessment.reviewCode === 'review_unpaid_purchase' || pending.current?.outcome === 'unpaid_candidate' ? <option value="unpaid_candidate">Unpaid candidate — separate execution required</option> : null}</select></label>
        <label>Review reason<textarea value={reason} maxLength={1000} disabled={busy || pending.current !== null} onChange={(event) => setReason(event.target.value)} /></label>
        <button className="workspace-button primary" type="button" disabled={busy || reason.trim().length < 6} onClick={() => void review()}>{busy ? 'Recording…' : pending.current ? 'Retry same review' : 'Record review'}</button>
      </> : null}
    </> : null}
  </section>;
}
function Evidence({ label, value }: { label: string; value: string }) {
  return <div className="workspace-stat"><span>{label}</span><strong>{value}</strong></div>;
}
