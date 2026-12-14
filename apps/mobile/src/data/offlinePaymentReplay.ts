import type { OfflinePaymentAllocation } from './offlineSalesRepository';
import type { PosAllocationCheckoutResult } from './posPaymentRepository';

type CapturedAllocation = Pick<OfflinePaymentAllocation, 'paymentMethodId' | 'amount' | 'confirmNow' | 'methodSnapshot'>;
const EPSILON = 0.005;
const roundMoney = (value: number) => Math.round((value + Number.EPSILON) * 100) / 100;
const equalMoney = (a: number, b: number) => Number.isFinite(a) && Number.isFinite(b) && Math.abs(a - b) <= EPSILON;

/** Validate the server's existing checkout facts without requesting a payment transition.
 * A pending allocation may have been verified by the server after a lost reply.
 * Only an exact-command acknowledgement may reflect that subsequent confirmation.
 */
export function offlinePaymentReplayConflict(
  orderId: string, total: number, payLater: boolean,
  allocations: CapturedAllocation[], result: PosAllocationCheckoutResult,
): string | null {
  const conflict = (reason: string) => 'Offline payment replay ' + reason + '. Review this queued sale.';
  if (result.orderId !== orderId || !Number.isFinite(total) || total <= 0) return conflict('returned an inconsistent sale');
  if (result.payments.length !== allocations.length ||
      new Set(result.payments.map(p => p.paymentId)).size !== allocations.length) {
    return conflict('duplicated or lost a governed payment allocation');
  }
  // Match each captured allocation once, including repeated methods and amounts.
  const remaining = [...result.payments];
  let confirmed = 0;
  for (const allocation of [...allocations].sort((a, b) => Number(b.confirmNow) - Number(a.confirmNow))) {
    const index = remaining.findIndex(payment =>
      payment.paymentMethodId === allocation.paymentMethodId &&
      payment.methodType === allocation.methodSnapshot.methodType &&
      equalMoney(Number(payment.amount), allocation.amount) &&
      (allocation.confirmNow ? payment.status === 'confirmed' :
        payment.status === 'pending_verification' ||
        (result.idempotentReplay && payment.status === 'confirmed')));
    if (index < 0) return conflict('changed a payment method, amount or verification status');
    const [payment] = remaining.splice(index, 1);
    if (!payment) return conflict('lost a governed payment allocation');
    if (payment.status === 'confirmed') confirmed += Number(payment.amount);
  }
  const allocated = roundMoney(allocations.reduce((sum, a) => sum + a.amount, 0));
  const confirmedAllocated = roundMoney(confirmed);
  const isPartial = allocated > EPSILON && allocated < total - EPSILON;
  if (allocated > total + EPSILON || (payLater ? allocations.length !== 0 : allocations.length === 0))
    return conflict('has inconsistent captured payment terms');
  if (!equalMoney(Number(result.amountPaid), confirmedAllocated) ||
      !equalMoney(Number(result.outstandingAmount), roundMoney(Math.max(total - confirmedAllocated, 0))))
    return conflict('returned a different confirmed amount or outstanding balance');
  const shouldFinalize = payLater || (isPartial && confirmedAllocated > EPSILON) ||
    (allocated >= total - EPSILON && confirmedAllocated >= total - EPSILON);
  if (shouldFinalize ? result.status !== 'completed' || result.inventoryMovementCount < 1 :
      result.status !== 'awaiting_payment_confirmation' || result.inventoryMovementCount !== 0)
    return conflict('did not follow the governed POS completion policy');
  if ((payLater && result.paymentTerms !== 'pay_later') ||
      (isPartial && result.paymentTerms !== 'partial') ||
      (!payLater && !isPartial && result.paymentTerms !== 'immediate'))
    return conflict('changed the captured payment terms');
  if ((confirmedAllocated >= total - EPSILON) !== (result.paymentStatus === 'paid'))
    return conflict('returned an inconsistent paid status');
  return null;
}
