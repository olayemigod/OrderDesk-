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
  const renewal = record(preview?.renewal);
  const usage = record(preview?.usageEvidence);
  const meterReadiness = record(usage.meterReadiness);
  const staffPopulation = record(usage.staffPopulationContext);
  const changeReviews = rows(preview?.planChangeReviews);
  const renewalMessages: Record<string, string> = {
    no_subscription: 'No native Branch subscription is available to renew.',
    subscription_review: 'This Branch needs a subscription review before renewal.',
    renewal_pending: 'A renewal commitment already exists. Review it in your billing records.',
    withdrawn_plan_review_required: 'The previous plan is no longer offered. Contact support for a reviewed replacement before renewing.',
    subscriber_treatment_required: 'No approved renewal offer is currently available. Contact support to review your subscription terms.',
    recovery_offer_available: 'This Branch subscription has expired. Review the available offer to restore access. A new term starts after verified settlement and agreement confirmation; the expired period is not backdated.',
    offer_available: 'These are the currently approved renewal offers for this Branch, including any authorised retained subscription price.',
  };
  const due = typeof renewal.renewalDueAt === 'string' ? new Date(renewal.renewalDueAt) : null;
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
          || result.purchaseEnabled !== false || !Array.isArray(result.options)
          || record(result.renewal).renewalEnabled !== false || !Array.isArray(record(result.renewal).options)
          || record(result.usageEvidence).enforcementReady !== false
          || record(result.usageEvidence).quotaMeasurementVerified !== false || !Array.isArray(result.planChangeReviews)) {
        throw new Error('Branch plan comparison could not be verified.');
      }
      const readiness = record(record(result.usageEvidence).meterReadiness);
      if (record(result.usageEvidence).meterReadiness != null && (
          readiness.contractVersion !== 1 || readiness.enforcementReady !== false
          || readiness.quotaMeasurementVerified !== false || !Array.isArray(readiness.limits)
          || rows(readiness.limits).some((limit) => limit.enforcementReady !== false
            || limit.commercialUsage !== null || limit.available !== null || !Array.isArray(limit.observations)))) {
        throw new Error('Branch usage evidence could not be verified.');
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
    {preview ? <><section className="panel page-stack">
      <h3>Branch renewal preview</h3>
      <p>{renewalMessages[text(renewal.status)] || 'Renewal status is unavailable.'}</p>
      {renewal.priorPlanWithdrawn === true ? <div className="role-lock">
        <strong>{text(renewal.priorPlanName) || 'Previous plan'} is no longer offered</strong>
        <p className="muted">{renewal.expiredRecovery === true ? 'Your past subscription and records are preserved. A replacement must be reviewed before access can restart.' : 'Your purchased term is unchanged. A replacement plan requires review before the next term.'}</p>
      </div> : null}
      {due && Number.isFinite(due.getTime()) ? <p className="muted">{renewal.expiredRecovery === true ? 'Previous term ended:' : 'Current term ends:'} {due.toLocaleDateString('en-NG')}</p> : null}
      {renewal.currentSubscriptionAmount != null ? <p>{renewal.expiredRecovery === true ? 'Previous subscription:' : 'Current subscription:'} {money(renewal.currentSubscriptionAmount,text(renewal.currency))}</p> : null}
      {record(renewal.planMigrationImpact).targetPlanVersionId ? <div className="role-lock">
        <strong>{renewal.priorPlanWithdrawn === true ? 'Approved replacement plan' : 'Approved change at your next renewal'}</strong>
        <p className="muted">{renewal.expiredRecovery === true ? 'The replacement starts a new term after verified settlement.' : 'Your current plan remains unchanged until the term ends.'} No historical records will be removed. Restrictive changes require further review.</p>
        {rows(record(renewal.planMigrationImpact).limitChanges).map((change, index) => <p key={index}>{text(change.name)}: {change.priorUnlimited === true ? 'Unlimited' : String(change.priorLimit ?? 'Not specified')} → {change.targetUnlimited === true ? 'Unlimited' : String(change.targetLimit ?? 'Not specified')}</p>)}
      </div> : null}
      {rows(renewal.options).map((offer) => <div className="access-card" key={[offer.planVersionId,offer.templateId,offer.currency].map(text).join(':')}>
        <div><span>{text(offer.planName)} · {text(offer.templateName)}</span>
          {rows(offer.addonLines).map((addon) => <p className="muted" key={text(addon.addonVersionId)}>{text(addon.displayName)} · {money(addon.amount,text(offer.currency))}</p>)}
        </div>
        <strong>{money(offer.totalAmount,text(offer.currency))}</strong>
      </div>)}
    </section>
    <section className="panel page-stack">
      <h3>Current Branch usage evidence</h3>
      <p className="muted">Recorded activity and current configuration only. These figures are not commercial quota balances.{renewal.expiredRecovery === true ? ' Current-term activity is unavailable while the Branch subscription is expired.' : ''}</p>
      {meterReadiness.contractVersion === 1 ? <div className="settings-grid two">
        {rows(meterReadiness.limits).map((limit) => <div className="role-lock" key={text(limit.code)}>
          <strong>{text(limit.displayName)}</strong>
          <p className="muted">{limit.commercialState === 'definition_not_active' || limit.commercialState === 'meter_unbound' ? 'Usage allowance not configured' : 'Usage allowance not verified'}</p>
          {limit.code === 'staff_seats' && <p className="muted">Operating scope describes current Branch permissions, not subscription availability. Explicit and default assignments are subsets, and read-only access is not operating access.</p>}
          {limit.code === 'device_count' && <p className="muted">Registers, open shifts and printers are configuration and activity records, not verified POS installations. Physical POS device usage is unavailable.</p>}
          {limit.code === 'whatsapp_usage' && <p className="muted">Processing and queue states describe the same recorded messages, not additional usage. Provider acknowledgement does not confirm recipient delivery.</p>}
          {rows(limit.observations).length === 0 ? <p>Recorded activity unavailable</p> : rows(limit.observations).map((observation) => <p key={text(observation.sourceCode)}>{text(observation.displayName)}: {observation.observationState === 'observed' && typeof observation.observedValue === 'number' ? observation.observedValue.toLocaleString('en-NG') : 'Unavailable'}</p>)}
          {limit.code === 'staff_seats' && staffPopulation.scopeKind === 'business' && <div className="page-stack">
            <strong>Business-wide team context</strong>
            <p className="muted">These memberships and pending invitation records are not assigned to this Branch as seats.</p>
            {[
              ['Cashier memberships',staffPopulation.currentCashierMemberships],
              ['Manager memberships',staffPopulation.currentManagerMemberships],
              ['Owner memberships',staffPopulation.currentOwnerMemberships],
              ['Unexpired pending Cashier invitations',staffPopulation.unexpiredPendingCashierInvitations],
              ['Unexpired pending Manager invitations',staffPopulation.unexpiredPendingManagerInvitations],
            ].map(([label,value]) => <p key={String(label)}>{String(label)}: {typeof value === 'number' ? value.toLocaleString('en-NG') : 'Unavailable'}</p>)}
          </div>}
        </div>)}
      </div> : <><p className="muted">Commercial usage allowances and report export usage are unavailable.</p>
      <div className="settings-grid two">
        {[
          ['Cashiers with Branch read scope',usage.staffWithReadAccess],
          ['Active registers',usage.activeRegisters],
          ['Active printer records',usage.activePrinterRecords],
          ['Inbound messages this term',usage.recordedInboundMessages],
          ['Recorded AI order activity this term',usage.recordedAiOrderActivityUnits],
        ].map(([name,value]) => <div className="role-lock" key={String(name)}><span>{String(name)}</span><strong>{typeof value === 'number' ? value.toLocaleString('en-NG') : 'Unavailable'}</strong></div>)}
      </div></>}
    </section>
    <h3>General plan comparison (not a renewal offer)</h3><p className="muted">{preview.setupRequired === true ? 'Branch setup is included.' : 'Existing eligible setup evidence means no repeat setup charge is included.'} Add-ons and new adjustments are not included in this comparison. Final purchase terms must be confirmed separately.</p>
      {rows(preview.options).length === 0 ? <div className="empty-state">No complete plan and payment schedule is currently available.</div> : null}
      {rows(preview.options).map((offer) => {
        const review = changeReviews.find((item) => item.targetPlanVersionId === offer.planVersionId);
        return <div className="panel" key={[offer.planVersionId,offer.billingCycle,offer.currency,offer.templateId].map(text).join(':')}>
        <h3>{text(offer.planName)} · {offer.billingCycle === 'yearly' ? 'Annual' : 'Monthly'}</h3>
        <p>{text(offer.summary)}</p>
        {review ? <div className="role-lock">
          <strong>{review.restrictive === true ? 'Restrictive change — review required' : 'No restrictive change identified in plan grants'}</strong>
          <p className="muted">Comparison only. Commercial approval, usage verification and enforcement are separate.</p>
          {review.effectiveEntitlementReviewRequired === true ? <p>Existing add-on or Business-specific entitlements need a separate review before changing this plan.</p> : null}
          {Array.isArray(review.removedFeatures) && review.removedFeatures.length > 0 ? <p>Features removed: {review.removedFeatures.map(text).join(', ')}</p> : null}
          {Array.isArray(review.removedCapabilities) && review.removedCapabilities.length > 0 ? <p>Capabilities removed: {review.removedCapabilities.map(text).join(', ')}</p> : null}
          {rows(review.limitChanges).map((change,index) => <p key={index}>{text(change.name)}: {change.priorUnlimited === true ? 'Unlimited' : String(change.priorLimit ?? 'Not specified')} → {change.targetUnlimited === true ? 'Unlimited' : String(change.targetLimit ?? 'Not specified')}</p>)}
        </div> : null}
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
      </div>; })}</> : null}
  </article>;
}
