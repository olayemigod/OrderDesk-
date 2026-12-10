import { useEffect, useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson } from './supabase';

type Row = {
  branchId: string; branchName: string; branchCode: string; branchActive: boolean;
  currentAvailable: boolean; currentReasonCode: string | null;
  subscriptionFound: boolean; effectiveStatus: string; accessMode: string; reasonCode: string | null;
  planName: string | null; billingCycle: string | null; periodEnd: string | null;
};
type Page = { tenantId: string; resolvedAt: string; runtimeCutoverActive: false; items: Row[]; nextAfterBranchId: string | null };
function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid Branch access response.');
  return value as Record<string, unknown>;
}
function optionalText(value: unknown): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value !== 'string') throw new Error('Invalid Branch access response.');
  return value;
}
function parsePage(value: unknown, tenantId: string): Page {
  const root = record(value);
  if (root.tenantId !== tenantId || root.runtimeCutoverActive !== false ||
      typeof root.resolvedAt !== 'string' || !Number.isFinite(Date.parse(root.resolvedAt)) ||
      !Array.isArray(root.items) || root.items.length > 20) throw new Error('Invalid Branch access response.');
  const items = root.items.map((value): Row => {
    const row = record(value);
    if (typeof row.branchId !== 'string' || typeof row.branchName !== 'string' || typeof row.branchCode !== 'string' ||
        typeof row.branchActive !== 'boolean' || typeof row.currentAvailable !== 'boolean' || typeof row.subscriptionFound !== 'boolean' ||
        typeof row.effectiveStatus !== 'string' || typeof row.accessMode !== 'string') throw new Error('Invalid Branch access response.');
    const periodEnd = optionalText(row.periodEnd);
    if (periodEnd !== null && !Number.isFinite(Date.parse(periodEnd))) throw new Error('Invalid Branch access expiry.');
    return { branchId:row.branchId,branchName:row.branchName,branchCode:row.branchCode,branchActive:row.branchActive,
      currentAvailable:row.currentAvailable,currentReasonCode:optionalText(row.currentReasonCode),
      subscriptionFound:row.subscriptionFound,effectiveStatus:row.effectiveStatus,accessMode:row.accessMode,
      reasonCode:optionalText(row.reasonCode),planName:optionalText(row.planName),billingCycle:optionalText(row.billingCycle),periodEnd };
  });
  const nextAfterBranchId=optionalText(root.nextAfterBranchId);
  if (nextAfterBranchId !== null && nextAfterBranchId !== items.at(-1)?.branchId) throw new Error('Invalid Branch access page.');
  return {tenantId,resolvedAt:root.resolvedAt,runtimeCutoverActive:false,items,nextAfterBranchId};
}
const labels: Record<string,string> = {
  branch_inactive:'Branch inactive',business_access_restricted:'Business subscription restricted',
  subscription_missing:'No Branch subscription',subscription_pending:'Purchase or setup pending',
  subscription_not_started:'Term not started',subscription_expired:'Subscription expired',
  subscription_suspended:'Subscription suspended',subscription_cancelled:'Subscription cancelled',
  subscription_state_unresolved:'Subscription status unresolved',none:'Not purchased',
  active:'Active',provisional:'Provisional',pending:'Pending',expired:'Expired',
  suspended:'Suspended',cancelled:'Cancelled',not_started:'Not started',
  full:'Full access',read_only:'Read only',preparation:'Preparation',unresolved:'Unresolved',
};
function label(value: string | null): string { return value ? labels[value] ?? 'Review required' : '—'; }
function date(value: string | null): string { return value ? new Date(value).toLocaleString() : '—'; }

export default function AdminBranchAccess({session,tenantId}:{session:Session;tenantId:string}) {
  const [page,setPage]=useState<Page|null>(null);
  const [cursor,setCursor]=useState<string|null>(null);
  const [loading,setLoading]=useState(true);
  const [error,setError]=useState<string|null>(null);
  const sequence=useRef(0);
  async function load(after:string|null) {
    const seq=++sequence.current;
    setPage(null);setLoading(true);setError(null);
    try {
      const result=await invokeJson<{page?:unknown}>('platform-admin-commercial',{action:'branch_access',tenantId,afterBranchId:after,limit:20},session);
      const next=parsePage(result.page,tenantId);
      if (seq===sequence.current) {setPage(next);setCursor(after);}
    } catch (cause) {
      if (seq===sequence.current) setError(cause instanceof Error ? cause.message : 'Unable to load Branch access.');
    } finally { if(seq===sequence.current)setLoading(false); }
  }
  useEffect(()=>{void load(null);return()=>{++sequence.current;};},[tenantId,session.user.id,session.access_token]);
  return <section className="workspace-panel">
    <div className="workspace-panel-heading"><div><h2>Branch access</h2><p>Current Business access and recorded Branch subscription terms. Staff permissions are checked separately.</p></div>
      <button type="button" className="workspace-button secondary compact" disabled={loading} onClick={()=>void load(cursor)}>Refresh</button></div>
    <div className="workspace-banner info">Business subscription access remains in effect. Recorded Branch subscription terms do not yet change operational access.</div>
    {loading ? <p>Loading Branch access…</p> : null}
    {error ? <div className="workspace-banner error">{error} <button type="button" className="workspace-button text compact" onClick={()=>void load(cursor)}>Retry</button></div> : null}
    {page ? <>
      <p>Checked {date(page.resolvedAt)}</p>
      <div className="workspace-table-wrap"><table className="workspace-table compact-table">
        <thead><tr><th>Branch</th><th>Current availability</th><th>Recorded subscription</th><th>Plan / cycle</th><th>Term ends</th><th>Subscription access</th></tr></thead>
        <tbody>{page.items.map(row=><tr key={row.branchId}>
          <td><strong>{row.branchName}</strong><small>{row.branchCode}</small></td>
          <td><span className={`workspace-status ${row.currentAvailable?'success':'attention'}`}>{row.currentAvailable?'Available':'Restricted'}</span><small>{label(row.currentReasonCode)}</small></td>
          <td>{row.subscriptionFound?label(row.effectiveStatus):'Not purchased'}</td>
          <td>{row.planName??'—'}<small>{row.billingCycle==='yearly'?'Annual':row.billingCycle==='monthly'?'Monthly':'—'}</small></td>
          <td>{date(row.periodEnd)}</td><td>{label(row.accessMode)}<small>{label(row.reasonCode)}</small></td>
        </tr>)}{!page.items.length?<tr><td colSpan={6}>No Branches found.</td></tr>:null}</tbody>
      </table></div>
      <div style={{display:'flex',gap:8,flexWrap:'wrap'}}>
        {cursor?<button className="workspace-button secondary" type="button" onClick={()=>void load(null)}>First page</button>:null}
        {page.nextAfterBranchId?<button className="workspace-button secondary" type="button" onClick={()=>void load(page.nextAfterBranchId)}>Next page</button>:null}
      </div>
    </>:null}
  </section>;
}
