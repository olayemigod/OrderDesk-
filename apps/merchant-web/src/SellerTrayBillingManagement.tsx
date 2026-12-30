import { useEffect, useRef, useState } from 'react';
import { errorMessage, supabase } from './supabase';
import { SellerTraySelect } from './SellerTrayElements';
import SellerTrayInitialPurchase from './SellerTrayInitialPurchase';
import BranchSubscriptionPreview from './BranchSubscriptionPreview';
import PurchaseRecoveryRequest from './PurchaseRecoveryRequest';
import { initialPurchasePresentation } from './initialPurchasePresentation';

type OrderFormState = 'confirmed' | 'ready_for_review' | 'preparing' | 'legacy';
type SettlementState = {
  grossAmount: number;
  approvedAdjustmentAmount: number;
  gatewayPaymentAmount: number;
  directPaymentAmount: number;
  totalConfirmedPaymentAmount: number;
  netAmountDue: number;
  outstandingAmount: number;
  overpaymentAmount: number;
  settlementStatus: string;
  nextInstallmentScheduleId: string | null;
  nextPayableAmount: number;
};
type HistoryRow = {
  id: string;
  amount: number;
  branchId?: string;
  branchName?: string;
  reason?: string;
  paymentReference?: string;
  paymentMethod?: string;
  provider?: string;
  providerReference?: string;
  paidAt?: string;
  approvedAt?: string;
  recordedAt?: string;
};
type PaymentMethodOption = { id: string; displayName: string; onlineCheckout: boolean; instructions: string | null };
type BranchSettlement = SettlementState & {
  obligationId: string;
  branchName: string;
  methodName: string | null;
  selectedMethodId: string | null;
  availablePaymentMethods: PaymentMethodOption[];
  paymentMethodChangeBlocked: boolean;
  paymentCheckoutAvailable: boolean;
};
type CommercialOrder = {
  isBranchPurchase: boolean;
  branchObligations: BranchSettlement[];
  commercialOrderId: string;
  orderReference: string;
  orderedAt: string;
  currency: string;
  grossAmount: number;
  planCode: string | null;
  billingCycle: string | null;
  installmentObligationId: string | null;
  orderFormId: string | null;
  orderFormReference: string | null;
  orderFormState: OrderFormState;
  settlement: SettlementState;
  recoveryAvailable: boolean;
  purchaseDisposition: string;
  collectibleOutstandingAmount: number;
  replacementOrderId: string | null;
  adjustments: HistoryRow[];
  directPayments: HistoryRow[];
  gatewayPayments: HistoryRow[];
};
type BillingCenter = {
  tenantId: string;
  actorRole: 'owner' | 'manager';
  canPay: boolean;
  orders: CommercialOrder[];
};
type CheckoutResponse = { status?: string; needsNewCommand?: boolean; authorizationUrl?: string };
type BillingProps = { tenantId: string; onReviewOrderForm: () => void };

