# Physical count tool (phone / iPad)

**Shelved (Nov 2026).** The count tool is shelved. `count.html` only redirects to the shop home (`?view=dashboard`). It cannot read or write stock. The notes below are history from before it was shelved.

Fast shelf count for the parts room. It is **not** the live inventory app. Opening it requires the same sign-in as the inventory app. It still does not write Supabase. When you finish, export JSON and import it in the web app.

| | |
|--|--|
| Tool | `count.html` — after a push: https://inventory.inmarsystems.com/count.html |
| Catalog | The live inventory, read after sign-in — part # / name / source / category / prices / app qty (lookup only). No public catalog file (BUG-041) |
| Live app | https://inventory.inmarsystems.com/ → **More → Import JSON** |

---

## Prepare the iPad (do this once, on Wi‑Fi)

**Best path:** put the tool on GitHub Pages, then open it in Safari. Opening a local HTML file from the Files app is clumsy on iPad.

### A. Get the files onto Pages (Mac)

The tool is `public/count.html`. It is already on GitHub Pages. On the iPad open:

`https://inventory.inmarsystems.com/count.html`

(After a new push, Pages can take 1–2 minutes. Hard-refresh if you still see the old site.)

### B. First launch on the iPad (Safari)

1. Open the URL above in **Safari or Chrome** (not a Files preview). Pick **one** browser and stay in it for the whole count — drafts do not sync between Safari and Chrome.
2. Confirm search finds known parts (try `belt` or `1588`). If search is empty, check you are signed in and online, then reload. (**Load catalog file…** still takes a private catalog JSON from Files.)
3. **Add to Home Screen:**
   - **Safari:** Share → **Add to Home Screen** → name it `Parts count`.
   - **Chrome:** Share → **Add to Home Screen** (or Chrome’s menu). Open that icon later, not a new blank Chrome tab to a different URL.
4. Drafts are saved **in that browser only**. Clearing that browser’s data, using Incognito/Private, or switching browsers mid-count will lose or hide the draft.

### C. Optional: same Wi‑Fi from your Mac (if not using Pages)

On the Mac, in the project folder:

```bash
cd "/Users/kylegrantham/Inmar Parts Inventory"
python3 -m http.server 8000
```

On the iPad, open `http://YOUR-MAC-LAN-IP:8000/count.html`. Fine for a test; Pages is better for a real walk-through.

---

## During the count

1. Tap **Rename** → e.g. `Parts room 2026-08-14`.
2. Search a name or part # → tap the match → enter **shelf qty** → **Save line**.  
   Catalog / live-app **name, notes, source, category, location, and prices** fill in so you can keep or edit them. Shelf **qty** is always what you type (old app qty is shown only as a reference).
