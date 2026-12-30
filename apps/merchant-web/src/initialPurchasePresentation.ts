/** Presentation only: the existing server billing center owns purchase authorization. */
export function initialPurchasePresentation(value: unknown) {
  const center = value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown> : {};
  const isOwner = center.actorRole === 'owner';
  const action = typeof center.initialPurchaseActionCode === 'string' ? center.initialPurchaseActionCode : '';
  const surface = typeof center.initialPurchaseActionSurface === 'string' ? center.initialPurchaseActionSurface : '';
  const reviewRequired = action === 'review_master_agreement' && surface === 'merchant_web';
  const planStage = action === 'select_plan' && surface === 'merchant_web';
  // Older verified centers may lack the next-action projection; their explicit
  // server permission still controls the command. Conflicting facts fail closed.
  const canPurchase = isOwner && center.canPurchaseInitial === true
    && (planStage || (!action && !surface));
  return {
    isOwner,
    canPurchase,
    reviewRequired,
    agreementLabel: reviewRequired ? 'Agreements · Review required'
      : planStage || canPurchase ? 'Agreements ✓' : 'Agreements',
    blockedReason: reviewRequired ? 'Review and accept the current Master Agreement before preparing your Order Form.'
      : !isOwner ? 'Only the Business Owner can prepare the first purchase.'
      : 'The first purchase is not currently available. Review the onboarding requirements or refresh Billing.',
  };
}
