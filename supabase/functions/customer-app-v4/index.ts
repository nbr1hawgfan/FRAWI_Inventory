/* CUSTOMER APP v4 - data for the question-first customer app (Franklin first).
   Sign-in, sign-out and user management stay on customer-app-v3; this uses the same sessions.
   POST JSON { action, token, ... }
     data   -> all pallets on hand + every saved in/out event for the signed-in customer
     usage  -> admin only: last 30 days of who used the app and what they asked
     user_delete  admin: { id }  removes a person and their PIN for good; what they did stays in the activity log
     note   { kind, what }  records a search, bay, day or download under the person's name
   verify_jwt = false: it does its own PIN-session check, like v2 and v3. */
import { createClient } from "npm:@supabase/supabase-js@2";

const ALLOWED = ["https://nbr1hawgfan.github.io", "https://franklin.logisticswarehouse.net"];
const KINDS: Record<string, string> = { ask: "Asked about ", bay: "Opened bay ", day: "Looked at shipments for ", file: "Downloaded ", label: "Printed ", miss: "Asked, not understood: " };
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

function reply(body: unknown, status: number, origin: string | null) {
  return new Response(JSON.stringify(body), { status, headers: {
    "Access-Control-Allow-Origin": origin && ALLOWED.includes(origin) ? origin : ALLOWED[0],
    "Access-Control-Allow-Methods": "POST, OPTIONS", "Access-Control-Allow-Headers": "content-type", "Vary": "Origin",
    "Content-Type": "application/json", "Cache-Control": "no-store" } });
}
async function sha256Hex(t: string) {
  const b = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(t));
  return Array.from(new Uint8Array(b)).map((x) => x.toString(16).padStart(2, "0")).join("");
}
async function session(token: string) {
  if (!/^[0-9a-f]{64}$/.test(token)) return null;
  const { data } = await db.from("cust_app_sessions")
    .select("expires_at, customer_code, user_id, cust_app_users!inner(name, role, active, customer_code)")
    .eq("token_hash", await sha256Hex(token)).maybeSingle();
  // deno-lint-ignore no-explicit-any
  const u = (data as any)?.cust_app_users;
  if (!data || !u?.active || u.customer_code !== data.customer_code || new Date(data.expires_at) < new Date()) return null;
  return { userId: data.user_id as number, name: u.name as string, role: u.role as string, customer: data.customer_code as string };
}

Deno.serve(async (req) => {
  const origin = req.headers.get("Origin");
  if (req.method === "OPTIONS") return reply("ok", 200, origin);
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405, origin);
  try {
    const body = await req.json().catch(() => ({}));
    const s = await session(String(body.token ?? ""));
    if (!s) return reply({ error: "SESSION_EXPIRED" }, 401, origin);
    if (body.action === "data") {
      const { data, error } = await db.rpc("cust4_app_data", { p_customer: s.customer });
      if (error) throw error;
      return reply({ ...data, me: { name: s.name, role: s.role } }, 200, origin);
    }
    if (body.action === "usage") {
      if (s.role !== "admin") return reply({ error: "Only an admin can see this." }, 403, origin);
      const { data, error } = await db.rpc("cust4_usage", { p_customer: s.customer });
      if (error) throw error;
      return reply(data, 200, origin);
    }
    if (body.action === "user_delete") {
      if (s.role !== "admin") return reply({ error: "Only an admin can delete people." }, 403, origin);
      const uid = Number(body.id);
      if (!Number.isSafeInteger(uid) || uid <= 0) return reply({ error: "That person was not found." }, 400, origin);
      if (uid === s.userId) return reply({ error: "You can't delete yourself. Ask another admin." }, 400, origin);
      const { data, error } = await db.from("cust_app_users").delete()      // their sessions go with them (cascade)
        .eq("id", uid).eq("customer_code", s.customer).select("name");
      if (error) throw error;
      if (!data?.length) return reply({ error: "That person was not found." }, 404, origin);
      await db.from("cust_app_access_log").insert({ customer_code: s.customer, user_name: s.name, action: `Deleted user ${data[0].name}` });
      return reply({ ok: true }, 200, origin);
    }
    if (body.action === "note") {
      const k = KINDS[String(body.kind)];
      const what = String(body.what ?? "").replace(/\s+/g, " ").trim().slice(0, 160);
      if (!k || !what) return reply({ error: "Nothing to record." }, 400, origin);
      const { error } = await db.from("cust_app_access_log").insert({ customer_code: s.customer, user_name: s.name, action: k + what });
      if (error) throw error;
      return reply({ ok: true }, 200, origin);
    }
    return reply({ error: "Unknown action" }, 400, origin);
  } catch (e) {
    console.error(e);
    return reply({ error: "Something went wrong. Please try again." }, 500, origin);
  }
});