export default function SellerTrayBillingManagement({ tenantId, onReviewOrderForm }: BillingProps) {
  const [center, setCenter] = useState<BillingCenter | null>(null);
  const [centerPayload, setCenterPayload] = useState<unknown | null>(null);
  const [loading, setLoading] = useState(true);
  const [payingOrderId, setPayingOrderId] = useState<string | null>(null);
  const [methodDrafts, setMethodDrafts] = useState<Record<string, string>>({});
  const [selectingMethod, setSelectingMethod] = useState<string | null>(null);
  const selectionInFlight = useRef(false);
  const currentTenant = useRef(tenantId);
  currentTenant.current = tenantId;
  const [loadError, setLoadError] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const loadSequence = useRef(0);

  useEffect(() => { setMethodDrafts({}); setCenter(null); setCenterPayload(null); void load(); }, [tenantId]);

  async function load() {
    const sequence = ++loadSequence.current;
    setLoading(true); setLoadError(null); setError(null);
    try {
      const { data, error: functionError } = await supabase.functions.invoke('commercial-billing', { body: { action: 'center', tenantId } });
      if (functionError) throw functionError;
      if (sequence !== loadSequence.current) return;
      const rawCenter = record(data).center;
      const parsedCenter = parseCenter(rawCenter);
      if (parsedCenter.tenantId !== tenantId) throw new Error('SellerTray billing details were unavailable.');
      setCenterPayload(rawCenter);
      setCenter(parsedCenter);
    } catch {
      if (sequence !== loadSequence.current) return;
      setCenter(null);
      setCenterPayload(null);
      setLoadError('SellerTray billing details could not be loaded. Refresh and try again.');
    } finally { if (sequence === loadSequence.current) setLoading(false); }
  }

  async function selectPaymentMethod(order: CommercialOrder, branch: BranchSettlement) {
    const methodVersionId = methodDrafts[branch.obligationId];
    if (selectionInFlight.current || payingOrderId || loading || center?.tenantId !== tenantId || !center.canPay
      || order.purchaseDisposition !== 'open' || order.orderFormState !== 'confirmed'
      || branch.paymentMethodChangeBlocked || branch.outstandingAmount < 0.005 || !branch.nextInstallmentScheduleId
      || !branch.availablePaymentMethods.some((method) => method.id === methodVersionId)
      || methodVersionId === branch.selectedMethodId) return;
    selectionInFlight.current = true;
    setSelectingMethod(branch.obligationId); setError(null); setMessage(null);
    try {
      const { data: authData, error: authError } = await supabase.auth.getSession();
      const actorId = authData.session?.user.id;
      if (authError || !actorId) throw new Error('Sign in again before selecting payment.');
      if (currentTenant.current !== tenantId) return;
      const storageKey = 'sellertray:commercial-method:' + actorId + ':' + tenantId + ':' + branch.obligationId + ':' + methodVersionId;
      const saved = safeSessionStorageGet(storageKey);
      const commandId = isUuid(saved) ? saved : crypto.randomUUID();
      // Persist the exact intent before sending; a failed/ambiguous response
      // must be retried with the same command, not a new selection event.
      window.sessionStorage.setItem(storageKey, commandId);
      const { data, error: functionError } = await supabase.functions.invoke('commercial-billing', {
        body: { action: 'select_payment_method', tenantId, installmentObligationId: branch.obligationId,
          paymentMethodVersionId: methodVersionId, commandId },
      });
      if (functionError) throw functionError;
      const result = record(data);
      if (result.ok !== true || !isUuid(stringOrNull(result.selectionId))) throw new Error('Payment selection could not be verified.');
      safeSessionStorageRemove(storageKey);
      if (currentTenant.current !== tenantId) return;
      setMethodDrafts((current) => { const next = { ...current }; delete next[branch.obligationId]; return next; });
      setMessage('Payment method recorded. No payment has been confirmed.');
      await load();
    } catch (cause) {
      if (currentTenant.current === tenantId) {
        setError(errorMessage(cause, 'Unable to verify the payment-method selection. Refresh or retry the same selection.'));
      }
    } finally {
      selectionInFlight.current = false;
      setSelectingMethod(null);
    }
  }

  async function pay(order: CommercialOrder, branch?: BranchSettlement) {
    if (selectionInFlight.current || loading || center?.tenantId !== tenantId) return;
    if (order.isBranchPurchase && (!branch || !order.branchObligations.some((item) =>
      item.obligationId === branch.obligationId && item.nextInstallmentScheduleId === branch.nextInstallmentScheduleId
      && item.paymentCheckoutAvailable))) return;
    const payable = branch ?? order.settlement;
    const scheduleId = payable.nextInstallmentScheduleId;
    const paymentReady = order.orderFormState === 'confirmed' || order.orderFormState === 'legacy';
    if (order.purchaseDisposition !== 'open' || !paymentReady || !center?.canPay || !scheduleId || payable.outstandingAmount < 0.005 || payingOrderId) return;
    setPayingOrderId(branch?.obligationId ?? order.commercialOrderId); setError(null); setMessage(null);
    const storageKey = checkoutStorageKey(tenantId, scheduleId);
    const storedCommand = safeSessionStorageGet(storageKey);
    const commandId = isUuid(storedCommand) ? storedCommand : crypto.randomUUID();
    safeSessionStorageSet(storageKey, commandId);
    try {
      const { data, error: functionError } = await supabase.functions.invoke('billing-checkout', { body: { tenantId, installmentScheduleId: scheduleId, commandId } });
      if (functionError) throw functionError;
      const response = record(data) as CheckoutResponse;
      if (response.status === 'paid') {
        safeSessionStorageRemove(storageKey);
        setMessage('This SellerTray balance is already paid.');
        await load();
        return;
      }
      if (response.status === 'retry_required' && response.needsNewCommand === true) {
        safeSessionStorageRemove(storageKey);
        setMessage('The previous secure checkout could not start. Select Pay SellerTray again to create a new payment attempt.');
        await load();
        return;
      }
      if (typeof response.authorizationUrl !== 'string' || !response.authorizationUrl) throw new Error('SellerTray did not return the secure payment page.');
      window.location.assign(response.authorizationUrl);
    } catch (cause) {
      setError(errorMessage(cause, 'Unable to start SellerTray payment. Retry to continue the same checkout.'));
    } finally { setPayingOrderId(null); }
  }

  if (loading && !center) return <article className="panel"><p className="muted">Loading billing…</p></article>;
  const initialPresentation = initialPurchasePresentation(centerPayload);

  return <section className="page-stack">
    <div className="section-heading">
      <div><p className="eyebrow">SellerTray subscription</p><h2>Billing</h2></div>
      <p className="muted">Choose your SellerTray plan, review the purchase-specific Order Form, then complete the amount due. Customer receivables remain under Payments & Receivables.</p>
    </div>
    <article className="panel" aria-label="Commercial onboarding workflow">
      <div className="section-heading"><div><p className="eyebrow">Commercial onboarding</p><h3>{initialPresentation.reviewRequired ? 'Step 1 of 3 · Agreements' : 'Step 2 of 3 · Billing'}</h3></div><span className="status-chip">{initialPresentation.reviewRequired ? 'Agreement required' : 'Billing'}</span></div>
      <div className="settings-grid two">
        <Fact label="Step 1" value={initialPresentation.agreementLabel} />
        <Fact label="Step 2" value={initialPresentation.reviewRequired ? 'Billing · Locked' : 'Billing'} />
        <Fact label="Step 3" value="Setup & Activation" />
      </div>
      <p className="muted">{initialPresentation.reviewRequired ? initialPresentation.blockedReason : 'Choose the plan and Branches for this purchase. SellerTray then prepares an Order Form for your review before payment.'}</p>
      {initialPresentation.reviewRequired ? <div className="settings-actions"><button type="button" className="primary-button" onClick={onReviewOrderForm}>Review Master Agreement</button></div> : null}
    </article>
    {loadError ? <div className="error-banner">{loadError}<button type="button" onClick={() => void load()}>Retry</button></div> : null}
    {error ? <div className="error-banner">{error}<button type="button" onClick={() => setError(null)}>Dismiss</button></div> : null}
    {message ? <div className="success-banner">{message}<button type="button" onClick={() => setMessage(null)}>Dismiss</button></div> : null}

    {center && centerPayload !== null && record(centerPayload).nativeBranchPurchaseEnabled === true
      ? <BranchSubscriptionPreview key={tenantId} tenantId={tenantId} centerData={centerPayload} /> : null}

    {center && centerPayload !== null && center.orders.length === 0 ? <SellerTrayInitialPurchase tenantId={tenantId} centerData={centerPayload} onChanged={load} onContinueToOrderForm={onReviewOrderForm} /> : null}

    {center && center.orders.length === 0 ? <article className="panel empty-state"><strong>No SellerTray purchase yet</strong><p>{initialPresentation.canPurchase ? 'The Business Owner can choose a plan above to prepare the first purchase and its Order Form.' : initialPresentation.blockedReason}</p></article> : center?.orders.map((order) => {
      const state = order.settlement;
      const paymentReady = order.orderFormState === 'confirmed' || order.orderFormState === 'legacy';
      const closed = order.purchaseDisposition !== 'open';
      const canPay = !closed && paymentReady && center.canPay && state.outstandingAmount >= 0.005 && Boolean(state.nextInstallmentScheduleId);
      return <article className="panel" key={order.commercialOrderId}>
        <div className="panel-head">
          <div><p className="eyebrow">{order.orderReference || 'SellerTray purchase'}</p><h3>{order.planCode ? `${title(order.planCode)} SellerTray` : 'SellerTray purchase'}</h3><p className="muted">Created {formatDate(order.orderedAt)}{order.billingCycle ? ` · ${title(order.billingCycle)} billing` : ''}</p></div>
          <span className="role-pill">{title((closed ? order.purchaseDisposition : state.settlementStatus).replaceAll('_', ' '))}</span>
        </div>
        <div className="settings-grid two">
          <Fact label="Purchase total" value={money(state.grossAmount || order.grossAmount, order.currency)} />
          <Fact label="Discounts" value={money(state.approvedAdjustmentAmount, order.currency)} />
          <Fact label="Paid" value={money(state.totalConfirmedPaymentAmount, order.currency)} />
          <Fact label="Outstanding payable" value={money(order.collectibleOutstandingAmount, order.currency)} />
        </div>

        {closed ? <div className="governance-note">
          This purchase is {order.purchaseDisposition}. It is no longer payable. Original financial records remain available.
          {order.replacementOrderId ? ' Replacement purchase: ' + (center.orders.find((item) => item.commercialOrderId === order.replacementOrderId)?.orderReference ?? 'see current purchases above') : ''}
        </div> : null}
        {!closed && order.orderFormState === 'ready_for_review' ? <div className="access-card">
          <span style={{ flex: 1 }}><strong>Order Form ready for review</strong><small>{order.orderFormReference ? `${order.orderFormReference} · ` : ''}Review and confirm the purchase-specific Order Form before payment.</small></span>
          <button type="button" className="primary-button" onClick={onReviewOrderForm}>Review Order Form</button>
        </div> : null}
        {!closed && order.orderFormState === 'preparing' ? <div className="warning-banner">SellerTray is preparing the Order Form for this purchase. Payment will become available after the Order Form is ready and confirmed.</div> : null}
        {!closed && order.orderFormState === 'legacy' ? <div className="governance-note">This existing purchase predates the current Order Form workflow. Its payment history remains available without rewriting the original commercial record.</div> : null}

        {order.isBranchPurchase ? <div className="page-stack">
          <h3>Branch payment balances</h3>
          {!order.branchObligations.length ? <div className="warning-banner">Branch payment details are unavailable. Refresh Billing before making a payment.</div> : null}
          {order.branchObligations.map((branch) => <div key={branch.obligationId} className="panel">
            <div className="panel-head"><div><h3>{branch.branchName}</h3><p className="muted">{branch.methodName || 'Payment method not selected'}</p></div><span className="role-pill">{title(branch.settlementStatus.replaceAll('_', ' '))}</span></div>
            <div className="settings-grid two">
              <Fact label="Branch purchase total" value={money(branch.grossAmount, order.currency)} />
              <Fact label="Paid" value={money(branch.totalConfirmedPaymentAmount, order.currency)} />
              <Fact label="Outstanding" value={money(branch.outstandingAmount, order.currency)} />
              <Fact label="Amount due now" value={money(branch.nextPayableAmount, order.currency)} />
            </div>
            {!closed && paymentReady && branch.outstandingAmount >= 0.005 ? <div className="page-stack">
              {center.canPay && branch.availablePaymentMethods.length > 0 && !branch.paymentMethodChangeBlocked ? <div className="access-card">
                <label style={{ flex: 1 }}>Payment method for {branch.branchName}
                  <SellerTraySelect value={methodDrafts[branch.obligationId] ?? (branch.availablePaymentMethods.some((method) => method.id === branch.selectedMethodId) ? branch.selectedMethodId ?? '' : '')}
                    disabled={loading || selectingMethod !== null || payingOrderId !== null}
                    onChange={(event) => setMethodDrafts((current) => ({ ...current, [branch.obligationId]: event.target.value }))}>
                    <option value="">Choose a payment method</option>
                    {branch.availablePaymentMethods.map((method) => <option key={method.id} value={method.id}>{method.displayName}</option>)}
                  </SellerTraySelect>
                </label>
                <button type="button" className="secondary-button"
                  disabled={loading || selectingMethod !== null || payingOrderId !== null || !methodDrafts[branch.obligationId] || methodDrafts[branch.obligationId] === branch.selectedMethodId}
                  onClick={() => void selectPaymentMethod(order, branch)}>{selectingMethod === branch.obligationId ? 'Saving…' : 'Save payment method'}</button>
              </div> : null}
              {branch.paymentMethodChangeBlocked ? <p className="muted">An existing secure checkout is open. Complete or resolve it before changing payment method.</p> : null}
              {branch.availablePaymentMethods.find((method) => method.id === branch.selectedMethodId)?.instructions
                ? <div className="governance-note"><strong>Payment instructions</strong><p style={{ whiteSpace: 'pre-wrap' }}>{branch.availablePaymentMethods.find((method) => method.id === branch.selectedMethodId)?.instructions}</p><p>Payment remains outstanding until ProcessEdge verifies and confirms it.</p></div> : null}
              <div className="access-card">
                <span style={{ flex: 1 }}>{branch.paymentCheckoutAvailable ? 'Pay the current Branch installment.' : !branch.availablePaymentMethods.length ? 'No supported payment method is currently available. Contact SellerTray support.' : 'Online checkout requires a saved eligible online payment method.'}</span>
                {center.canPay && branch.paymentCheckoutAvailable && branch.nextInstallmentScheduleId
                  ? <button type="button" className="primary-button" disabled={loading || payingOrderId !== null || selectingMethod !== null || Boolean(methodDrafts[branch.obligationId] && methodDrafts[branch.obligationId] !== branch.selectedMethodId)} onClick={() => void pay(order, branch)}>{payingOrderId === branch.obligationId ? 'Opening secure payment…' : 'Pay Branch installment'}</button>
                  : null}
              </div>
            </div> : null}
          </div>)}
        </div> : null}
        {!order.isBranchPurchase && !closed && state.outstandingAmount >= 0.005 && paymentReady ? <div className="access-card">
          <span style={{ flex: 1 }}><strong>Amount due now: {money(state.nextPayableAmount, order.currency)}</strong><small>SellerTray calculates this from the confirmed purchase, approved discounts and payments already received.</small></span>
          {canPay ? <button type="button" className="primary-button" disabled={payingOrderId !== null} onClick={() => void pay(order)}>{payingOrderId === order.commercialOrderId ? 'Opening secure payment…' : 'Pay SellerTray'}</button> : center.canPay ? <span className="role-pill">No payable installment</span> : <span className="role-pill">Owner payment</span>}
        </div> : !closed && state.outstandingAmount < 0.005 ? <div className="success-banner">This SellerTray purchase is fully paid.</div> : null}

        {order.recoveryAvailable ? <PurchaseRecoveryRequest key={tenantId + ':' + order.commercialOrderId} tenantId={tenantId} commercialOrderId={order.commercialOrderId} /> : null}
        <HistorySection title="Discounts & adjustments" empty="No approved discount or adjustment." rows={order.adjustments} currency={order.currency} kind="adjustment" />
        <HistorySection title="Direct ProcessEdge payments" empty="No direct ProcessEdge payment confirmation." rows={order.directPayments} currency={order.currency} kind="direct" />
        <HistorySection title="Gateway payments" empty="No gateway payment confirmation." rows={order.gatewayPayments} currency={order.currency} kind="gateway" />
      </article>;
    })}
  </section>;
}

