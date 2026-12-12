import { useEffect, useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { invokeJson } from './supabase';

type Row = {
  branchId: string; branchName: string; branchCode: string; branchActive: boolean;
  currentAvailable: boolean; currentReasonCode: string | null;
  subscriptionFound: boolean; effectiveStatus: string; accessMode: string; reasonCode: string | null;
  planName: string | null; billingCycle: string | null; periodEnd: string | null;
  provenanceKind: string | null; complimentary: boolean | null; complimentaryAssessmentAvailable: boolean;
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
    const provenanceKind=optionalText(row.provenanceKind);
    const complimentary=row.complimentary === undefined ? null : row.complimentary;
    if (complimentary !== null && typeof complimentary !== 'boolean') throw new Error('Invalid subscription classification.');
    if (complimentary === true && provenanceKind !== 'complimentary' || provenanceKind === 'complimentary' && complimentary !== true)
      throw new Error('Invalid subscription classification.');
    if (row.complimentaryAssessmentAvailable !== undefined && typeof row.complimentaryAssessmentAvailable !== 'boolean')
      throw new Error('Invalid complimentary assessment capability.');
    return { provenanceKind,complimentary,complimentaryAssessmentAvailable:row.complimentaryAssessmentAvailable===true,branchId:row.branchId,branchName:row.branchName,branchCode:row.branchCode,branchActive:row.branchActive,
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


type Readiness = {
  tenantId:string;branchId:string;resolvedAt:string;masterAgreementAccepted:boolean;
  settledSetupEvidenceFound:boolean;unresolvedPurchaseCount:number;unlinkedCheckoutReviewRequired:boolean;
  serviceDeliveryReady:boolean;blockerCode:string|null;termValidationRequired:true;grantAuthorized:false;runtimeCutoverActive:false;
};
function parseReadiness(value:unknown,tenantId:string,branchId:string):Readiness {
  const x=record(value);
  if(x.tenantId!==tenantId||x.branchId!==branchId||x.grantAuthorized!==false||x.runtimeCutoverActive!==false||
    x.termValidationRequired!==true||typeof x.resolvedAt!=='string'||!Number.isFinite(Date.parse(x.resolvedAt))||
    typeof x.masterAgreementAccepted!=='boolean'||typeof x.settledSetupEvidenceFound!=='boolean'||
    typeof x.unresolvedPurchaseCount!=='number'||!Number.isInteger(x.unresolvedPurchaseCount)||x.unresolvedPurchaseCount<0||
    typeof x.unlinkedCheckoutReviewRequired!=='boolean'||typeof x.serviceDeliveryReady!=='boolean'||
    !(x.blockerCode===null||typeof x.blockerCode==='string')||
    x.serviceDeliveryReady!==(x.blockerCode===null))
    throw new Error('Invalid complimentary readiness response.');
  return x as Readiness;
}
const blockerLabels:Record<string,string>={
  legacy_access_review:'Existing Business subscription or suspension requires review.',
  provider_review:'Resolve payment verification exceptions first.',
  service_delivery_incomplete:'Complete the agreement, setup and settlement requirements first.',
  review_required:'Commercial review required.',
};
function ComplimentaryReadiness({session,tenantId,branchId}:{session:Session;tenantId:string;branchId:string}) {
  const [result,setResult]=useState<Readiness|null>(null);
  const [loading,setLoading]=useState(false);
  const [error,setError]=useState<string|null>(null);
  const sequence=useRef(0);
  useEffect(()=>()=>{++sequence.current;},[tenantId,branchId,session.user.id,session.access_token]);
  async function assess() {
    const seq=++sequence.current;setLoading(true);setResult(null);setError(null);
    try {
      const response=await invokeJson<{assessment?:unknown}>('platform-admin-commercial',{action:'complimentary_readiness',tenantId,branchId},session);
      const checked=parseReadiness(response.assessment,tenantId,branchId);
      if(seq===sequence.current)setResult(checked);
    } catch(cause) {
      if(seq===sequence.current)setError(cause instanceof Error?cause.message:'Unable to check complimentary readiness.');
    } finally {if(seq===sequence.current)setLoading(false);}
  }
  return <div>
    <button type="button" className="workspace-button secondary compact" disabled={loading} onClick={()=>void assess()}>{loading?'Checking…':'Check complimentary readiness'}</button>
    {error?<small role="alert">{error}</small>:null}
    {result?<div role="status">
      <small><strong>{result.serviceDeliveryReady?'Service prerequisites ready for review':'Further review required'}</strong></small>
      {result.blockerCode?<small>{blockerLabels[result.blockerCode]??'Commercial review required.'}</small>:null}
      <small>Master Agreement: {result.masterAgreementAccepted?'Accepted':'Required'}</small>
      <small>Settled Branch setup: {result.settledSetupEvidenceFound?'Verified':'Not verified'}</small>
      <small>Unresolved purchases: {result.unresolvedPurchaseCount}</small>
      {result.unlinkedCheckoutReviewRequired?<small>Unlinked checkout history requires review.</small>:null}
      <small>Checked {date(result.resolvedAt)}. Plan, duration and overlapping terms still require validation. No access granted.</small>
    </div>:null}
  </div>;
}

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
    <div className="workspace-banner info">Business subscription access remains in effect. Recorded Branch subscription terms do not yet change operational access. Complimentary readiness checks are read only; they cannot grant or revoke access.</div>
    {loading ? <p>Loading Branch access…</p> : null}
    {error ? <div className="workspace-banner error">{error} <button type="button" className="workspace-button text compact" onClick={()=>void load(cursor)}>Retry</button></div> : null}
    {page ? <>
      <p>Checked {date(page.resolvedAt)}</p>
      <div className="workspace-table-wrap"><table className="workspace-table compact-table">
        <thead><tr><th>Branch</th><th>Current availability</th><th>Recorded subscription</th><th>Plan / cycle</th><th>Term ends</th><th>Subscription access</th></tr></thead>
        <tbody>{page.items.map(row=><tr key={row.branchId}>
          <td><strong>{row.branchName}</strong><small>{row.branchCode}</small></td>
          <td><span className={`workspace-status ${row.currentAvailable?'success':'attention'}`}>{row.currentAvailable?'Available':'Restricted'}</span><small>{label(row.currentReasonCode)}</small></td>
          <td>{row.subscriptionFound?label(row.effectiveStatus):'Not purchased'}
            {row.complimentary===true?<small>Complimentary access · no automatic renewal</small>:row.provenanceKind==='legacy_compatibility'?<small>Legacy subscription</small>:row.provenanceKind==='commercial_order'?<small>Commercial subscription</small>:null}
            {row.complimentaryAssessmentAvailable?<ComplimentaryReadiness session={session} tenantId={tenantId} branchId={row.branchId}/>:null}
          </td>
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
