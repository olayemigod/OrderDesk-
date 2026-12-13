import { useLayoutEffect, useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson, isRecord } from './supabase';

type Plan = { id: string; name: string; version: number; cycles: string[] };
type Term = { id: string; name: string; endsAt: string };
export type Target = { branchId: string; branchName: string; operation: 'grant' | 'revoke' };
const purposes = [
  ['testing', 'Testing'], ['demonstration', 'Demonstration'],
  ['promotion', 'Promotion'], ['commercial_concession', 'Commercial concession'],
];
function isPlan(value: unknown): value is Plan {
  return isRecord(value) && typeof value.id === 'string' && typeof value.name === 'string' &&
    typeof value.version === 'number' && Array.isArray(value.cycles) &&
    value.cycles.length > 0 && value.cycles.every(c => c === 'monthly' || c === 'yearly');
}

export default function ComplimentaryAction({ session, tenantId, target, close, complete }: {
  session: Session; tenantId: string; target: Target; close: () => void; complete: (message: string) => void;
}) {
  const { branchId, branchName, operation } = target;
  const granting = operation === 'grant';
  const [plans, setPlans] = useState<Plan[]>([]);
  const [term, setTerm] = useState<Term | null>(null);
  const [planId, setPlan] = useState('');
  const [cycle, setCycle] = useState('');
  const [purpose, setPurpose] = useState('');
  const [days, setDays] = useState('30');
  const [reason, setReason] = useState('');
  const [commandId, setCommand] = useState('');
  const [busy, setBusy] = useState(true);
  const [error, setError] = useState('');
  const active = useRef(false);
  const plan = plans.find(p => p.id === planId);
  const valid = reason.replace(/\s/g, '').length >= 6 && (granting
    ? plan?.cycles.includes(cycle) && purpose && Number.isInteger(+days) && +days >= 1 && +days <= 90
    : !!term);
  async function request(action: string, fields: Record<string, unknown>) {
    const { result } = await invokeJson<{ result: unknown }>('platform-admin-commercial', {
      action: 'complimentary_command', operation: action, tenantId, branchId, ...fields,
    }, session);
    if (!isRecord(result) || result.tenantId !== tenantId || result.branchId !== branchId ||
        result.action !== action || result.runtimeCutoverActive !== false) throw new Error('Refresh Branch access to verify this result.');
    return result;
  }
  useLayoutEffect(() => {
    let live = true;
    active.current = true;
    void request('prepare_' + operation, {}).then(x => {
      if (!live) return;
      if (granting && Array.isArray(x.plans) && x.plans.every(isPlan)) {
        if (!x.plans.length) throw new Error('No published plan is available.');
        setPlans(x.plans);
      } else if (!granting && isRecord(x.term) && typeof x.term.id === 'string' &&
          typeof x.term.name === 'string' && typeof x.term.endsAt === 'string' && Number.isFinite(Date.parse(x.term.endsAt))) {
        setTerm({ id: x.term.id, name: x.term.name, endsAt: x.term.endsAt });
      } else throw new Error('Refresh Branch access before continuing.');
    }).catch(e => { if (live) setError(e.message); }).finally(() => { if (live) setBusy(false); });
    return () => { live = false; active.current = false; };
  }, [tenantId, branchId, operation, session.access_token]);

  async function submit() {
    if (!valid || busy || !commandId) return;
    setBusy(true);
    setError('');
    try {
      const result = await request(operation, { commandId, confirmed: true, reason: reason.trim(),
        ...(granting ? { planId, cycle, purpose, days: +days } : { subscriptionId: term?.id }) });
      if (result.commandId !== commandId || typeof result.branchSubscriptionId !== 'string' ||
          (!granting && result.branchSubscriptionId !== term?.id) ||
          result.status !== (granting ? 'active' : 'cancelled')) throw new Error('Refresh Branch access to check the current term.');
      if (active.current) complete(branchName + (granting ? ' · Complimentary term recorded.' : ' · Complimentary term revoked.'));
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Unable to verify the change. Refresh Branch access.');
      setBusy(false);
    }
  }
  const verb = granting ? 'Grant' : 'Revoke';
  return <section className="workspace-card workspace-form-stack" aria-label="Complimentary access">
    <h3>{verb} complimentary access · {branchName}</h3>
    {busy && <p role="status">{commandId ? 'Saving…' : 'Checking access…'}</p>}
    {error && <div className="workspace-banner error" role="alert">{error}</div>}
    {(plans.length > 0 || term) && <>
      {granting && !commandId && <div className="workspace-field-grid two">
        <label>Published plan<select value={planId} onChange={e => { setPlan(e.target.value); setCycle(''); }}>
          <option value="">Choose a plan</option>{plans.map(p => <option key={p.id} value={p.id}>{p.name} · v{p.version}</option>)}
        </select></label>
        <label>Plan cycle<select value={cycle} disabled={!plan} onChange={e => setCycle(e.target.value)}>
          <option value="">Choose a cycle</option>{plan?.cycles.map(c => <option key={c} value={c}>{c === 'monthly' ? 'Monthly' : 'Annual'}</option>)}
        </select></label>
        <label>Purpose<select value={purpose} onChange={e => setPurpose(e.target.value)}>
          <option value="">Choose a purpose</option>{purposes.map(([key, name]) => <option key={key} value={key}>{name}</option>)}
        </select></label>
        <label>Duration in days (1–90)<input type="number" min="1" max="90" step="1" value={days} onChange={e => setDays(e.target.value)} /></label>
      </div>}
      {term && <p>{term.name} · Scheduled end {new Date(term.endsAt).toLocaleString()}. Revoking ends this term immediately.</p>}
      {granting && <p>Starts on confirmation. No payment or automatic renewal. Existing obligations remain due.</p>}
      {commandId ? <div className="workspace-banner info" style={{ overflowWrap: 'anywhere' }}>
        {granting && <p>{plan?.name} · v{plan?.version} · {cycle} · {days} days · {purposes.find(p => p[0] === purpose)?.[1]}</p>}
        <p>Reason for {operation} — {reason}</p>
        <p>This records a Branch term change and keeps the current Business access rules in place.</p>
      </div> : <label>Reason for {operation} (at least six non-space characters)
        <textarea value={reason} maxLength={1000} onChange={e => setReason(e.target.value)} /></label>}
      {commandId ? <button type="button" className="workspace-button primary" disabled={busy}
        onClick={() => void submit()}>{error ? 'Retry same request' : 'Confirm ' + operation}</button>
        : <button type="button" className="workspace-button primary" disabled={busy || !valid}
          onClick={() => setCommand(crypto.randomUUID())}>Review {operation}</button>}
      {/* After submission the outcome may be uncertain. Only replay the reviewed command. */}
      {commandId && !busy && !error && <button type="button" className="workspace-button secondary"
        onClick={() => setCommand('')}>Edit details</button>}
    </>}
    <button type="button" className="workspace-button secondary" disabled={busy && !!commandId} onClick={close}>Close</button>
  </section>;
}
