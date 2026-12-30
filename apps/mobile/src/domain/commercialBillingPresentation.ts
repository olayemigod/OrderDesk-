// Commercial facts are presentation only; never grant operational access from them.
export type CommercialBillingRow = {
  key: string;
  orderReference: string;
  scopeLabel: string;
  currency: string;
  outstandingAmount: number;
  provisionalUntil: string | null;
};

function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error('Invalid commercial billing response.');
  }
  return value as Record<string, unknown>;
}

function nonEmpty(value: unknown): string {
  if (typeof value !== 'string' || !value.trim()) throw new Error('Invalid commercial billing response.');
  return value;
}

function money(value: unknown): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    throw new Error('Invalid commercial billing amount.');
  }
  return value;
}

function date(value: unknown): string {
  if (typeof value !== 'string' || !Number.isFinite(Date.parse(value))) {
    throw new Error('Invalid commercial entitlement period.');
  }
  return value;
}

export function canViewCommercialBilling(role: string): boolean {
  return role === 'owner' || role === 'manager';
}

export function parseCommercialBillingResponse(payload: unknown, tenantId: string, role: string): CommercialBillingRow[] {
  if (!canViewCommercialBilling(role)) throw new Error('Commercial billing access is restricted.');
  const response = record(payload);
  if (response.ok !== true) throw new Error('Invalid commercial billing response.');
  const center = record(response.center);
  if (center.tenantId !== tenantId || center.actorRole !== role || !Array.isArray(center.orders)) {
    throw new Error('Commercial billing context could not be verified.');
  }

  const rows: CommercialBillingRow[] = [];
  const keys = new Set<string>();
  function add(row: CommercialBillingRow) {
    if (keys.has(row.key)) throw new Error('Duplicate commercial billing obligation.');
    keys.add(row.key);
    rows.push(row);
  }
  for (const raw of center.orders) {
    const order = record(raw);
    const recovery = record(order.purchaseRecovery);
    // Historical cancelled/replaced purchases are not currently collectible.
    if (recovery.purchaseDisposition === 'cancelled' || recovery.purchaseDisposition === 'replaced') continue;
    if (recovery.purchaseDisposition !== 'open') throw new Error('Invalid commercial purchase disposition.');
    const orderId = nonEmpty(order.commercialOrderId);
    const orderReference = nonEmpty(order.orderReference);
    const currency = nonEmpty(order.currency);
    if (!/^[A-Z]{3}$/.test(currency)) throw new Error('Invalid commercial billing currency.');

    if (order.orderKind === 'branch_commercial_v2') {
      if (!Array.isArray(order.branchObligations)) throw new Error('Invalid Branch billing obligations.');
      for (const rawBranch of order.branchObligations) {
        const branch = record(rawBranch);
        if (branch.currency !== currency) throw new Error('Invalid Branch billing currency.');
        add({
          key: nonEmpty(branch.installmentObligationId),
          orderReference,
          scopeLabel: nonEmpty(branch.branchName),
          currency,
          outstandingAmount: money(branch.outstandingAmount),
          // Commercial V2 Branch settlement is not operational entitlement.
          // Do not infer a Branch period from the legacy Business subscription.
          provisionalUntil: null,
        });
      }
      continue;
    }

    const billing = order.billingState == null ? null : record(order.billingState);
    add({
      key: orderId,
      orderReference,
      scopeLabel: 'Business purchase',
      currency,
      outstandingAmount: money(recovery.collectibleOutstandingAmount),
      provisionalUntil: billing?.entitlementState === 'provisional' ? date(billing.provisionalUntil) : null,
    });
  }
  return rows;
}
