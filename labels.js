/* 4x6 labels (Code 128), one per page, for pallets, part numbers and bays. Used by index.html and counts.html.
   pallets rows: { tag, id, item, desc, qty, bay, rec, ref, rc, wh }   parts: { item, desc, n, qty, bays }   bays: { bay, n, wh } */
(function () {
  "use strict";
  const C = window.APP_CONFIG, L = C.label || {}, MANY = 150;
  const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => "&#" + c.charCodeAt(0) + ";");
  const num = (n) => Number(n || 0).toLocaleString("en-US");
  const day = (s) => { const m = /^(\d{4})-(\d\d)-(\d\d)/.exec(s || ""); return m ? `${m[2]}/${m[3]}/${m[1]}` : ""; };
  const same = (a, b) => String(a || "").replace(/\s+/g, " ").trim().toUpperCase() === String(b || "").replace(/\s+/g, " ").trim().toUpperCase();
  const bc = (v, cls) => (v ? `<svg class="${cls || ""}" data-bc="${esc(v)}"></svg>` : "");
  const head = () => `<div class="t46-head"><div class="t46-co">${esc(L.from || "Logistics Warehouse, Inc.")}<small>${esc(L.account || "")}</small></div><div class="t46-cust">${esc(L.customer || C.fileBase)}</div></div>`;
  const foot = (wh) => `<div class="t46-foot"><span>${esc(wh || "")}</span><span>Printed ${esc(new Date().toLocaleDateString("en-US"))}</span></div>`;
  const grid = (a) => `<dl class="t46-grid">${a.filter((x) => x[1] !== "" && x[1] != null).map(([k, v]) => `<dt>${k}</dt><dd>${esc(v)}</dd>`).join("")}</dl>`;
  const fit = (s, max, w = 430) => Math.min(max, Math.floor(w / Math.max(1, String(s).length)));

  const pallet = (r) => {
    const big = r.tag || r.id;
    return `<div class="t46">${head()}<div class="t46-lab">${r.tag ? "CUSTOMER ID" : "LWH ID"}</div>${bc(big, "t46-big")}<div class="t46-bigtxt" style="font-size:${fit(big, 24)}pt">${esc(big)}</div>
      ${r.tag ? "" : '<div class="t46-note">No customer ID on file: the large barcode is the LWH ID</div>'}
      <div class="t46-row"><div class="t46-small">${r.tag ? `${bc(r.id)}<div>LWH ID ${esc(r.id)}</div>` : ""}</div><div class="t46-bay">Bay<b>${esc(r.bay)}</b></div></div>
      <div class="t46-part"><div class="t46-lab">PART NUMBER</div>${bc(r.item)}<div>${esc(r.item)}</div></div>
      <div class="t46-qty"><div>Qty<b>${num(r.qty)}</b></div>${bc(String(Number(r.qty) || 0))}</div>
      ${grid([["Description", same(r.desc, r.item) ? "" : r.desc], ["Date received", day(r.rec)], ["Bill-to ref", r.ref], ["Inv receipt", r.rc]])}${foot(r.wh)}</div>`;
  };
  const part = (r) => `<div class="t46">${head()}<div class="t46-lab">PART NUMBER</div><div class="t46-name" style="font-size:${fit(r.item, 40, 365)}pt;white-space:pre">${esc(r.item)}</div>${bc(r.item, "t46-mid")}
      <div style="height:.2in"></div>${grid([["Description", same(r.desc, r.item) ? "" : r.desc], ["Pallets", num(r.n)], ["Qty", num(r.qty)], ["Bays", num(r.bays)]])}${foot()}</div>`;
  const bay = (r) => `<div class="t46">${head()}<div class="t46-lab">BAY</div><div class="t46-name" style="font-size:${fit(r.bay, 110, 365)}pt">${esc(r.bay)}</div>${bc(r.bay, "t46-mid")}<div style="height:.6in"></div>${foot(r.wh)}</div>`;

  function note(what) {
    let t = null; try { t = JSON.parse(localStorage.getItem("custapp_" + C.customer) || "null"); } catch { /* ignore */ }
    if (t && t.token) fetch(C.apiData, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ token: t.token, action: "note", kind: "label", what }) }).catch(() => {});
  }
  function print(rows, make, one) {
    if (!rows.length) { alert("There is nothing to print."); return; }
    if (!window.JsBarcode) { alert("The barcode tool didn't load. Refresh the page and try again."); return; }
    if (rows.length > MANY && !confirm(`This prints ${num(rows.length)} labels, one 4x6 each. Continue?`)) return;
    let host = document.getElementById("tagPrint");
    if (!host) { host = document.createElement("div"); host.id = "tagPrint"; document.body.appendChild(host); }
    host.innerHTML = rows.map(make).join("");
    host.querySelectorAll("svg[data-bc]").forEach((s) => {
      try {
        window.JsBarcode(s, s.getAttribute("data-bc"), { format: "CODE128", displayValue: false, margin: 0, width: 2, height: 100 });
        s.setAttribute("viewBox", `0 0 ${parseFloat(s.getAttribute("width"))} 100`); s.setAttribute("preserveAspectRatio", "none");
        s.removeAttribute("width"); s.removeAttribute("height"); s.style.transform = "none";
      } catch { s.outerHTML = "<p>Can't make a barcode for this value</p>"; }
    });
    const page = document.createElement("style"), old = document.title;
    page.textContent = "@page{size:4in 6in;margin:0}"; document.head.appendChild(page);
    document.body.classList.add("printing-tags"); document.title = `${C.fileBase} 4x6 labels`;
    const done = () => { document.body.classList.remove("printing-tags"); page.remove(); host.innerHTML = ""; document.title = old; window.removeEventListener("afterprint", done); };
    window.addEventListener("afterprint", done);
    note(`${num(rows.length)} 4x6 ${one} label${rows.length === 1 ? "" : "s"}`);
    setTimeout(() => window.print(), 80);
  }
  window.Labels = { pallets: (r) => print(r, pallet, "pallet"), parts: (r) => print(r, part, "part number"), bays: (r) => print(r, bay, "bay") };
})();
