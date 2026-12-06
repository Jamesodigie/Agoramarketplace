// Agora's fee, and what Bachs takes. Ported from the money module reviewed on
// 6 December 2026, and kept in step with migration 0002's quote_fees().
//
// Everything here is integer kobo. ₦1 = 100 kobo. No floats, no naira decimals:
// 2.5% of ₦2,999 is ₦74.975, and a float will eventually render that as ₦74.97
// in one place and ₦74.98 in another.

export type Kobo = number;

export const naira = (n: number): Kobo => Math.round(n * 100);
export const toNaira = (k: Kobo): number => k / 100;

/** ₦1,234.56, the way it is written in Nigeria. */
export const formatNaira = (k: Kobo): string =>
  "₦" + (k / 100).toLocaleString("en-NG", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

/**
 * Half away from zero, declared once.
 *
 * JavaScript's Math.round is half *up*, which rounds -0.5 to -0.0 and quietly
 * loses a kobo on every refund. Declaring the rule here means the database and
 * these functions cannot round the same half-kobo in opposite directions.
 */
export function applyRate(amount: Kobo, basisPoints: number): Kobo {
  const exact = (amount * basisPoints) / 10_000;
  return exact < 0 ? -Math.round(-exact) : Math.round(exact);
}

// ─────────────────────────────────────────────────────── Agora's own fee

export interface FeeSchedule {
  buyerRateBp: number;
  sellerRateBp: number;
  buyerFlat: Kobo;
  minimumOrder: Kobo;
}

/**
 * Approved 6 December 2026: 2.5% from each side, plus a flat ₦150 on the buyer.
 *
 * The flat component exists because the processor's own flat charge does not
 * scale down. Without it every order below roughly ₦3,800 of product value costs
 * Agora money. There is no minimum order: a young marketplace needs the volume
 * more than the floor, and the flat fee already removes the loss the floor
 * would have prevented.
 *
 * These are defaults. The database holds the live values in `settings`, and
 * loadSchedule() below reads them, so changing a rate is a row and not a deploy.
 */
export const DEFAULT_SCHEDULE: FeeSchedule = {
  buyerRateBp: 250,
  sellerRateBp: 250,
  buyerFlat: naira(150),
  minimumOrder: 0,
};

export interface Quote {
  subtotal: Kobo;
  buyerFee: Kobo;
  sellerFee: Kobo;
  delivery: Kobo;
  /** What the buyer is charged. */
  charged: Kobo;
  /** What the seller receives, before Agora's payout cost. */
  sellerProceeds: Kobo;
  feeIncome: Kobo;
}

export function quoteOrder(subtotal: Kobo, delivery: Kobo, s: FeeSchedule = DEFAULT_SCHEDULE): Quote {
  const buyerFee = applyRate(subtotal, s.buyerRateBp) + s.buyerFlat;
  const sellerFee = applyRate(subtotal, s.sellerRateBp);
  return {
    subtotal,
    buyerFee,
    sellerFee,
    delivery,
    charged: subtotal + buyerFee + delivery,
    sellerProceeds: subtotal - sellerFee,
    feeIncome: buyerFee + sellerFee,
  };
}

// ─────────────────────────────────────────────────────── what Bachs takes

export type PaymentMethod = "card" | "bank_transfer" | "virtual_account";

interface MethodRate {
  bp: number;
  /** Null means no published cap. */
  cap: Kobo | null;
}

/**
 * Bachs's published rates.
 *
 * The card rate has no published cap, which is the single most expensive fact in
 * this file: on a ₦1,000,000 order a card costs ₦20,000 against a transfer's
 * ₦2,000. Transfer beats card at every order size, and the gap only widens.
 * That is why checkout defaults to transfer.
 */
export const BACHS = {
  collection: {
    card: { bp: 200, cap: null },
    bank_transfer: { bp: 150, cap: naira(2_000) },
    virtual_account: { bp: 100, cap: naira(300) },
  } as Record<PaymentMethod, MethodRate>,
  payoutFlat: naira(50),

  /**
   * Unsettled questions, carried here rather than in a document nobody opens.
   * Each one changes the numbers if the answer is not what is assumed.
   */
  caveats: [
    "Card has no published cap. Confirm before accepting card on large orders.",
    "Whether collection is charged on the gross charge or net of delivery.",
    "Whether a failed payout is refunded or still costs the ₦50.",
    "Whether stamp duty applies on Bachs as it does on Paystack above ₦10,000.",
  ],
};

export function collectionCost(charged: Kobo, method: PaymentMethod): Kobo {
  const r = BACHS.collection[method];
  const raw = applyRate(charged, r.bp);
  return r.cap === null ? raw : Math.min(raw, r.cap);
}

export const payoutCost = (): Kobo => BACHS.payoutFlat;

/** What the buyer saves Agora by paying with a transfer instead of a card. */
export const methodSaving = (charged: Kobo): Kobo =>
  collectionCost(charged, "card") - collectionCost(charged, "bank_transfer");

// ─────────────────────────────────────────────────────── margin

export function margin(q: Quote, method: PaymentMethod, paidOut = true): Kobo {
  return q.feeIncome - collectionCost(q.charged, method) - (paidOut ? payoutCost() : 0);
}

// ─────────────────────────────────────────────────────── live settings

/**
 * Reads the schedule from the database so a rate change is a row, not a deploy.
 * Falls back to the defaults above if a key is missing, because a checkout that
 * refuses to quote is worse than one that quotes the documented schedule.
 */
export async function loadSchedule(
  admin: { from: (t: string) => any },
): Promise<FeeSchedule> {
  try {
    const { data } = await admin.from("settings").select("key, value");
    if (!data?.length) return DEFAULT_SCHEDULE;
    const m = new Map(data.map((r: { key: string; value: unknown }) => [r.key, Number(r.value)]));
    const pick = (k: string, fallback: number) => {
      const v = m.get(k);
      return typeof v === "number" && Number.isFinite(v) ? v : fallback;
    };
    return {
      buyerRateBp: pick("fees.buyer_rate_bp", DEFAULT_SCHEDULE.buyerRateBp),
      sellerRateBp: pick("fees.seller_rate_bp", DEFAULT_SCHEDULE.sellerRateBp),
      buyerFlat: pick("fees.buyer_flat_kobo", DEFAULT_SCHEDULE.buyerFlat),
      minimumOrder: pick("fees.minimum_order_kobo", DEFAULT_SCHEDULE.minimumOrder),
    };
  } catch {
    return DEFAULT_SCHEDULE;
  }
}

export async function loadReleaseTerms(admin: { from: (t: string) => any }) {
  try {
    const { data } = await admin.from("settings").select("key, value");
    const m = new Map((data ?? []).map((r: { key: string; value: unknown }) => [r.key, Number(r.value)]));
    return {
      holdDays: Number(m.get("release.hold_days")) || 7,
      backstopDays: Number(m.get("release.backstop_days")) || 21,
    };
  } catch {
    return { holdDays: 7, backstopDays: 21 };
  }
}