3. **+ New part** for something not in the catalog (`Generic, specific…`, no spaces in the part #).
4. On any saved line, tap **Edit** to change name, qty, source, prices, or notes. Searching a part already in the count opens that line to edit.
5. Draft **auto-saves on this iPad**. Tap **Save draft** if you want a confirmation toast.
6. You can lock the iPad or switch apps. Re-open the **same Home Screen icon** and the draft should still be there.
7. **End of each day:** tap **Backup file…** and AirDrop / save to Files. A multi-day count is not safe with only the on-device draft.

Do **not** use Private / Incognito. Do **not** clear Safari or Chrome website data until you have a backup file. A lost or wiped iPad cannot recover an un-backed-up draft.

**Restore:** **Restore backup…** and pick a `*-backup.json` (or a previously exported count JSON).

---

## When you are finished

1. On the iPad, tap **Export JSON**. Safari saves a file like `Parts_room_2026-08-14.json` (Files → Downloads, or the share sheet).
2. Get that file to wherever you import from (AirDrop to Mac, iCloud Drive, email to yourself).
3. Open the **live inventory app**: https://inventory.inmarsystems.com/
4. Sign in (five shop accounts). Select your name on the unlock screen. There is no header name dropdown.
5. **More → Import JSON** → pick the exported file.
6. Confirm the import. The app **creates new part numbers only**.

**Existing part numbers in Supabase are skipped.** Qty on those rows is **not** updated. Use this export to load a **clean** list (empty database, or only PNs that are not already in the app). If the 609 old rows are still live and you want this count to be the new truth, export a backup from **More** first, then **Clear all inventory…**, then import the count JSON.

After import, the live app owns pricing: **sell $** = list × sell factor, rounded **up to the next $5**; **buy $** for Wynn and Alu = list × **exchange rate** − 30%; **FFS buy $** = € list × EUR rate, rounded to cents, with no discount (Wynn £, FFS €, Alu kr). Use **More** to set/apply sell factors and FX rates.

7. Spot-check Home: names, sources, qtys. Then print labels from the **Labels** tab when you are ready.
8. Keep the exported JSON as the archive of that count. You can **Clear this count…** on the iPad after you know the import succeeded (two confirms). That only wipes the iPad draft.

---

## If something goes wrong

| Problem | What to do |
|---------|------------|
| Search finds nothing | Sign in, get online, reload. Confirm you opened the Pages URL, not a Files preview |
| Draft disappeared | Wrong browser / Private mode / Safari data cleared. No server copy exists |
| Import added 0 / skipped all | Those part numbers already exist in the live app |
| Export button does nothing | Add at least one saved line; fix any red validation on the line first |

## Naming (enforced)

`Generic, specific, more specific…`

| Good | Bad |
|------|-----|
| `Blade, Artic 800mm` | `800mm Articulated Blade` |
| `Motor, Parv 65, 115VAC` | `Wynn Motor 65` |
| `Belt, Vee A52` | `A52 V-belt` |

Pick the **generic type** from the list (or add one on purpose). The tool blocks names that start with a brand (Wynn, FFS, Siemens, …).

Label tip: keep names ≤ **32** characters when you can. Longer names save but get clipped on DK-1201 labels.

## Part numbers (enforced)

- Required, unique in this count
- **No spaces** (stripped as you type)
- Max **40** characters (same as the web app form)
- Placeholders must include `PLACEHOLDER` if the real PN is unknown (web app convention)

## Export JSON (web app import)

Array of objects. Fields the live app already accepts:

```json
[
  {
    "part_number": "1279-553-800",
    "name": "Blade, Artic 800mm",
    "qty": 4,
    "qty_used": 0,
    "reorder_level": 0,
    "source": "Wynn",
    "category": "Blade",
    "location": "Shelf A-3",
    "buy_price": null,
    "sell_price": 163.22,
    "notes": null,
    "exclude_from_valuation": false,
    "list_price": 63.14,
    "list_currency": "GBP"
  }
]
```

Optional extras the app ignores if columns are missing: `list_price`, `list_currency`, `exclude_from_valuation`, `qty_used`.  
`barcode` is omitted — the web app generates a stable label ID on import. Reorder defaults to **0** in the live app if omitted.

`qty` is **what you counted**. Old spreadsheet quantities are never written into the export.

## Catalog vs your count

The catalog is the live `inventory` table, read after sign-in (BUG-041). The old `count-seed.json` (built from the Wynn 2026 catalog and the consolidated sheet) is no longer on the site.

With a loaded catalog file, if the catalog name disagrees with an old sheet, the form shows a **note** and you choose. Nothing is overwritten silently.

Old sheet qty is **not** trusted. You always type the shelf count.

## Offline

After the catalog has loaded once while signed in, search and draft work without a network. **Sign out** clears that saved catalog on the phone. Export still just downloads a file.

## Clear

**Clear this count…** wipes the draft on this device only (two confirms). It does not touch Supabase or the live app.

---

*Last updated: 2026-10-22 — BUG-041: the count tool reads its parts catalog from the live inventory after sign-in; count-seed.json is off the site (a build check refuses it). 2026-09-01: count tool live on Pages; after import, live app uses FX for buy (not sell factor).*
