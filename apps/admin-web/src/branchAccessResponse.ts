type Conversion =
  | { status: 'verified'; convertedAt: string }
  | { status: 'unavailable' | 'unverified'; convertedAt: null };

function parseConversion(value: unknown): Conversion | null {
  if (value == null) return null;
  const { status, convertedAt } = record(value);
  if (status === 'verified' && typeof convertedAt === 'string' && Number.isFinite(Date.parse(convertedAt)))
    return { status, convertedAt };
  if ((status === 'unavailable' || status === 'unverified') && convertedAt === null)
    return { status, convertedAt };
  throw new Error('Invalid paid conversion history.');
}

type Row = {
  firstPaidConversion: Conversion | null;
  branchId: string; branchName: string; branchCode: string; branchActive: boolean;
  currentAvailable: boolean; currentReasonCode: string | null;
  subscriptionFound: boolean; effectiveStatus: string; accessMode: string; reasonCode: string | null;
  planName: string | null; billingCycle: string | null; periodEnd: string | null;
  provenanceKind: string | null; complimentary: boolean | null; complimentaryAssessmentAvailable: boolean;
};
export type Page = { tenantId: string; resolvedAt: string; runtimeCutoverActive: false; items: Row[]; nextAfterBranchId: string | null };
function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid Branch access response.');
  return value as Record<string, unknown>;
}
function optionalText(value: unknown): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value !== 'string') throw new Error('Invalid Branch access response.');
  return value;
}
export function parsePage(value: unknown, tenantId: string): Page {
  const root = record(value);
  if (root.tenantId !== tenantId || root.runtimeCutoverActive !== false ||
      typeof root.resolvedAt !== 'string' || !Number.isFinite(Date.parse(root.resolvedAt)) ||
      !Array.isArray(root.items) || root.items.length > 20) throw new Error('Invalid Branch access response.');
  const seen = new Set<string>();
  const items = root.items.map((value): Row => {
    const row = record(value);
    if (typeof row.branchId !== 'string' || typeof row.branchName !== 'string' || typeof row.branchCode !== 'string' ||
        typeof row.branchActive !== 'boolean' || typeof row.currentAvailable !== 'boolean' || typeof row.subscriptionFound !== 'boolean' ||
        typeof row.effectiveStatus !== 'string' || typeof row.accessMode !== 'string') throw new Error('Invalid Branch access response.');
    if (!row.branchId.trim() || seen.has(row.branchId) || (!row.branchActive && row.complimentaryAssessmentAvailable === true))
      throw new Error('Invalid Branch access scope.');
    seen.add(row.branchId);
    const periodEnd = optionalText(row.periodEnd);
    if (periodEnd !== null && !Number.isFinite(Date.parse(periodEnd))) throw new Error('Invalid Branch access expiry.');
    const provenanceKind=optionalText(row.provenanceKind);
    const complimentary=row.complimentary === undefined ? null : row.complimentary;
    if (complimentary !== null && typeof complimentary !== 'boolean') throw new Error('Invalid subscription classification.');
    if (complimentary === true && provenanceKind !== 'complimentary' || provenanceKind === 'complimentary' && complimentary !== true)
      throw new Error('Invalid subscription classification.');
    if (row.complimentaryAssessmentAvailable !== undefined && typeof row.complimentaryAssessmentAvailable !== 'boolean')
      throw new Error('Invalid complimentary assessment capability.');
    return { firstPaidConversion: parseConversion(row.firstPaidConversion), provenanceKind,complimentary,complimentaryAssessmentAvailable:row.complimentaryAssessmentAvailable===true,branchId:row.branchId,branchName:row.branchName,branchCode:row.branchCode,branchActive:row.branchActive,
      currentAvailable:row.currentAvailable,currentReasonCode:optionalText(row.currentReasonCode),
      subscriptionFound:row.subscriptionFound,effectiveStatus:row.effectiveStatus,accessMode:row.accessMode,
      reasonCode:optionalText(row.reasonCode),planName:optionalText(row.planName),billingCycle:optionalText(row.billingCycle),periodEnd };
  });
  const nextAfterBranchId=optionalText(root.nextAfterBranchId);
  if (nextAfterBranchId !== null && nextAfterBranchId !== items.at(-1)?.branchId) throw new Error('Invalid Branch access page.');
  return {tenantId,resolvedAt:root.resolvedAt,runtimeCutoverActive:false,items,nextAfterBranchId};
}
export type Readiness = {
  tenantId:string;branchId:string;resolvedAt:string;masterAgreementAccepted:boolean;
  settledSetupEvidenceFound:boolean;unresolvedPurchaseCount:number;unlinkedCheckoutReviewRequired:boolean;
  serviceDeliveryReady:boolean;blockerCode:string|null;termValidationRequired:true;grantAuthorized:false;runtimeCutoverActive:false;
};
export function parseReadiness(value:unknown,tenantId:string,branchId:string):Readiness {
  const x=record(value);
  if(x.tenantId!==tenantId||x.branchId!==branchId||x.grantAuthorized!==false||x.runtimeCutoverActive!==false||
    x.termValidationRequired!==true||typeof x.resolvedAt!=='string'||!Number.isFinite(Date.parse(x.resolvedAt))||
    typeof x.masterAgreementAccepted!=='boolean'||typeof x.settledSetupEvidenceFound!=='boolean'||
    typeof x.unresolvedPurchaseCount!=='number'||!Number.isSafeInteger(x.unresolvedPurchaseCount)||x.unresolvedPurchaseCount<0||
    typeof x.unlinkedCheckoutReviewRequired!=='boolean'||typeof x.serviceDeliveryReady!=='boolean'||
    !(x.blockerCode===null||(typeof x.blockerCode==='string' && x.blockerCode.trim().length>0))||
    x.serviceDeliveryReady!==(x.blockerCode===null))
    throw new Error('Invalid complimentary readiness response.');
  // A positive assessment must agree with its evidence. Never infer readiness
  // from the evidence alone: provider or legacy access review may still block it.
  if (x.serviceDeliveryReady && (!x.masterAgreementAccepted || !x.settledSetupEvidenceFound ||
      x.unresolvedPurchaseCount !== 0 || x.unlinkedCheckoutReviewRequired))
    throw new Error('Inconsistent readiness information. Refresh Branch access and check again.');
  return x as Readiness;
}
const blockerLabels:Record<string,string>={
  legacy_access_review:'Existing Business subscription or suspension requires review.',
  provider_review:'Resolve payment verification exceptions first.',
  service_delivery_incomplete:'Complete the agreement, setup and settlement requirements first.',
  review_required:'Commercial review required.',
};

export function blockerMessage(code: string): string {
  return Object.hasOwn(blockerLabels, code) ? blockerLabels[code] : blockerLabels.review_required;
}
