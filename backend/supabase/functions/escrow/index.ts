// POST /functions/v1/escrow { action, ... }
//
// confirm      {order_id, photo?}  buyer: the order arrived as described -> pay the seller
// dispute      {order_id, reason}  buyer: something is wrong -> money stays held, staff review
// release      {order_id}          admin: pay the seller after a dispute is resolved
// refund       {order_id, fault?}  admin: give the buyer their money back
// auto_release                     cron: pay sellers whose hold has expired, and
//                                        escalate parcels the carrier never confirmed
// bank         {bank_code, account_number}  seller: register payout account
//
// Terms approved 6 December 2026, replacing a flat 72-hour hold:
//
//   The hold runs seven days from *confirmed delivery*, never from payment. A
//   clock started at payment pays the seller while the parcel is still moving,
//   on exactly the orders where escrow is meant to matter.
//
//   A parcel still unconfirmed twenty-one days after dispatch escalates to a
//   person. It does not pay out. The whole point of a backstop is that the
//   carrier's silence is not evidence the buyer got anything.

import { admin, caller, cors, isService, json } from "../_shared/db.ts";
import * as bachs from "../_shared/bachs.ts";
import { loadReleaseTerms, payoutCost } from "../_shared/fees.ts";

/**
 * Pays the seller their proceeds: the product value less Agora's seller fee.
 *
 * Delivery was collected on GIG's behalf and was never the seller's money, and
 * the ₦50 payout charge is Agora's cost of doing business rather than a
 * deduction from someone who had no say in the payment rail.
 */
async function release(orderId: string) {
  const { data: o } = await admin
    .from("orders")
    .select("id, status, subtotal_kobo, seller_fee_kobo, bachs_payout_id, stores(bachs_destination_id, name)")
    .eq("id", orderId)
    .single();
  if (!o) throw new Error("Order not found");
  if (!["delivered", "disputed"].includes(o.status)) {
    throw new Error(`Cannot release an order that is ${o.status}`);
  }
  // Paying twice is worse than not paying at all, and a retry after a timeout is
  // the ordinary case rather than the exotic one.
  if (o.bachs_payout_id) return { id: o.bachs_payout_id, already: true };

  const dest = (o as any).stores?.bachs_destination_id;
  if (!dest) throw new Error("The seller has no verified payout account yet");

  const proceeds = o.subtotal_kobo - o.seller_fee_kobo;
  const p = await bachs.payout(dest, proceeds, o.id);

  await admin
    .from("orders")
    .update({
      bachs_payout_id: p.id,
      payout_cost_kobo: payoutCost(),
      status: "released",
      released_at: new Date().toISOString(),
    })
    .eq("id", o.id);
  return p;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json();

    if (body.action === "auto_release") {
      if (!isService(req)) return json({ error: "Service only" }, 401);
      const { holdDays, backstopDays } = await loadReleaseTerms(admin);
      const now = Date.now();

      // Hold expired on a delivery the carrier actually confirmed.
      const holdCutoff = new Date(now - holdDays * 86_400_000).toISOString();
      const { data: due } = await admin
        .from("orders")
        .select("id")
        .eq("status", "delivered")
        .is("bachs_payout_id", null)
        .lt("delivered_at", holdCutoff);

      const released: string[] = [];
      for (const o of due ?? []) {
        try {
          await release(o.id);
          released.push(o.id);
        } catch (e) {
          console.error("release failed", o.id, e);
        }
      }

      // Dispatched long ago, never confirmed delivered. These escalate.
      const backstopCutoff = new Date(now - backstopDays * 86_400_000).toISOString();
      const { data: stale } = await admin
        .from("orders")
        .select("id")
        .eq("status", "dispatched")
        .is("escalated_at", null)
        .lt("dispatched_at", backstopCutoff);

      const escalated: string[] = [];
      for (const o of stale ?? []) {
        await admin.from("orders").update({ escalated_at: new Date().toISOString() }).eq("id", o.id);
        escalated.push(o.id);
      }

      return json({ released, escalated, hold_days: holdDays, backstop_days: backstopDays });
    }

    const user = await caller(req);
    if (!user) return json({ error: "Please sign in" }, 401);

    if (body.action === "bank") {
      const d = await bachs.payoutDestination(body.bank_code, body.account_number);
      await admin
        .from("stores")
        .update({
          bank_code: body.bank_code,
          account_number: body.account_number,
          account_name: d.accountName,
          bachs_destination_id: d.id,
        })
        .eq("owner_id", user.id);
      return json({ account_name: d.accountName, bank_name: d.bankName, usable: d.usable });
    }

    const { data: o } = await admin
      .from("orders")
      .select("id, buyer_id, status, bachs_charge_id, charged_total_kobo, delivery_fee_kobo, store_id")
      .eq("id", body.order_id)
      .single();
    if (!o) return json({ error: "Order not found" }, 404);
    const isBuyer = o.buyer_id === user.id;
    const isAdmin = user.role === "admin";

    switch (body.action) {
      case "confirm": {
        if (!isBuyer) return json({ error: "Only the buyer can confirm" }, 403);
        // The buyer's confirmation is its own event, recorded at the time they
        // gave it, not at the time the payout happened to succeed.
        await admin
          .from("orders")
          .update({
            confirmed_at: new Date().toISOString(),
            ...(body.photo ? { confirm_photo: body.photo } : {}),
          })
          .eq("id", o.id);
        return json({ payout: await release(o.id) });
      }

      case "dispute": {
        if (!isBuyer) return json({ error: "Only the buyer can open a dispute" }, 403);
        await admin
          .from("orders")
          .update({ status: "disputed", refund_reason: body.reason ?? null })
          .eq("id", o.id)
          .in("status", ["held", "dispatched", "delivered"]);
        return json({ ok: true });
      }

      case "release": {
        if (!isAdmin) return json({ error: "Staff only" }, 403);
        return json({ payout: await release(o.id) });
      }

      case "refund": {
        if (!isAdmin) return json({ error: "Staff only" }, 403);
        if (!o.bachs_charge_id) return json({ error: "No payment to refund" }, 409);

        // Approved terms. Before dispatch nothing has been spent, so the buyer
        // gets everything back including delivery. After dispatch the carrier has
        // been paid and that money is gone; on seller fault the seller carries it,
        // so the buyer is still made whole and the cost is billed to the seller
        // rather than quietly absorbed by Agora.
        const dispatched = !["awaiting_payment", "held"].includes(o.status);
        const sellerAtFault = body.fault === "seller";
        const amount = o.charged_total_kobo;

        await bachs.refund(o.bachs_charge_id, o.id, amount);
        await admin
          .from("orders")
          .update({
            status: "refunded",
            refund_reason: body.reason ?? (sellerAtFault ? "seller_fault" : "cancelled"),
          })
          .eq("id", o.id);

        return json({
          ok: true,
          refunded_kobo: amount,
          // Surfaced rather than silently booked: somebody has to actually
          // recover this from the seller's next payout.
          seller_owes_delivery_kobo: dispatched && sellerAtFault ? o.delivery_fee_kobo : 0,
        });
      }
    }
    return json({ error: `Unknown action ${body.action}` }, 400);
  } catch (e) {
    console.error(e);
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
