import AsyncStorage from '@react-native-async-storage/async-storage';
import { supabase } from '../lib/supabase';
import { parseBranchAccess, type Access } from './branchAccessProjection';
import { isLikelyConnectivityError } from './connectivityError';
import { isCachedBranchAccessAllowed, type BranchOperationalAccess, type CachedOperationalAccess } from './offlineAccessPolicy';

// Retain the old writer for legacy subscription consumers, but it can no
// longer authorize a new local sale. Existing outbox records remain intact.
export async function cacheOperationalAccess(tenantId: string, actorUserId: string, access: CachedOperationalAccess): Promise<void> {
  await AsyncStorage.setItem(`sellertray.operational-access.v1:${tenantId}:${actorUserId}`, JSON.stringify(access));
}

const key = (tenantId: string, branchId: string, actorUserId: string) => `sellertray.operational-access.v2:${tenantId}:${branchId}:${actorUserId}`;
type ObservedAccess = Access & { localRequestStartedAt: number };
const inFlight = new Map<string, Promise<ObservedAccess>>();
const invalidated = new Set<string>();
const cacheTails = new Map<string, Promise<void>>();
function withScopeCache<T>(scope: string, operation: () => Promise<T>): Promise<T> {
  const result = (cacheTails.get(scope) ?? Promise.resolve()).then(operation);
  const tail = result.then(() => undefined, () => undefined);
  cacheTails.set(scope, tail);
  void tail.then(() => { if (cacheTails.get(scope) === tail) cacheTails.delete(scope); });
  return result;
}
type ObservedBranchRecord = BranchOperationalAccess & { lastObservedAt: number };

export async function assertOfflineActor(actorUserId: string): Promise<void> {
  const { data, error } = await supabase.auth.getSession();
  if (error) throw error;
  if (!actorUserId || data.session?.user.id !== actorUserId) throw new Error('Cashier access changed. Sign in as the original cashier to continue this sale.');
}

export function loadCurrentBranchAccess(tenantId: string, branchId: string, actorUserId: string): Promise<ObservedAccess> {
  const scope = key(tenantId, branchId, actorUserId);
  const existing = inFlight.get(scope);
  if (existing) return existing;
  const request = (async () => {
    try {
      await assertOfflineActor(actorUserId);
      const localRequestStartedAt = Date.now();
      const { data,error } = await supabase.rpc('get_sellertray_current_branch_access',{p_tenant_id:tenantId,p_branch_id:branchId});
      if (error) throw error;
      const access = parseBranchAccess(data,tenantId,branchId,actorUserId);
      await assertOfflineActor(actorUserId);
      const record: ObservedBranchRecord = {
        version: 2, tenantId, branchId, actorUserId, canWrite:access.accessMode==='full',
        resolvedAt:access.resolvedAt, offlineValidUntil:access.offlineValidUntil,
        localRequestStartedAt,localReceivedAt:Date.now(),lastObservedAt:Date.now(),
      };
      await withScopeCache(scope, async () => {
        invalidated.add(scope);
        if (record.canWrite && !isCachedBranchAccessAllowed(record,tenantId,branchId,actorUserId)) {
          throw new Error('Branch access expired during verification. Refresh and try again.');
        }
        await AsyncStorage.setItem(scope,JSON.stringify(record));
        invalidated.delete(scope);
      });
      return { ...access, localRequestStartedAt };
    } catch (error) {
      // A transport outage does not erase a valid bounded snapshot. A server
      // denial, malformed response or identity failure invalidates it.
      if (!isLikelyConnectivityError(error)) {
        await withScopeCache(scope, async () => {
          invalidated.add(scope);
          await AsyncStorage.removeItem(scope).catch(() => undefined);
        });
      }
      throw error;
    }
  })();
  inFlight.set(scope,request);
  void request.then(()=>inFlight.delete(scope),()=>inFlight.delete(scope));
  return request;
}

export async function assertCachedOperationalAccess(tenantId: string, branchId: string, actorUserId: string): Promise<void> {
  await assertOfflineActor(actorUserId);
  const scope = key(tenantId,branchId,actorUserId);
  await withScopeCache(scope, async () => {
    let value: unknown = null;
    try { const raw = await AsyncStorage.getItem(scope); value = raw ? JSON.parse(raw) : null; } catch { /* Missing or invalid authority fails closed. */ }
    const now = Date.now();
    const record = value as Partial<ObservedBranchRecord> | null;
    const last = record?.lastObservedAt ?? record?.localReceivedAt;
    if (invalidated.has(scope) || typeof last !== 'number' || !Number.isFinite(last) || now < last ||
        !isCachedBranchAccessAllowed(value,tenantId,branchId,actorUserId,now)) {
      invalidated.add(scope);
      await AsyncStorage.removeItem(scope).catch(() => undefined);
      throw new Error('Connect to SellerTray to confirm this Branch is ready for offline selling. Access may have expired or require setup or payment.');
    }
    // Persist the high-water mark before authorizing a new local sale.
    try {
      await AsyncStorage.setItem(scope,JSON.stringify({...record,lastObservedAt:now}));
    } catch {
      invalidated.add(scope);
      throw new Error('Connect to SellerTray to confirm offline selling access.');
    }
  });
}
