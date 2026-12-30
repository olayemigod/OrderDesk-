import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';
import { hostedEnvironment, hostedEmailDeliveryAllowed, merchantWebOriginForBackend } from './hosted-environment.mjs';
const root = new URL('../../../', import.meta.url);
const read = path => readFileSync(new URL(path, root), 'utf8');
const mobileSource = read('apps/mobile/src/data/merchantWebHandoff.ts');
const webSource = read('apps/merchant-web/src/merchantHandoff.ts');
const edgeSource = read('supabase/functions/merchant-web-handoff/index.ts');
const production = 'https://eujxswjspolugrzlsjnn.supabase.co';
const staging = 'https://iukgsukdoowvnhlfmpml.supabase.co';
function extract(source, name) {
  const body = source.match(new RegExp('export function ' + name + '\\([\\s\\S]*?\\n\\}'))?.[0];
  assert.ok(body);
  return vm.runInNewContext(stripTypeScriptTypes(body.replace('export function', 'function')) + '\n' + name, {URL});
}
const mobile = extract(mobileSource,'merchantWebOriginForBackend');
const web = extract(webSource,'merchantWebOriginForBackend');
for (const [backend, expected] of [
  [production, 'https://app.sellertray.com'], [staging, 'https://test.sellertray.com'],
  [staging + '/', 'https://test.sellertray.com'], [production + '/', 'https://app.sellertray.com'],
  [undefined, null], ['', null], ['http://localhost:54321', null],
  [staging + '.evil.example', null], [staging + '/rest/v1', null],
  [staging + '?x=1', null], [staging + '#x', null],
  [staging.replace('https://', 'https://x@'), null], [staging + ':443', null], [staging + '//', null],
]) {
  test('Edge, Mobile and Merchant Web agree on pinned backend: ' + backend, () => {
    assert.equal(merchantWebOriginForBackend(backend), expected);
    assert.equal(mobile(backend), expected);
    assert.equal(web(backend), expected);
  });
}
test('Mobile allows only the exact environment continuation fragment', () => {
  const verify = extract(mobileSource,'isSecureMerchantWebUrl');
  const hash = '#st_handoff=' + 'a'.repeat(43);
  const origin = 'https://test.sellertray.com';
  assert.equal(verify(origin + '/' + hash, origin), true);
  for (const url of ['https://app.sellertray.com/' + hash, origin + '/wrong' + hash, origin + '/?x=1' + hash, origin + '/' + hash + '&x=1', origin + '/#st_handoff=a', origin.replace('https://', 'https://user@') + '/' + hash]) assert.equal(verify(url, origin), false);
});
test('server rejects unknown environment and mismatched consume origin before token use', async () => {
  const code = stripTypeScriptTypes(edgeSource.replace(/^import .*;\n/gm, ''));
  let handler;
  let clients = 0;
  let backend = 'https://unknown.supabase.co';
  const ctx = vm.createContext({
    Response, Request, Headers, URL, TextEncoder, TextDecoder, crypto, console,
    merchantWebOriginForBackend,
    Deno: {env:{get:name => name === 'SUPABASE_URL' ? backend : 'fixture'},serve:fn => {handler=fn;}},
    createClient: () => {clients++;return {from:()=>assert.fail('Token access before origin validation')};},
  });
  vm.runInContext(code,ctx);
  const request = origin => new Request('https://fixture/handoff', {method:'POST', headers:{origin}, body:JSON.stringify({action:'consume',handoffToken:'a'.repeat(43)})});
  assert.equal((await handler(request('https://app.sellertray.com'))).status,503);
  assert.equal(clients,0);
  backend=staging;
  assert.equal((await handler(request('https://app.sellertray.com'))).status,403);
});
test('outbound email policy is Production-only', () => {
  assert.equal(hostedEnvironment(staging),'test');
  assert.equal(hostedEmailDeliveryAllowed(production),true);
  assert.equal(hostedEmailDeliveryAllowed(staging),false);
  assert.equal(hostedEmailDeliveryAllowed('https://unknown.supabase.co'),false);
});
test('client origin checks precede handoff and web removes token before refusal', () => {
  assert.ok(mobileSource.indexOf('if (!merchantWebOrigin)') < mobileSource.indexOf("supabase.functions.invoke('merchant-web-handoff'"));
  assert.ok(webSource.indexOf('window.history.replaceState') < webSource.indexOf('window.location.origin !== merchantWebOrigin'));
  assert.ok(webSource.indexOf('window.location.origin !== merchantWebOrigin') < webSource.indexOf("supabase.functions.invoke('merchant-web-handoff'"));
});

test('mail containment guards execute before delivery or new invite reservation', () => {
  for (const [path,guard,boundary] of [
    ['supabase/functions/send-auth-email/index.ts',"!hostedEmailDeliveryAllowed(Deno.env.get('SUPABASE_URL'))","fetch('https://api.resend.com/emails'"],
    ['supabase/functions/platform-setup-installer/index.ts','!hostedEmailDeliveryAllowed(SUPABASE_URL)',"await rpc<string>('platform_admin_reserve_setup_installer_invitation'"],
    ['supabase/functions/team-management/index.ts','!hostedEmailDeliveryAllowed(SUPABASE_URL)',"await rpc<JsonRecord>('invite_orderdesk_team_member'"],
  ]) {
    const source = read(path);
    assert.ok(source.includes(guard) && source.includes(boundary) && source.indexOf(guard)<source.indexOf(boundary),path);
  }
});
