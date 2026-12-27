import assert from 'node:assert/strict';
import { test } from 'node:test';

const tenantId = '00000000-0000-4000-8000-000000000001';
const branchId = '00000000-0000-4000-8000-000000000002';
const userId = '00000000-0000-4000-8000-000000000003';
const otherBranch = '00000000-0000-4000-8000-000000000004';
const endpoint = 'https://sellertray.invalid';
const authorization = 'Bearer synthetic-test-merchant-jwt';
const answer = { answer: 'Synthetic insight', highlights: [], dataNotes: [], followUps: [], confidence: 'high' };
const env = {
  SUPABASE_URL: endpoint,
  SUPABASE_ANON_KEY: 'synthetic-anon-key',
  SUPABASE_SERVICE_ROLE_KEY: 'synthetic-service-key',
  OPENAI_API_KEY: 'synthetic-provider-key',
  SELLERTRAY_AI_INSIGHTS_MODEL: 'synthetic-model',
};

test('AI Edge telemetry binds every outcome to the verified service Branch; no live network', async (suite) => {
  const originalFetch = globalThis.fetch;
  const originalDeno = globalThis.Deno;
  let handler;
  globalThis.Deno = { env: { get: (key) => env[key] }, serve: (callback) => { handler = callback; } };
  // Import the actual Edge implementation, not a replica of its logic.
  try {
    await import('../../../supabase/functions/merchant-ai/index.ts');
    assert.equal(typeof handler, 'function');

    const scenarios = [
      { name: 'success', status: 200, outcome: 'success' },
      { name: 'rate limited', status: 429, outcome: 'rate_limited', beforeProvider: true },
      { name: 'context RPC failure', status: 400, outcome: 'context_error', beforeProvider: true },
      { name: 'oversized context', status: 413, outcome: 'context_error', beforeProvider: true },
      { name: 'provider failure', status: 502, outcome: 'provider_error' },
      { name: 'missing output', status: 502, outcome: 'invalid_output' },
      { name: 'malformed output', status: 502, outcome: 'invalid_output' },
      { name: 'network failure', status: 502, outcome: 'network_error' },
      { name: 'unverified Branch', status: 403, denied: true },
      { name: 'restricted Branch', status: 403, denied: true },
      { name: 'telemetry failure does not fall back or change result', status: 200, outcome: 'success', telemetryFailure: true },
    ];

    for (const scenario of scenarios) {
      await suite.test(scenario.name, async () => {
        const calls = [];
        const records = [];
        const unknown = [];
        let providerCalls = 0;
        globalThis.fetch = async (url, options = {}) => {
          const actual = String(url);
          const body = options.body ? JSON.parse(options.body) : null;
          if (actual === endpoint + '/auth/v1/user') {
            calls.push('auth');
            assert.equal(options.headers.authorization, authorization);
            return Response.json({ id: userId });
          }
          const rpc = actual.startsWith(endpoint + '/rest/v1/rpc/') ? actual.split('/').at(-1) : null;
          if (rpc === 'get_sellertray_ai_insight_access') {
            calls.push('access');
            assert.deepEqual(body, { p_tenant_id: tenantId, p_branch_id: branchId });
            assert.equal(options.headers.authorization, authorization);
            return Response.json({ tenantId, branchId: scenario.name === 'unverified Branch' ? otherBranch : branchId,
              actorUserId: userId, runtimeCutoverActive: false, currentAllowed: scenario.name !== 'restricted Branch' });
          }
          if (rpc === 'consume_sellertray_rate_limit') {
            calls.push('rate');
            assert.equal(body.p_key, tenantId + ':' + userId);
            return Response.json(scenario.name !== 'rate limited');
          }
          if (rpc === 'sellertray_ai_insight_context_for_branch') {
            calls.push('context');
            assert.equal(options.headers.authorization, authorization);
            assert.equal(body.p_branch_id, branchId);
            if (scenario.name === 'context RPC failure') return Response.json({ message: 'Synthetic context failure' }, { status: 400 });
            return Response.json({ businessId: tenantId, serviceBranchId: branchId, dataScope: 'business_management_reports',
              ...(scenario.name === 'oversized context' ? { data: 'x'.repeat(121000) } : {}) });
          }
          if (actual === 'https://api.openai.com/v1/responses') {
            calls.push('provider');
            providerCalls += 1;
            assert.equal(body.store, false);
            if (scenario.name === 'network failure') throw new Error('Synthetic network failure');
            if (scenario.name === 'provider failure') return Response.json({ error: { message: 'Synthetic provider failure' } }, { status: 503 });
            if (scenario.name === 'missing output') return Response.json({ output: [] });
            if (scenario.name === 'malformed output') return Response.json({ output_text: 'not JSON' });
            return Response.json({ model: 'synthetic-model', output_text: JSON.stringify(answer),
              usage: { input_tokens: 10, output_tokens: 5, total_tokens: 15, input_tokens_details: { cached_tokens: 2 }, output_tokens_details: { reasoning_tokens: 0 } } });
          }
          if (rpc === 'record_sellertray_ai_insight_attempt_for_branch') {
            calls.push('telemetry');
            records.push(body);
            assert.equal(options.headers.authorization, 'Bearer ' + env.SUPABASE_SERVICE_ROLE_KEY);
            if (scenario.telemetryFailure) return Response.json({ message: 'Synthetic persistence failure' }, { status: 500 });
            return new Response(null, { status: 204 });
          }
          unknown.push(actual);
          throw new Error('Unexpected mock request');
        };

        const response = await handler(new Request(endpoint + '/functions/v1/merchant-ai', {
          method: 'POST', headers: { authorization, 'content-type': 'application/json' },
          body: JSON.stringify({ tenantId, branchId, question: 'Synthetic question', days: 30,
            actorUserId: otherBranch, serviceBranchId: otherBranch }),
        }));
        assert.equal(response.status, scenario.status);
        assert.deepEqual(unknown, []);
        assert.deepEqual(calls.slice(0, 2), ['auth', 'access']);
        if (scenario.denied) {
          assert.deepEqual(calls, ['auth', 'access']);
          assert.equal(records.length, 0);
          assert.equal(providerCalls, 0);
          return;
        }
        assert.equal(records.length, 1);
        assert.equal(calls.at(-1), 'telemetry');
        assert.equal(providerCalls, scenario.beforeProvider ? 0 : 1);
        const record = records[0];
        assert.equal(record.p_tenant_id, tenantId);
        assert.equal(record.p_service_branch_id, branchId);
        assert.equal(record.p_actor_user_id, userId);
        assert.equal(record.p_outcome, scenario.outcome);
        assert.match(record.p_request_id, /^[0-9a-f-]{36}$/);
        assert.equal(record.p_context_days, 30);
        assert.equal(record.p_question_length, 'Synthetic question'.length);
        assert.ok(!JSON.stringify(record).includes('Synthetic question'));
        if (scenario.status === 200) {
          const result = await response.json();
          assert.equal(result.requestId, record.p_request_id);
          assert.equal(result.branchId, branchId);
          assert.equal(record.p_total_tokens, 15);
        }
      });
    }
  } finally {
    globalThis.fetch = originalFetch;
    if (originalDeno === undefined) delete globalThis.Deno;
    else globalThis.Deno = originalDeno;
  }
});
