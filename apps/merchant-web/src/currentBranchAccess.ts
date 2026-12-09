import { useEffect, useState } from 'react';
import { supabase } from './supabase';

type Access = {
  version: 1;
  tenantId: string;
  branchId: string;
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
export function parseBranchAccess(data: unknown, tenantId: string, branchId: string): Access {
  if (!data || typeof data !== 'object') throw new Error('Branch access unavailable');
  const x = data as Access;
  const validDate = (v: unknown) => typeof v === 'string' && Number.isFinite(Date.parse(v));
  if (x.version !== 1 || x.tenantId !== tenantId || x.branchId !== branchId ||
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

// Never display another Business/Branch's result or allow a failed refresh
// to silently reuse a previous successful status. This is display-only;
// the existing command and offline replay authorities remain unchanged.
export function useCurrentBranchAccess(tenantId: string, branchId: string, identityKey: string) {
  const scope = JSON.stringify([tenantId,branchId,identityKey]);
  const [snapshot,setSnapshot] = useState<{scope:string; access:Access|null; loading:boolean}>({scope:'',access:null,loading:true});
  const [revision,setRevision] = useState(0);
  useEffect(() => {
    if (!tenantId || !branchId || !identityKey) return;
    let active = true;
    let sequence = 0;
    let expiry: ReturnType<typeof setTimeout> | undefined;
    const load = async () => {
      const request = ++sequence;
      if (expiry) clearTimeout(expiry);
      try {
        const { data,error } = await supabase.rpc('get_sellertray_current_branch_access',{p_tenant_id:tenantId,p_branch_id:branchId});
        if (error) throw error;
        const access = parseBranchAccess(data,tenantId,branchId);
        if (!active || request !== sequence) return;
        setSnapshot({scope,access,loading:false});
        // Relative to server resolution, not an assumed correct device clock.
        if (access.accessMode === 'full' && access.validUntil) {
          const remaining = Date.parse(access.validUntil)-Date.parse(access.resolvedAt);
          if (remaining>0 && remaining<=60_000) expiry=setTimeout(() => {
            if (active) { setSnapshot({scope,access:null,loading:true}); void load(); }
          },remaining);
        }
      } catch {
        if (active && request===sequence) setSnapshot({scope,access:null,loading:false});
      }
    };
    setSnapshot({scope,access:null,loading:true});
    void load();
    const timer = setInterval(() => void load(),60_000);
    const resume = () => { if (document.visibilityState === 'visible') { setSnapshot({scope,access:null,loading:true}); void load(); } }; document.addEventListener('visibilitychange',resume);
    return () => { active=false; clearInterval(timer); if (expiry) clearTimeout(expiry); document.removeEventListener('visibilitychange',resume); };
  },[scope,tenantId,branchId,identityKey,revision]);
  return {access:snapshot.scope===scope?snapshot.access:null,loading:snapshot.scope!==scope||snapshot.loading,refresh:()=>setRevision(n=>n+1)};
}
