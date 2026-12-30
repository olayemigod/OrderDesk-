/** Navigation guidance from the authenticated shared onboarding read model.
 * Never infer agreement acceptance from a route, selected plan, or business role.
 * Historical Billing remains accessible for businesses with existing orders.
 */
export type MerchantOnboardingGuidance = { requireAgreementFirst: boolean; nextAction: string };

function object(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

export function projectMerchantOnboarding(value: unknown, tenantId: string): MerchantOnboardingGuidance | null {
  const state = object(value);
  if (!tenantId || state.tenantId !== tenantId || !Object.hasOwn(state, 'commercialOrder')) return null;
  const agreement = object(state.agreement);
  const action = object(state.nextAction);
  if (typeof agreement.accepted !== 'boolean' || typeof action.code !== 'string') return null;
  const noOrder = state.commercialOrder === null;
  const requireAgreementFirst = noOrder && agreement.required === true && agreement.accepted === false
    && (action.code === 'review_master_agreement' || action.code === 'await_master_agreement_publication');
  return { requireAgreementFirst, nextAction: action.code };
}

export function guardCommercialRoute<T extends string>(page: T, guidance: MerchantOnboardingGuidance | null): T | 'agreements' {
  return guidance?.requireAgreementFirst && (page === 'sellertray_billing' || page === 'setup') ? 'agreements' : page;
}
