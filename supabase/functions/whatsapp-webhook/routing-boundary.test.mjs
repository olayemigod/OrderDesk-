import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { activeWhatsAppTenantLookupQuery, validateWhatsAppOrderAccess } from './routing-boundary.mjs';

test('inbound WhatsApp lookup excludes retired and disconnected tenants', () => {
  const q = activeWhatsAppTenantLookupQuery('1271836092686870');
  const parsed = new URL('https://dummy.example' + q);
  assert.equal(parsed.pathname, '/rest/v1/tenants');
  assert.equal(parsed.searchParams.get('select'), 'id');
  assert.equal(parsed.searchParams.get('whatsapp_phone_number_id'), 'eq.1271836092686870');
  assert.equal(parsed.searchParams.get('retired_at'), 'is.null');
  assert.equal(parsed.searchParams.get('whatsapp_connection_status'), 'eq.connected');
  assert.equal(parsed.searchParams.get('limit'), '1');
});

test('actual ingestion cannot re-route a retired or disconnected tenant after consent', () => {
  const q = activeWhatsAppTenantLookupQuery('123&retired_at=not.is.null', true);
  const url = new URL('https://dummy.example' + q);
  assert.equal(url.pathname, '/rest/v1/tenants');
  assert.equal(url.searchParams.get('select'), 'id,currency,name');
  assert.equal(url.searchParams.get('whatsapp_phone_number_id'), 'eq.123&retired_at=not.is.null');
  assert.equal(url.searchParams.get('retired_at'), 'is.null');
  assert.equal(url.searchParams.get('whatsapp_connection_status'), 'eq.connected');

  const src = readFileSync(new URL('./index.ts', import.meta.url), 'utf8');
  const consentStart = src.indexOf('async function resolveConsentedWebhookPhoneNumbers(');
  const consentEnd = src.indexOf('\nfunction extractInboundMessages(', consentStart);
  const ingestStart = src.indexOf('async function ingestMessage(');
  const ingestEnd = src.indexOf('\nasync function ', ingestStart + 30);
  assert.ok(consentStart > 0 && consentEnd > consentStart);
  assert.ok(ingestStart > consentEnd);
  const consent = src.slice(consentStart, consentEnd);
  const ingestion = src.slice(ingestStart, ingestEnd > ingestStart ? ingestEnd : undefined);
  assert.match(consent, /activeWhatsAppTenantLookupQuery\(phoneNumberId\)/);
  assert.match(ingestion, /activeWhatsAppTenantLookupQuery\(event\.phoneNumberId, true\)/);
  assert.doesNotMatch(src, /whatsapp_phone_number_id=eq\./);
  assert.throws(() => activeWhatsAppTenantLookupQuery('123', 'true'), TypeError);
  assert.throws(() => activeWhatsAppTenantLookupQuery('123', null), TypeError);
});

test('lookups escape provider IDs and reject empty/non-string IDs', () => {
  assert.equal(new URL('https://dummy.example' + activeWhatsAppTenantLookupQuery('id&retired_at=not.is.null'))
    .searchParams.get('whatsapp_phone_number_id'), 'eq.id&retired_at=not.is.null');
  for (const invalid of ['', null, undefined, 123]) {
    assert.throws(() => activeWhatsAppTenantLookupQuery(invalid), TypeError);
  }
});

test('webhook consults the guarded lookup before legal policy consent', () => {
  const src = readFileSync(new URL('./index.ts', import.meta.url), 'utf8');
  const start = src.indexOf('async function resolveConsentedWebhookPhoneNumbers(');
  const end = src.indexOf('\nfunction extractInboundMessages(', start);
  assert.ok(start > 0 && end > start);
  const scoped = src.slice(start, end);
  const lookup = scoped.indexOf('activeWhatsAppTenantLookupQuery(phoneNumberId)');
  const consent = scoped.indexOf('sellertray_whatsapp_consent_active');
  assert.ok(lookup > 0 && consent > lookup);
  assert.ok(!scoped.includes("'&whatsapp_phone_number_id=eq.'"), 'never bypass the guarded lookup');
});

