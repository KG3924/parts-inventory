# Parts Inventory – Remote Web App (Supabase)

**Live app:** [https://inventory.inmarsystems.com/](https://inventory.inmarsystems.com/)

### Run locally

```bash
npm install
npm run dev
```

Open http://localhost:5173/ (the dev server uses the same relative `./` base as the live site). `npm run build` writes `dist/`. GitHub Pages deploys that build, not the raw repo. After this is on `main`, the repo setting **Settings → Pages → Source** must be **GitHub Actions**, not “Deploy from a branch.” Count is shelved. http://localhost:5173/count.html only redirects to the shop home (`?view=dashboard`). It cannot read or write stock.

Phone-friendly inventory tracker for **In-Mar Systems** with live remote access, barcode scanning, labels, quotes, and basic reports.

**Labels use QR codes** that deep-link into the app (`?p=` + the stable label ID). The printed part number is human-readable text; the QR stays valid when the name or part # changes. `?part=` and `?pn=` are still accepted. The key is read after sign-in. Then `p`, `part`, and `pn` are removed and the address is cleaned to `?view=scan`.

---

## Features (live)

| Area | What it does |
|------|----------------|
| **Front row** | **Home · Scan · Inventory · Labels**. The second row is **Quote · Customers · PO**. Tabs, Quote, Scan start, Commit, Save, and Approve are large thumb targets. The header **‹ Back** is hidden on the first screen. After that it steps back through the screens you opened. |
| **Home** | Stats row: Parts, Units, Low, Open Orders. Until the parts list loads, these tiles and the value cards (cost, sell, margin, Needs Delivery Date) show —. They then fill from that list and do not wait for settings. A parts tile opens that list on Inventory. Units is a count only. **Find Quotes**, **Find Invoices**, and **Find POs** are tiles side by side under that row and above the value cards. Each opens its own area, fresh every time. Find is not a tab and not under More. **More** is a link here, not a front-row tab. Add to Home Screen uses the manifest named In-Mar Systems Parts (short name Parts) and the Systems icons. |
| **Inventory** | Parts list, search, source + category chips, **No shelf** tick box beside **Show inactive** (shows only parts whose shelf is blank; combines with the other filters and shows how many matching parts have no shelf), Website chips (All / On website / Not on website), **+/−** on new qty, **Adjust**, Quote / Edit. Ticked parts show **On website** in words. A part with a photo shows **Photo on website** or **Photo not on website**. **Select parts** can turn Show on website or Show photo on website on or off for the filtered ticks. Delete part is at the bottom of Edit. **+ Add part** is at the top. On a phone each part is a card with the buttons on their own row. No sideways scrolling. |
| **Scan** | Camera or type part # → review → pick **New or Used** → **Commit** stock in/out/set; **Quote** and **Edit part**. A second tap on **Commit change** does nothing until that one stock change finishes. **Back** to Scan redraws the found card from the current parts list. Remove of more than is on hand is refused and points at Set. Add 0 and Remove 0 are refused. Set 0 still works. |
| **Add / Edit** | Opened from Inventory. Delete part is at the bottom, only while editing an existing part, and it asks before deleting. Name, part #, qty new + used (whole numbers, 0 or more), reorder (default 0), buy/sell (not negative, rounded to cents), source/category/location dropdowns, notes, open order. Website prep: **Show on website** (off until ticked), **Show photo on website** (off until ticked, and greyed out until a photo exists), web description, Fits, lead time, and a photo after the part is saved. **Take photo** or **Choose from library**, then a thumbnail with **Replace** and **Remove**. Photos stay private to signed-in staff. A part # with spaces asks before it is saved without spaces. If the qty changed, Save reads the live row first and refuses when the shelf moved: `Stock changed since you opened this part. Reopen it.` A successful Save replaces the Add step in Back's history with Inventory. |
| **Quote** | On the second row, with Customers and PO. Cart + saved quotes in `src/quote.js`: | customer vs project, **Cash sale**, RFQ, FOB, terms, lead time, validity (30 days for In-Mar Systems, 90 for In-Mar Solutions, 90 until a company is picked), prepared-by = signed-in person. Valid Until can't be before Date. Save, print, packing list, and draft invoice do not change stock. **Invoice…** saves the cart first if it is not a saved quote yet. **Approve** on a draft invoice is the sale and needs a customer on that invoice. A short line shows `wants N / shelf M` and does not block. **Save & print** reuses the newest open draft. A draft print shows DRAFT. Approve failures stay at the top of the screen. **Cancel quote** does not restock and keeps the number. A new quote picks In-Mar Solutions or In-Mar Systems; the number is given on the first save. |
| **Reports** | Inside **More**. Pick a report from the dropdown, set its options, then Generate. Opening Reports shows no rows. The chosen report stays in the address (`?view=reports&report=…`). Valuation (new qty only); **total inventory valuation** (one line per part, column picker, print); adjustment log; **price history**; **LIFO/FIFO ending inventory**; needs-attention |
| **Labels** | **QR deep-link** labels (stable ID in URL) → phone Camera opens app to that part; Brother DK-1201 or letter paper (8/sheet) |
| **More** | Link on Home. Export/Import JSON; sell factors; **GBP/EUR/NOK exchange rates** (fetch or type); FIFO/LIFO; setup SQL; Passwords; Reports; clear all. The bottom line is the running build: short commit SHA and the Pages build time in US Central. After a merge, wait until that SHA matches the merged commit. If a newer build is already on Pages, More shows **Newer version ready. Reload.** |
| **Shelves** | Home → Shelves. Open a shelf to edit parts in place. The list stays in a set order: **Part #** by default (2 before 10), or **Name**. That choice stays on that phone or computer. Parts with no **Bin / Box** come first in that order, then boxes A–Z ignoring case ([Bin / Box](#bin--box)). **Find on this shelf** narrows the list as you type. Saving a part does not move it. Each card shows **Updated today** or **Not updated today**, plus **Saved today 7:42 AM** (or **Saved Dec 19, 3:10 PM**) in US Central, and who saved it when that stamp exists. **Not updated today** filters the shelf and works with Find. After a successful save the card is clean: no Unsaved tag, and leaving does not ask to discard work. **Print count sheet** opens a letter sheet for that Area and Shelf: active parts only, first the parts with no Bin / Box grouped by category A–Z (**No category** last), then each box A–Z ignoring case; inside each group the chosen **Part #** or **Name** sort applies, app New and Used qtys, and blank boxes for Counted New, Counted Used, and Notes. Count on paper, then update the numbers on this shelf page. |
| **Physical count** | Shelved. [`count.html`](count.html) only redirects to the shop home (`?view=dashboard`). It cannot read or write stock. [`COUNT.md`](COUNT.md) keeps the old how-to as history. |

Inventory, Labels, Price history, Scan, the quote builder's **Add a part**, and the PO **Add a part** share the punctuation-blind part match, so dashes, spaces, and capitals in a part number do not matter. The count tool is shelved and does not search. On Edit, **Find quotes with this part** and **Find invoices with this part** open that Find screen with the part number filled in and the search already run. That match needs no SQL.

A second tap on **Save quote** or **Save as new quote** while a save is running does nothing, so one save takes one number. Buttons pass a typed part number from the button's own data. They do not put it inside the click code. A failed parts list says `Couldn't load — try again.` The connection line says `Couldn't load — try again`. The list does not stay on `Loading…`. Saved Quotes says `Couldn't load — try again` and shows **Retry**.

**Sign-in:** Glynn Grantham, Kyle Grantham, Toby Whitfield, Grant Adams, and Ricky Whitfield each have their own login. Unlock once on that phone for a 12-hour shift. The phone’s saved password (Face ID, Touch ID, or fingerprint) fills the next unlock. The unlock screen asks you to select your name. There is no header name dropdown. Prepared By and the adjustment log use only the signed-in person. **Sign out** is in the header. **More → Passwords** sets a new password for any of the five. They save it again on their phone.

The public anon key is in `public-config.js`. Never commit a service-role key.

### Database lock

`schema/auth_lock_after_merge.sql` is **already applied** on the live database. Unsigned requests cannot read or change stock. Do not recreate open “anyone can edit” policies. More → Copy SQL only adds columns and tables, and grants them to signed-in users.

**Theme:** Light (white background)

---

## Required files on GitHub Pages

| File | Purpose |
|------|---------|
| `index.html` | The app (Vite entry; built into `dist/`) |
| `public/public-config.js` | Public Supabase URL + anon key (copied into `dist/`) |
| `public/shop-auth.js` | Sign-in wall (copied into `dist/`) |
| `public/inmar-logo.jpg` | Older shop logo. Document prints no longer use it |
| `public/In-Mar-Solutions-logo-v4.png` | In-Mar Solutions logo (company L) |
| `public/In-Mar-Systems-logo-v4.png` | In-Mar Systems logo (company S) |
| `public/count.html` | Shelved. Redirects to the shop home (`?view=dashboard`). It cannot read or write stock |
| `public/manifest.webmanifest` | Home Screen manifest. Name is In-Mar Systems Parts. Short name is Parts |
| `public/icon-180.png`, `public/icon-192.png`, `public/icon-512.png` | Home Screen icons (the Systems mark). `icon-180.png` is also the Apple touch icon |

**Archive** (`archive.html`) is not linked from the app. It is a read-only search of the old Logs site's quotes and invoices. After Pages is green and every phone has hard-refreshed, run `schema/archive_v1.sql` once in the Supabase SQL editor. The repo has no archive records.

---

## 1. Supabase setup

1. Create a project at [supabase.com](https://supabase.com).
2. In **SQL Editor**, run the setup SQL from the app (**More → Copy SQL**) or the files under `schema/` in the repo. That includes:
   - `inventory` extras (`category`, `barcode`)
   - `inventory_adjustments`
   - Phase 1 quotes: `customers`, `quotes`, `quote_lines`, `document_counters`
   - Phase 2: quote extras (project, RFQ, FOB, terms, lead time), `app_settings`, `app_lookups`, packing lists, invoices
   - Phase 3: `qty_used`, `inventory_price_history`, `inventory_cost_layers`
3. **Project Settings → API** → the public anon key belongs in `public-config.js` only. Never commit a service-role key.

Shop tables are signed-in only. The live database lock is already applied (`schema/auth_lock_after_merge.sql`). Do not paste old “allow all” policies back in.

Stock changes and document numbers already go through `schema/a1_stock_doc_referee.sql`. **Approve invoice** SQL started as `schema/a2_approve_invoice.sql`. Round 1 replaces both functions. See `schema/r1_round1_guards.sql` below. Check Supabase before running an older file again. The quote-screen work after Approve (Invoice… lock, short warning, draft reuse, Void quote, save-before-invoice, fail banner, empty cart) added no SQL.

**A2.4** is `schema/a2_4_void_quote_approve_lock.sql`. Run it once, only after this build is on live Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. It makes Approve refuse a void quote, and a missing quote row, before any debit. The draft stays a draft. Do not run it before the phones show this build. After Round 1, re-running this file or `schema/a2_approve_invoice.sql` puts the older Approve function back. Run `schema/r1_round1_guards.sql` again right after.

**A2.4b** is `schema/a2_4b_void_quote_final.sql`. Run it once, only after this build is on live Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Re-run that same file to pick up the line-delete rule. A void quote stays void. Changing that row, or inserting or updating its lines, raises `Q-… is void. Start a new quote to bring this deal back.` Deleting a line is refused while the void quote is still there. Deleting the void quote removes its lines with it. It does not void invoices and does not change Approve. A grey Save button alone is not the lock.

**A2.6** is `schema/a2_6_freeze_approved_invoice.sql`. Run it once, only after this build is on live Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Once an invoice is approved, any later update of that row, and any insert, update, or delete of its lines, raises `INV-… is approved. This invoice can't change.` The first Approve still stamps a draft. A second Approve does not debit again. Save & print still rewrites a draft. Deleting an approved invoice still says `Approved invoices stay on the books`. It does not change `shop_approve_invoice`, does not void drafts, and does not restock. A grey button alone is not the lock.

**Quote lines lock (run SQL only after this page is on the phones)** is `schema/ql1_lock_quote_lines.sql`. Run it once, only after this build is on live Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Safe to re-run. A quote with an approved invoice (`status` is approved, or `approved_at` is set) refuses a line insert, update, or delete: `Q-… has approved invoice I-…. Its lines can't change. Void the invoice first to change them.` A blank quote number says `This quote`. Voiding that invoice unlocks the lines. It does not change Approve, and it does not change the cutover reset. The merge does not run this SQL.

**Save quote in one step (run SQL only after this page is on the phones)** is `schema/sv1_save_quote.sql`. Run it once, only after this build is on live Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Safe to re-run. Save on an existing quote calls `shop_save_quote` once, so the lines and the header change together or not at all. Until this SQL is applied, that Save keeps today's order: replace the lines, then write the header. The first save still uses `shop_save_new_quote`. The merge does not run this SQL.

**Stock PO vendor part # (run SQL only after this page is on the phones)** is `schema/po7_stock_line_vendor.sql`. Run it once after this build is on live Pages and every phone has hard-refreshed. Safe to re-run. A stock PO line can then save a vendor part #. Until this SQL is applied, Save says `Saving a vendor part # on a stock PO line needs the PO stock vendor SQL step. Nothing was saved or printed.` Saved PO prices are not rewritten. The merge does not run this SQL.

**Part # unique index** needs two files, in this order: first the read-only `schema/pn1_part_number_duplicates_before_check.sql`, then `schema/pn1_part_number_unique.sql` only if that check returns no rows. The unique index treats `ZZ-10` and `zz-10` as the same number.

**Grants check** is the read-only `schema/sec2_anon_grants_check.sql`. Paste it into the Supabase SQL editor. It writes nothing.

**Saved purchase orders (run SQL only after this page is on the phones)** is `schema/po5_saved_pos.sql`. It is the only SQL step for this release. Run it once, only after this build is on live Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh once → SQL → smoke. Safe to re-run. A PO is saved before it prints. The first Save gives P-L00001 or P-S00001. Later Saves keep that number. Until this SQL is applied, Save PO and Print PO say `Saving POs needs the PO5 SQL step. Nothing was saved or printed.` The merge does not run this SQL. Find POs, Open/Closed, and links to one quote and one invoice need this file. The cutover reset script must never be run once a real PO has gone out. After this release that reset also clears saved POs and sets P-L and P-S back to 0. It is not part of the release.

**Round 1** is `schema/r1_round1_guards.sql`. Run it once, only after GitHub Pages is serving this build and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Safe to re-run. Do not run `VALIDATE CONSTRAINT` on the new checks. Commit no longer floors a short remove at zero. It refuses that remove and points at Set. Add 0 and Remove 0 are refused. Set 0 still works. Approve still uses its own short-shelf sentence. A blank customer on the invoice is refused before any debit. Approve still marks a Draft or Sent quote Accepted, and the screen says so when it was not already Accepted. $0.00 lines and $0.00 invoices still save and approve. Quote numbers are issued the same way as before. RLS, the freeze, and the void locks are unchanged. Re-running `schema/a1_stock_doc_referee.sql`, `schema/a2_approve_invoice.sql`, or `schema/a2_4_void_quote_approve_lock.sql` after this file puts the older functions back. Run `schema/r1_round1_guards.sql` again right after. A grey button alone is not the lock. The merge does not run this SQL.

**BUG-038** is schema/b038_part_delete_guard.sql. Run it once, only after GitHub Pages is serving this build and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Safe to re-run. A part on an open quote (not void, no approved invoice; a draft invoice counts through its quote) can't be deleted: "Not deleted. This part is on open quote Q-…. Remove it from that quote first." Clear all inventory is refused as a whole while any part is on an open quote, nothing is deleted, and the message lists every blocking quote ("Not deleted. N parts are on open quotes …"). It changes no rows and does not touch Approve, RLS, the freeze, or the void locks. The merge does not run this SQL.

**CRM follow-up report** is on Customers → **Follow-up report**. It needs `schema/crm1_followup.sql` on the database. Until that SQL is run, the screen says the SQL step hasn't been run.

**CRM follow-up report SQL (C1)** is `schema/crm1_followup.sql`. Run it once after QA passes and Kyle approves. Safe to re-run. It adds staff-only functions only: no new tables. After-check: `schema/crm1_followup_after_check.sql`. Rollback: `schema/crm1_followup_rollback.sql`. The merge does not run this SQL.

**CRM follow-up report speed-up (C1b)** is `schema/crm1b_followup_perf.sql`. Run it once after C1 and C3, only after QA passes and Kyle approves. Safe to re-run. It replaces `public.crm_followup_report` with a set-based body that returns the same rows, and it makes the C3 merge helpers follow `merged_into` for up to 20 hops, matching C1. After-check: `schema/crm1b_followup_perf_after_check.sql`. Rollback: `schema/crm1b_followup_perf_rollback.sql`. The merge does not run this SQL.

**Customer list** is schema/c1_customer_list.sql. Run it once, only after GitHub Pages is serving this build and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Safe to re-run. The database itself refuses duplicate names (lower, trim, collapse spaces). Type-ahead and Did you mean are shop_customer_suggest. Adding from the quote is shop_add_customer and tags the row New, not in QuickBooks yet. Merge is SQL-editor only (shop_merge_customers). The file also adds optional billing_address, contact_name, ship_to_address and tax_exempt_number columns (blank until filled in). **Customers** (next to Quote) searches the list and edits those fields; it added no SQL (CL1b). No real customer data in the repo. The merge does not run this SQL.

**Show on website** is `schema/web1_show_on_website.sql`. Run it once, only after GitHub Pages is serving this build and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Safe to re-run. It adds staff ticks that are off for every existing and new part, plus web description, Fits, lead time, a private photo bucket, and a separate Show photo on website tick. It does not grant anon, does not publish a catalogue, and does not change prices, labels, or inactive parts. Until that SQL is run, Inventory hides the Website controls and says the SQL step is needed. The merge does not run this SQL.

**Storefront pilot (database)** is `schema/web2_storefront_pilot.sql`. Run it once after this build is on Pages and every phone has hard-refreshed. Safe to re-run. It adds the catalog view, website quote-request tables, and two settings: website categories and the request inbox. It grants nothing to the public. Then run `schema/web2_anon_storefront_check.sql` (read-only). Do **not** run `schema/web2_DO_NOT_RUN_until_website_launch.sql` until the public website is ready. Home → **Web requests** lists incoming requests. Deploy the `submit-web-quote-request` Edge Function separately; the merge does not deploy it. After a request is saved, that function emails the request inbox (`web_quote_inbox`, set in the app under Home, then Web requests) through Resend. The email needs the `RESEND_API_KEY` Edge Function secret, and the inmarsystems.com domain must be verified in Resend, because it sends from `In-Mar Spare Parts <quotes@inmarsystems.com>` (override with the `WEB_QUOTE_FROM` secret). If the key or the inbox is missing, or Resend fails, the request is still saved and the customer still gets the normal success reply; the problem is only written to the function logs. Reply goes to the customer's email.

**CL2** copies a picked customer's contact, phone, email, billing address, ship-to, payment terms, tax-exempt number, and customer notes onto the quote. A blank field stays blank. Billing is never copied into ship-to. The invoice is filled from that quote snapshot, and each field stays editable before Approve. Opening or reprinting a quote or invoice does not read those fields back from the customer. **Save as this customer's ship-to** sits by the invoice ship-to box. It shows only when a listed customer is picked and ship-to has text, and it is unchecked until someone checks it. Cash sale, a blank customer, and a blank ship-to hide it. The box is saved on the invoice. Approve writes that ship-to over the customer's one saved ship-to only when the box was checked, the customer is a listed customer, and ship-to has text. A failed Approve does not write it. A second Approve does not write it again. When that write happens and the customer is In QuickBooks for the invoice's company, the Approve message adds `Ship-to updated. Update it in QuickBooks too.` A Systems invoice reads `qb_status_systems`. Any other company reads `qb_status`. Multiple ship-to addresses are later. `schema/cl2_customer_carry.sql` adds the snapshot columns and `invoices.save_ship_to`. It does not add columns on `customers`. Run it once after this build is on live Pages and every phone has hard-refreshed. Safe to re-run. The merge does not run this SQL.

---

### Staff-only access (sec2, sec3 and sec4)

**sec2** is `schema/sec2_staff_gate.sql` (#102). **sec3** is `schema/sec3_staff_rpcs_storage.sql` (#104). **sec4** is `schema/sec4_revoke_service_role_rpcs.sql`. Run each only after its build is on GitHub Pages and every phone has hard-refreshed. Order: merge → Pages → hard-refresh → SQL → smoke. Run sec2 first, then sec3, then sec4. Nothing runs on live until QA passes it and Kyle approves that exact step.

1. **Before running sec2**, run this read-only query in the Supabase SQL editor. The first number is all login accounts; the second is accounts with no staff profile.

```sql
select count(*), count(*) filter (where not exists (select 1 from public.profiles p where p.id = u.id)) from auth.users u;
```

   **Stop if the second number is above 0.** Add a `public.profiles` row for each staff account that lacks one, or remove each account that should not have access (Authentication → Users). Then run the query again.
2. Run `schema/sec2_staff_gate.sql`, then the read-only `schema/sec2_staff_gate_after_check.sql`. The migration repeats the check above before changing anything and stops if any account has no profile.
3. Run `schema/sec3_staff_rpcs_storage.sql`, then the read-only `schema/sec3_staff_rpcs_storage_after_check.sql`. Expect **8|8|0|4|4|0|t|t** at this point. Supabase grants `service_role` EXECUTE on new public functions by default, and sec3 adds staff checks without removing that grant. The third value, `sec3_functions_auth_only`, becomes 8 only after sec4.
4. Run `schema/sec4_revoke_service_role_rpcs.sql`. It revokes `service_role` EXECUTE on the 8 shop RPCs and changes nothing else. Run the same read-only `schema/sec3_staff_rpcs_storage_after_check.sql` again. Expect **8|8|8|4|4|0|t|t**.

**Rollback order (required):** first roll back **sec4** with `schema/sec4_revoke_service_role_rpcs_rollback.sql`, then roll back **sec3 (#104)** with `schema/sec3_staff_rpcs_storage_rollback.sql`, then roll back **sec2 (#102)** with `schema/sec2_staff_gate_rollback.sql`. sec3 uses `public.is_staff()`, which the sec2 rollback removes.

**Local tests:** `bash schema/tests/sec4_run_local.sh` builds throwaway local Postgres databases and runs the sec3 and sec4 tests. For manual runs, load `schema/tests/sec_bootstrap.sql` first. It and `schema/tests/crm1_bootstrap.sql` mirror Supabase's default function grants in `public` to `anon`, `authenticated` and `service_role`. The sec3 and sec4 tests stop if the default `service_role` grants are missing.

**Other after-checks under Supabase's default function grants** (compared locally on PG17; no live SQL):

- `schema/sec2_staff_gate_after_check.sql`: unchanged, `is_staff_grants_ok = true`. sec2 explicitly revokes `service_role` from `public.is_staff()`.
- CRM C1, C1b and C3 after-checks: unchanged. Those migrations explicitly revoke `service_role`.
- Vessels after-checks in V1 through V10e that include one, and the V10, V10b and V10c rollback checks: unchanged. The public vessel functions checked for `service_role` explicitly revoke it; the other vessel functions are in the separate `vessels` schema.
- `schema/web3_storefront_hardening_after_check.sql`: `shop_make_quote_from_web_request` shows `service_exec = true` before sec4, instead of `false` in the old local setup. sec4 changes it to `false`. The three `web_quote_*` functions intentionally keep `service_role` EXECUTE.
- `schema/sec2_anon_grants_check.sql`: `inventory_guard_qty()` shows `staff_execute = true` instead of `false`, because the full default also grants `authenticated`. sec4 does not change this. This check does not report `service_role`.

### Grant hygiene (sec5)

**Rule for every new migration:** before granting anything back, revoke from `public`, `anon`, `authenticated` and `service_role` on each table, sequence and function it creates or replaces. Supabase's default privileges in `public` give `anon`, `authenticated` and `service_role` ALL on new tables and sequences and EXECUTE on new functions, so a revoke that names only `public` and `anon` leaves the other roles in place. Grant back only the roles that should have access.

**sec5** is `schema/sec5_grant_hygiene.sql`. It closes leftovers from those defaults. It is safe to run more than once and skips any object or role that does not exist. It does not change default privileges, and it does not touch the 8 shop RPCs that sec4 owns. Run it only after QA passes it and Kyle approves that exact step.

- Revokes ALL on `public.invoice_stock_takes_id_seq` from `anon` and `authenticated`. Inserts into `public.invoice_stock_takes` happen only inside SECURITY DEFINER functions owned by `postgres`, and `authenticated` has no privilege on that table, so no signed-in insert needs the sequence.
- Revokes TRUNCATE from `authenticated` on the 9 tables that have it: `app_lookups`, `app_settings`, `inventory`, `inventory_adjustments`, `inventory_cost_layers`, `inventory_price_history`, `profiles`, `web_quote_requests`, `web_quote_request_lines`.
- `service_role` keeps its table privileges, including TRUNCATE. It bypasses RLS by design, and the API does not expose TRUNCATE.
- Revokes `service_role` EXECUTE on 28 functions whose migrations meant owner-only or authenticated-only. Keeps it on the 5 functions called by Edge Functions and on 22 `vessels` functions whose migrations grant `service_role` explicitly.
- Revokes `authenticated` EXECUTE on the trigger-only functions `inventory_guard_qty()` and `invoices_guard_approve()`. Nothing calls them directly.

After install, run the read-only `schema/sec5_grant_hygiene_after_check.sql`. Expect one row:

`0|0|0|27|0|8|8|0|8|t|0` before sec4 has run, or `0|0|0|27|0|8|8|0|0|t|0` after sec4 has run.

Columns: sequence grants to `anon` and `authenticated`; tables where `authenticated` has TRUNCATE; revoked functions that still allow `service_role`; kept functions that still allow `service_role` (27); the two trigger functions still executable by `authenticated`; sec4 functions present; sec4 functions executable by `authenticated`; sec4 functions executable by `anon` or `public`; sec4 functions executable by `service_role` (8 before sec4, 0 after); default ACLs unchanged; functions outside the kept and sec4 lists that `service_role` can execute. The last column catches a later function that picks up `service_role` from the defaults.

**Customer inserts after sec5:** an insert into `public.customers` with the service_role key fails, because the `customers_guard` trigger calls `shop_customer_key`, which `service_role` can no longer execute. Nothing does that today. A future service-key import must run as `postgres` or go through a SECURITY DEFINER RPC.

Rollback: `schema/sec5_grant_hygiene_rollback.sql` re-grants exactly the privileges that were there before sec5, in the same order.

Default privileges are left unchanged. Changing `supabase_admin` defaults is not possible from `postgres`, and changing `postgres` defaults could surprise later migrations. Recommendation only: tightening the `postgres` defaults for new tables, sequences and functions in `public` would stop new leftovers, but only for objects `postgres` creates, and only if every later migration is checked against the new defaults first.

**Local tests:** the bootstraps `schema/tests/sec_bootstrap.sql` and `schema/tests/crm1_bootstrap.sql`, and the stub sections of the ves1, ql1, sv1 and web2 tests, now set the table, sequence and function defaults before the first `public` table, matching the live default ACLs.

### Vessels service_role grants (sec5b)

**sec5b** is `schema/sec5b_vessels_service_role.sql`. It revokes `service_role` EXECUTE on the 22 `vessels` functions that sec5 kept. No Edge Function, app code or loader calls them with the service key. The vessels refresh runs as `postgres` over psql. It does not change `anon`, `authenticated` or `postgres` access, table or schema privileges, or default privileges. It is safe to run more than once and skips any function or role that does not exist. Run it only after QA passes it and Kyle approves that exact step.

The read-only `schema/sec5b_vessels_service_role_after_check.sql` returns one row. With sec4 and sec5 applied, expect **22|22|0|22|0|5** before sec5b and **22|0|0|22|0|5** after it. Columns: sec5b functions present; those executable by `service_role`; those executable by `anon`, `authenticated` or `public`; those owned and executable by `postgres`; other `vessels` functions executable by `service_role`; the 5 Edge Function RPCs still executable by `service_role`.

After sec5b, `schema/sec5_grant_hygiene_after_check.sql` reads **0|0|0|5|0|8|8|0|0|t|0**. Its fourth field drops from 27 to 5 by design: only the 5 Edge Function RPCs remain. Its last field stays 0.

The `vessel_contact_no_phone` check on `vessels.vessel_contact` calls `vessels.contact_text_has_phone(text)`, and checks run as the writer. After sec5b, a direct `service_role` write to that table fails. No current Edge Function, app code or loader does that; future writes should run as `postgres`.

**Rerunning earlier vessels migrations:** the earlier migration files are left unchanged. Rerunning these grants `service_role` again on some of the 22 functions:

- `schema/ves1_vessels.sql` (1), `schema/ves2_import.sql` (4), `schema/ves3_refs.sql` (4), `schema/ves4_aliases_parts.sql` (2)
- `schema/ves10_refresh.sql` (9), `schema/ves10b_labels.sql` (2)

V2, V3, V4, V10b and V10c (`schema/ves10c_qa_fixes.sql`, which grants `service_role` on `vessels.ves2_apply_batch`) also restore `service_role` on other vessels functions. Do not rerun older vessels migrations out of order. If one is rerun, run `schema/sec5b_vessels_service_role.sql` again and check the result. If V2, V3, V4 or V10c is rerun, also follow the later migrations, including `schema/ves10d_retire_legacy.sql`, because sec5b does not revoke those other functions.

Rollback: `schema/sec5b_vessels_service_role_rollback.sql` re-grants `service_role` EXECUTE on exactly the 22 functions. Local test: `schema/tests/sec5b_vessels_service_role.test.sql`.

## Bin / Box

**Bin / Box** is an optional free-text sub-location within a shelf, stored in `inventory.bin`. It does not change part names, part numbers, prices, or quantities. On Add / Edit, the field suggests boxes already used on that part's shelf. The app trims the value and saves a blank as null.

**Set bin** and **Clear bin** work on ticked parts in Inventory, Labels, the inactive lists, the shelf and area **Add parts** search lists, and **Select parts for Bin / Box** on a shelf. Both confirm the number of parts first.

- **Shelf page:** parts with no box keep their usual order. Boxes follow, A–Z ignoring case, each under **Box: <name>**. Parts inside a box use the chosen sort. The shelf cards, Inventory list, and Scan show the box.
- **Printed count sheet:** parts with no box print first, grouped by category A–Z with **No category** last. Then each box prints as its own table under a heading such as **Box: O-rings (12 items)**. Boxes are A–Z ignoring case, and a box is not split by category. Counts include active parts only.
- **Page breaks:** a box with up to 10 items is kept on one page and moves to the next page if it doesn't fit. A box with more than 10 items can span pages, and its heading repeats on each continuation page.
- **Count sheet Box filter:** beside **Print count sheet**. Choose **All** (default), one box on that shelf, or **No box**. The filter resets to **All** when you open another shelf.
- **Valuation report:** **Bin / Box** is an optional column, off by default.

The SQL is `schema/bin1_inventory_bin.sql`. Run it after this build is on Pages and every phone has hard-refreshed. Safe to re-run. Until then, the app works as before and hides the Bin / Box controls. Reload after running the SQL to show them.

![Count sheet with all parts and two boxes, using ZZ test data](docs/bin-sublocation/bin-groups.png)

![Count sheet printed for a single box, using ZZ test data](docs/bin-sublocation/bin-single.png)

## Vessels data (V1, schema only)

`schema/ves1_vessels.sql` creates the `vessels` schema: vessels, aliases, reference numbers, equipment, documents, organizations, contacts, possible duplicates, old-key redirects, import batches, and empty staging tables. Outlook-only emails are document rows with no path. Signed-in staff can read; nobody using the app can write. It is planned as a manual search box where staff type whatever they have. There is no Vessels screen yet. Run it only after QA passes and Kyle approves. Safe to re-run only before V3. Never re-run `schema/ves1_vessels.sql` after V3. To undo it, `schema/archive/ves1_vessels_rollback.sql` drops the `vessels` schema. It refuses if `vessels.vessel` has rows unless `vessels.allow_drop` is set to `yes` in the same session after exporting the data.

## 2. Importing spreadsheet data

Use **More → Import JSON**.

```json
[
  {
    "part_number": "54540248",
    "name": "Gas struts for column - 530 chair",
    "source": "Alu Design",
    "category": "Spring/Strut",
    "qty": 0,
    "notes": "optional"
  }
]
```

- Sign in first. Import stamps the signed-in person.
- Existing part numbers are **skipped**.
- Optional `barcode`; if omitted and the column exists, the app generates one.
- Optional `qty_used` (used/salvage on the same part #). Reorder defaults to **0** if omitted.
- Optional `bin` (**Bin / Box**). The app trims it and saves blank as null. If the database doesn't have `bin` yet, the import restores the rest of each part without it.
- No spaces in part numbers.
- Placeholders: include `PLACEHOLDER` in the part number (e.g. `WYNN-PLACEHOLDER-001`).
- Wipe and restart: **More → Clear all inventory…** (type `DELETE ALL`). Export a backup first. Once schema/b038_part_delete_guard.sql has been run, Clear all is refused as a whole while any part is on an open quote, nothing is deleted, and the message lists every blocking quote.

---

## 3. Labels (QR deep-links)

Labels use a **QR code** that opens the live app with a query parameter, e.g.  
`https://inventory.inmarsystems.com/?p=IMXXXXXXXX`

Labels printed before Nov 2026 encode https://kg3924.github.io/parts-inventory/?p=…; GitHub redirects those to the new address with the ?p= kept. Never rename, transfer, or turn off Pages on this repo, and never add a custom domain to the kg3924.github.io repo, or those labels break.

The value is the part’s **stable label ID** (`barcode` in Supabase), not the human part number — so renaming a part does **not** require reprinting. Name and part # still print as text next to the QR.

### Brother QL-710W + DK-1201
- Size: **1.1″ high × 3.5″ wide**
- Labels → select → **Generate preview** → **Print on Brother QL (DK-1201)**
- Print: media **DK-1201**, scale **100%**, no fit-to-page
- One die-cut per page (popup print window)

### Letter paper (shelves / laminate)
- **Print on letter paper (8 / sheet)** — 2×4 grid, larger QR

### Scanning
1. **Phone Camera app** → opens the web app → Scan screen with that part → pick **New or Used**, action, qty → **Commit change**
2. **In-app scanner** → reads the same QR (or a plain part number) → same Commit flow

---


## 4. Quotes, packing lists, and invoices

These are three related documents that share the same cart and look similar, but they are not the same thing:

| Document | Job | Shows money? |
|----------|-----|----------------|
| **Quote** | Offer to sell. Valid 30 days for In-Mar Systems, 90 days for In-Mar Solutions, and 90 days until a company is picked. | Yes — unit prices and quoted total. Notes 3.5% CC fee if a card is used later. |
| **Packing list** | What was physically shipped (warehouse / receiver). | **No.** No prices, payment terms, lead time, or CC note. |
| **Invoice** | Request for payment after the sale. | Yes — merchandise, shipping, duty, tariffs, optional 3.5% CC fee, amount due. |

1. Add lines from Inventory or Scan with **Quote**.
2. On the **Quote** row fill: **Customer** (separate from **Project**), or tap **Cash sale**, RFQ #, dates (Valid Until defaults to **30 days** for In-Mar Systems, **90 days** for In-Mar Solutions, and **90 days** until a company is picked; it can't be before Date), FOB (Origin / Destination / type-and-save), payment terms (can be stored on the customer), lead time, prepared by (defaults to whoever is logged in). **Cash sale** writes the words `Cash sale` in the customer box. It does not add a customer row. A one-off line is a description, a qty, and a price. It is not a stock part.
3. **Save quote** stores it in Supabase (after Phase 1 SQL). New header fields need **Phase 2 SQL**.
4. **Print quote** — branded offer. On a quote that was never saved, it says `Save the quote first.` and opens no window. The quote builder has no **Packing list** button. **Invoice…** — adds PO, ship-to, due date (it starts as the quote's Valid Until, and stays there until someone types a due date), shipping/duty/tariffs (not negative), optional CC fee. A new draft has no number until Approve. If the cart is not a saved quote yet, Invoice… saves it first. **Save & print invoice** stores a draft on that quote, prints a DRAFT stamp, and does not change stock. If this quote already has an open draft, Save & print updates that draft and reprints it. A draft with no number prints `Draft — number at Approve`, with `From quote` and the quote number under it. If the open quote is Cancelled, Save & print refuses, names that Q-, and does not create or refresh a draft. A quote line qty must be a whole number, 1 or more. A negative price is refused and the old price stays. $0.00 is allowed. Prices round to cents. The invoice box shows the open draft's own PO, ship-to, due date, fees and card fee when a quote is opened, and empties on New quote, Clear cart, Duplicate, Cancel, and opening another quote. If the draft changed or didn't load, Save & print refuses with "This invoice changed or didn't load. Close and tap Invoice… again to reload it before saving." and writes nothing.
5. A line that wants more than the shelf shows `wants N / shelf M` on the quote before Save & print. Save & print and Approve are still allowed.
6. **Approve** on that draft takes every stock line off the shelf, or none of them. A second Approve does nothing to the shelf. When the quote was not already Accepted, success toasts `Approved I-L00001. Parts left the shelf. Quote marked Accepted.` Otherwise it toasts `Approved I-L00001. Parts left the shelf.` A refused Approve uses no number. Either way it opens a new blank quote. The sold quote leaves Saved quotes. Find can still open it. A blank or spaces-only customer on the saved invoice is refused: `This invoice has no customer. Add a customer or tap Cash sale, then Save & print before Approve.` The name that counts is the one on the invoice at Save & print. If Approve fails (short shelf, missing shelf id, quote already sold, a cancelled quote, no customer, or anything else) a red message stays at the top of the screen, the shelf stays as it was, the draft stays a draft, and the quote stays open. Approve is not greyed when a line is short. It is grey when that draft's quote is Cancelled, and the row names the Q-. A tap still asks the database, which refuses. If the lines or the Notes on screen differ from the draft, Approve stays grey until **Save & print**, and the note names that INV. **Invoice…** is grey only while the quote on screen already has an approved invoice. New, Duplicate, Clear cart, or opening another quote unlocks it. After Approve, that invoice and its lines stay as sold. A later change is refused with `INV-… is approved. This invoice can't change.` $0.00 lines and $0.00 invoices still approve.
7. **New quote** starts a blank quote. It asks `Clear the working cart? (Saved quotes in the database are kept.)` only from that button, and only when the lines on screen are not the saved lines. The toast is `Builder ready — add lines then Save quote`. Approve and Cancel do not ask that question. A failed Approve leaves the lines. Save quote and Save & print leave them, except Save when the status just saved is Cancelled and that quote is open. **Cancel quote** on the quote that is open starts a blank quote, including Cancel on that row in the list. The toast is `Q-… cancelled. Stock unchanged.` Cancelling a different quote leaves the lines. **Clear cart** asks that same question when the cart has any lines. An empty cart does not ask. Either way it starts a blank quote and says `Cart cleared`. Neither company is picked. The In-Mar Solutions and In-Mar Systems buttons both show, neither is highlighted, and the locked company name is hidden. The number reads `New — number on first save`. Customer and the other header boxes are empty. Saved quotes stay in the database.
8. The saved list is live unsold only: Open (stored as draft), Sent, or Accepted, and no approved invoice. Cancelled, Expired, and any quote that already has an approved invoice are left off this list. **Search all quotes** under the list opens Find quotes, fresh. **Edit**, **Print**, **Dup**, **Cancel quote**. Cancel keeps the number and does not put stock back. Lists say Cancelled. The stored status stays void. If the quote open in the builder already has an approved invoice, Cancel quote and Save quote are grey, the note names that INV, Cancelled or Expired cannot be saved, and Save quote does not replace the sold lines. **Save as new quote** keeps the company already picked and writes the lines on screen on the first save, with a blank customer and the other header fields blank. A draft-only quote can still be cancelled and still saves. There is no Delete and no draft-invoice void. A draft invoice on a cancelled quote is not voided for you. Once a quote is Cancelled, it stays Cancelled: the status dropdown is locked, Save quote and Invoice… are hidden, and Save refuses with `Q-… is cancelled. Start a new quote to bring this deal back.` Bring the deal back with **Save as new quote** or **Duplicate**. Do not flip the status.
9. Type at least two letters and pick a customer, or tap **+ Add “…” as a new customer**. App-added rows are tagged **New, not in QuickBooks yet**. An unknown name still saves on the quote without a list row.
10. **Saved Quotes** has a search box (`Search Q number or customer`). It filters the live unsold list by the Q number or the customer. A piece of either is enough. No match says `No quotes match.` It does not search parts. **Search all quotes** still opens Find. The builder has **Add a part**. Two characters of a part number or a name show up to eight matches. A tap adds the line. The toast names the quote: `Added ZZ-TEST to Q-L00001`, or `Added ZZ-TEST to the new quote` when there is no number yet. The box stays dim until settings are ready. Opening a quote counts. A slower open stops when a newer **Edit** or **New quote** has started. The reload that reopens the last quote does the same, so it will not wipe that newer quote. The newest one stays on screen. Saving an Accepted quote while the status box is still Accepted, when the lines differ from the saved lines (part, qty, or price), sets it back to Open and says `Lines changed, so Q-… is back to Open. Mark it Accepted again once the customer agrees.` A change that does not touch the lines leaves it Accepted. The open quote's id stays on the phone. A reload opens that same quote and keeps the same number, without the `Opened Q-…` toast. That toast is only for opening a quote in the current session. Unsaved line edits come back when nobody else saved it: `Reopened with your unsaved line changes. Save to update it.` If another phone saved it, those lines are kept: `This quote changed on another phone. Your unsaved line edits weren't kept.` A sold or cancelled quote does not restore the unsaved lines. If it cannot be opened, the builder is cleared and the toast is `Couldn't reopen the last quote. Open it again from Saved Quotes.`

New quote numbers look like `Q-L00001` or `Q-S00001` and are taken on the first Save. New invoice numbers look like `I-L00001` or `I-S00001` and are taken at Approve. A packing list takes no number. Old `PL-2026-001` rows stay in the packing list tables. The working cart stays in the browser until **Save quote** or **Invoice…** (Invoice… saves the quote first). **New quote** and a successful **Approve** empty that cart. Quote, packing list, and draft invoice do not change inventory qty. **Approve** does. If that save fails, no number is used.

A database error keeps a known sale sentence exactly (`Q-… is cancelled…`, `I-L… is approved…` (or `I-S…`, or an older `INV-…`), a short shelf, `Only N on hand…`, `Enter how many to remove — 1 or more.`, `Enter how many to add — 1 or more.`, `This invoice has no customer…`, `Quote changed since INV-… was printed. Save & print before Approve`, `Couldn't approve — try again`, `Not deleted. This part is on open quote Q-…. Remove it from that quote first.`, pick a company first, no longer on the shelf list, can't be deleted, keeps its number, the company is locked, invoice numbers only at Approve). Other database text is not shown. An unknown save says `Couldn't save — try again`. An unknown load says `Couldn't load — try again`.

**Find Quotes**, **Find Invoices**, and **Find POs** are Home tiles side by side under the stats row. Find POs matches a PO number, the recipient, or the Customer PO #. It does not search by part. Each area starts fresh on every entry: empty search, no dates, no list, no open document. **Back** returns one screen. On an open document it returns one document at a time (a quote's invoice, then that quote, then the list), then to the screen Find was opened from. Search text, dates, a list, or an open document in one area does not show in the other. Find quotes searches a Q- number, a customer, or a part on the lines. Find invoices searches an invoice number, a customer, or a part on the lines. A part match uses the part number or the name. Dashes, spaces and capitals don't matter. Find Invoices includes drafts, including a draft with no number yet. Cancelled quotes are included. A piece of the number, name, or part is enough. `schema/bl3a_find_by_part.sql` is run once in the Supabase SQL editor after this build is on Pages and every phone has hard-refreshed. It is safe to re-run. It reads only. The merge does not run it. Until that SQL has run, Find adds `Search needs an update. Only numbers and customers were searched.` and still searches numbers and customers. The list says `Searching…` as soon as Find is tapped, and a slow older search does not replace a newer one. Opening a row says `Opening…` right away. An empty search with no dates lists nothing. Empty results say `No quotes match.` or `No invoices match.` **Last 7 days** and **From–To** use America/Chicago. Last 7 is Chicago today and the six days before it. A quote is dated by `created_at`, then `quote_date`, then `updated_at`. An invoice is dated by `invoice_date`, or by `approved_at` when that stamp is the sale day. Typed search and date browse show about 50 newest. More than that says `Narrow the dates.` A typed search with no dates says `Narrow the search.` Opening a match stays on Find until **Open**. **Open** is on a live unsold quote (Open, Sent, or Accepted, and no approved invoice). It loads that quote in the builder, and **Back** returns to the Find document. A quote lists each of its invoices as a button (the number, or —, plus the status). An invoice's quote number is a button back to that quote. **Reprint** and **Dup** stay on a quote. An approved invoice in Find Invoices also has **Packing list** next to Reprint. The quote builder has no Packing list button. A quote, a draft invoice, and an invoice with no I- number do not show it. There is no Approve on Find. A quote there has no Void button. An approved invoice whose number starts with I- can be voided. **Reprint** opens the document to look at and does not open the print dialog. **Packing list** opens the print dialog with that invoice's I- number and `From quote`. It takes no number and writes nothing. The packing list paper shows a plain Ship to block (with the I- number and From quote) in the top-right quarter, so it shows through the packing list pouch when the sheet is folded in thirds and then in half; it prints at 100% scale. **Print quote** and **Save & print invoice** still open the print dialog. **Reprint** of a quote shows that saved quote (QUOTE, Quote #, Quote date, Valid Until, Quoted total, no Status line) and does not change the open quote form. It has no Invoice #, no Amount due, and no DRAFT stamp. **Reprint** of an invoice uses the same invoice as **Save & print** and does not write a row. An approved invoice reprint shows the stored header and lines, with no DRAFT stamp. A draft invoice reprint shows the DRAFT stamp and `Draft — number at Approve`, and does not say `Draft — current rows`. A quote that already sold reprints the quote. Open the invoice in Find Invoices for the sold paper. A cancelled quote hides Reprint and shows `Q-… is cancelled. Start a new quote to bring this deal back.` A draft invoice on that cancelled quote hides Reprint and shows `Q-… is cancelled. This invoice can't be approved.` An approved invoice can still be reprinted after its quote is cancelled. **Dup** makes a new draft from the quote, or from the invoice's parent quote. Nothing here stores a PDF.

---

## 4b. Pricing (list → sell / buy)

- **Wynn** list is £ GBP. **FFS** list is € EUR. **Alu Design** list is kr NOK. Everything else is $ USD.
- **Sell $** = list × sell factor, then **rounded up to the next $5**.
- **Buy $** = list × **exchange rate**, rounded to cents. Wynn and Alu then take minus 30% (× 0.70). FFS = € list × EUR rate, with no discount. Not the sell factor.
- **More → Global sell factors** apply sell $. **Exchange rates** (GBP / EUR / NOK) apply buy $. Fetch uses `api.frankfurter.dev` (the old `.app` URL 301s without CORS). You can still type rates.
- Same part # can have **new** qty (valued) and **used/salvage** qty (not valued). Scan asks which one to issue. Home **+/−** changes new qty only.

---

## 5. Reports

Open **More → Reports**, choose a report, set its options, then tap **Generate**. The first screen is the picker only. A refresh keeps the chosen report in the address and still waits for Generate.

- **Inventory at Cost** = Σ (new qty × buy). Used/salvage is excluded.
- **At Sell Price** / **Potential Margin** (new qty)
- **Total inventory valuation** (More → Reports): one line per part. Tick the columns to show, including List price and Line value; the choice stays on that phone. The page total still shows when Line value is hidden. Filter Active, Inactive, or both, and by source, area, or shelf. Tick **Has stock, missing price** to list parts that have stock and no buy price, then print that list for the supplier. A `*` marks only a part excluded from inventory valuation. Print is landscape letter, with the header on each page and the print time in US Central.
- **Adjustment report**
- **Price history** and **Ending inventory (FIFO or LIFO)** — needs Phase 3 SQL
- **Needs attention:** Low only if reorder level is set above 0
- **About these numbers:** pick that report to read where each shop total, price, count, and date window comes from. The notes do not change the math.

---

## Tips

- Unlock on that phone before changing stock or saving quotes. Stamps use the signed-in person.
- Leave Est. Delivery blank when unknown — “Needs Delivery Date” flags it.
- Use source/category chips and Home tiles to narrow the list.
- Export JSON from More before large imports or clears.
- Hosted on GitHub Pages; **inventory and saved quotes live in Supabase** (realtime). Closing a chat session does not delete them. An unsaved quote cart stays in that browser until Save. The open quote is remembered on that phone and reopens with the same number. Count is shelved, so there is no count draft.

---

## Phone layout

The shop is used on an iPhone. These rules hold at 320–430px wide, at text size 100% and at the largest A (115%):

- **(a)** No horizontal overflow on any screen.
- **(b)** Date inputs are the same width as the text field above them, with a visible border and height, and the text on the left. The rule lives once in `src/phone.css` (also loaded by the archive).
- **(c)** Line items are stacked cards on a narrow screen, not a squeezed row or table. Find quote, invoice, and PO detail stay tables at 641px and wider, and in print.
- **(d)** Inputs are at least 16px. Buttons, tabs, and fields are at least 44px tall. Other text is at least 12px.
- **(e)** Long names wrap (`overflow-wrap: anywhere`, and `min-width: 0` on the flex or grid child that holds the text). Part numbers, headers, qty, and money stay on one line.

Search boxes share one clear button (×) and one set of attributes (`autocomplete`, `autocorrect`, `autocapitalize`, `spellcheck`, `enterkeyhint`, and a name that is not a login field). Suggestion lists close on ×, on a tap outside, on Escape, and after a pick. Filter boxes clear and show the full list again.

Printing does not call `window.open`. Quote, invoice, packing list, PO, Find reprint, the adjustment report, and QR labels open an in-page sheet with Close and Print. Document sheets also have Share PDF. Close, Escape, and the browser Back button leave the sheet and return to the same screen.

`npm run test:phone` builds the site and runs the WebKit phone checks. `npm test` does not run that file.

## Physical count (phone)

Count is shelved. **`count.html`** only redirects to the shop home (`?view=dashboard`). It cannot read or write stock. [`COUNT.md`](COUNT.md) keeps the old walk-through as history.

---

*Last updated: 2026-11-20 — #41–#46. Older notes are in git log.*
*2026-11-25 — Packing list pouch shows a bold PACKING LIST line above Ship to (ship-to height budget 144px). Edit Part hides Clear; Add Part still shows it. Valid Until shows the whole-day count from the quote Date, and Save quote, Save as new quote, and Save & print invoice ask before any number or row write when Valid Until is more than 180 days after that date.*
*2026-11-25 — A new quote's Date uses the phone's calendar day, so after 6 PM Central it stays today. Valid Until starts at that day plus 30 days for In-Mar Systems, 90 days for In-Mar Solutions, and 90 days until a company is picked. Save & print uses the same local day for the invoice date. The 180-day question still counts whole calendar days.*
*2026-11-25 — Sign-in is by name through the staff-sign-in Edge Function. Login emails stay in the database and are not written in the site. There is no lockout.*

*2026-12-30 — Vessels V2 base import: `schema/ves2_import.sql`, `schema/archive/ves2_import_rollback.sql`, `scripts/vessels-v2-load.mjs`, and ZZ-only tests (`schema/tests/ves2_import.test.sql`, `tests/vessels-v2-loader.mjs`). Staging-to-live import with validation, idempotent re-apply, and batch rollback. Merge does not run SQL or load data. Run the generated load as the postgres role. On the Supabase Session pooler (port 5432) the user is `postgres.<project-ref>`: `postgres.<project-ref>`. ANALYZE needs table ownership; run as service_role it only warns "skipping", and the apply can hang. The generated `load_psql.sql` and apply file refuse to run when `current_user` does not own the staging tables. If a `\copy` fails, run `delete from vessels.import_batch where id = '<batch_id>'::uuid and status = 'staged';` and start again. The status guard stops this from wiping batch_id on an applied batch.*

*2026-12-30 — Vessels V3 reference index & V2 loader fix: `schema/ves3_refs.sql`, `schema/archive/ves3_refs_rollback.sql`, `scripts/vessels-v3-extract-refs.mjs`, `scripts/vessels-v3-load.mjs`, and ZZ-only tests (`schema/tests/ves3_refs.test.sql`, `tests/vessels-v3-loader.mjs`). Widens `vessel_ref` (`nsn`, `niin`, `solicitation`, `serial`; `archive_serial`, `archive_drawing`, `raw_quote`, `nsn_crossref`), adds optional `vessel_ref.part_code`, adds `vessels.part_reference` (RLS + staff read), and adds btree `text_pattern_ops` prefix indexes on `ref_norm`, `ref_base`, and `equipment.part_key`. NSNs store 13 digits and NIINs 9 digits with leading zeros kept; conflicting NSN/NIIN-to-part mappings are marked `conflict = true`; FFS refs keep their suffix. Extracting from `archive.*` (`vessels.ves3_extract_from_archive`) is a separate in-database step requiring its own approval. Never re-run `schema/ves1_vessels.sql` after V3. V2 loader (`scripts/vessels-v2-load.mjs`) now requires `dropped_equipment.csv` by default unless `--allow-missing dropped_equipment` is passed.*

## Vessels V3 run steps

1. After QA Sentinel review, Kyle merges the PR. Merging does not run SQL or load data.
2. Wait for GitHub Pages to be green, then hard-refresh the phones.
3. **[Approval] Kyle runs `schema/ves3_refs.sql` himself.** In the Supabase SQL editor, paste the entire file **as-is**, including its `begin;`, `commit;`, and trailing after-check SELECT, and run it.
   - **Optional alternative:** Chief of Staff may run it through `apply_migration` only with **Kyle's own direct approval**. `apply_migration` wraps the file in its own transaction, so first strip the outer `begin;` and `commit;` and the trailing after-check SELECT.
4. **Historical step. Do not use it to load data now; use the Vessels refresh runbook below. The generated `load_psql.sql` now only stages.** **[Approval] Load the V3 reference extract.** Copy `reference_extract.csv` to the Mac, outside the repo. In bash or zsh on the Mac, from the repo:
   ```bash
   node scripts/vessels-v3-load.mjs --file ~/vessels-v3-extract/reference_extract.csv --out ~/vessels-v3-run --label "Vessels V3 reference extract"
   read -s PGURI
   ~/Applications/Postgres.app/Contents/Versions/latest/bin/psql "$PGURI" -X -v ON_ERROR_STOP=1 -f ~/vessels-v3-run/load_psql.sql
   unset PGURI
   ```
   When prompted, paste the Supabase Session pooler URI (port 5432) for the table owner `postgres.<project-ref>` and press Enter. Do not put the URI on the command line. Never commit the extract or the generated bundle.
   - If a `\copy` fails, clean up only the failed staged batch and start again:
     ```sql
     delete from vessels.import_batch where id = '<batch_id>'::uuid and status = 'staged';
     ```
5. Run the data after-check below before running the archive step, so the counts can be compared with the reference-extract counts.
6. **Retired by V10d: do not run the archive extraction.** It is listed only as history. **[Approval — separate] Kyle runs the archive extraction** as the database owner in the Supabase SQL editor:
   ```sql
   begin;
   set local statement_timeout = '5min';
   select vessels.ves3_extract_from_archive();
   commit;
   ```
   Save the returned `batch_id` for a possible batch rollback. For a rerun, call `vessels.ves3_extract_from_archive('<batch_id>'::uuid)` with that same ID inside the same transaction pattern.
7. Run the data after-check again. Never re-run `schema/ves1_vessels.sql` after V3.

### Vessels V3 data after-check

```sql
select jsonb_pretty(jsonb_build_object(
  'vessel_ref_total', (select count(*) from vessels.vessel_ref),
  'vessel_ref_by_type', (select jsonb_object_agg(ref_type, c) from (select ref_type, count(*) c from vessels.vessel_ref group by ref_type) t),
  'vessel_ref_by_company', (select jsonb_object_agg(coalesce(company, 'none'), c) from (select company, count(*) c from vessels.vessel_ref group by 1) t),
  'part_reference_total', (select count(*) from vessels.part_reference),
  'part_reference_conflicts', (select count(*) from vessels.part_reference where conflict),
  'batches', (select jsonb_agg(jsonb_build_object('id', id, 'label', source_label, 'status', status) order by started_at) from vessels.import_batch)
));
```

### Vessels V2 loader inputs

Historical note: the generated V2 `load_psql.sql` now only stages, and applying goes through the Vessels refresh runbook below. When reloading V2 data, all eight input CSVs are required, including `dropped_equipment.csv`. The loader stops and names `dropped_equipment.csv` if it is missing. To omit it intentionally, pass `--allow-missing dropped_equipment`:

```bash
node scripts/vessels-v2-load.mjs --dir <input-folder> --out ~/vessels-v2-run --label "Vessels V2 base import"
read -s PGURI
~/Applications/Postgres.app/Contents/Versions/latest/bin/psql "$PGURI" -X -v ON_ERROR_STOP=1 -f ~/vessels-v2-run/load_psql.sql
unset PGURI
```

### Vessels V3 maintenance and rollback

- Never re-run `schema/ves1_vessels.sql` after V3. It restores V1's narrower CHECK constraints and resets V1 permissions.
- For future CHECK constraint changes on populated tables, add the replacement constraint with `NOT VALID`, commit, and run `ALTER TABLE ... VALIDATE CONSTRAINT` in a separate transaction to avoid holding the exclusive lock during validation.
- `vessels.part_reference` has `service_role` SELECT, INSERT, UPDATE, and DELETE grants. V3 does not change archive permissions; run archive extraction as the database owner.
- Rolling back V3 with `vessels.allow_drop_v3 = 'yes'` also deletes staff rows that use V3 reference types or source kinds, drops all `vessels.part_reference` rows including staff rows, and removes `part_code` values. Export first.

## Vessels V4 run steps

1. After QA Sentinel review, Kyle merges the PR. Merging does not run SQL or load data.
2. Wait for GitHub Pages to be green, then hard-refresh the phones.
3. **[Approval] Kyle runs `schema/ves4_aliases_parts.sql` himself.** In the Supabase SQL editor, paste the entire file **as-is**, including its `begin;`, `commit;`, and trailing after-check SELECT, and run it.
   - **Optional alternative:** Chief of Staff may run it through `apply_migration` only with **Kyle's own direct approval**. `apply_migration` wraps the file in its own transaction, so first strip the outer `begin;` and `commit;` and the trailing after-check SELECT.
4. **Historical step. Do not use it to load data now; use the Vessels refresh runbook below. The generated `load_psql.sql` now only stages.** **[Approval] Load the V4 derived-alias and org-alias extract and build the V4 indexes.** Copy `v4_alias_extra.csv` and `v4_org_alias.csv` to the Mac, outside the repo (e.g., `~/vessels-v4-extract/`). In bash or zsh on the Mac, from the repo:
   ```bash
   node scripts/vessels-v4-load.mjs --dir ~/vessels-v4-extract --out ~/vessels-v4-run --label "Vessels V4 aliases and parts"
   read -s PGURI
   ~/Applications/Postgres.app/Contents/Versions/latest/bin/psql "$PGURI" -X -P pager=off -v ON_ERROR_STOP=1 -f ~/vessels-v4-run/load_psql.sql
   unset PGURI
   ```
   When prompted, paste the Supabase Session pooler URI (port 5432) for the table owner `postgres.<project-ref>`, with `sslmode=require` added to the URI, and press Enter. Do not put the URI on the command line. Never commit the extract or the generated bundle.
   - If a `\copy` fails, clean up only the failed staged batch and start again:
     ```sql
     delete from vessels.import_batch where id = '<batch_id>'::uuid and status = 'staged';
     ```
5. Run the V4 data after-check in the Supabase SQL editor. Never re-run `schema/ves1_vessels.sql` after V3/V4.

### Vessels V4 data after-check

```sql
select jsonb_pretty(jsonb_build_object(
  'part_index', (select count(*) from vessels.part_index),
  'vessel_alias_extra', (select count(*) from vessels.vessel_alias_extra),
  'platform_map', (select count(*) from vessels.platform_map),
  'search_term', (select count(*) from vessels.search_term),
  'org_alias', (select count(*) from vessels.org_alias),
  'platform_map_orphans', (select count(*) from vessels.platform_map pm left join vessels.vessel p on p.id = pm.platform_id left join vessels.vessel v on v.id = pm.vessel_id where p.id is null or v.id is null or pm.platform_id = pm.vessel_id),
  'batches', (select jsonb_agg(jsonb_build_object('id', id, 'label', source_label, 'status', status) order by started_at) from vessels.import_batch)
));
```

## Vessels V5 run steps (search RPC)

1. After QA Sentinel passes the PR, Kyle merges it. Merging does not run SQL.
2. Wait for GitHub Pages to be green, then hard-refresh the phones.
3. **[Approval] Apply `schema/ves5_search.sql`.**
   - **Default:** Kyle pastes the entire file **as-is** (including `begin;`, `commit;`, and the trailing after-check SELECT) into the Supabase SQL editor and runs it.
   - **Optional alternative:** Chief of Staff applies QA-passed SQL through `apply_migration` only with Kyle's direct approval, stripping the outer `begin;` / `commit;` and the trailing SELECT.
4. Confirm the after-check returns 1 row: `vessel_search`, `prosecdef = false`, `anon_exec = false`, `auth_exec = true`, `search_path=pg_catalog, pg_temp`. Never re-run `schema/ves1_vessels.sql`.

## Vessels V6 run steps (Customers landing, Vessels search screen, and search RPC fixes)

1. **[Approval]** After QA Sentinel passes the PR, Kyle merges it. Merging deploys the UI; it does not run SQL.
2. Wait for GitHub Pages to be green, then hard-refresh the phones. The V6 UI works immediately against the live V5 `public.vessel_search` RPC.
3. **[Approval]** Apply `schema/ves6_search_fixes.sql` (adds the three platform-search edge-case fixes; keeps the exact V5 signature, `SECURITY INVOKER`, pinned `search_path`, and authenticated-only `EXECUTE` grants):
   - **Default:** Kyle pastes the entire file **as-is** (including `begin;`, `commit;`, and the trailing after-check SELECT) into the Supabase SQL editor and runs it.
   - **Optional alternative:** Chief of Staff applies QA-passed SQL through `apply_migration` only with Kyle's own direct approval, stripping the outer `begin;` / `commit;` and the trailing SELECT.
4. Confirm the after-check returns 1 row: `vessel_search`, `prosecdef = false`, `anon_exec = false`, `auth_exec = true`, `search_path=pg_catalog, pg_temp`. Never re-run `schema/ves1_vessels.sql`.

## Vessels V7 run steps (Vessel detail page and multi-platform search fix)

1. **[Approval]** After QA Sentinel passes the PR, Kyle merges it. Merging deploys the UI; it does not run SQL.
2. Wait for GitHub Pages to be green, then hard-refresh the phones. Before V7 SQL is applied, Customers -> Vessels search continues to work and opening a hit falls back cleanly to the basic V6 metadata view until V7 SQL is run.
3. **[Approval] Apply `schema/ves7_detail.sql`.**
   - **Default:** Kyle pastes the entire file **as-is** (including `begin;`, `commit;`, and the trailing after-check SELECT) into the Supabase SQL editor and runs it.
   - **Optional alternative:** Chief of Staff applies QA-passed SQL through `apply_migration` only with Kyle's own direct approval, stripping the outer `begin;` / `commit;` and the trailing after-check SELECT.
4. Confirm the after-check returns 2 rows (`vessel_detail` and `vessel_search`), both with `prosecdef = false`, `anon_exec = false`, `service_exec = false`, `auth_exec = true`, `search_path=pg_catalog, pg_temp`. Never re-run `schema/ves1_vessels.sql`.

Local testing note: the V5 and V6 SQL test suites leave their own `vessel_search` installed. On a throwaway local database, re-apply `schema/ves7_detail.sql` after running either suite and before running the V7 tests or another suite against V7. If V8 is installed, then also re-apply `schema/ves8_documents.sql`.


## Vessels V8 run steps (Documents list and SharePoint links)

1. **[Approval]** After QA Sentinel passes the PR, Kyle merges it. Merging deploys the UI; it does not run SQL.
2. Wait for GitHub Pages to be green, then hard-refresh the phones. Before V8 SQL is applied, the vessel detail page keeps the V7 document count and says the document list appears once the Vessels V8 SQL step is applied.
3. **[Approval] Apply `schema/ves8_documents.sql`.**
   - **Default:** Kyle pastes the entire file **as-is** (including `begin;`, `commit;`, and the trailing after-check SELECT) into the Supabase SQL editor and runs it.
   - **Optional alternative:** Chief of Staff applies QA-passed SQL through `apply_migration` only with Kyle's own direct approval, stripping the outer `begin;` / `commit;` and the trailing after-check SELECT.
4. Confirm the after-check shows `vessel_detail` with `prosecdef = false`, `anon_exec = false`, `service_exec = false`, `auth_exec = true`, and `setting_rows = 1` with `base_is_null = true`.
5. **Later, separate approved step.** Kyle runs the following UPDATE himself in the Supabase SQL editor by default. Replace each placeholder only after confirming the library prefix, its site, and the library's URL segment. If a library URL segment is not confirmed, use JSON `null` for that entry; those documents stay as plain text with Copy path. Do not run this until Kyle approves that exact step.

```sql
update vessels.app_setting
set sharepoint_base_url = 'https://inmarsystems.sharepoint.com',
    sharepoint_library_map = '[
      {"prefix": "<first library prefix>", "site_path": "sites/<first site>", "library_segment": "<confirmed first library URL segment>"},
      {"prefix": "<second library prefix>", "site_path": "sites/<second site>", "library_segment": "<confirmed second library URL segment>"}
    ]'::jsonb,
    updated_at = now()
where id;
```

The base is restricted to `https://inmarsystems.sharepoint.com`. Both settings start empty. A document links only when its first path segment matches exactly one mapping entry with a library segment. Unknown or ambiguous prefixes show the path as plain text with Copy path and "Link unavailable". When the base is null, documents show "Link not set up yet". Outlook-only email records are listed as non-link records. Search in Outlook stays in V9.

Rollback: if V8b is installed, first run `schema/archive/ves8b_mapping_masking_rollback.sql`, then run `schema/archive/ves8_documents_rollback.sql`. The V8 rollback restores the exact V7 `public.vessel_detail` body (MD5 `631729ebed459d6cf4b62c31ef531fe9`) and drops `vessels.app_setting`, in one transaction. `public.vessel_search` is unchanged (MD5 `be269ae3637b23ca94e7dd85d6c882d4`).

### V8b: library mapping validation and masking changes

After merging and waiting for GitHub Pages, hard-refresh phones. After QA, Kyle runs `schema/ves8b_mapping_masking.sql` himself, as-is, in the Supabase SQL Editor. It preserves the existing SharePoint settings. The after-check should return `validator_exists = true` and `library_map_valid = true`. No further set-base update is needed.

Each mapping entry must have exactly `prefix`, `site_path`, and `library_segment`. Use JSON null for an unconfirmed library segment. A map can contain at most 50 entries. Prefixes must be unique regardless of case and cannot contain a slash. Prefixes and library segments cannot be blank or contain control characters or newlines.

Accepted masking tradeoff: numbers labeled as identifiers remain visible even if they look like phone numbers, for example `Part 555-123-4567` and `PO 555-123-4567`.

**Rollback order (required):**
1. First run `schema/archive/ves8b_mapping_masking_rollback.sql`. This restores V8 and preserves the saved SharePoint settings.
2. Only if you also need to return to V7, run `schema/archive/ves8_documents_rollback.sql`. This drops `vessels.app_setting`, including its saved settings.

To undo only V8b, stop after step 1. V8b tests: `schema/tests/ves8b_mapping_masking.test.sql`, starting from V8 state.

Local testing note: the V5 and V6 SQL test suites replace `public.vessel_search` with their own versions. On a throwaway local database, after running either suite, restore `schema/ves7_detail.sql` and then `schema/ves8_documents.sql`, in that order, before running the next suite or the V8 tests.

### V10: Refresh procedure and batch report

**Operator ownership:** Kyle runs every live step himself—the staging load from his Mac, `schema/ves10_stage_cleanup.sql`, and every `ves10_run_refresh` / `ves10_rollback_refresh` call. A bot runs nothing on live without Kyle's own direct approval.

After merging, Kyle runs `schema/ves10_refresh.sql` himself, as-is, in the Supabase SQL Editor (after QA pass). It is add-only on V1–V9 tables and functions (it adds V10 tables, functions, and row-level triggers only; no V1–V9 table definitions or RPC signatures change). The after-check should return one row: `v10_tables = 3`, `v10_functions = 10`, `v10_triggers = 17`, `report_rpc_auth_only = true`, and `refresh_report_rls = true`.

#### Vessels refresh runbook (psql, end to end)

**Operator ownership:** Kyle runs every live step himself, from his Mac. A bot runs nothing on live without Kyle's own direct approval.

**Migration run order:** V10c (`schema/ves10c_qa_fixes.sql`), then V10d (`schema/ves10d_retire_legacy.sql`), then V10e. V10c grants EXECUTE on `vessels.ves2_apply_batch` back to `service_role`, so V10c must run before V10d. Undo migrations in reverse order: V10e, then V10d, then V10c.

The V2, V3 and V4 loaders only stage. Their generated `load_psql.sql` files load the staging tables and never call `ves2_apply_batch`, `ves3_apply_ref_batch` or `ves4_apply_batch`. There is no flag to bring the old apply step back. The only way to apply a staged batch is `vessels.ves10_run_refresh`, which runs the dry run, the 470 MB size cap, the missing-vessel guard, the delta snapshot for rollback, and the "Moved or removed" flags.

Use `psql` over the Supabase Session pooler (port 5432, `sslmode=require`, user `postgres.<project-ref>`). Do not use the Supabase Dashboard SQL Editor for a refresh: it has a hard 60-second limit and ignores a session-level `set statement_timeout`. A cold refresh takes about 17 s, so the 120 s statement timeout below leaves room. Load files with real data are generated outside this repository; never commit them.

1. **Rebuild the CSVs.** The data owner reruns the rebuild and delivers the 8 base CSVs (`vessels_summary.csv`, `dropped_entries.csv`, `vessel_equipment.csv`, `dropped_equipment.csv`, `vessel_drawings.csv`, `vessel_emails.csv`, `possible_duplicates.csv`, `cleanup_log.csv`), plus `reference_extract.csv` for V3 and `v4_alias_extra.csv` and `v4_org_alias.csv` for V4 when those are refreshed too. If a vessel is removed from `vessels_summary.csv`, its rows in the child CSVs must be removed too, or V2 validation fails by design.

2. **Check free space (read-only).** In `psql`:
   ```sql
   select vessels.ves10_size_headroom();
   ```
   If `headroom_bytes` is low, see "Checking free database space before a refresh" below before staging.

3. **Generate the stage files under one batch_id.** From the repo on the Mac, with the CSV folders outside the repo:
   ```bash
   node scripts/vessels-v2-load.mjs --dir /path/to/rebuild-csvs --out /path/to/refresh-v2 --label "Vessels refresh YYYY-MM-DD"
   ```
   Copy the `batch_id` printed by that command, then generate the V3 and V4 stage files with the same id:
   ```bash
   node scripts/vessels-v3-load.mjs --file /path/to/v3-extract/reference_extract.csv --out /path/to/refresh-v3 --label "Vessels refresh YYYY-MM-DD" --batch-id <batch_id>
   node scripts/vessels-v4-load.mjs --dir /path/to/v4-extract --out /path/to/refresh-v4 --label "Vessels refresh YYYY-MM-DD" --batch-id <batch_id>
   ```
   Skip the V3 or V4 command if that extract is not part of this refresh. Each `load_psql.sql` starts with `-- STAGE ONLY`.

4. **Stage.** Kyle runs each generated driver himself:
   ```bash
   read -s PGURI
   ~/Applications/Postgres.app/Contents/Versions/latest/bin/psql "$PGURI" -X -P pager=off -v ON_ERROR_STOP=1 -f /path/to/refresh-v2/load_psql.sql
   ~/Applications/Postgres.app/Contents/Versions/latest/bin/psql "$PGURI" -X -P pager=off -v ON_ERROR_STOP=1 -f /path/to/refresh-v3/load_psql.sql
   ~/Applications/Postgres.app/Contents/Versions/latest/bin/psql "$PGURI" -X -P pager=off -v ON_ERROR_STOP=1 -f /path/to/refresh-v4/load_psql.sql
   unset PGURI
   ```
   Each driver ends by printing `staged_batch_id` and `batch_status = staged`. A driver refuses to stage if the batch is no longer `staged`, or if its own staging tables already hold rows for that batch.

5. **Dry run.** Save the statements below as a file outside the repo and run it with the same `psql` pattern:
   ```sql
   set statement_timeout = '120s';
   set lock_timeout = '10s';
   select vessels.ves10_run_refresh('<batch_id>'::uuid, '{"dry_run": true}'::jsonb);
   ```
   The dry run writes nothing and leaves staging rows in place. Continue only if `passed = true` and `validation_failures = []`. Review `counts`, `missing_vessels` and `storage`. The batch is refused if fewer than 1 vessel is staged, if more than 10% of active non-staff-edited vessels would go missing, or if the database plus the estimated growth would pass 470 MB.

6. **Apply.**
   ```sql
   set statement_timeout = '120s';
   set lock_timeout = '10s';
   select vessels.ves10_run_refresh('<batch_id>'::uuid);
   ```
   Expect `applied = true`, `passed = true` and `status = 'applied'`. A successful apply truncates all 10 staging tables. Re-running the same batch returns `already_applied = true` and changes nothing. Missing vessels are never deleted: they are redirected to a single active successor when `cleanup_log` names one, otherwise marked inactive.

7. **Read the report.**
   ```sql
   select vessels.ves10_get_report('<batch_id>'::uuid);
   ```
   Signed-in staff can also read `select public.vessel_refresh_report();` in the app.

8. **Roll back, only if needed.** Only the latest applied batch can be rolled back, because each successful apply keeps only the latest batch's snapshot.
   ```sql
   set statement_timeout = '120s';
   set lock_timeout = '10s';
   select vessels.ves10_rollback_refresh();
   ```
   Expect `status = 'rolled_back'` and `checksum_matched = true`. Staff-owned rows and later staff edits are kept.

9. **Clean up staging.** A successful apply already empties staging. If a dry run or a rejected batch left staging rows that will not be used, inspect them first, then run:
   ```sql
   select vessels.ves10_clear_staging();
   ```

**If something fails**

- **A `\copy` fails while staging:** the driver's transaction rolls back its copies. Remove only that staged batch, then stage again:
  ```sql
  delete from vessels.import_batch where id = '<batch_id>'::uuid and status = 'staged';
  ```
  If V3 or V4 fails after V2 staged under the same batch, this also removes the V2 staged rows, so stage all parts again.
- **The dry run fails or is rejected:** nothing was applied. Read `validation_failures`, fix the CSVs or free space, clear staging, and stage again with a new batch_id.
- **The apply stops with an error, a timeout, or `ves10_refresh_locked` (SQLSTATE 55P03):** the whole apply rolls back, so live data is unchanged and staging is kept. Wait if another refresh or rollback is running, then run the dry run again before retrying the apply.
- **The result is wrong after a successful apply:** roll back the latest batch (step 8) before any newer refresh is applied.

**Migration rollback:** running `schema/ves10_refresh_rollback.sql` removes the V10 tables, triggers, and functions and restores the exact V9 schema state (expect `v10_tables = 0`, `v10_functions = 0`, `v10_triggers = 0`). **Note:** migration rollback drops `vessels.refresh_snapshot` and `vessels.refresh_snapshot_row`, permanently deleting any retained rollback snapshot. V10 tests: `schema/tests/ves10_refresh.test.sql`, local throwaway PostgreSQL only.

### Vessels V10b: Inactive and Moved or removed labels

Release order: merge, wait for GitHub Pages to go green, hard-refresh the phones, then Kyle runs the SQL himself. V10 (`schema/ves10_refresh.sql`) must already be installed.

1. Kyle runs `schema/ves10b_labels.sql` in the Supabase SQL Editor. It adds the nullable column `vessels.document.missing_since_batch`. Existing documents start with no flag; the next successful refresh sets the flags.
2. The read-only after-check at the end of the file must return `missing_col = 1`, `v10b_functions = 2`, and true for `search_has_is_active`, `detail_has_moved_flag`, `search_auth_only`, `detail_auth_only`, `search_invoker_pinned`, and `detail_invoker_pinned`.

- **Inactive vessels:** search results and the detail page show the text label **Inactive**. Within each search tier, inactive vessels sort below active ones. Tiers do not change, so an exact hit stays exact. Merged vessels keep their existing redirects.
- **Moved or removed documents:** a successful applied refresh sets `missing_since_batch` on import documents whose path is absent from that batch, and keeps the first batch id while the document stays absent. The flag clears when the document reappears. No document is deleted. The flag does not change vessel `is_active` or staff `saved_document_id` links. The detail page shows **Moved or removed**, keeps Copy path, labels the SharePoint link, and sorts flagged documents after current ones. The batch report shows the total in `counts.documents_moved_or_removed`. Rolling back the latest batch restores the previous flags. Only the latest batch can be rolled back.
- **Outlook-only records:** these are checked by `source_key`, the key the importer uses for them. They are flagged only when that `source_key` is absent from the batch, because an Outlook-only record that disappears from the export is also missing from the rebuild. Their staff links stay as they are.
- **Partial loads:** if a batch stages no document paths, path-document flags are left unchanged. If a batch stages no Outlook-only rows, Outlook-only flags are left unchanged.
- **Lock:** refresh, rollback and staging cleanup take `LOCK TABLE vessels.refresh_snapshot IN EXCLUSIVE MODE NOWAIT` before doing anything else. Staff roles cannot lock that table, unlike the old advisory lock. Staff can still read reports, search and open vessel details during a refresh.
- **Loader:** the V2 loader and the refresh function cover the same 10 staging tables. Each analyzes a table only if `to_regclass()` finds it, so the V2 loader also works on a fresh V1+V2 database that does not yet have the V4 staging tables.
- **Snapshot access:** V10b removes all `service_role` privileges from `vessels.refresh_snapshot` and `vessels.refresh_snapshot_row`, so `service_role` cannot lock them and block a refresh. No Edge Function or repo script uses `service_role` on these tables. Run refresh, data rollback and staging cleanup as the table owner or `postgres`. Re-running V10 SQL re-grants the old privileges; re-run V10b afterward.
- **Timing:** plan for a cold refresh of about 17 s. Measured here: 8.75 s and 8.91 s; QA measured 16.7 s and 17.1 s. Use the higher figure when planning, and still follow the timeout guidance above.
- **Undo:** Kyle runs `schema/ves10b_labels_rollback.sql` to restore V10 exactly, including the V10 grants on the snapshot tables. This drops `missing_since_batch` and all of its flags. Reinstalled V10b starts with no flags. Undo V10b before undoing V10. Do not re-run `schema/ves10_refresh.sql` after V10b unless you then re-run V10b, because it replaces the refresh functions.
- V10b tests: `schema/tests/ves10b_labels.test.sql`, local throwaway PostgreSQL only, `tests/vessels-v10b-labels.test.mjs`, and the 375px mobile test `tests/vessels-v10b-mobile.test.mjs`.

##### Checking free database space before a refresh

Kyle can run this read-only check at any time, before loading staging data:

```sql
select vessels.ves10_size_headroom();
```

It returns `db_bytes`, `max_db_bytes` and `headroom_bytes`, plus `db_size`, `max_db_size` and `headroom_size`. Headroom is the cap minus the current database size and is negative if the database is over the cap. The default cap remains **470 MB** (`492830720` bytes). The same fields are returned by `ves10_run_refresh`, including `dry_run`, and by `public.vessel_refresh_report` and `ves10_get_report`. The refresh result measures the size at the end of that call; reports and the standalone check measure the current size. A custom `max_db_bytes` passed to a refresh applies to that refresh's result.

If headroom is low (for example, below 50 MB) or a dry run is rejected for `db_size_limit_exceeded`:

1. Do not apply the batch. If you have already loaded staging data, run `select vessels.ves10_clear_staging();` after inspecting it. This discards all staged rows, including the pending batch, so load the batch again afterward.
2. Run `select vessels.ves10_size_headroom();` again and find the largest tables with `select schemaname, relname, pg_size_pretty(pg_total_relation_size(format('%I.%I', schemaname, relname)::regclass)) as size from pg_stat_user_tables order by pg_total_relation_size(format('%I.%I', schemaname, relname)::regclass) desc limit 10;`.
3. Keep the rollback snapshot if you may still need to undo the latest refresh. Do not delete vessel, document or staff data just to free space. If space is still low, take a backup and have the owner compact bloated tables during downtime with `VACUUM FULL`, which locks each table while it runs, or move the Supabase project to a plan with more storage. Recheck the size after cleanup.
4. Reload the batch and run a dry run before applying. Keep `max_db_bytes` at its default; do not raise it to force a batch through on the 500 MB Free plan.

### Vessels V10c: QA fixes

Apply `schema/ves10c_qa_fixes.sql` after V10b (rollback: `schema/ves10c_qa_fixes_rollback.sql`, before rolling back V10b).

- **Saved email links (V9-6 / MF-2 / SF-2 / SF-4):** linked saved emails show their own masked title and their own `Moved or removed` flag (independent of the Outlook row's flag), must share a vessel with the Outlook row, and cannot be modified away from `doc_kind = 'email'` with a path while referenced. `document_count` and `documents_total` both count distinct visible documents for the vessel (counting each linked Outlook + saved-email pair once).
- **Outlook queries (V9-3 / SF-3 / V9-4):** internal double quotes inside `subject:"..."` are stripped identically in `ves2_apply_batch`, `vessel_detail`, and `outlookSearchText`. Accepted tradeoff: 2 real Outlook subjects contain identifier-like numbers that `mask_contact_text` masks as `[phone]`, so a copied search for those two subjects will not match verbatim.
- **Permissions & V8b alignment (SF-5 / V8b-a/b/c):** revokes `EXECUTE` on `vessels.ves10_size_headroom(bigint)` from `service_role`; aligns SQL and JS SharePoint map validation (C-collation ASCII case folding, JSON `null` map, strict prefixes); trims a bare name at the 2,000-character raw cut in `mask_contact_text`.

### Vessels V10d: retire the legacy apply, rollback and extract functions

Release order: merge, wait for GitHub Pages to go green, then Kyle runs the SQL himself. Migration run order: V10c, V10d, V10e. V10c must already be installed.

1. Kyle runs `schema/ves10d_retire_legacy.sql` himself, as-is, after QA passes and he approves. It drops nothing. It revokes EXECUTE on `vessels.ves2_apply_batch`, `vessels.ves2_rollback_batch`, `vessels.ves3_apply_ref_batch`, `vessels.ves3_rollback_batch`, `vessels.ves3_extract_from_archive`, `vessels.ves4_apply_batch` and `vessels.ves4_rollback_batch` from every role except the owner, including `service_role`. It saves the old grants in `vessels.ves10d_saved_grant`.
2. `ves10_run_refresh` is SECURITY INVOKER and calls the three legacy apply functions internally. Kyle runs it as the owner (`postgres.<project-ref>`), which keeps EXECUTE, so refresh still works. `service_role` could not run a refresh after V10b anyway, because it cannot lock `vessels.refresh_snapshot`.
3. The after-check at the end of the file returns one row: `legacy_functions = 7`, and true for `service_role_revoked`, `anon_authenticated_revoked`, `only_owner_can_execute`, `owner_can_execute`, `saved_grants_kept` and `refresh_present`.
4. To undo (before undoing V10c), Kyle runs `schema/ves10d_retire_legacy_rollback.sql`, which restores the exact saved grants and drops `vessels.ves10d_saved_grant`.
5. The pre-V10 rollback files are in `schema/archive/`. Do not run them; see `schema/archive/README.md`.

## CRM C3 run steps (Find by person SQL)

1. After QA passes, Kyle merges the PR. Merging does not run SQL.
2. **[Approval]** Kyle pastes `schema/crm3_person_search.sql` as-is into the Supabase SQL editor and runs it.
3. Run `schema/crm3_person_search_after_check.sql`. Expect `crm_person_search`, `prosecdef = false`, `anon_exec = false`, `service_exec = false`, `auth_exec = true`, pinned `search_path`, `helper_count = 6`, `new_crm_tables = 0`.
4. Undo with `schema/crm3_person_search_rollback.sql`.

## CRM C4 (Find by person screen)

After C3 SQL is applied, Customers → **Find by person**. Type 2 or more letters. Results are grouped Vessels / Jobs / Emails. Similar names stay under Did you mean.
