// Bachs calls this when money moves. Set the webhook URL in the Bachs dashboard to
// https://<project>.supabase.co/functions/v1/bachs-webhook (deploy with --no-verify-jwt).
//
// checkout.completed -> order is paid: mark it "held" (escrow) and book the GIG pickup.
// payout.paid        -> the seller got their money: mark the order "released".
// payout.failed      -> flag it for Agora staff.

import { admin, json } from "../_shared/db.ts";
import * as bachs from "../_shared/bachs.ts";
import { collectionCost, type PaymentMethod } from "../_shared/fees.ts";
import { bookOrder } from "../_shared/shipping.ts";

Deno.serve(async (req) => {
  const raw = await req.text();
  const signed = await bachs.verifyWebhook(req, raw);
  const evt = JSON.parse(raw);
  const type: string = evt.type ?? evt.event;
  const data = evt.data ?? {};

  try {
    if (type === "checkout.completed") {
      // Never trust the payload alone: read the checkout back from Bachs.
      const c = await bachs.getCheckout(data.id);
      if (!signed && c.status !== "completed") return json({ error: "unverified" }, 401);
      if (c.payment_status !== "paid" && c.data?.payment_status !== "paid") return json({ ok: true, ignored: "not paid" });
      const { data: o } = await admin.from("orders").select("id, status, charged_total_kobo, payment_method").eq("bachs_checkout_id", c.id).single();
      if (o && o.status === "awaiting_payment") {
        // What Bachs actually took, recorded at the moment it takes it. Without
        // this, margin can only ever be an estimate — which is exactly how the
        // November brief came to overstate it by more than double.
        //
        // The method Bachs reports wins over the one the buyer was steered to:
        // hosted checkout lets them change their mind on the payment page, and
        // a card charged at 2% uncapped must not be costed as a 1.5% transfer.
        const settled = (c.payment_method ?? c.charge?.payment_method ?? o.payment_method) as PaymentMethod;
        const method: PaymentMethod =
          settled === "card" || settled === "bank_transfer" || settled === "virtual_account"
            ? settled
            : "bank_transfer";
        await admin.from("orders").update({
          status: "held",
          paid_at: new Date().toISOString(),
          bachs_charge_id: c.charge?.id ?? data.charge?.id ?? null,
          payment_method: method,
          collection_cost_kobo: collectionCost(o.charged_total_kobo, method),
        }).eq("id", o.id);
        await bookOrder(o.id).catch((e) => console.error("GIG booking will retry", e));
      }
    } else if (signed && type === "payout.paid") {
      await admin.from("orders").update({ status: "released", released_at: new Date().toISOString() }).eq("bachs_payout_id", data.id);
    } else if (signed && type === "payout.failed") {
      console.error("Payout failed", data.id, data.failure_reason);
    }
    return json({ ok: true });
  } catch (e) {
    console.error(e);
    return json({ error: String(e) }, 500); // Bachs retries on errors
  }
});
