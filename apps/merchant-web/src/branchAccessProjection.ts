export type Access = {
  version: 1;
  tenantId: string;
  branchId: string;
  actorUserId: string;
  resolvedAt: string;
  runtimeAuthority: 'business_compatibility';
  runtimeCutoverActive: false;
  effectiveStatus: string;
  accessMode: 'full' | 'read_only';
  reasonCode: string | null;
  validUntil: string | null;
  recoveryAction: 'review_billing' | 'review_branch' | 'contact_business_owner' | null;
  branchSubscription: { found: boolean; effectiveStatus: string; accessMode: string; periodEnd: string | null };
};
export function parseBranchAccess(data: unknown, tenantId: string, branchId: string, actorUserId: string): Access {
  if (!data || typeof data !== 'object') throw new Error('Branch access unavailable');
  const x = data as Access;
  const validDate = (v: unknown) => typeof v === 'string' && Number.isFinite(Date.parse(v));
  if (x.version !== 1 || x.tenantId !== tenantId || x.branchId !== branchId || x.actorUserId !== actorUserId ||
      x.runtimeAuthority !== 'business_compatibility' || x.runtimeCutoverActive !== false ||
      !validDate(x.resolvedAt) || (x.validUntil !== null && !validDate(x.validUntil)) ||
      !['full','read_only'].includes(x.accessMode) ||
      (x.accessMode === 'full') !== (x.effectiveStatus === 'available') ||
      (x.accessMode === 'full' && x.validUntil !== null && Date.parse(x.validUntil) <= Date.parse(x.resolvedAt)) ||
      !['available','inactive','preparation','expired','suspended','cancelled','restricted'].includes(x.effectiveStatus) ||
      ![null,'review_billing','review_branch','contact_business_owner'].includes(x.recoveryAction) ||
      !x.branchSubscription || typeof x.branchSubscription.found !== 'boolean' ||
      typeof x.branchSubscription.effectiveStatus !== 'string' ||
      !['full','read_only','preparation','unresolved'].includes(x.branchSubscription.accessMode) ||
      (x.branchSubscription.periodEnd !== null && !validDate(x.branchSubscription.periodEnd))) {
    throw new Error('Branch access could not be verified');
  }
  return x;
}

/** Charge request latency against the server's window, without comparing
 * the device clock directly with the server clock. */
export function remainingAccessMs(access: Access, started: number, received: number): number | null {
  if (access.accessMode !== 'full' || access.validUntil === null) return null;
  const elapsed = received - started;
  const remaining = Date.parse(access.validUntil) - Date.parse(access.resolvedAt) - elapsed;
  if (!Number.isFinite(remaining) || elapsed < 0 || remaining <= 0) {
    throw new Error('Branch access expired during verification');
  }
  return remaining;
}
