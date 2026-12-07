import { useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson, isRecord } from './supabase';

type Cursor = { beforeRecordedAt: string; beforeFingerprint: string };
type Item = {
  eventFingerprint: string; providerReference: string | null;
  providerTransactionReference: string | null; amountSubunit: number | null;
  currency: string | null; providerPaidAt: string | null; recordedAt: string;
  commercialOrderId: string | null; exceptionCode: string;
};
type Page = { items: Item[]; nextCursor: Cursor | null };
const labels: Record<string,string> = {
  unattributed: 'Business not identified', receipt_missing: 'Processing receipt missing',
  receipt_scope_mismatch: 'Business evidence mismatch', processing_exception: 'Processing needs review',
  processing_pending: 'Processing pending',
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
      providerPaidAt: optional(row.providerPaidAt), commercialOrderId: optional(row.commercialOrderId) };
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
  async function load(next: Cursor | null, nextHistory: Array<Cursor | null>) {
    if (inFlight.current) return;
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
      <button className="workspace-button subtle compact" type="button" disabled={busy} onClick={() => void load(null, [])}>{busy ? 'Loading…' : page ? 'Refresh exceptions' : 'Inspect exceptions'}</button>
    </div>
    {error ? <div className="workspace-banner error" role="alert">{error}</div> : null}
    {page ? <>
      <div className="workspace-banner info">Review the provider reference, reported amount and original purchase evidence before any reconciliation. No payment or access can be confirmed here.</div>
      <div className="workspace-table-wrap"><table className="workspace-table"><thead><tr><th>Provider reference</th><th>Reported amount (minor units)</th><th>Payment time</th><th>Review reason</th><th>Purchase</th></tr></thead><tbody>
        {page.items.map(row => <tr key={row.eventFingerprint}><td><strong>{row.providerReference ?? 'Not recorded'}</strong><small>{row.providerTransactionReference ?? 'No transaction reference'}</small></td>
          <td>{row.amountSubunit === null || !row.currency ? 'Incomplete amount evidence' : row.currency + ' ' + row.amountSubunit.toLocaleString('en-NG')}</td><td>{date(row.providerPaidAt)}<small>Received {date(row.recordedAt)}</small></td>
          <td><span className="workspace-status-pill warn">{labels[row.exceptionCode] ?? 'Further review required'}</span></td><td>{row.commercialOrderId ?? 'Not linked'}</td></tr>)}
        {!page.items.length ? <tr><td colSpan={5}><div className="workspace-empty"><strong>No matching exceptions</strong><p>No captured exceptions in this scope and page. This is not a provider balance verification.</p></div></td></tr> : null}
      </tbody></table></div>
      <div className="workspace-pagination"><span>Page {history.length + 1} · {page.items.length} shown</span><div>
        <button className="workspace-button subtle compact" type="button" disabled={busy || !history.length} onClick={() => void load(history[history.length-1] ?? null,history.slice(0,-1))}>Previous</button>
        <button className="workspace-button subtle compact" type="button" disabled={busy || !page.nextCursor} onClick={() => { if (page.nextCursor) void load(page.nextCursor,[...history,cursor]); }}>Next</button>
      </div></div>
    </> : null}
  </section>;
}
