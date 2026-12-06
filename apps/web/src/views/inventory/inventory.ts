// SPDX-License-Identifier: AGPL-3.0-or-later
// Shapes and labels shared by the inventory screens.
export type Tone = 'neutral' | 'success' | 'warning' | 'danger' | 'info';

export interface InventoryRow {
  id: string; stock_number: string; status: string; vin: string; model_year: number; make: string; model: string;
  trim: string | null; exterior_color: string | null; title_brand: string; odometer_in: number | null;
  list_price: string | null; min_price?: string | null; total_cost?: string; potential_gross?: string | null;
  days_in_stock: number; age_tone: Tone; status_tone: Tone; lot_location: string | null;
  received_date: string | null; purchase_date: string | null; buyers_guide_type: string; buyers_guide_printed_at: string | null;
  photos_count: number; main_photo_id: string | null;
  [key: string]: unknown;
}

export const STATUS_LABELS: Record<string, string> = {
  in_transit: 'In transit', in_recon: 'In recon', available: 'Available', hold: 'On hold', pending_sale: 'Pending sale',
  sold: 'Sold', wholesaled: 'Wholesaled', consigned_out: 'Consigned out', returned_to_auction: 'Returned to auction',
};

export const SOURCE_LABELS: Record<string, string> = {
  auction: 'Auction', online_auction: 'Online auction', street_purchase: 'Bought from a private seller',
  wholesaler: 'Wholesaler', dealer_trade: 'Dealer trade', other: 'Other',
  trade_in: 'Trade-in', consignment: 'Consignment', repossession: 'Repossession',
};

export const FUEL_TYPES: Record<string, string> = {
  gas: 'Gas', diesel: 'Diesel', hybrid: 'Hybrid', phev: 'Plug-in hybrid', ev: 'Electric', other: 'Other',
};

export const TITLE_BRANDS: Record<string, string> = {
  clean: 'Clean', salvage: 'Salvage', rebuilt: 'Rebuilt', flood: 'Flood', lemon_buyback: 'Lemon buyback', hail: 'Hail',
  junk: 'Junk', tmu: 'True mileage unknown',
};

export const BUYERS_GUIDE: Record<string, string> = {
  as_is: 'As is — no dealer warranty', implied_only: 'Implied warranties only',
  dealer_warranty_full: 'Dealer warranty — full', dealer_warranty_limited: 'Dealer warranty — limited',
};

export const COST_TYPES: Record<string, string> = {
  recon: 'Recon / repair / detail', transport: 'Transport', auction_fee: 'Auction fee', inspection: 'Inspection',
  title_fee: 'Title fee', gps_device: 'GPS device', accessory: 'Accessory', adjustment: 'Adjustment',
};

/** Badge colors for the views' *_tone columns. */
export const toneBadge = (tone: Tone) =>
  tone === 'neutral' ? { theme: 'secondary' as const, variant: 'outline' as const } : { theme: tone, variant: 'subtle' as const };

export const vehicleName = (r: { model_year: number; make: string; model: string; trim?: string | null }) =>
  `${r.model_year} ${r.make} ${r.model}${r.trim ? ` ${r.trim}` : ''}`;

/** URL of a vehicle photo for <img src>: images can't send the rooftop header, so it goes in the query. */
export const photoUrl = (photoId: string, size: 'large' | 'thumb', dealershipId: string) =>
  `/api/photos/${photoId}/${size}?dealership=${encodeURIComponent(dealershipId)}`;