function HistorySection({ title: heading, empty, rows, currency, kind }: { title: string; empty: string; rows: HistoryRow[]; currency: string; kind: 'adjustment' | 'direct' | 'gateway' }) {
  return <div className="page-stack">
    <div className="section-heading"><div><h3>{heading}</h3></div></div>
    {!rows.length ? <div className="empty-state"><p>{empty}</p></div> : rows.map((row) => <div className="access-card" key={row.id}>
      <span style={{ flex: 1 }}><strong>{money(row.amount, currency)}</strong>{row.branchName ? <small>Branch: {row.branchName}</small> : null}<small>{kind === 'adjustment' ? row.reason || 'Approved discount' : kind === 'direct' ? `${row.paymentMethod ? title(row.paymentMethod.replaceAll('_', ' ')) : 'Direct payment'}${row.paymentReference ? ` · ${row.paymentReference}` : ''}` : `${row.provider ? title(row.provider) : 'Gateway'}${row.providerReference ? ` · ${row.providerReference}` : ''}`}</small></span>
      <span className="role-pill">{formatDate(row.paidAt || row.approvedAt || row.recordedAt || '')}</span>
    </div>)}
  </div>;
}
function Fact({ label, value }: { label: string; value: string }) { return <div className="role-lock"><span>{label}</span><strong>{value}</strong></div>; }
function record(value: unknown): Record<string, unknown> { return typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Record<string, unknown> : {}; }
function stringOrNull(value: unknown): string | null { return typeof value === 'string' && value ? value : null; }
function numberValue(value: unknown): number { const parsed = typeof value === 'number' ? value : Number(value ?? 0); return Number.isFinite(parsed) ? parsed : 0; }
function parseHistory(value: unknown): HistoryRow[] {
  return Array.isArray(value) ? value.flatMap((raw) => {
    const row = record(raw); const id = stringOrNull(row.id); if (!id) return [];
    return [{ id, amount: numberValue(row.amount), branchId: stringOrNull(row.branchId) ?? undefined, branchName: stringOrNull(row.branchId) ? stringOrNull(row.branchName) ?? undefined : undefined, reason: stringOrNull(row.reason) ?? undefined, paymentReference: stringOrNull(row.paymentReference) ?? undefined, paymentMethod: stringOrNull(row.paymentMethod) ?? undefined, provider: stringOrNull(row.provider) ?? undefined, providerReference: stringOrNull(row.providerReference) ?? undefined, paidAt: stringOrNull(row.paidAt) ?? undefined, approvedAt: stringOrNull(row.approvedAt) ?? undefined, recordedAt: stringOrNull(row.recordedAt) ?? undefined }];
  }) : [];
}
function parseSettlement(row: Record<string, unknown>): SettlementState {
  return {
    grossAmount: numberValue(row.grossAmount), approvedAdjustmentAmount: numberValue(row.approvedAdjustmentAmount),
    gatewayPaymentAmount: numberValue(row.gatewayPaymentAmount), directPaymentAmount: numberValue(row.directPaymentAmount),
    totalConfirmedPaymentAmount: numberValue(row.totalConfirmedPaymentAmount), netAmountDue: numberValue(row.netAmountDue),
    outstandingAmount: numberValue(row.outstandingAmount), overpaymentAmount: numberValue(row.overpaymentAmount),
    settlementStatus: String(row.settlementStatus ?? 'unsettled'),
    nextInstallmentScheduleId: stringOrNull(row.nextInstallmentScheduleId), nextPayableAmount: numberValue(row.nextPayableAmount),
  };
}
function parseCenter(value: unknown): BillingCenter {
  const root = record(value);
  const orders = Array.isArray(root.orders) ? root.orders.flatMap((raw) => {
    const row = record(raw); const commercialOrderId = stringOrNull(row.commercialOrderId); if (!commercialOrderId) return [];
    const settlementRaw = record(row.settlement);
    const settlement = parseSettlement(settlementRaw);
    const isBranchPurchase = row.orderKind === 'branch_commercial_v2' || Array.isArray(settlementRaw.obligations);
    const branchObligations: BranchSettlement[] = Array.isArray(row.branchObligations) ? row.branchObligations.flatMap((raw) => {
      const item = record(raw);
      const obligationId = stringOrNull(item.installmentObligationId);
      if (!obligationId || item.commercialOrderId !== commercialOrderId || item.tenantId !== root.tenantId
        || !stringOrNull(item.branchId)) return [];
      return [{ ...parseSettlement(item), obligationId, branchName: stringOrNull(item.branchName) ?? 'Branch',
        methodName: stringOrNull(record(item.paymentMethodSelection).displayName),
        selectedMethodId: stringOrNull(record(item.paymentMethodSelection).paymentMethodVersionId),
        availablePaymentMethods: Array.isArray(item.availablePaymentMethods) ? item.availablePaymentMethods.flatMap((rawMethod) => {
          const method = record(rawMethod); const id = stringOrNull(method.id); const name = stringOrNull(method.displayName);
          if (!isUuid(id) || !name) return [];
          return [{ id, displayName: name, onlineCheckout: method.onlineCheckout === true, instructions: stringOrNull(method.instructions) }];
        }) : [],
        paymentMethodChangeBlocked: item.paymentMethodChangeBlocked === true,
        paymentCheckoutAvailable: item.paymentCheckoutAvailable === true }];
    }) : [];
    const rawOrderFormState = String(row.orderFormState ?? '');
    const orderFormState: OrderFormState = rawOrderFormState === 'confirmed' || rawOrderFormState === 'ready_for_review'
      || rawOrderFormState === 'preparing' || (rawOrderFormState === 'legacy' && !isBranchPurchase)
      ? rawOrderFormState : 'preparing';
    const recovery = record(row.purchaseRecovery);
    const recoveryAvailable = ['open', 'cancelled', 'replaced'].includes(String(recovery.purchaseDisposition));
    const purchaseDisposition = recoveryAvailable ? String(recovery.purchaseDisposition) : 'open';
    return [{ isBranchPurchase, branchObligations, recoveryAvailable, purchaseDisposition, collectibleOutstandingAmount: recoveryAvailable ? numberValue(recovery.collectibleOutstandingAmount) : settlement.outstandingAmount, replacementOrderId: stringOrNull(recovery.replacementOrderId), commercialOrderId, orderReference: String(row.orderReference ?? ''), orderedAt: String(row.orderedAt ?? ''), currency: String(row.currency ?? settlementRaw.currency ?? 'NGN'), grossAmount: numberValue(row.grossAmount), planCode: stringOrNull(row.planCode), billingCycle: stringOrNull(row.billingCycle), installmentObligationId: stringOrNull(row.installmentObligationId), orderFormId: stringOrNull(row.orderFormId), orderFormReference: stringOrNull(row.orderFormReference), orderFormState, settlement, adjustments: parseHistory(row.adjustments), directPayments: parseHistory(row.directPayments), gatewayPayments: parseHistory(row.gatewayPayments) } satisfies CommercialOrder];
  }) : [];
  return { tenantId: String(root.tenantId ?? ''), actorRole: root.actorRole === 'owner' ? 'owner' : 'manager', canPay: root.canPay === true, orders };
}
function checkoutStorageKey(tenantId: string, scheduleId: string) { return `sellertray:installment-checkout:${tenantId}:${scheduleId}`; }
function safeSessionStorageGet(key: string) { try { return window.sessionStorage.getItem(key); } catch { return null; } }
function safeSessionStorageSet(key: string, value: string) { try { window.sessionStorage.setItem(key, value); } catch { /* browser storage unavailable */ } }
function safeSessionStorageRemove(key: string) { try { window.sessionStorage.removeItem(key); } catch { /* browser storage unavailable */ } }
function isUuid(value: string | null): value is string { return typeof value === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value); }
function money(value: number, currency: string) { try { return new Intl.NumberFormat('en-NG', { style: 'currency', currency: currency || 'NGN' }).format(value); } catch { return `${currency || 'NGN'} ${value.toLocaleString()}`; } }
function formatDate(value: string) { if (!value) return '—'; const date = new Date(value); return Number.isNaN(date.getTime()) ? '—' : new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium', timeStyle: 'short' }).format(date); }
function title(value: string) { return value ? value.replace(/\b\w/g, (letter) => letter.toUpperCase()) : value; }
