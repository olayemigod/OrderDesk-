import { useEffect, useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson } from './supabase';

type ProcessingStatus = 'pending' | 'retryable' | 'manual_attention' | 'resolved';
type ProcessingRow = {
  id: string;
  orderReference: string;
  subjectKind: 'commercial_order' | 'installment_obligation';
  installmentAmount: number | null;
  installmentCurrency: string | null;
  branchName: string | null;
  status: ProcessingStatus;
  attemptCount: number;
  lastResultCode: string | null;
  lastAttemptAt: string | null;
  nextRetryAt: string | null;
};
type RecoveryRequest = { processingId: string; commandId: string; reason: string };
type RecoveryResponse = { ok?: boolean; result?: unknown };

const statuses: Record<ProcessingStatus, string> = {
  pending: 'Preparing',
  retryable: 'Retry available',
  manual_attention: 'Needs review',
  resolved: 'Resolved',
};
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const isUuid = (value: unknown): value is string => typeof value === 'string' && uuid.test(value);
const isStatus = (value: unknown): value is ProcessingStatus =>
  value === 'pending' || value === 'retryable' || value === 'manual_attention' || value === 'resolved';
const isRecoverable = (row: ProcessingRow) => row.status === 'retryable' || row.status === 'manual_attention';
const record = (value: unknown): Record<string, unknown> =>
  value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
const optionalText = (value: unknown) => typeof value === 'string' && value.length > 0 ? value : null;
const normalizeReason = (value: string) => value.trim().replace(/\s+/g, ' ');
const validReason = (value: string) => value.length >= 6 && value.length <= 1000;

function readSavedRequest(key: string): RecoveryRequest | null {
  try {
    const raw = sessionStorage.getItem(key);
    if (!raw) return null;
    const row = record(JSON.parse(raw));
    if (!isUuid(row.processingId) || !isUuid(row.commandId) || typeof row.reason !== 'string' || !validReason(row.reason)) return null;
    return { processingId: row.processingId, commandId: row.commandId, reason: row.reason };
  } catch {
    return null;
  }
}

export function parseProcessing(value: unknown, tenantId: string): ProcessingRow[] {
  const root = record(value);
  return (Array.isArray(root.items) ? root.items : []).flatMap((item): ProcessingRow[] => {
    const row = record(item);
    if (row.tenantId !== tenantId || !isUuid(row.id) || !isStatus(row.status)
      || (row.subjectKind !== 'commercial_order' && row.subjectKind !== 'installment_obligation')) return [];
    return [{
      id: row.id,
      orderReference: optionalText(row.orderReference) ?? 'Reference unavailable',
      subjectKind: row.subjectKind,
      installmentAmount: typeof row.installmentAmount === 'number' && Number.isFinite(row.installmentAmount) ? row.installmentAmount : null,
      installmentCurrency: optionalText(row.installmentCurrency),
      branchName: optionalText(row.branchName),
      status: row.status,
      attemptCount: typeof row.attemptCount === 'number' && Number.isInteger(row.attemptCount) ? row.attemptCount : 0,
      lastResultCode: optionalText(row.lastResultCode),
      lastAttemptAt: optionalText(row.lastAttemptAt),
      nextRetryAt: optionalText(row.nextRetryAt),
    }];
  });
}

function formatDate(value: string | null) {
  const date = value ? new Date(value) : null;
  return date && !Number.isNaN(date.getTime())
    ? new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium', timeStyle: 'short' }).format(date)
    : '—';
}

function subjectLabel(row: ProcessingRow) {
  if (row.subjectKind === 'commercial_order') return 'Complete purchase';
  let label = 'Installment agreement';
  if (row.branchName) label += ' · ' + row.branchName;
  if (row.installmentAmount !== null && row.installmentCurrency && /^[A-Z]{3}$/.test(row.installmentCurrency)) {
    label += ' · ' + new Intl.NumberFormat('en-NG', { style: 'currency', currency: row.installmentCurrency }).format(row.installmentAmount);
  }
  return label;
}

