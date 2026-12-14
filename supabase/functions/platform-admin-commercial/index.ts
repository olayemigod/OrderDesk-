import { verifyObservedPaystackCharge } from './paystack-verification.mjs';
type JsonRecord = Record<string, unknown>;
type PortfolioAction = 'installments' | 'agreements';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL') ?? '';
const SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const MAX_BODY_BYTES = 32_768;

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  if (request.method !== 'POST') return json({ error: 'Method not allowed' }, 405);
  if (!SUPABASE_URL || !SERVICE_ROLE_KEY) return json({ error: 'Server configuration error' }, 500);

  const authorization = request.headers.get('authorization') ?? '';
  const identity = await verifiedIdentity(authorization);
  if (!identity) return json({ error: 'Authentication required' }, 401);
  if (identity.aal !== 'aal2') {
    return json({ error: 'MFA verification is required for ProcessEdge administrator access' }, 403);
  }

  const bodyRead = await readRequestTextLimited(request, MAX_BODY_BYTES);
  if (!bodyRead.ok) return json({ error: 'Payload too large' }, 413);

  let body: JsonRecord;
  try { body = JSON.parse(bodyRead.text) as JsonRecord; }
  catch { return json({ error: 'Invalid JSON' }, 400); }

  if (!body || typeof body !== 'object' || Array.isArray(body)) return json({ error: 'Invalid request' }, 400);
  if (body.action === 'branch_access') {
    const tenantId = cleanUuid(body.tenantId);
    const after = body.afterBranchId == null ? null : cleanUuid(body.afterBranchId);
    const limit = body.limit ?? 20;
    if (!tenantId || (body.afterBranchId != null && !after) || typeof limit !== 'number' || !Number.isInteger(limit) || limit < 1 || limit > 50)
      return json({ error: 'Choose a Business and a valid Branch access page' }, 400);
    try {
      const page = await rpc<JsonRecord>('list_sellertray_admin_branch_access_internal', {
        p_actor_user_id: identity.userId, p_tenant_id: tenantId, p_after_branch_id: after, p_limit: limit,
      });
      return json({ ok: true, page });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Merchant read capability required') return json({ error: message }, 403);
      if (message === 'Active Business not found') return json({ error: message }, 404);
      return json({ error: 'Unable to load Branch access' }, 400);
    }
  }
  if (body.action === 'complimentary_command') {
    const tenant = cleanUuid(body.tenantId);
    const branch = cleanUuid(body.branchId);
    const operation = body.operation;
    if (!tenant || !branch || (operation !== 'prepare_grant' && operation !== 'prepare_revoke' &&
        operation !== 'grant' && operation !== 'revoke')) return json({ error: 'Choose a Business, Branch and action.' }, 400);
    const args: JsonRecord = { p_tenant_id: tenant, p_branch_id: branch, p_action: operation };
    if (operation === 'grant' || operation === 'revoke') {
      const command = cleanUuid(body.commandId);
      if (!command || body.confirmed !== true || typeof body.reason !== 'string' ||
          body.reason.replace(/\s/g, '').length < 6 || body.reason.length > 1000)
        return json({ error: 'Confirm the change and provide a reason.' }, 400);
      args.p_command_id = command;
      args.p_reason = body.reason.trim();
      if (operation === 'grant') {
        const plan = cleanUuid(body.planId);
        if (!plan || typeof body.days !== 'number' || !Number.isInteger(body.days) || body.days < 1 || body.days > 90 ||
            typeof body.purpose !== 'string' || (body.cycle !== 'monthly' && body.cycle !== 'yearly'))
          return json({ error: 'Check the plan, cycle, purpose and duration.' }, 400);
        Object.assign(args, { p_plan_id: plan, p_cycle: body.cycle, p_purpose: body.purpose, p_days: body.days });
      } else {
        const term = cleanUuid(body.subscriptionId);
        if (!term) return json({ error: 'Review the current term.' }, 400);
        args.p_subscription_id = term;
      }
    }
    // Preserve the original signed subject and AAL at the SQL boundary.
    try {
      const response = await fetch(SUPABASE_URL + '/rest/v1/rpc/sellertray_admin_complimentary', {
        method: 'POST', headers: { apikey: SERVICE_ROLE_KEY, authorization, 'content-type': 'application/json' },
        body: JSON.stringify(args),
      });
      const result = await response.json() as JsonRecord;
      if (response.ok && result.tenantId === tenant && result.branchId === branch &&
          result.action === operation && result.runtimeCutoverActive === false) return json({ ok: true, result });
      if (result.code === '42501') return json({ error: 'Review only. This change requires an authorised administrator with MFA for this Business.' }, 403);
      if (result.code === '23P01') return json({ error: 'This period overlaps another Branch subscription.' }, 409);
      if (result.code === '23505') return json({ error: 'This request was already used. Refresh Branch access.' }, 409);
      if (result.code === '23514' || result.code === '22023')
        return json({ error: 'Check the current term, plan, setup and outstanding purchases before continuing.' }, 400);
    } catch { /* The outcome is uncertain. The client retains the same command. */ }
    return json({ error: 'Unable to confirm the result. Retry the same request or refresh Branch access.' }, 502);
  }
  if (body.action === 'complimentary_readiness') {
    const tenantId = cleanUuid(body.tenantId);
    const branchId = cleanUuid(body.branchId);
    if (!tenantId || !branchId) return json({ error: 'Choose a Business and Branch' }, 400);
    try {
      const assessment = await rpc<JsonRecord>('assess_sellertray_admin_complimentary_readiness_internal', {
        p_actor_user_id: identity.userId, p_tenant_id: tenantId, p_branch_id: branchId,
      });
      return json({ ok: true, assessment });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Scoped complimentary assessment capability required') return json({ error: message }, 403);
      return json({ error: 'Unable to check complimentary readiness' }, 400);
    }
  }
  // Existing verified identity and AAL2 gate above applies to both recovery actions.
  if (body.action === 'recovery_status' || body.action === 'review_recovery') {
    const tenantId = cleanUuid(body.tenantId);
    const orderId = cleanUuid(body.commercialOrderId);
    if (!tenantId || !orderId) return json({ error: 'Business and commercial purchase are required' }, 400);
    const subject = { p_tenant_id: tenantId, p_commercial_order_id: orderId, p_actor_user_id: identity.userId };
    try {
      if (body.action === 'recovery_status') {
        const recovery = await rpc<JsonRecord>('get_sellertray_commercial_recovery_status_internal', { ...subject, p_admin: true });
        return json({ ok: true, recovery });
      }
      const requestId = cleanUuid(body.requestId);
      const commandId = cleanUuid(body.commandId);
      const outcome = cleanEnum(body.outcome, ['declined', 'further_review_required', 'unpaid_candidate']);
      const reason = typeof body.reason === 'string' ? body.reason.trim() : '';
      const assessment = body.expectedAssessment;
      if (!requestId || !commandId || !outcome || reason.length < 6 || reason.length > 1000 ||
          !assessment || typeof assessment !== 'object' || Array.isArray(assessment)) {
        return json({ error: 'Recovery request, review outcome, current assessment and reason are required' }, 400);
      }
      const review = await rpc<JsonRecord>('review_sellertray_commercial_purchase_recovery_internal', {
        ...subject, p_request_id: requestId, p_command_id: commandId, p_outcome: outcome,
        p_reason: reason, p_expected_assessment: assessment,
      });
      return json({ ok: true, review });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Commercial installment management capability required') return json({ error: message }, 403);
      if (/^(Commercial recovery evidence changed; refresh the assessment before reviewing|Commercial purchase requires further evidence review|Recovery review command id already belongs to different facts)$/.test(message)) return json({ error: message }, 409);
      if (/^(Commercial purchase not found for this Business|Recovery request not found for this purchase)$/.test(message)) return json({ error: 'Commercial recovery subject not found' }, 404);
      return json({ error: 'Unable to process SellerTray purchase recovery' }, 400);
    }
  }

  if (body.action === 'execute_purchase_recovery') {
    const tenantId = cleanUuid(body.tenantId);
    const orderId = cleanUuid(body.commercialOrderId);
    const reviewId = cleanUuid(body.reviewId);
    const commandId = cleanUuid(body.commandId);
    const requestedAction = cleanEnum(body.requestedAction, ['cancel', 'replace']);
    const reason = typeof body.reason === 'string' ? body.reason.trim() : '';
    if (!tenantId || !orderId || !reviewId || !commandId || !requestedAction || reason.length < 6 || reason.length > 1000)
      return json({ error: 'Purchase, review, command and execution reason required' }, 400);
    try {
      const execution = await rpc<JsonRecord>('execute_sellertray_admin_purchase_recovery_internal', {
        p_tenant_id: tenantId, p_order_id: orderId, p_review_id: reviewId, p_command_id: commandId,
        p_action: requestedAction, p_reason: reason, p_actor_user_id: identity.userId,
      });
      return json({ ok: true, execution });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Commercial installment management capability required' || message === 'Replacement request must remain authorized by the Business Owner')
        return json({ error: message }, 403);
      const conflicts = ['Current recovery execution evidence changed; inspect purchase again','Commercial recovery evidence changed or requires further review',
        'Commercial purchase is already cancelled','Commercial purchase already has a replacement','Current unpaid candidate review is required',
        'Current Owner replacement request is required','Current recovery request is required','Replacement cannot create a competing subscription purchase',
        'Current governed replacement prices are unavailable','Current replacement Order Form is not ready','Active Business is required for replacement',
        'Replacement requires an active plan and active Branches belonging to this Business','Replacement requires the current Master Agreement and initial purchase preparation state',
        'Cancellation command id already belongs to different facts','Replacement command id already belongs to different facts',
        'Zero-value replacement requires separate review'];
      if (conflicts.includes(message)) return json({ error: message }, 409);
      return json({ error: 'Recovery execution outcome requires review; retry the same command' }, 502);
    }
  }

  // Explicit Business scope, or a separate platform-authorized unattributed
  // queue. The browser never supplies the actor identity.
  if (body.action === 'payment_exceptions') {
    const tenantId = body.tenantId === null ? null : cleanUuid(body.tenantId);
    if (body.tenantId !== null && !tenantId) return json({ error: 'Choose an explicit payment exception scope' }, 400);
    const limit = body.limit ?? 20;
    const before = body.beforeRecordedAt ?? null;
    const fingerprint = body.beforeFingerprint ?? null;
    if (typeof limit !== 'number' || !Number.isInteger(limit) || limit < 1 || limit > 50 ||
        (before === null) !== (fingerprint === null) ||
        (before !== null && (typeof before !== 'string' || before.length > 48 || !Number.isFinite(Date.parse(before)))) ||
        (fingerprint !== null && (typeof fingerprint !== 'string' || !/^[a-f0-9]{64}$/.test(fingerprint)))) {
      return json({ error: 'Invalid payment exception page' }, 400);
    }
    try {
      const exceptions = await rpc<JsonRecord>('list_sellertray_provider_charge_exceptions_internal', {
        p_actor_user_id: identity.userId, p_tenant_id: tenantId,
        p_before_recorded_at: before, p_before_fingerprint: fingerprint, p_limit: limit,
      });
      return json({ ok: true, exceptions });
    } catch (error) {
      if (error instanceof Error && error.message === 'Payment reconciliation capability required') {
        return json({ error: error.message }, 403);
      }
      return json({ error: 'Unable to load payment exceptions' }, 400);
    }
  }

  if (body.action === 'match_existing_payment') {
    const tenantId = body.tenantId === null ? null : cleanUuid(body.tenantId);
    const fingerprint = body.eventFingerprint;
    const commandId = cleanUuid(body.commandId);
    const reason = typeof body.reason === 'string' ? body.reason.trim() : '';
    if ((body.tenantId !== null && !tenantId) || typeof fingerprint !== 'string' || !/^[a-f0-9]{64}$/.test(fingerprint)
      || !commandId || reason.length < 6 || reason.length > 1000) {
      return json({ error: 'Payment observation, command and review reason required' }, 400);
    }
    try {
      const match = await rpc<JsonRecord>('match_sellertray_provider_charge_existing_payment_internal', {
        p_actor_user_id: identity.userId, p_scope_tenant_id: tenantId,
        p_event_fingerprint: fingerprint, p_command_id: commandId, p_reason: reason,
      });
      return json({ ok: true, match });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Payment reconciliation capability required') return json({ error: message }, 403);
      if (message === 'Payment observation not found in this scope') return json({ error: message }, 404);
      if (['No authorized exact confirmed payment match; further reconciliation required',
        'Payment match command already belongs to different facts','Payment observation already has a recorded match'].includes(message)) {
        return json({ error: message }, 409);
      }
      return json({ error: 'Unable to record existing payment match' }, 400);
    }
  }

  // On-demand provider verification persists only immutable evidence. Never accept
  // a provider reference from the browser and never create financial facts.
  if (body.action === 'verify_payment_exception') {
    const tenantId = body.tenantId === null ? null : cleanUuid(body.tenantId);
    const fingerprint = body.eventFingerprint;
    const commandId = cleanUuid(body.commandId);
    if ((body.tenantId !== null && !tenantId) || typeof fingerprint !== 'string' || !/^[a-f0-9]{64}$/.test(fingerprint) || !commandId) {
      return json({ error: 'Choose an explicit payment observation scope' }, 400);
    }
    const subject = { p_actor_user_id: identity.userId, p_scope_tenant_id: tenantId,
      p_event_fingerprint: fingerprint, p_command_id: commandId };
    try {
      const reservation = await rpc<JsonRecord>('begin_sellertray_provider_verification_internal', subject);
      if (reservation.state === 'completed' && reservation.verification) {
        return json({ ok: true, eventFingerprint: fingerprint, verification: reservation.verification });
      }
      const requestId = cleanUuid(reservation.requestId);
      const observation = reservation.observation as Parameters<typeof verifyObservedPaystackCharge>[0]['observation'];
      if (reservation.state !== 'reserved' || !requestId || !observation ||
          observation.tenant_id !== tenantId || observation.event_fingerprint !== fingerprint) {
        return json({ error: 'Unable to establish provider verification request' }, 502);
      }
      const verification = await verifyObservedPaystackCharge({
        observation, supabaseUrl: SUPABASE_URL, secretKey: Deno.env.get('PAYSTACK_SECRET_KEY') ?? '',
      });
      const saved = await rpc<JsonRecord>('complete_sellertray_provider_verification_internal', {
        ...subject, p_request_id: requestId, p_provider_result: verification,
      });
      if (!saved) return json({ error: 'Unable to retain provider verification evidence' }, 502);
      return json({ ok: true, eventFingerprint: fingerprint, verification: saved });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Payment reconciliation capability required') return json({ error: message }, 403);
      if (message === 'Payment observation not found in this scope') return json({ error: message }, 404);
      if (['Verification command already belongs to different facts','Verification request expired or superseded; start a new check',
        'Verification already in progress; retry the same command'].includes(message)) return json({ error: message }, 409);
      if (message === 'Verification request identity mismatch') return json({ error: message }, 403);
      const safe = ['Payment verification environment not configured','A valid stored provider reference is required',
        'Provider verification unavailable','Provider verification identity could not be established','Provider returned incomplete or unsafe payment evidence'];
      return json({ error: safe.includes(message) ? message : 'Unable to verify payment observation' }, 502);
    }
  }

  if (body.action === 'allocate_verified_payment' || body.action === 'reconcile_allocated_payment') {
    const tenantId = cleanUuid(body.tenantId);
    const commandId = cleanUuid(body.commandId);
    if (!tenantId || !commandId) return json({ error: 'Business and command required' }, 400);
    try {
      if (body.action === 'reconcile_allocated_payment') {
        const allocationId = cleanUuid(body.allocationId);
        if (!allocationId) return json({ error: 'Payment allocation required' }, 400);
        const reconciliation = await rpc<JsonRecord>('reconcile_sellertray_allocated_provider_charge_internal', {
          p_actor_user_id: identity.userId, p_tenant_id: tenantId, p_allocation_id: allocationId, p_command_id: commandId,
        });
        return json({ ok: true, reconciliation });
      }
      const fingerprint = body.eventFingerprint;
      const verificationId = cleanUuid(body.verificationId);
      const reason = typeof body.reason === 'string' ? body.reason.trim() : '';
      if (typeof fingerprint !== 'string' || !/^[a-f0-9]{64}$/.test(fingerprint) || !verificationId || reason.length < 6 || reason.length > 1000) {
        return json({ error: 'Payment observation, verification, command and reason required' }, 400);
      }
      const allocation = await rpc<JsonRecord>('allocate_sellertray_verified_provider_charge_internal', {
        p_actor_user_id: identity.userId, p_tenant_id: tenantId, p_event_fingerprint: fingerprint,
        p_verification_id: verificationId, p_command_id: commandId, p_reason: reason,
      });
      const allocationId = cleanUuid(allocation.allocationId);
      if (!allocationId || allocation.paymentConfirmed !== true) return json({ error: 'Allocation outcome requires review; retry the same command' }, 502);
      // A distinct RPC transaction: failure must never undo a payment that
      // already committed. An exact allocation retry safely reuses this command.
      let reconciliation: JsonRecord | null = null;
      try {
        reconciliation = await rpc<JsonRecord>('reconcile_sellertray_allocated_provider_charge_internal', {
          p_actor_user_id: identity.userId, p_tenant_id: tenantId, p_allocation_id: allocationId, p_command_id: commandId,
        });
      } catch { /* allocation committed; explicit retry remains available */ }
      return json({ ok: true, allocation, reconciliation });
    } catch (error) {
      const message = error instanceof Error ? error.message : '';
      if (message === 'Business payment reconciliation capability required') return json({ error: message }, 403);
      const safe = ['Payment must have an exact linked Business installment checkout','Fresh latest exact provider verification required',
        'Payment does not match the reserved installment money and identity','Existing confirmed payment requires matching, not allocation',
        'Provider processing receipt requires further review','Provider reference belongs to a usage settlement',
        'Allocation command already belongs to different facts','Payment allocation not found in this Business',
        'Reconciliation command already belongs to different facts','Installment checkout cannot be confirmed from its current state',
        'Installment checkout provider initialization was not begun','Installment checkout was superseded by newer commercial settlement facts',
        'SellerTray installment is already paid by another provider transaction'];
      if (safe.includes(message)) return json({ error: message }, 409);
      return json({ error: 'Payment command outcome requires review; retry the same command' }, 502);
    }
  }

  const action = cleanAction(body.action);
  if (!action) return json({ error: 'Unsupported commercial portfolio action' }, 400);

  const search = cleanOptionalText(body.search, 120);
  if (search === undefined) return json({ error: 'Commercial portfolio search must be text up to 120 characters' }, 400);
  const requestedLimit = Number(body.limit ?? 20);
  if (!Number.isInteger(requestedLimit) || requestedLimit < 1 || requestedLimit > 50) {
    return json({ error: 'Commercial portfolio page size must be between 1 and 50' }, 400);
  }

  const beforeId = body.beforeId === null || body.beforeId === undefined ? null : cleanUuid(body.beforeId);
  if (body.beforeId !== null && body.beforeId !== undefined && !beforeId) {
    return json({ error: 'Invalid commercial portfolio cursor' }, 400);
  }

  try {
    if (action === 'installments') {
      const filter = cleanEnum(body.filter ?? 'open', ['all', 'open', 'awaiting_first_payment', 'in_progress', 'settled']);
      if (!filter) return json({ error: 'Unsupported installment portfolio filter' }, 400);
      const beforeCreatedAt = cleanOptionalTimestamp(body.beforeCreatedAt);
      if (beforeCreatedAt === undefined) return json({ error: 'Invalid installment portfolio cursor' }, 400);
      if ((beforeCreatedAt === null) !== (beforeId === null)) return json({ error: 'Installment portfolio cursor is incomplete' }, 400);

      const portfolio = await rpc<JsonRecord>('platform_admin_commercial_installment_portfolio', {
        p_actor_user_id: identity.userId,
        p_search: search,
        p_filter: filter,
        p_before_created_at: beforeCreatedAt,
        p_before_id: beforeId,
        p_limit: requestedLimit,
      });
      return json({ portfolio });
    }

    const filter = cleanEnum(body.filter ?? 'awaiting_acceptance', ['all', 'awaiting_acceptance', 'accepted', 'replaced']);
    if (!filter) return json({ error: 'Unsupported agreement portfolio filter' }, 400);
    const beforeIssuedAt = cleanOptionalTimestamp(body.beforeIssuedAt);
    if (beforeIssuedAt === undefined) return json({ error: 'Invalid agreement portfolio cursor' }, 400);
    if ((beforeIssuedAt === null) !== (beforeId === null)) return json({ error: 'Agreement portfolio cursor is incomplete' }, 400);

    const portfolio = await rpc<JsonRecord>('platform_admin_commercial_agreement_portfolio', {
      p_actor_user_id: identity.userId,
      p_search: search,
      p_filter: filter,
      p_before_issued_at: beforeIssuedAt,
      p_before_id: beforeId,
      p_limit: requestedLimit,
    });
    return json({ portfolio });
  } catch (error) {
    const message = error instanceof Error ? error.message : 'Commercial portfolio request failed';
    const status = /administrator access|required|authori[sz]ed/i.test(message) ? 403 : 400;
    return json({ error: message }, status);
  }
});

