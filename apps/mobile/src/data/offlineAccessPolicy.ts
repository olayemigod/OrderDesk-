export type CachedOperationalAccess = { canWrite: boolean; validUntil: string | null };

export function isCachedOperationalAccessAllowed(value: CachedOperationalAccess | null, now = Date.now()): boolean {
  if (value?.canWrite !== true) return false;
  return value.validUntil === null || (Number.isFinite(Date.parse(value.validUntil)) && Date.parse(value.validUntil) > now);
}

/** Version 2 is deliberately incompatible with the Business-only v1 grant.
 * A deadline comes from the server, not from a client-selected term.
 * Elapsed local time is measured from request start (conservative for latency).
 * Clock rollback before receipt, missing facts and unknown versions fail closed.
 * This is a local safety check, never a substitute for server replay authority.
 */
export type BranchOperationalAccess = {
  version: 2; tenantId: string; branchId: string; actorUserId: string;
  canWrite: boolean; resolvedAt: string; offlineValidUntil: string | null;
  localRequestStartedAt: number; localReceivedAt: number;
};
export function isCachedBranchAccessAllowed(value: unknown, tenantId: string, branchId: string, actorUserId: string, now = Date.now()): boolean {
  if (!value || typeof value !== 'object' || !tenantId || !branchId || !actorUserId) return false;
  const x = value as BranchOperationalAccess;
  if (x.version !== 2 || x.canWrite !== true || x.tenantId !== tenantId || x.branchId !== branchId || x.actorUserId !== actorUserId ||
      typeof x.resolvedAt !== 'string' || typeof x.offlineValidUntil !== 'string' ||
      !Number.isFinite(x.localRequestStartedAt) || !Number.isFinite(x.localReceivedAt) || !Number.isFinite(now) ||
      x.localReceivedAt < x.localRequestStartedAt || now < x.localReceivedAt) return false;
  const duration = Date.parse(x.offlineValidUntil)-Date.parse(x.resolvedAt);
  return Number.isFinite(duration) && duration > 0 && duration <= 86_400_000 &&
    now-x.localRequestStartedAt < duration;
}