function blockerLabel(code: string | null) {
  switch (code) {
    case 'master_agreement_missing': return 'Required Master Agreement unavailable';
    case 'order_form_template_missing':
    case 'production_order_form_template_missing': return 'Published Order Form template unavailable';
    case 'order_form_template_not_production_authorized': return 'Order Form template requires review';
    case 'orchestration_error': return 'Agreement preparation could not finish';
    default: return 'Agreement preparation requires review';
  }
}

export default function AgreementPackageRecovery({ session, tenantId, processing, onRefresh }: {
  session: Session;
  tenantId: string;
  processing: unknown;
  onRefresh: () => Promise<void>;
}) {
  // A transport failure is ambiguous. Keep the exact command in this tab,
  // including across a refresh. The server remains the authorization,
  // result and replay authority; no offline mutation is queued.
  const storageKey = 'sellertray:agreement-recovery:v1:' + session.user.id + ':' + tenantId;
  const [pending, setPending] = useState<RecoveryRequest | null>(() => readSavedRequest(storageKey));
  const [selectedId, setSelectedId] = useState<string | null>(pending?.processingId ?? null);
  const [reason, setReason] = useState(pending?.reason ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [confirmDiscard, setConfirmDiscard] = useState(false);
  const mounted = useRef(true);
  const inFlight = useRef(false);
  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; };
  }, []);

  const items = parseProcessing(processing, tenantId);
  const exceptions = items.filter((row) => row.status !== 'resolved');
  const selected = items.find((row) => row.id === selectedId) ?? null;

  async function recover() {
    if (inFlight.current) return;
    const clean = normalizeReason(reason);
    if (!pending && (!selected || !isRecoverable(selected) || !validReason(clean))) return;
    const request = pending ?? { processingId: selected!.id, commandId: crypto.randomUUID(), reason: clean };
    try {
      sessionStorage.setItem(storageKey, JSON.stringify(request));
    } catch {
      setError('This browser could not retain a retry reference. Enable session storage before submitting recovery.');
      return;
    }
    setPending(request);
    setReason(request.reason);
    inFlight.current = true;
    setBusy(true);
    setError(null);
    setMessage(null);
    setConfirmDiscard(false);
    try {
      const response = await invokeJson<RecoveryResponse>('master-agreements', {
        action: 'admin_reconcile_agreement_package',
        tenantId,
        processingId: request.processingId,
        commandId: request.commandId,
        reason: request.reason,
      }, session);
      const result = record(response.result);
      if (response.ok !== true || result.processingId !== request.processingId
        || !isStatus(result.processingStatus) || typeof result.idempotentReplay !== 'boolean') {
        throw new Error('Recovery response could not be verified.');
      }
      // Clear only after a bound result. If storage clearing fails, the saved
      // request still replays safely instead of causing another attempt.
      try { sessionStorage.removeItem(storageKey); } catch { /* exact replay remains safe */ }
      if (!mounted.current) return;
      setPending(null);
      setSelectedId(null);
      setReason('');
      setMessage(result.processingStatus === 'resolved'
        ? 'Agreement Package is ready for merchant review. No acceptance or payment was performed.'
        : 'Recovery was recorded. The Agreement Package still needs attention; review its current status before starting another attempt.');
      await onRefresh();
    } catch (cause) {
      if (!mounted.current) return;
      const detail = cause instanceof Error ? cause.message : 'The result was not confirmed.';
      setError(detail + ' Retry the same request to retrieve its recorded result without counting another attempt.');
    } finally {
      inFlight.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  function clearSavedRequest() {
    if (inFlight.current || !confirmDiscard) return;
    try { sessionStorage.removeItem(storageKey); } catch {
      setError('Unable to remove the saved retry reference. Retry the original request instead.');
      return;
    }
    setPending(null);
    setSelectedId(null);
    setReason('');
    setConfirmDiscard(false);
    setError(null);
    setMessage('Local retry reference cleared. No server-side action was reversed.');
  }

  return <article className="workspace-panel">
    <div className="workspace-panel-heading">
      <div>
        <h2>Agreement Package recovery</h2>
        <p>Review preparation exceptions for the selected Business. Recovery prepares the governed document; it does not accept an agreement, confirm a purchase or record payment.</p>
      </div>
      <button type="button" className="workspace-button text compact" disabled={busy} onClick={() => { void onRefresh(); }}>Refresh</button>
    </div>
    {error ? <div className="workspace-banner error" role="alert">{error}</div> : null}
    {message ? <div className="workspace-banner success" role="status">{message}</div> : null}
    {!exceptions.length && !pending ? <div className="workspace-empty-state"><strong>No preparation exceptions in the current view</strong></div> : null}
    {exceptions.length ? <div className="workspace-form-stack">
      {exceptions.map((row) => <div className="workspace-panel" key={row.id}>
        <div className="workspace-panel-heading">
          <div>
            <strong>{row.orderReference}</strong>
            <p>{subjectLabel(row)}</p>
          </div>
          <span className="workspace-status-pill warn">{statuses[row.status]}</span>
        </div>
        <div className="workspace-detail-grid">
          <div className="workspace-detail"><span>Reason</span><strong>{row.status === 'pending' ? 'Preparing the document' : blockerLabel(row.lastResultCode)}</strong></div>
          <div className="workspace-detail"><span>Attempts</span><strong>{row.attemptCount}</strong></div>
          <div className="workspace-detail"><span>Last attempt</span><strong>{formatDate(row.lastAttemptAt)}</strong></div>
          <div className="workspace-detail"><span>Retry eligibility</span><strong>{formatDate(row.nextRetryAt)}</strong></div>
        </div>
        <small className="workspace-muted">Exception reference: {row.id}</small>
        {isRecoverable(row) ? <div className="workspace-actions">
          <button type="button" className="workspace-button text compact" disabled={busy || Boolean(pending)}
            onClick={() => { setSelectedId(row.id); setReason(''); setError(null); setMessage(null); }}>Review recovery</button>
        </div> : null}
      </div>)}
    </div> : null}
    {(pending || (selected && isRecoverable(selected))) ? <div className="workspace-form-stack">
      <h3>{pending ? 'Resume recovery request' : 'Recover selected Agreement Package'}</h3>
      <p>{selected ? selected.orderReference + ' · ' + subjectLabel(selected) : 'Saved exception reference: ' + pending?.processingId}</p>
      <label><span>Recovery reason</span>
        <textarea rows={3} maxLength={1000} value={reason} disabled={busy || Boolean(pending)}
          onChange={(event) => setReason(event.target.value)} placeholder="Record why recovery is required. Do not include secrets." />
      </label>
      <div className="workspace-actions">
        <button type="button" className="workspace-button primary" disabled={busy || (!pending && !validReason(normalizeReason(reason)))}
          onClick={() => { void recover(); }}>{busy ? 'Recovering…' : pending ? 'Retry same request' : 'Recover Agreement Package'}</button>
        {!pending ? <button type="button" className="workspace-button text compact" disabled={busy}
          onClick={() => { setSelectedId(null); setReason(''); }}>Cancel</button> : null}
        {pending ? <button type="button" className="workspace-button text compact" disabled={busy}
          onClick={() => setConfirmDiscard(true)}>Clear local retry</button> : null}
      </div>
      {pending && confirmDiscard ? <div className="workspace-banner info">
        <p>Only clear this local reference after checking the current exception and audit result. Clearing it does not undo a committed server action.</p>
        <div className="workspace-actions">
          <button type="button" className="workspace-button text compact" disabled={busy} onClick={clearSavedRequest}>I have checked — clear reference</button>
          <button type="button" className="workspace-button text compact" onClick={() => setConfirmDiscard(false)}>Keep retry reference</button>
        </div>
      </div> : null}
    </div> : null}
  </article>;
}
