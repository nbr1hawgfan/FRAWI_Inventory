/* Franklin look for the counts and labels page: shared menu + label printing. Counts themselves are in counts.js. */
(function () {
  "use strict";
  const A = window.App, $ = A.$;
  let s = {}; try { s = JSON.parse(localStorage.getItem("custapp_" + A.cfg.customer) || "{}") || {}; } catch { /* ignore */ }
  const T = { ask: "Do we have it?", items: "Here is what we have", shipped: "What shipped", vol: "Shipping volumes", map: "Bay map", usage: "People and activity" };
  $("nav").innerHTML = Object.keys(T).filter((k) => k !== "usage" || s.admin).map((k) => `<a href="./#${k}">${T[k]}</a>`).join("") +
    '<a href="counts.html" aria-current="page">Counts and labels</a><div class="pad"></div>';
  const dash = () => A.S.dash || { items: [], bays: [] };
  function parts() {
    const q = $("lbItem").value.trim().toUpperCase();
    const rows = dash().items.filter((i) => !q || (i.item_number + " " + (i.description || "")).toUpperCase().includes(q));
    if (!rows.length) A.toast("No part numbers on hand match that.");
    return { q, rows };
  }
  $("lbItems").onclick = () => { const { rows } = parts(); if (rows.length) window.Labels.parts(rows.map((i) => ({ item: i.item_number, desc: i.description, n: i.pallets, qty: i.qty, bays: i.bays }))); };
  $("lbItemsL").onclick = () => { const { q, rows } = parts(); if (rows.length) window.Sheets.items(rows, q ? `"${q}"` : undefined); };
  const palQ = () => { const q = $("lbPal").value.trim(); if (!q) A.toast("Enter customer IDs, a part number or a bay first."); return q; };
  $("lbPals").onclick = async () => {
    const q = palQ(); if (!q) return;
    A.busy(true, "Getting the pallets");
    let r; try { r = await A.api("export", { query: q, location: "ALL", purpose: "count" }); } catch (e) { A.busy(false); A.fail(e); return; }
    A.busy(false);
    if (!r.rows.length) return A.toast("No pallets on hand match that.");
    window.Labels.pallets(r.rows.map((p) => ({ tag: p.customer_id, id: p.lwh_id, item: p.item_number, desc: p.item_description, qty: p.qty, bay: p.bay, rec: p.date_received, ref: p.bill_to_ref, rc: p.inv_receipt, wh: p.location_code || p.location })));
  };
  $("lbPalsL").onclick = () => { const q = palQ(); if (q) window.Sheets.pallets(q); };
  $("lbBays").onclick = () => {
    const pats = $("lbBay").value.toUpperCase().split(/[\s,;]+/).filter(Boolean);
    const hit = (b) => !pats.length || pats.some((p) => (p.includes("*") ? b.startsWith(p.split("*")[0]) : b === p));
    const rows = dash().bays.filter((b) => b.bay !== "Not Assigned" && hit(b.bay.toUpperCase())).sort((a, b) => a.bay.localeCompare(b.bay, "en", { numeric: true }));
    if (!rows.length) return A.toast("No bays in use match that.");
    window.Labels.bays(rows.map((b) => ({ bay: b.bay, n: b.pallets, wh: b.location_code })));
  };
  [["lbItem", "lbItems"], ["lbPal", "lbPals"], ["lbBay", "lbBays"]].forEach(([i, b]) => $(i).addEventListener("keydown", (e) => { if (e.key === "Enter") $(b).click(); }));
})();
