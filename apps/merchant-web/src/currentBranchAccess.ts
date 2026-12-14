import { useEffect, useState } from 'react';
import { supabase } from './supabase';

import { parseBranchAccess, remainingAccessMs, type Access } from './branchAccessProjection';
export { parseBranchAccess } from './branchAccessProjection';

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
      const startedAt = Date.now();
      try {
        const { data,error } = await supabase.rpc('get_sellertray_current_branch_access',{p_tenant_id:tenantId,p_branch_id:branchId});
        if (error) throw error;
        const access = parseBranchAccess(data,tenantId,branchId,identityKey);
        if (!active || request !== sequence) return;
        // Preserve the previous expiry while a refresh is in flight. Charge
        // network time against the server interval, independent of clock skew.
        const remaining = remainingAccessMs(access, startedAt, Date.now());
        if (expiry) clearTimeout(expiry);
        setSnapshot({scope,access,loading:false});
        if (remaining !== null && remaining <= 2_147_483_647) {
          expiry = setTimeout(() => {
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
