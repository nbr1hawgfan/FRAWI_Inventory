/* The only file that changes per customer.
   To make an app for another customer: copy this repo, change these values,
   and add the customer row in Supabase (see README). */
window.APP_CONFIG = {
  customer: "FRAWI",                        // WMS customer code (must exist in cust_app_customers)
  title: "Franklin Electric Inventory",              // header + browser tab
  shortTitle: "Franklin Inventory",         // home-screen icon label
  fileBase: "Franklin",                     // Excel file names start with this
  apiAuth: "https://tjivcqxnkftujceumdtx.supabase.co/functions/v1/customer-app-v3",   // sign-in, sign-out, people and PINs
  apiData: "https://tjivcqxnkftujceumdtx.supabase.co/functions/v1/customer-app-v4",   // inventory, history, usage
  apiPaper: "https://tjivcqxnkftujceumdtx.supabase.co/functions/v1/customer-paperwork", // scanned BOLs and vendor paperwork
  api: "https://tjivcqxnkftujceumdtx.supabase.co/functions/v1/customer-app",          // counts.html only
  label: { from: "Logistics Warehouse, Inc.", account: "1019 Logistics account", customer: "FRANKLIN ELECTRIC" },   // 4x6 labels
  classic: true,                            // show the "Counts and labels" link
  weather: { lat: 35.3859, lon: -94.3985, place: "Fort Smith" }   // header time, temperature and forecast
};
