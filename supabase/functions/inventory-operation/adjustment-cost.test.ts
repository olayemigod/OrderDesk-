import { test } from 'node:test';
import { readFileSync } from 'node:fs';
import { parseAdjustmentUnitCost, parseAdjustmentEvidenceText } from './adjustment-cost.ts';

function equal(actual: unknown, expected: unknown): void {
  if (actual !== expected) throw new Error(`Expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
}

test('explicit numeric zero is valid; omitted and coercible non-numbers are not verified cost', () => {
  equal(parseAdjustmentUnitCost(0), 0);
  equal(parseAdjustmentUnitCost('0.00'), 0);
  for (const invalid of [undefined, null, '', '  ', false, true, [], [0], {}, -1, '-1', Infinity, NaN, 'Infinity', '0x10', 1000000000000000]) {
    equal(parseAdjustmentUnitCost(invalid), null);
  }
});

test('documented decimal costs and the database upper limit remain supported', () => {
  equal(parseAdjustmentUnitCost(49000), 49000);
  equal(parseAdjustmentUnitCost(' 12.34567890 '), 12.3456789);
  equal(parseAdjustmentUnitCost('.5'), 0.5);
  equal(parseAdjustmentUnitCost(999999999999999), 999999999999999);
});

test('evidence is normalized but never silently truncated', () => {
  equal(parseAdjustmentEvidenceText('  Invoice  42  ', 160), 'Invoice 42');
  equal(parseAdjustmentEvidenceText('a'.repeat(160), 160), 'a'.repeat(160));
  equal(parseAdjustmentEvidenceText('a'.repeat(161), 160), null);
  equal(parseAdjustmentEvidenceText('a'.repeat(501), 500), null);
  equal(parseAdjustmentEvidenceText('  ', 500), null);
  equal(parseAdjustmentEvidenceText(42, 500), null);
});

test('both cost-bearing commands reject malformed verified cost and preserve explicit zero', () => {
  for (const invalid of [null, undefined, false, true, [], [1], {}, ' ', '+3', '1e3', '0x10', 1000000000000000]) {
    equal(parseAdjustmentUnitCost(invalid), null);
  }
  equal(parseAdjustmentUnitCost(0), 0);
  equal(parseAdjustmentUnitCost('000.00'), 0);
  equal(parseAdjustmentEvidenceText('😀'.repeat(160), 160), '😀'.repeat(160));
  equal(parseAdjustmentEvidenceText('😀'.repeat(161), 160), null);
});

test('the authenticated inventory gateway uses strict verified cost/evidence in both branches', () => {
  const source = readFileSync(new URL('./index.ts', import.meta.url), 'utf8');
  const openingStart = source.indexOf("if (action === 'opening')");
  const openingEnd = source.indexOf('const uomId = cleanUuid', openingStart);
  if (openingStart < 0 || openingEnd < 0) throw new Error('Opening/adjustment entry paths not found');
  const opening = source.slice(openingStart, openingEnd);
  const adjustment = source.slice(openingEnd, source.indexOf('function rpcError', openingEnd));
  for (const token of ['parseAdjustmentUnitCost(body.stockUnitCost)', 'parseAdjustmentEvidenceText(body.reference, 160)', 'stockUnitCost === null', "admin.rpc('apply_sellertray_opening_inventory'"]) {
    if (!opening.includes(token)) throw new Error(`Opening inventory lost cost/evidence validation: ${token}`);
  }
  for (const token of ['hasCost ? parseAdjustmentUnitCost(body.stockUnitCost) : null', 'parseAdjustmentEvidenceText(body.costReference, 160)', 'parseAdjustmentEvidenceText(body.costReason, 500)', 'hasCost && (stockUnitCost === null || !costReference || !costReason)', "adjustmentDirection === 'decrease'", "admin.rpc('apply_sellertray_stock_adjustment_with_cost'"]) {
    if (!adjustment.includes(token)) throw new Error(`Stock-adjustment path lost cost/evidence validation: ${token}`);
  }
});