async function rpc<T>(name: string, body: JsonRecord): Promise<T> {
  const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${encodeURIComponent(name)}`, {
    method: 'POST',
    headers: {
      apikey: SERVICE_ROLE_KEY,
      authorization: `Bearer ${SERVICE_ROLE_KEY}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify(body),
  });

  if (!response.ok) {
    let message = `Commercial portfolio RPC failed with HTTP ${response.status}`;
    try {
      const payload = await response.json() as JsonRecord;
      if (typeof payload.message === 'string' && payload.message) message = payload.message;
      else if (typeof payload.error === 'string' && payload.error) message = payload.error;
    } catch {
      // Keep bounded fallback message.
    }
    throw new Error(message);
  }

  const raw = await response.text();
  return (raw ? JSON.parse(raw) : null) as T;
}

async function verifiedIdentity(authorization: string): Promise<{ userId: string; aal: 'aal1' | 'aal2' } | null> {
  if (!authorization.startsWith('Bearer ')) return null;
  const token = authorization.slice(7);
  if (!token) return null;

  const response = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: SERVICE_ROLE_KEY, authorization },
  });
  if (!response.ok) return null;

  let user: JsonRecord;
  try { user = await response.json() as JsonRecord; }
  catch { return null; }

  const userId = cleanUuid(user.id);
  const aal = getJwtAal(token);
  return userId && aal ? { userId, aal } : null;
}

