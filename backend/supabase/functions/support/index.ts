// POST /functions/v1/support { action, ... }
//
// Tickets
//   open      {subject, category, body, order_id?, attachments?}  customer
//   reply     {ticket_id, body, internal?, attachments?}          customer or agent
//   update    {ticket_id, status?, priority?, agent_id?}          agent
//   rate      {ticket_id, satisfaction}                           customer
//
// Chat
//   chat_open   {}                            customer: start or resume a conversation
//   chat_send   {conversation_id, body, image_url?}
//   chat_close  {conversation_id}
//   escalate    {conversation_id, subject, category}
//
//   presence    {}                            is anyone on support right now
//
// Everything here goes through the caller's own token, not the service key, so
// row-level security decides what they may touch. The checks in this file are
// for clear error messages; the database is what actually enforces the rule.
// A function that used the service key would be the only thing standing between
// one customer and another customer's conversation, and one bug away from
// failing at it.

import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { admin, caller, cors, json } from "../_shared/db.ts";

const CATEGORIES = ["order", "payment", "delivery", "account", "transaction", "refund", "general"];
const STATUSES = ["open", "in_progress", "awaiting_customer", "resolved", "closed"];
const PRIORITIES = ["low", "normal", "high", "urgent"];

/** A client that acts as the caller, so their own policies apply. */
function asCaller(req: Request) {
  const jwt = (req.headers.get("authorization") ?? "").replace("Bearer ", "");
  return createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { authorization: `Bearer ${jwt}` } } },
  );
}

