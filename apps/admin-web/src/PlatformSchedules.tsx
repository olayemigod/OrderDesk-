import { useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson } from './supabase';

type Schedule = {
  id: string; name: string; version: number; custom: boolean; months: number; qualifies: number;
  lines: { percent: number; day: number | null }[];
};
type Catalog = {
  templates: Schedule[];
  policy: { policyVersionId: string; enabled: boolean; defaultTemplateId: string; allowedAlternativeTemplateIds: string[] };
};

export default function PlatformSchedules({ session }: { session: Session }) {
  const [cycle, setCycle] = useState('yearly');
  const [catalog, setCatalog] = useState<Catalog>();
  const [selected, setSelected] = useState('');
  const [enabled, setEnabled] = useState(false);
  const [allowed, setAllowed] = useState<string[]>([]);
  const [draft, setDraft] = useState<Schedule>();
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const retry = useRef({ body: '', id: '' });
  const template = catalog?.templates.find(t => t.id === selected);
  const shown = draft ?? template;
  const upfront = catalog?.templates.find(t => t.lines.length === 1 && t.lines[0]?.percent === 100 && !t.lines[0].day);
  const total = draft?.lines.reduce((sum, l) => sum + Math.round(l.percent * 1e6), 0) ?? 0;
  const label = (t: Schedule) => t.name + ' · v' + t.version + ' · ' + t.lines.map(l => l.percent).join('/') + '%';

  async function refresh(publish: boolean) {
    setBusy(true); setError(''); setNotice('');
    try {
      if (publish && catalog) {
        const change = {
          expected: catalog.policy.policyVersionId, enabled, reason: reason.trim(),
          defaultId: enabled ? selected : upfront?.id,
          alternatives: enabled ? allowed.filter(id => draft || id !== selected) : [],
          draft: draft && { ...draft, source: draft.custom ? draft.id : undefined },
        };
        const body = JSON.stringify([cycle, change]);
        if (retry.current.body !== body) retry.current = { body, id: crypto.randomUUID() };
        await invokeJson('platform-admin-settlement', {
          action: 'schedule_publish', cycle, commandId: retry.current.id, change,
        }, session);
        setNotice('Published the ' + cycle + ' platform policy. Signed terms are unchanged.');
        setCatalog(undefined);
      }
      const { result } = await invokeJson<{ result: Catalog }>('platform-admin-settlement',
        { action: 'schedule_catalog', cycle }, session);
      setSelected(result.policy.defaultTemplateId);
      setAllowed(result.policy.allowedAlternativeTemplateIds);
      setEnabled(result.policy.enabled);
      setDraft(undefined); setReason(''); setCatalog(result);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Could not load or save the platform policy.');
    } finally { setBusy(false); }
  }

  return <details className="workspace-card">
    <summary>Platform instalment schedules</summary>
    <p className="workspace-muted">Changes apply immediately to eligible new Branch offers across businesses. More specific policies take precedence.</p>
    <form className="workspace-form-stack" onSubmit={event => { event.preventDefault(); if (!busy) void refresh(true); }}>
      <fieldset disabled={busy} className="workspace-form-stack">
        <legend>Platform policy</legend>
        <label>Billing cycle<select value={cycle} onChange={event => {
          setCycle(event.target.value); setCatalog(undefined); setNotice(''); setError('');
        }}><option value="monthly">Monthly</option><option value="yearly">Yearly</option></select></label>
        <button type="button" className="workspace-button" onClick={() => void refresh(false)}>
          {catalog ? 'Reload and discard edits' : 'Load policy'}
        </button>
        {catalog && <>
          <label><input type="checkbox" checked={enabled} onChange={event => {
            setEnabled(event.target.checked); setDraft(undefined);
          }} /> Offer instalments</label>
          {enabled ? <>
            <label>Default schedule<select disabled={!!draft} value={selected} onChange={event => setSelected(event.target.value)}>
              {catalog.templates.map(t => <option key={t.id} value={t.id}>{label(t)}</option>)}
            </select></label>
            {!draft && template && <>
              <button className="workspace-button" type="button" onClick={() => { setAllowed([...new Set([...allowed, selected])]); setDraft({
                ...template, custom: false, name: '', lines: [{ percent: 0, day: 0 }, { percent: 0, day: 0 }],
                qualifies: 1, months: 0,
              }); }}>Create new schedule</button>
              {template.lines.length > 1 && <button className="workspace-button" type="button" onClick={() =>
                setDraft({ ...template, lines: template.lines.map(l => ({ ...l, day: l.day ?? 0 })) })}>
                {template.custom ? 'Revise as a new version' : 'Copy into a custom schedule'}
              </button>}
            </>}
            {shown && !draft && <p>Payment {shown.qualifies} qualifies for {shown.months} months of provisional access.
              Due days from order date — {shown.lines.map(l => l.day ?? 'unspecified').join(', ')}</p>}
            {draft && <>
              <label>New default schedule name<input required maxLength={120} value={draft.name}
                onChange={e => setDraft({ ...draft, name: e.target.value })} /></label>
              {draft.lines.map((line, i) => <div key={i} className="workspace-form-grid">
                {(['percent', 'day'] as const).map(field => <label key={field}>Payment {i + 1} {field === 'day' ? 'due day from order' : 'percentage'}
                  <input required type="number" min={field === 'day' ? (draft.lines[i - 1]?.day ?? 0) : 0.000001}
                    step={field === 'day' ? 1 : 0.000001} max={field === 'day' ? undefined : 100}
                    value={line[field] ?? ''} onChange={e => setDraft({ ...draft, lines: draft.lines.map((l, j) =>
                      i === j ? { ...l, [field]: e.target.valueAsNumber } : l) })} />
                </label>)}
                <button type="button" className="workspace-button" disabled={draft.lines.length <= 2}
                  onClick={() => setDraft({ ...draft, lines: draft.lines.filter((_, j) => i !== j) })}>Remove payment {i + 1}</button>
              </div>)}
              <p>Total {Number.isFinite(total) ? total / 1e6 : '—'}% of 100%</p>
              <button type="button" className="workspace-button" onClick={() => setDraft({ ...draft,
                lines: [...draft.lines, { percent: 0, day: draft.lines[draft.lines.length - 1]?.day ?? 0 }] })}>Add payment</button>
              <label>Payments required for provisional access<input type="number" required min={1} max={draft.lines.length}
                value={draft.qualifies} onChange={e => setDraft({ ...draft, qualifies: e.target.valueAsNumber })} /></label>
              <label>Provisional months (0 for none)<input type="number" required min={0} max={120}
                value={draft.months} onChange={e => setDraft({ ...draft, months: e.target.valueAsNumber })} /></label>
              <button type="button" className="workspace-button" onClick={() => setDraft(undefined)}>Discard schedule edits</button>
            </>}
            <fieldset><legend>Other schedules offered alongside the default</legend>
              {catalog.templates.filter(t => draft || t.id !== selected).map(t => <label key={t.id}>
                <input type="checkbox" checked={allowed.includes(t.id)} onChange={e =>
                  setAllowed(e.target.checked ? [...allowed, t.id] : allowed.filter(id => id !== t.id))} /> {label(t)}
              </label>)}
            </fieldset>
          </> : <p>Only full payment upfront will be available under this policy.</p>}
          <label>Reason for change<textarea required minLength={6} maxLength={1000} value={reason}
            onChange={e => setReason(e.target.value)} /></label>
          <button className="workspace-button primary" type="submit" disabled={!!draft && total !== 100000000 ||
            !enabled && !upfront || reason.trim().length < 6}>Publish {cycle} platform policy</button>
        </>}
      </fieldset>
      {notice && <p role="status">{notice}</p>}
      {error && <p role="alert">{error}</p>}
    </form>
  </details>;
}
