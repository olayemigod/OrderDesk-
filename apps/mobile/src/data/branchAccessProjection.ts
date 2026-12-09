export type Access = {
  version: 1;
  tenantId: string;
  branchId: string;
  actorUserId: string;
  offlineValidUntil: string | null;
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
      (x.accessMode === 'full' ? !validDate(x.offlineValidUntil) : x.offlineValidUntil !== null) ||
      x.runtimeAuthority !== 'business_compatibility' || x.runtimeCutoverActive !== false ||
      !validDate(x.resolvedAt) || (x.validUntil !== null && !validDate(x.validUntil)) ||
      !['full','read_only'].includes(x.accessMode) ||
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
export function branchAccessLabel(access: Access | null): string {
  if (!access) return 'Access not verified';
  if (access.accessMode === 'full') return 'Operations available';
  return ({ inactive:'Branch inactive',preparation:'Purchase or setup required',expired:'Access expired',
    suspended:'Access suspended',cancelled:'Access cancelled',restricted:'Operations restricted' } as Record<string,string>)[access.effectiveStatus] ?? 'Read only';
}
export function branchRecoveryLabel(access: Access): string | null {
  return access.recoveryAction === 'review_billing' ? 'Review Billing with your Business Owner'
    : access.recoveryAction === 'review_branch' ? 'Review Branch settings with your Business Owner'
    : access.recoveryAction === 'contact_business_owner' ? 'Contact your Business Owner' : null;
}