const trimmed = (v: unknown, max: number) => String(v ?? "").trim().slice(0, max);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));

    // Presence is the one thing an unauthenticated visitor may ask: the chat
    // widget needs to know whether to offer live chat or the offline form.
    if (body.action === "presence") {
      const { data } = await admin.rpc("support_is_online");
      return json({ online: data === true });
    }

    const user = await caller(req);
    if (!user) return json({ error: "Please sign in" }, 401);
    const db = asCaller(req);

    switch (body.action) {
      case "open": {
        const subject = trimmed(body.subject, 160);
        const message = trimmed(body.body, 4000);
        if (!subject) return json({ error: "Give your ticket a subject" }, 422);
        if (!message) return json({ error: "Tell us what happened" }, 422);
        const category = CATEGORIES.includes(body.category) ? body.category : "general";

        const { data: ticket, error } = await db
          .from("support_tickets")
          .insert({ customer_id: user.id, subject, category, order_id: body.order_id ?? null })
          .select()
          .single();
        if (error) return json({ error: error.message }, 403);

        const { error: msgError } = await db.from("ticket_messages").insert({
          ticket_id: ticket.id,
          author: "customer",
          author_id: user.id,
          body: message,
          attachments: Array.isArray(body.attachments) ? body.attachments.slice(0, 5) : [],
        });
        // The ticket exists but carries no message, which would show the
        // customer an empty thread. Say so rather than reporting success.
        if (msgError) return json({ ticket, warning: "The ticket opened but the message did not save. Please add it again." }, 207);

        return json({ ticket });
      }

      case "reply": {
        const message = trimmed(body.body, 4000);
        if (!message) return json({ error: "Write something before sending" }, 422);

        // Only support may mark a note internal; the database refuses it from a
        // customer, and sending it as a public message instead would publish a
        // note meant for colleagues.
        const internal = body.internal === true;
        const isSupport = await isSupportAgent(user.id);
        if (internal && !isSupport) return json({ error: "Only support can add an internal note" }, 403);

        const { data, error } = await db
          .from("ticket_messages")
          .insert({
            ticket_id: body.ticket_id,
            author: isSupport ? "agent" : "customer",
            author_id: user.id,
            body: message,
            internal,
            attachments: Array.isArray(body.attachments) ? body.attachments.slice(0, 5) : [],
          })
          .select()
          .single();
        if (error) return json({ error: "That ticket is not yours" }, 403);
        return json({ message: data });
      }

      case "update": {
        if (!await isSupportAgent(user.id)) return json({ error: "Support only" }, 403);
        const patch: Record<string, unknown> = {};
        if (STATUSES.includes(body.status)) patch.status = body.status;
        if (PRIORITIES.includes(body.priority)) patch.priority = body.priority;
        if ("agent_id" in body) patch.agent_id = body.agent_id || null;
        if (!Object.keys(patch).length) return json({ error: "Nothing to change" }, 422);

        const { data, error } = await db
          .from("support_tickets").update(patch).eq("id", body.ticket_id).select().single();
        if (error) return json({ error: error.message }, 403);
        return json({ ticket: data });
      }

      case "rate": {
        const score = Number(body.satisfaction);
        if (!Number.isInteger(score) || score < 1 || score > 5) {
          return json({ error: "Rate it from 1 to 5" }, 422);
        }
        // Rating is the customer's, so it goes in with the service client after
        // confirming the ticket is theirs — the update policy is support-only,
        // and widening it would let a customer reopen or reassign their ticket.
        const { data: t } = await admin
          .from("support_tickets").select("id, customer_id, status").eq("id", body.ticket_id).single();
        if (!t || t.customer_id !== user.id) return json({ error: "Ticket not found" }, 404);
        if (!["resolved", "closed"].includes(t.status)) {
          return json({ error: "You can rate a ticket once it is resolved" }, 409);
        }
        await admin.from("support_tickets").update({ satisfaction: score }).eq("id", t.id);
        return json({ ok: true });
      }

      case "chat_open": {
        // One live conversation at a time. Opening the widget twice should land
        // the customer back in the thread they were already in.
        const { data: existing } = await db
          .from("chat_conversations")
          .select("*")
          .eq("customer_id", user.id)
          .neq("state", "closed")
          .order("last_message_at", { ascending: false })
          .limit(1)
          .maybeSingle();
        if (existing) return json({ conversation: existing, resumed: true });

        const { data, error } = await db
          .from("chat_conversations").insert({ customer_id: user.id }).select().single();
        if (error) return json({ error: error.message }, 403);
        const { data: online } = await admin.rpc("support_is_online");
        return json({ conversation: data, resumed: false, online: online === true });
      }

      case "chat_send": {
        const message = trimmed(body.body, 2000);
        if (!message) return json({ error: "Write something before sending" }, 422);
        const isSupport = await isSupportAgent(user.id);
        const { data, error } = await db
          .from("chat_messages")
          .insert({
            conversation_id: body.conversation_id,
            author: isSupport ? "agent" : "customer",
            author_id: user.id,
            body: message,
            image_url: body.image_url ?? null,
          })
          .select()
          .single();
        if (error) return json({ error: "That conversation is not yours" }, 403);
        return json({ message: data });
      }

      case "chat_close": {
        const { error } = await db
          .from("chat_conversations").update({ state: "closed" }).eq("id", body.conversation_id);
        if (error) return json({ error: error.message }, 403);
        return json({ ok: true });
      }

      case "escalate": {
        const category = CATEGORIES.includes(body.category) ? body.category : "general";
        // escalate_chat is security definer and checks ownership itself, so a
        // customer can escalate their own conversation without being granted
        // insert rights on tickets they do not own.
        const { data, error } = await db.rpc("escalate_chat", {
          p_conversation: body.conversation_id,
          p_subject: trimmed(body.subject, 160),
          p_category: category,
        });
        if (error) return json({ error: error.message }, 403);
        return json({ ticket: data });
      }
    }
    return json({ error: `Unknown action ${body.action}` }, 400);
  } catch (e) {
    console.error(e);
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});

async function isSupportAgent(profileId: string): Promise<boolean> {
  const { data } = await admin
    .from("staff_members")
    .select("duty, active")
    .eq("id", profileId)
    .maybeSingle();
  return !!data?.active && ["support", "all"].includes(data.duty);
}
