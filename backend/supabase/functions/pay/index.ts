// POST /functions/v1/pay { order_id, method? }  -> { url, quote }
//
// The buyer's app opens the Bachs checkout URL. Payment lands in Agora's balance
// (escrow) and is released to the seller after delivery.
//
// Two things changed in December 2026. The buyer is now quoted Agora's fee as a
// separate line rather than having it hidden in the seller's margin, and the
// quote is re-derived here from the order's own subtotal rather than trusting a
// total the client sent.

import { admin, caller, cors, json } from "../_shared/db.ts";
import * as bachs from "../_shared/bachs.ts";
import { formatNaira, loadSchedule, type PaymentMethod, quoteOrder } from "../_shared/fees.ts";

const METHODS: PaymentMethod[] = ["card", "bank_transfer", "virtual_account"];

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const user = await caller(req);
    if (!user) return json({ error: "Please sign in" }, 401);

    const { order_id, method } = await req.json();
    const { data: o } = await admin
      .from("orders")
      .select("id, buyer_id, subtotal_kobo, delivery_fee_kobo, status")
      .eq("id", order_id)
      .single();
    if (!o || o.buyer_id !== user.id) return json({ error: "Order not found" }, 404);
    if (o.status !== "awaiting_payment") return json({ error: "This order is already paid" }, 409);

    // Transfer is 1.5% capped at ₦2,000; card is 2% with no published cap. An
    // unknown method from the client falls back to transfer rather than to the
    // more expensive one.
    const chosen: PaymentMethod = METHODS.includes(method) ? method : "bank_transfer";

    const schedule = await loadSchedule(admin);
    const q = quoteOrder(o.subtotal_kobo, o.delivery_fee_kobo, schedule);

    if (schedule.minimumOrder > 0 && q.subtotal < schedule.minimumOrder) {
      return json({ error: `Orders start at ${formatNaira(schedule.minimumOrder)}` }, 422);
    }

    // Written before the checkout exists, so that what the buyer is about to be
    // charged is already on the record if anything fails mid-payment.
    await admin
      .from("orders")
      .update({
        buyer_fee_kobo: q.buyerFee,
        seller_fee_kobo: q.sellerFee,
        payment_method: chosen,
      })
      .eq("id", o.id);

    const { data: u } = await admin.auth.admin.getUserById(user.id);
    const site = Deno.env.get("SITE_URL") ?? "https://agoramarket.ng";
    const c = await bachs.checkout(
      { id: o.id, totalKobo: q.charged, buyerEmail: u.user?.email ?? "", method: chosen },
      `${site}/orders/${o.id}?paid=1`,
      `${site}/orders/${o.id}?cancelled=1`,
    );
    await admin.from("orders").update({ bachs_checkout_id: c.id }).eq("id", o.id);

    // The app shows this breakdown before sending the buyer to Bachs, so the
    // fee is never a surprise on the payment page.
    return json({
      url: c.url,
      quote: {
        subtotal_kobo: q.subtotal,
        agora_fee_kobo: q.buyerFee,
        delivery_kobo: q.delivery,
        total_kobo: q.charged,
        method: chosen,
      },
    });
  } catch (e) {
    console.error(e);
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
