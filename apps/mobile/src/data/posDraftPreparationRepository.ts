import { createPosDraft, type CreatePosDraftInput } from './commerceRepository';
import { supabase } from '../lib/supabase';
import { updatePosDraftItems } from './posSaleRepository';

export type GovernedPosDraftLine = CreatePosDraftInput['items'][number] & {
  uomName: string;
  sellingPrice: number;
};

export type GovernedPosDraftInput = Omit<CreatePosDraftInput, 'items'> & {
  items: GovernedPosDraftLine[];
};

type DraftItemRow = {
  id: string;
  catalog_item_id: string | null;
  selected_uom: string;
  quantity: number | string;
  unit_price: number | string;
  conversion_factor: number | string;
};

/**
 * Creates the governed POS draft at the configured catalogue price, then applies
 * any authorised per-line selling-price overrides through the existing draft
 * edit command. This keeps price authority on the server and makes retries safe:
 * the stable client reference returns the same draft and the edit command can be
 * retried without creating a second sale.
 */
export async function prepareGovernedPosDraft(input: GovernedPosDraftInput): Promise<string> {
  const orderId = await createPosDraft({
    ...input,
    items: input.items.map((line) => ({
      catalogItemId: line.catalogItemId,
      uomId: line.uomId,
      quantity: line.quantity,
      expectedSellingPrice: line.expectedSellingPrice,
      expectedConversionFactor: line.expectedConversionFactor,
    })),
  });

  const overrides = input.items.filter(
    (line) => Math.abs(line.sellingPrice - line.expectedSellingPrice) > 0.005,
  );
  if (!overrides.length) return orderId;

  const { data, error } = await supabase
    .from('order_items')
    .select('id,catalog_item_id,selected_uom,quantity,unit_price,conversion_factor')
    .eq('tenant_id', input.tenantId)
    .eq('order_id', orderId);
  if (error) throw error;

  const rows = (data ?? []) as DraftItemRow[];
  const used = new Set<string>();
  let alreadyMatches = rows.length === input.items.length;
  const edits = input.items.map((line) => {
    const match = rows.find((row) =>
      !used.has(row.id)
      && row.catalog_item_id === line.catalogItemId
      && row.selected_uom.trim().toLowerCase() === line.uomName.trim().toLowerCase(),
    );
    if (!match) {
      throw new Error('SellerTray could not match a saved sale line while applying its selling price.');
    }
    used.add(match.id);
    alreadyMatches = alreadyMatches
      && match.quantity !== null && match.unit_price !== null && match.conversion_factor !== null
      && Number.isFinite(Number(match.quantity))
      && Number.isFinite(Number(match.unit_price))
      && Number.isFinite(Number(match.conversion_factor))
      && Math.abs(Number(match.quantity) - line.quantity) < 0.0000005
      && Math.abs(Number(match.unit_price) - line.sellingPrice) < 0.005
      && Math.abs(Number(match.conversion_factor) - line.expectedConversionFactor) < 0.0000005;
    return {
      orderItemId: match.id,
      quantity: line.quantity,
      ...(Math.abs(line.sellingPrice - line.expectedSellingPrice) > 0.005
        ? { unitPrice: line.sellingPrice }
        : {}),
    };
  });

  // A lost response may follow a committed override or a completed checkout.
  // Do not request another write when every persisted sale line already matches
  // the original captured facts. Any actual change remains server-governed.
  if (alreadyMatches) return orderId;
  await updatePosDraftItems({ tenantId: input.tenantId, orderId, items: edits });
  return orderId;
}
