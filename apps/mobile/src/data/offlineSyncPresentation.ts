import type { OfflinePosSale } from './offlineSalesRepository';

// These labels describe captured intent, not authoritative settlement.
export function offlineIntentLabel(sale: Pick<OfflinePosSale, 'completionIntent' | 'paymentPlan' | 'total'>): string {
  if (sale.completionIntent === 'draft') return 'Held draft · not completed';
  if (sale.completionIntent === 'cash') return 'Cash recorded offline';
  if (sale.completionIntent === 'bank') return 'Bank transfer evidence recorded · check payment status';
  const plan = sale.paymentPlan;
  if (!plan) return 'Payment details need review';
  if (plan.payLater) return 'Pay later · full balance recorded as outstanding';
  const amount = plan.allocations.reduce((sum, allocation) => sum + allocation.amount, 0);
  const methods = [...new Set(plan.allocations.map(allocation =>
    allocation.methodSnapshot.methodType === 'cash' ? 'Cash' :
    allocation.methodSnapshot.methodType === 'bank_transfer' ? 'Bank transfer' : 'Card / terminal'))];
  const partial = amount < sale.total - 0.005;
  const split = plan.allocations.length > 1;
  const terms = partial && split ? 'Partial split payment' : partial ? 'Partial payment' : split ? 'Split payment' : 'Payment';
  const verification = plan.allocations.some(allocation => !allocation.confirmNow) ? ' · check payment verification' : '';
  return terms + ' · ' + (methods.join(' + ') || 'details need review') + verification;
}

export function canDiscardOfflineSale(sale: Pick<OfflinePosSale, 'completionIntent' | 'status' | 'attempts'>): boolean {
  return sale.completionIntent === 'draft' && sale.status !== 'syncing' && sale.status !== 'synced' && sale.attempts === 0;
}