test('WhatsApp access preflight is bound to the original message, customer and Business', () => {
  const valid={tenantId:'tenant',customerId:'customer',sourceMessageId:'message',
    branchId:'00000000-0000-4000-8000-000000000001',runtimeCutoverActive:false,accessMode:'full',reasonCode:null};
  assert.equal(validateWhatsAppOrderAccess(valid,'tenant','customer','message'),valid);
  assert.equal(validateWhatsAppOrderAccess({...valid,accessMode:'read_only',reasonCode:'branch_inactive'},'tenant','customer','message').accessMode,'read_only');
  for(const invalid of [null,{...valid,tenantId:'other'},{...valid,customerId:'other'},
    {...valid,sourceMessageId:'other'},{...valid,branchId:null},{...valid,runtimeCutoverActive:true},
    {...valid,accessMode:'unknown'},{...valid,accessMode:'read_only',reasonCode:null}])
    assert.throws(()=>validateWhatsAppOrderAccess(invalid,'tenant','customer','message'),/Invalid WhatsApp/);
});
test('text and native order routes share immutable-message preflight before atomic order creation', () => {
  const src=readFileSync(new URL('./index.ts',import.meta.url),'utf8');
  const text=src.slice(src.indexOf('async function processClaimedInboundMessage('),src.indexOf('type ConversationOrderRow'));
  const native=src.slice(src.indexOf('async function createNativeWhatsAppCatalogueOrder('),src.indexOf('async function recordInboundImageMedia('));
  for(const route of [text,native]){
    const check=route.indexOf('await getWhatsAppOrderAccess(tenantId, customerId, sourceMessageId)');
    assert.ok(check>=0&&check<route.indexOf('create_sellertray_whatsapp_order_atomic'));
  }
  assert.ok(text.indexOf('await handleCustomerPaymentSelfService')<text.indexOf('await getWhatsAppOrderAccess'));
  assert.ok(text.indexOf('await maybeHandleCustomerSelfService')<text.indexOf('await getWhatsAppOrderAccess'));
});

test('new remote payment paths use original order access and leave existing evidence paths available', () => {
 const payment=readFileSync(new URL('./payment.ts',import.meta.url),'utf8');
 const runtime=readFileSync(new URL('../payment-runtime/index.ts',import.meta.url),'utf8');
 const options=payment.slice(payment.indexOf('async function sendOptions'),payment.indexOf('async function selectMethod'));
 const selection=payment.slice(payment.indexOf('async function selectMethod'),payment.indexOf('async function recordPaidClaim'));
 assert.ok(options.indexOf('await paymentAvailable')>=0 && options.indexOf('await paymentAvailable')<options.indexOf('await loadMethods'));
 assert.ok(selection.indexOf('await paymentAvailable')>=0 && selection.indexOf('await paymentAvailable')<selection.indexOf('create_sellertray_order_payment_for_method'));
 const evidence=payment.slice(payment.indexOf('async function recordPaidClaim'),payment.indexOf('async function loadMethods'));
 assert.ok(!evidence.includes('await paymentAvailable'));
 assert.ok(runtime.indexOf('sellertray_remote_checkout_initialization_allowed_internal')<runtime.indexOf('https://api.paystack.co/transaction/initialize'));
 assert.ok(runtime.includes('duplicateInitializationPrevented: true'));
});

test('delivery intent and receipt fallback share canonical message-bound confirmation',()=>{
 const src=readFileSync(new URL('./index.ts',import.meta.url),'utf8');
 const unified=src.slice(src.indexOf("if (decision.intent === 'delivery_confirm')"),src.indexOf("decision.intent === 'payment_claim'",src.indexOf("if (decision.intent === 'delivery_confirm')")));
 const confirmation=src.slice(src.indexOf('async function confirmCustomerDelivery('),src.indexOf('async function kickNotificationWorker('));
 assert.ok(unified.includes('extractPublicOrderId(text)') && unified.includes('await confirmCustomerDelivery'));
 assert.ok(confirmation.includes('/rest/v1/rpc/confirm_sellertray_whatsapp_delivery_internal'));
 assert.ok(confirmation.includes('p_source_message_id: sourceMessageId'));
 assert.ok(!confirmation.includes("method: 'PATCH'") && !unified.includes('recordCommercialAction'));
 assert.ok(confirmation.includes('payment_required') && confirmation.includes('access_restricted'));
});
