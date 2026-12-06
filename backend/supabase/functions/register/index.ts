// POST /functions/v1/register { email, password, full_name, role }
//
// Creates an account server-side and marks the address confirmed, so signing
// up does not depend on an email being delivered.
//
// Why this exists: Supabase sends a confirmation email during signup and rolls
// the whole account back if the mail server refuses. With no working SMTP that
// makes signup impossible, no matter what the app does. Creating the user with
// the service role skips that path entirely.
//
// The trade-off, stated plainly: addresses created this way are unverified.
// Nobody has proved they own the inbox. That is acceptable while Agora is
// taking its first testers and no money moves; it should not survive the day
// payments switch on. Turn it off by deleting this function once email works.

import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, apikey, content-type",
  "access-control-allow-methods": "POST, OPTIONS",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "content-type": "application/json" },
  });

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const { email, password, full_name, role } = await req.json();

    const address = String(email ?? "").trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(address)) {
      return json({ error: "That does not look like an email address." }, 422);
    }
    if (String(password ?? "").length < 6) {
      return json({ error: "Use at least six characters." }, 422);
    }
    const name = String(full_name ?? "").trim();
    if (!name) return json({ error: "Tell us what to call you." }, 422);

    // Only these two. A role arriving from a client never makes anyone staff.
    const kind = role === "seller" ? "seller" : "buyer";

    const { error } = await admin.auth.admin.createUser({
      email: address,
      password: String(password),
      email_confirm: true,
      user_metadata: { full_name: name, role: kind },
    });

    if (error) {
      const m = (error.message ?? "").toLowerCase();
      if (m.includes("already") || m.includes("registered") || m.includes("exists")) {
        return json({ error: "That email already has an account. Log in instead." }, 409);
      }
      return json({ error: error.message }, 400);
    }

    // No session is returned on purpose. The app signs in with the password it
    // already has, so a token never travels back through this response.
    return json({ ok: true });
  } catch (e) {
    console.error(e);
    return json({ error: "Could not create the account. Try again." }, 500);
  }
});
