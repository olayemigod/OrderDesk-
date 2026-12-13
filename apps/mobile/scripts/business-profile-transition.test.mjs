import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';

// Execute the actual Mobile repository without Expo, credentials or a network client.
// Keep the dependency substitution explicit so a changed import fails closed.
const source = readFileSync(new URL('../src/data/businessRepository.ts', import.meta.url), 'utf8');
const clientImport = "import { supabase } from '../lib/supabase';";
assert.ok(source.includes(clientImport));
const isolated = stripTypeScriptTypes(source.replace(clientImport, 'export const supabase = {};'));
const { supabase, updateBusinessProfile } = await import('data:text/javascript;base64,' +
  Buffer.from(isolated).toString('base64'));

const input = {
  name: '  Profile test  ', businessEmail: ' fixture@example.test ', businessPhone: '  ',
  businessType: ' Retail ', logoUrl: null, currency: ' ngn ', timezone: ' Africa/Lagos ',
};

function recordCalls(error = null) {
  const calls = [];
  supabase.from = table => {
    calls.push({ table });
    assert.fail('Profile saves must never fall back to direct table writes');
  };
  supabase.rpc = async (name, args) => {
    calls.push({ name, args });
    return { data: error ? null : { name: args.p_name }, error };
  };
  return calls;
}

test('successor sends exactly the governed profile fields for each selected Business', async () => {
  const calls = recordCalls();
  for (const id of ['business-a', 'business-b']) {
    await updateBusinessProfile(id, { ...input, role: 'owner', tenantId: 'other', subscription_status: 'active' });
  }
  assert.deepEqual(calls, ['business-a', 'business-b'].map(id => ({
    name: 'save_sellertray_business_profile',
    args: {
      p_tenant_id: id, p_name: 'Profile test', p_business_email: 'fixture@example.test',
      p_business_phone: null, p_business_type: 'Retail', p_logo_url: null,
      p_currency: 'NGN', p_timezone: 'Africa/Lagos',
    },
  })));
});

test('invalid local inputs never reach either write path', async () => {
  const calls = recordCalls();
  for (const patch of [{ name: ' ' }, { currency: 'NG' }, { timezone: ' ' }]) {
    await assert.rejects(updateBusinessProfile('business-a', { ...input, ...patch }));
  }
  assert.deepEqual(calls, []);
});

for (const code of ['42501', 'PGRST202', 'NETWORK_ERROR']) {
  test('profile failure ' + code + ' reaches the caller without fallback or automatic replay', async () => {
    const error = { code, message: 'Synthetic failure' };
    const calls = recordCalls(error);
    await assert.rejects(updateBusinessProfile('business-a', input), cause => cause === error);
    assert.equal(calls.length, 1);
    assert.equal(calls[0].name, 'save_sellertray_business_profile');
  });
}
