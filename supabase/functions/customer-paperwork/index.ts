/* CUSTOMER PAPERWORK - load paperwork for the Franklin app. Same PIN sessions as customer-app-v3 and v4; the session decides the customer.
   POST JSON { action, token, ... }
     list                         what this person may see; LWH and admin also get the scans that need a look
     open    { id, download }     10-minute link to one file
     set     LWH: { id, ref } puts a scan on a load, or { id, hide: true }
     enable  admin: { on }        show or hide paperwork for customer logins
   verify_jwt = false: it does its own PIN-session check. */
import { createClient } from "npm:@supabase/supabase-js@2";

const ALLOWED = ["https://nbr1hawgfan.github.io", "https://franklin.logisticswarehouse.net"];
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
class UserError extends Error { constructor(m: string, public status = 400) { super(m); } }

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
  const { data } = await db.from("cust_app_sessions").select("expires_at, customer_code, cust_app_users!inner(name, role, active, customer_code)")
    .eq("token_hash", await sha256Hex(token)).maybeSingle();
  // deno-lint-ignore no-explicit-any
  const u = (data as any)?.cust_app_users;
  if (!data || !u?.active || u.customer_code !== data.customer_code || new Date(data.expires_at) < new Date()) return null;
  return { name: u.name as string, admin: u.role === "admin", staff: u.role === "admin" || u.role === "lwh", customer: data.customer_code as string };
}
// deno-lint-ignore no-explicit-any
async function rpc(fn: string, args: Record<string, unknown>): Promise<any> {
  const { data, error } = await db.rpc(fn, args);
  if (error) { if (error.code === "P0001") throw new UserError(error.message); throw error; }
  return data;
}

Deno.serve(async (req) => {
  const origin = req.headers.get("Origin");
  if (req.method === "OPTIONS") return reply("ok", 200, origin);
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405, origin);
  try {
    const b = await req.json().catch(() => ({}));
    const s = await session(String(b.token ?? ""));
    if (!s) return reply({ error: "SESSION_EXPIRED" }, 401, origin);
    const C = s.customer, log = (action: string) => db.from("cust_app_access_log").insert({ customer_code: C, user_name: s.name, action: action.slice(0, 200) });
    if (b.action === "list") return reply(await rpc("cust_paper_list", { p_customer: C, p_staff: s.staff }), 200, origin);
    const id = String(b.id ?? "");
    if (b.action === "enable") {
      if (!s.admin) throw new UserError("Only an admin can change this.", 403);
      const { data, error } = await db.from("cust_paper_settings").update({ enabled: b.on === true }).eq("customer", C).select("enabled").maybeSingle();
      if (error) throw error;
      if (!data) throw new UserError("Paperwork is not set up for this app.", 404);
      await log(b.on === true ? "Turned on paperwork for customer logins" : "Turned off paperwork for customer logins");
      return reply({ ok: true, enabled: data.enabled }, 200, origin);
    }
    if (!/^[0-9a-f-]{36}$/.test(id)) throw new UserError("That paperwork was not found.", 404);
    if (b.action === "open") {
      const { data: cfg } = await db.from("cust_paper_settings").select("enabled").eq("customer", C).maybeSingle();
      const { data: f, error: e } = await db.rpc("cust_paper_rows", { p_customer: C }).eq("id", id).maybeSingle();
      if (e) throw e;
      // deno-lint-ignore no-explicit-any
      const p = f as any;
      if (!p || (!s.staff && (!cfg?.enabled || p.show !== "ok"))) throw new UserError("That paperwork was not found.", 404);
      const what = p.ref || `trailer ${p.trailer} ${p.ship_date}`;
      const { data, error } = await db.storage.from("cust-bols").createSignedUrl(p.path, 600, b.download === true ? { download: `Franklin ${what}.pdf` } : undefined);
      if (error) throw error;
      await log(`Opened paperwork for ${p.show === "review" ? p.file_name : what}`);
      return reply({ url: data.signedUrl }, 200, origin);
    }
    if (b.action === "set") {
      if (!s.staff) throw new UserError("Only LWH can change paperwork.", 403);
      const ref = String(b.ref ?? "").trim().slice(0, 40);
      if (b.hide !== true && !/\d{5}/.test(ref)) throw new UserError("Enter the load number, like FS1209863.");
      const r = await rpc("cust_paper_set", { p_customer: C, p_id: id, p_ref: ref, p_hide: b.hide === true, p_user: s.name });
      await log(r.ref ? `Put scan ${r.name} on ${r.ref}` : `Hid scan ${r.name}`);
      return reply(r, 200, origin);
    }
    throw new UserError("Unknown action");
  } catch (e) {
    if (e instanceof UserError) return reply({ error: e.message }, e.status, origin);
    console.error(e);
    return reply({ error: "Something went wrong. Please try again." }, 500, origin);
  }
});
