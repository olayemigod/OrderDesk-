import { useEffect, useState } from 'react';
import { AppState } from 'react-native';
import { loadCurrentBranchAccess } from '../data/operationalAccessCache';
import { remainingAccessMs, type Access } from '../data/branchAccessProjection';
export { branchAccessLabel, branchRecoveryLabel } from '../data/branchAccessProjection';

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

      try {
        const access = await loadCurrentBranchAccess(tenantId,branchId,identityKey);
        if (!active || request !== sequence) return;
        // Preserve the previous expiry while a refresh is in flight. Charge
        // network time against the server interval, independent of clock skew.
        const remaining = remainingAccessMs(access, access.localRequestStartedAt, Date.now());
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
    const resume = AppState.addEventListener('change', state => { if (state === 'active') { setSnapshot({scope,access:null,loading:true}); void load(); } });
    return () => { active=false; clearInterval(timer); if (expiry) clearTimeout(expiry); resume.remove(); };
  },[scope,tenantId,branchId,identityKey,revision]);
  return {access:snapshot.scope===scope?snapshot.access:null,loading:snapshot.scope!==scope||snapshot.loading,refresh:()=>setRevision(n=>n+1)};
}
