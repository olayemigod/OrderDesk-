import { useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson, isRecord } from './supabase';

type Outcome = 'declined' | 'further_review_required' | 'unpaid_candidate';
type Assessment = Record<string, unknown>;
type Recovery = {
  purchaseDisposition: string;
  request: { requestId: string; requestedAction: string; reason: string; requestedAt: string } | null;
  review: { outcome: Outcome; reason: string; reviewedAt: string } | null;
  currentAssessment: Assessment;
  execution?: { eligibleForExecutionReview: boolean; blocker: string | null; requestedAction: string | null; reviewId: string | null; replacementSelection: { planCode: string; branchNames: string[]; billingCycle: string } | null };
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

export default function PurchaseRecoveryReview({ session, tenantId, commercialOrderId, onExecuted }: { session: Session; tenantId: string; commercialOrderId: string; onExecuted: (tenantId: string, orderId: string) => void }) {
  const [status, setStatus] = useState<Recovery | null>(null);
  const [outcome, setOutcome] = useState<Outcome>('further_review_required');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const pending = useRef<{ commandId: string; requestId: string; outcome: Outcome; reason: string; expectedAssessment: Assessment } | null>(null);
  const inFlight = useRef(false);
  const [executionReason, setExecutionReason] = useState('');
  const [confirmExecution, setConfirmExecution] = useState(false);
  const executionPending = useRef<{commandId: string; reviewId: string; requestedAction: string; reason: string} | null>(null);
  async function execute() {
    const candidate = status?.execution;
    if (inFlight.current || pending.current || !candidate?.eligibleForExecutionReview || !candidate.reviewId ||
      !['cancel','replace'].includes(candidate.requestedAction ?? '') || !confirmExecution || executionReason.trim().length < 6) return;
    executionPending.current ??= { commandId: crypto.randomUUID(), reviewId: candidate.reviewId,
      requestedAction: candidate.requestedAction!, reason: executionReason.trim() };
    const command = executionPending.current;
    inFlight.current = true; setBusy(true); setError(''); setMessage('');
    try {
      const data = await invoke({ action: 'execute_purchase_recovery', ...command });
      const result = data.execution;
      if (!data.ok || !isRecord(result) || typeof result.commercialOrderId !== 'string' ||
          (command.requestedAction === 'cancel' ? result.status !== 'cancelled' || result.commercialOrderId !== commercialOrderId
            : result.originalOrderId !== commercialOrderId || result.requiresOrderFormConfirmation !== true)) {
        throw new Error('Recovery execution outcome requires review; retry the same command');
      }
      executionPending.current = null; setConfirmExecution(false); setExecutionReason('');
      setStatus(null);
      setMessage(command.requestedAction === 'cancel' ? 'Purchase cancelled. History retained; no subscription access granted.'
        : 'Replacement purchase created. Owner must review and confirm the new Order Form before payment. No access granted.');
      onExecuted(tenantId, result.commercialOrderId);
    } catch (cause) {
      const detail = cause instanceof Error ? cause.message : 'Recovery execution outcome requires review; retry the same command';
      if (detail !== 'Recovery execution outcome requires review; retry the same command' &&
          ['Current recovery execution evidence changed; inspect purchase again','Commercial recovery evidence changed or requires further review',
          'Commercial purchase is already cancelled','Commercial purchase already has a replacement','Current unpaid candidate review is required',
          'Current Owner replacement request is required','Current recovery request is required','Replacement cannot create a competing subscription purchase',
          'Current governed replacement prices are unavailable','Current replacement Order Form is not ready','Active Business is required for replacement',
          'Replacement requires an active plan and active Branches belonging to this Business','Replacement requires the current Master Agreement and initial purchase preparation state',
          'Cancellation command id already belongs to different facts','Replacement command id already belongs to different facts',
          'Zero-value replacement requires separate review','Commercial installment management capability required','Replacement request must remain authorized by the Business Owner'].includes(detail)) {
        executionPending.current = null; setConfirmExecution(false); setStatus(null);
      }
      setError(detail);
    } finally { inFlight.current = false; setBusy(false); }
  }
  async function invoke(body: Record<string, unknown>) {
    return invokeJson<{ ok: boolean; recovery?: Recovery; execution?: unknown }>('platform-admin-commercial', { ...body, tenantId, commercialOrderId }, session);
  }
  async function refresh() {
    if (inFlight.current || executionPending.current) return;
    setConfirmExecution(false); setExecutionReason('');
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
    if (inFlight.current || executionPending.current || !status?.request || !status.currentAssessment || status.purchaseDisposition === 'replaced' || reason.trim().length < 6) return;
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
    <div className="workspace-card-heading"><div><p className="workspace-eyebrow">Commercial recovery</p><h3>Purchase recovery review</h3><p className="workspace-muted">Review Owner intent against current settlement and commitment evidence. Review does not execute a commercial change.</p></div><button className="workspace-button subtle compact" disabled={busy || executionPending.current !== null} onClick={() => void refresh()} type="button">{status ? 'Refresh evidence' : 'Inspect recovery'}</button></div>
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
        <label>Review outcome<select disabled={busy || pending.current !== null || executionPending.current !== null} value={outcome} onChange={(event) => setOutcome(event.target.value as Outcome)}><option value="further_review_required">Further review required</option><option value="declined">Decline request</option>{assessment.reviewCode === 'review_unpaid_purchase' || pending.current?.outcome === 'unpaid_candidate' ? <option value="unpaid_candidate">Unpaid candidate — separate execution required</option> : null}</select></label>
        <label>Review reason<textarea value={reason} maxLength={1000} disabled={busy || pending.current !== null || executionPending.current !== null} onChange={(event) => setReason(event.target.value)} /></label>
        <button className="workspace-button primary" type="button" disabled={busy || executionPending.current !== null || reason.trim().length < 6} onClick={() => void review()}>{busy ? 'Recording…' : pending.current ? 'Retry same review' : 'Record review'}</button>
      </> : null}
      {status.execution?.eligibleForExecutionReview ? <div className="workspace-form-stack">
        <h4>{status.execution.requestedAction === 'replace' ? 'Execute replacement' : 'Execute cancellation'}</h4>
        <p>{status.execution.requestedAction === 'replace' ? 'Create a new unpaid annual purchase at current governed prices using the original plan and Branches. The Owner must confirm its new Order Form. The previous purchase stays in history.' : 'Close this unpaid purchase and remove it from collectible balances. This does not refund money, delete history or activate access.'}</p>
        {status.execution.replacementSelection ? <p className="workspace-muted">Plan: {status.execution.replacementSelection.planCode.replaceAll('_',' ')} · Branches: {status.execution.replacementSelection.branchNames.join(', ')}</p> : null}
        <label>Execution reason<textarea value={executionReason} maxLength={1000} disabled={busy || pending.current !== null || executionPending.current !== null} onChange={event => setExecutionReason(event.target.value)} /></label>
        <label><input type="checkbox" checked={confirmExecution} disabled={busy || pending.current !== null || executionPending.current !== null} onChange={event => setConfirmExecution(event.target.checked)} /> I have reviewed the current Owner request and understand this records a permanent commercial disposition.</label>
        <button className="workspace-button primary" type="button" disabled={busy || pending.current !== null || !confirmExecution || executionReason.trim().length < 6} onClick={() => void execute()}>{busy ? 'Processing…' : executionPending.current ? 'Retry same execution' : status.execution.requestedAction === 'replace' ? 'Confirm replacement' : 'Confirm cancellation'}</button>
      </div> : status.execution?.blocker && status.request ? <p className="workspace-muted">Execution unavailable: {({current_review_required:'Current unpaid-candidate review required',purchase_already_closed:'Purchase already closed',owner_request_no_longer_authorized:'Owner request requires renewal',evidence_requires_review:'Evidence changed or requires further review',replacement_selection_requires_review:'Original plan or Branch selection requires further review'} as Record<string,string>)[status.execution.blocker] ?? 'Further review required'}.</p> : null}
    </> : null}
  </section>;
}
function Evidence({ label, value }: { label: string; value: string }) {
  return <div className="workspace-stat"><span>{label}</span><strong>{value}</strong></div>;
}
