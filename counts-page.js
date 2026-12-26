/* Franklin look for the counts and labels page: shared menu + label printing. Counts themselves are in counts.js. */
(function () {
  "use strict";
  const A = window.App, $ = A.$;
  let s = {}; try { s = JSON.parse(localStorage.getItem("custapp_" + A.cfg.customer) || "{}") || {}; } catch { /* ignore */ }
  const T = { ask: "Do we have it?", items: "Here is what we have", shipped: "What shipped", vol: "Shipping volumes", map: "Bay map", usage: "People and activity" };
  $("nav").innerHTML = Object.keys(T).filter((k) => k !== "usage" || s.admin).map((k) => `<a href="./#${k}">${T[k]}</a>`).join("") +
    '<a href="counts.html" aria-current="page">Counts and labels</a><div class="pad"></div>';
  $("lbItems").onclick = () => {
    const q = $("lbItem").value.trim().toUpperCase(), all = (A.S.dash && A.S.dash.items) || [];
    const rows = all.filter((i) => !q || (i.item_number + " " + (i.description || "")).toUpperCase().includes(q));
    if (!rows.length) return A.toast("No part numbers on hand match that.");
    window.Sheets.items(rows, q ? `"${q}"` : undefined);
  };
  $("lbPals").onclick = () => {
    const q = $("lbPal").value.trim();
    if (!q) return A.toast("Enter customer IDs, a part number or a bay first.");
    window.Sheets.pallets(q);
  };
  [["lbItem", "lbItems"], ["lbPal", "lbPals"]].forEach(([i, b]) => $(i).addEventListener("keydown", (e) => { if (e.key === "Enter") $(b).click(); }));
})();