function getJwtAal(token: string): 'aal1' | 'aal2' | null {
  const payloadSegment = token.split('.')[1];
  if (!payloadSegment) return null;
  try {
    const normalized = payloadSegment.replace(/-/g, '+').replace(/_/g, '/');
    const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, '=');
    const payload = JSON.parse(atob(padded)) as JsonRecord;
    return payload.aal === 'aal2' ? 'aal2' : 'aal1';
  } catch {
    return null;
  }
}

function cleanAction(value: unknown): PortfolioAction | null {
  return value === 'installments' || value === 'agreements' ? value : null;
}

function cleanUuid(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const clean = value.trim();
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(clean) ? clean : null;
}

function cleanOptionalText(value: unknown, max: number): string | null | undefined {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string') return undefined;
  const clean = value.trim().replace(/\s+/g, ' ');
  return clean.length <= max ? clean || null : undefined;
}

function cleanOptionalTimestamp(value: unknown): string | null | undefined {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string') return undefined;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? new Date(parsed).toISOString() : undefined;
}

function cleanEnum<T extends string>(value: unknown, allowed: readonly T[]): T | null {
  return typeof value === 'string' && allowed.includes(value as T) ? value as T : null;
}

async function readRequestTextLimited(request: Request, maxBytes: number): Promise<{ ok: true; text: string } | { ok: false }> {
  const declared = Number(request.headers.get('content-length') ?? 0);
  if (Number.isFinite(declared) && declared > maxBytes) return { ok: false };
  if (!request.body) return { ok: true, text: '' };
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  const parts: string[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) { await reader.cancel(); return { ok: false }; }
      parts.push(decoder.decode(value, { stream: true }));
    }
    parts.push(decoder.decode());
    return { ok: true, text: parts.join('') };
  } finally {
    try { reader.releaseLock(); } catch { /* already released */ }
  }
}

function json(payload: JsonRecord, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { ...corsHeaders, 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' },
  });
}
