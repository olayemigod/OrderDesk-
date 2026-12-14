import { useLayoutEffect, useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import ComplimentaryAction, { type Target } from './ComplimentaryAction';
import { invokeJson } from './supabase';

import { parsePage, parseReadiness, blockerMessage, type Page, type Readiness } from './branchAccessResponse';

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


function ComplimentaryReadiness({session,tenantId,branchId}:{session:Session;tenantId:string;branchId:string}) {
  const [result,setResult]=useState<Readiness|null>(null);
  const [loading,setLoading]=useState(false);
  const [error,setError]=useState<string|null>(null);
  const sequence=useRef(0);
  useLayoutEffect(()=>()=>{++sequence.current;},[tenantId,branchId,session.user.id,session.access_token]);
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
      {result.blockerCode?<small>{blockerMessage(result.blockerCode)}</small>:null}
      <small>Master Agreement: {result.masterAgreementAccepted?'Accepted':'Required'}</small>
      <small>Settled Branch setup: {result.settledSetupEvidenceFound?'Verified':'Not verified'}</small>
      <small>Unresolved purchases: {result.unresolvedPurchaseCount}{result.unresolvedPurchaseCount>0?' · Review these purchases before continuing.':''}</small>
      {result.unlinkedCheckoutReviewRequired?<small>Unlinked checkout history requires review.</small>:null}
      <small>Checked {date(result.resolvedAt)}. Plan, duration and overlapping terms still require validation. No access granted.</small>
    </div>:null}
  </div>;
}

export default function AdminBranchAccess({session,tenantId}:{session:Session;tenantId:string}) {
  const [target,setTarget]=useState<Target|null>(null);
  const [notice,setNotice]=useState('');
  const [page,setPage]=useState<Page|null>(null);
  const [cursor,setCursor]=useState<string|null>(null);
  const [loading,setLoading]=useState(true);
  const [error,setError]=useState<string|null>(null);
  const sequence=useRef(0);
  async function load(after:string|null) {
    const seq=++sequence.current;
    setTarget(null);setCursor(after);setPage(null);setLoading(true);setError(null);
    try {
      const result=await invokeJson<{page?:unknown}>('platform-admin-commercial',{action:'branch_access',tenantId,afterBranchId:after,limit:20},session);
      const next=parsePage(result.page,tenantId);
      if (seq===sequence.current) {setPage(next);}
    } catch (cause) {
      if (seq===sequence.current) setError(cause instanceof Error ? cause.message : 'Unable to load Branch access.');
    } finally { if(seq===sequence.current)setLoading(false); }
  }
  useLayoutEffect(()=>{void load(null);return()=>{++sequence.current;};},[tenantId,session.user.id,session.access_token]);
  return <section className="workspace-panel">
    <div className="workspace-panel-heading"><div><h2>Branch access</h2><p>Current Business access and recorded Branch subscription terms. Staff permissions are checked separately.</p></div>
      <button type="button" className="workspace-button secondary compact" disabled={loading || !!target} onClick={()=>void load(cursor)}>Refresh</button></div>
    <div className="workspace-banner info">Business subscription access remains in effect. Recorded Branch subscription terms do not yet change operational access. Complimentary readiness checks are read only; they cannot grant or revoke access.</div>
    {notice && <p role="status">{notice}</p>}
    {target && <ComplimentaryAction session={session} tenantId={tenantId} target={target}
      close={()=>setTarget(null)} complete={message=>{setNotice(message);void load(cursor);}}/>}
    {loading ? <p>Loading Branch access…</p> : null}
    {error ? <div className="workspace-banner error">{error} <button type="button" className="workspace-button text compact" onClick={()=>void load(cursor)}>Retry</button></div> : null}
    {page && !target ? <>
      <p>Checked {date(page.resolvedAt)}</p>
      <div className="workspace-table-wrap"><table className="workspace-table compact-table">
        <thead><tr><th>Branch</th><th>Current availability</th><th>Recorded subscription</th><th>Plan / cycle</th><th>Term ends</th><th>Subscription access</th></tr></thead>
        <tbody>{page.items.map(row=><tr key={row.branchId}>
          <td><strong>{row.branchName}</strong><small>{row.branchCode}</small></td>
          <td><span className={`workspace-status ${row.currentAvailable?'success':'attention'}`}>{row.currentAvailable?'Available':'Restricted'}</span><small>{label(row.currentReasonCode)}</small></td>
          <td>{row.subscriptionFound?label(row.effectiveStatus):'Not purchased'}
            {row.complimentary===true?<small>Complimentary access · no automatic renewal</small>:row.provenanceKind==='legacy_compatibility'?<small>Legacy subscription</small>:row.provenanceKind==='commercial_order'?<small>Commercial subscription</small>:null}
            {row.firstPaidConversion ? <small>
              {row.firstPaidConversion.status === 'verified'
                ? `First fully paid subscription after complimentary access · ${date(row.firstPaidConversion.convertedAt)}`
                : row.firstPaidConversion.status === 'unavailable'
                  ? 'Paid conversion history unavailable'
                  : 'No fully paid conversion verified'}
            </small> : null}
            {row.complimentary===true && row.effectiveStatus==='active'
              ? <button className="workspace-button secondary compact" type="button"
                  onClick={()=>{setNotice('');setTarget({...row,operation:'revoke'});}}>Review revocation</button>
              : row.complimentaryAssessmentAvailable && !['active','pending','provisional','suspended'].includes(row.effectiveStatus??'')
                ? <button className="workspace-button secondary compact" type="button"
                    onClick={()=>{setNotice('');setTarget({...row,operation:'grant'});}}>Review grant</button>
                : null}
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
