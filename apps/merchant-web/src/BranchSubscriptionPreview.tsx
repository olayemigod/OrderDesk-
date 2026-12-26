import { useRef, useState } from 'react';
import { SellerTraySelect } from './SellerTrayElements';
import { errorMessage, supabase } from './supabase';

type Props = { tenantId: string; centerData: unknown };
const record = (value: unknown): Record<string, unknown> =>
  value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
const text = (value: unknown) => typeof value === 'string' ? value : '';
const rows = (value: unknown) => Array.isArray(value) ? value.map(record) : [];
function money(value: unknown, currency: string) {
  const amount = Number(value);
  if (!Number.isFinite(amount) || !currency) return 'Unavailable';
  try { return new Intl.NumberFormat('en-NG', { style: 'currency', currency }).format(amount); }
  catch { return 'Unavailable'; }
}
export default function BranchSubscriptionPreview({ tenantId, centerData }: Props) {
  const branches = rows(record(centerData).activeBranches);
  const [branchId, setBranchId] = useState('');
  const [preview, setPreview] = useState<Record<string, unknown> | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const request = useRef(0);
  async function compare() {
    if (!branchId || busy || !branches.some((branch) => branch.id === branchId)) return;
    const seq = ++request.current;
    setBusy(true); setError(''); setPreview(null);
    try {
      const { data, error: failure } = await supabase.functions.invoke('commercial-billing', {
        body: { action: 'branch_plan_preview', tenantId, branchId },
      });
      if (failure) throw failure;
      const result = record(record(data).preview);
      if (seq !== request.current) return;
      if (result.tenantId !== tenantId || result.branchId !== branchId || result.previewOnly !== true
          || result.purchaseEnabled !== false || !Array.isArray(result.options)) {
        throw new Error('Branch plan comparison could not be verified.');
      }
      setPreview(result);
    } catch (cause) {
      if (seq === request.current) setError(errorMessage(cause, 'Unable to compare Branch plans.'));
    } finally { if (seq === request.current) setBusy(false); }
  }
  return <article className="panel page-stack">
    <div className="panel-head"><div><h3>Compare Branch subscription plans</h3><p className="muted">Preview only. No purchase, renewal or payment will be created here.</p></div></div>
    <label className="field-label">Branch
      <SellerTraySelect value={branchId} disabled={busy} onChange={(event) => { setBranchId(event.target.value); setPreview(null); setError(''); request.current += 1; }}>
        <option value="">Choose Branch</option>
        {branches.map((branch) => <option key={text(branch.id)} value={text(branch.id)}>{text(branch.name)}</option>)}
      </SellerTraySelect>
    </label>
    <div className="settings-actions"><button type="button" className="secondary-button" disabled={busy || !branchId} onClick={() => void compare()}>{busy ? 'Loading plans…' : 'Compare plans'}</button></div>
    {error ? <div className="error-banner">{error}</div> : null}
    {preview ? <><p className="muted">{preview.setupRequired === true ? 'Branch setup is included.' : 'Existing eligible setup evidence means no repeat setup charge is included.'} Add-ons and new adjustments are not included in this comparison. Final purchase terms must be confirmed separately.</p>
      {rows(preview.options).length === 0 ? <div className="empty-state">No complete plan and payment schedule is currently available.</div> : null}
      {rows(preview.options).map((offer) => <div className="panel" key={[offer.planVersionId,offer.billingCycle,offer.currency,offer.templateId].map(text).join(':')}>
        <h3>{text(offer.planName)} · {offer.billingCycle === 'yearly' ? 'Annual' : 'Monthly'}</h3>
        <p>{text(offer.summary)}</p>
        <div className="settings-grid two">
          <div className="role-lock"><span>Subscription</span><strong>{money(offer.subscriptionAmount,text(offer.currency))}</strong></div>
          <div className="role-lock"><span>Setup</span><strong>{money(offer.setupAmount,text(offer.currency))}</strong></div>
          <div className="role-lock"><span>Total</span><strong>{money(offer.totalAmount,text(offer.currency))}</strong></div>
          <div className="role-lock"><span>Payment option</span><strong>{text(offer.templateName)}{offer.isDefault === true ? ' · Default' : ''}</strong></div>
        </div>
        {rows(offer.installments).map((line) => <div className="access-card" key={String(line.sequence)}>
          <span>Installment {String(line.sequence)}{typeof line.dueOffsetDays === 'number' ? ' · ' + line.dueOffsetDays + ' days from order' : ''}</span>
          <strong>{money(line.amount,text(offer.currency))}</strong>
        </div>)}
      </div>)}</> : null}
  </article>;
}
