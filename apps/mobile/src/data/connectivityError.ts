import { PosDraftRequestError } from './commerceRepository';

export function isLikelyConnectivityError(error: unknown): boolean {
  if (error instanceof PosDraftRequestError) return error.kind === 'network';
  if (error instanceof TypeError) return true;
  const message = error instanceof Error ? error.message : error && typeof error === 'object' && 'message' in error && typeof (error as { message?: unknown }).message === 'string' ? String((error as { message: string }).message) : String(error ?? '');
  if (/network request failed|failed to fetch|fetch failed|networkerror|unknownhost|unable to resolve host|connection.*failed|failed to send a request to the edge function/i.test(message)) return true;
  return false;
}

