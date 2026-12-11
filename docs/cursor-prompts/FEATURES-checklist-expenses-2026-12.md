# Cursor prompt — Event checklist, event-day sheet and expenses (Dec 2026)

**Run this only after `fix/all-2026-12` (docs/cursor-prompts/FIX-ALL-2026-12.md) is merged into `main`.** Branch from the updated `main` as `feat/event-ops-2026-12`.

You are working in the **We Decor Enquiries** repo: Flutter + Riverpod app in `lib/` (feature folders `lib/features/<feature>/{data,domain,presentation}`), Firebase Functions v2 TypeScript in `functions/src/` (region `asia-south1`, IST helpers in `istTime.ts`), Firestore rules `firestore.rules`, Storage rules `storage.rules`, rules tests `rules-tests/`, indexes `firestore.indexes.json`.

Read the whole prompt first. Build all three parts end to end. Do not ask me questions — when unclear, follow existing patterns and list your choices in the final summary. **EventOS is out of scope** — build everything here; do not touch `eventos*.ts`. Do not deploy or run `ship_release.sh`. One commit per part (1, 2, 3, then tests/docs).

## Ground rules
- Canonical statuses from `status_vocabulary.dart` / `statusVocabulary.ts`. "Booking" = canonical `approved` or `completed`.
- IST for all dates.
- Money (expenses, profit) is **admin-only**, exactly like `enquiries/{id}/financial/*` and `quotations/*` today. Staff must never read it — not in Firestore, not via a callable, not in a WhatsApp share they can trigger.
- Staff access to non-money parts follows the enquiry rule: admin, or `assignedTo == uid`.
- Reuse existing building blocks: dropdown management (`lib/features/admin/dropdowns`) for admin-edited lists, `EnquiryImageUploader` + `storage.rules` patterns for photos, `whatsapp_direct_share.dart` / `WhatsAppContacts` for sharing, existing enquiry history (`history` subcollection, `isValidHistoryEntry`), `AppTokens` / `lib/ui` primitives. No new colours or fonts.
- Every new collection gets rules + rules tests in the same commit.

---

## Part 1 — Event checklist

### What it does
On every **booking** (Approved/Completed) the details screen gets a **Checklist** section/tab: the things to carry and set up for this event.

- **Prefilled from a template for the event type** — NOT from the quotation. Templates are admin-managed in Settings → "Checklist templates" (one per event type value from the `eventTypes` dropdown, plus a "Default" template used when an event type has none).
- When a booking is first opened (or "Start checklist" tapped) and it has no checklist yet, create items from the template. Multi-function bookings: one checklist per booking, prefilled from the **main** function's event type; admin can "Add items from template…" for another type.
- Per event: add item, edit name/qty/note, remove item, reorder (drag). Removing a template item affects this event only.
- Each item: `name` (≤ 80), `qty` (int ≥ 1, default 1), `note` (≤ 200, optional), `status`: `todo → packed → loaded → setup → returned`, `updatedBy`, `updatedAt`, `order`.
- Tap cycles status forward; long-press shows all statuses + "Not needed" (`skipped`).
- Progress bar "12 / 20 packed" per stage.
- **Return check:** after the event day (IST) has passed, the section shows "N items not returned" for items at `setup` or `loaded` (never `skipped`/`returned`), with a red badge on the booking row in the Approved/Completed lists. Tapping a flagged item marks it returned. Optional "Mark all returned".
- **Save as template:** admin action — overwrite or create the template for this event type from the current list (names + qty + note, statuses reset).
- Who can do what: admin everything; assignee can tick statuses, add/edit/remove items on their own booking; only admins edit templates.

### Data
```
checklist_templates/{eventTypeValue}        // + "default"
  items: [{ name, qty, note }]  (≤ 150)
  updatedAt, updatedBy

enquiries/{id}/checklist/{itemId}
  name, qty, note, status, order, fromTemplate: bool,
  createdAt, createdBy, updatedAt, updatedBy
```
Stamp on the enquiry (server, via trigger on checklist writes): `checklistTotal`, `checklistDone` (status `returned` or `skipped`), `checklistUnreturned` (after event day) — used for list badges without reading subcollections. These are server-only fields (not client writable; rules test).

### Rules
- `checklist_templates`: read any active user; write admin only; validate item array size and field lengths.
- `enquiries/{id}/checklist/*`: read/write admin or assignee (use `get()` on the parent like `contacts`); validate keys `hasOnly`, lengths, `status in [...]`, `qty is int && qty >= 1 && qty <= 999`, `updatedBy == request.auth.uid`. Only when the parent is a booking (approved/completed raw values incl. legacy aliases).

---

## Part 2 — Event-day sheet

Same booking screen, section **Event day** (above Checklist):
- `setupStart` (time), `readyBy` (time) — per function for multi-function bookings (store on each function entry if `functions` exists, else top level).
- `crew` — multi-select of active users + free-text names (helpers not in the app), ≤ 15.
- `vehicle` (≤ 60), `venueContactName` (≤ 60), `venueContactPhone` (normalised like customer phone), `accessNotes` (≤ 500: lift, parking, no nails, power points…).
- Editable by admin and assignee. Store as a map `eventDay` on the enquiry; add `eventDay` to `staffEditableFields()` + `staff_editable_fields.dart` with validation in rules (map keys `hasOnly`, sizes).

### Share to crew (WhatsApp)
One button **"Share to crew"** on the booking: plain-text WhatsApp message (no money, ever):
```
*<Event type> — <Customer name>*
📅 <date>  ⏰ Setup <setupStart> · Ready by <readyBy>
📍 <location / area>  (Maps link if place coords exist)
👥 Crew: <names>   🚐 <vehicle>
☎️ Venue: <contact name> <phone>
📝 <access notes>

*Checklist* (<done>/<total>)
☐ Balloon arch ×1
☑ LED letters ×1
…
```
Use the existing share helper (opens WhatsApp chooser / share sheet, no fixed recipient). Skipped items omitted. Show a preview sheet before sharing with a "Copy" button.

### Dashboard
Approved tab rows show a small "Setup 2:00 PM" chip when `setupStart` is set, and the unreturned badge from Part 1.

---

## Part 3 — Expenses per event (admin only)

### What it does
Admins record what each event cost, and see the profit.
- Booking details → **Expenses** section (hidden for staff; not even an empty card).
- Add expense: `amount` (₹, > 0, ≤ 10,00,000), `category`, `paidTo` (≤ 80, optional), `date` (default today, IST), `mode` (`cash | upi | bank | card | other`), `note` (≤ 300), optional **bill photo** (one image, compressed with the existing uploader settings — keep quality readable).
- Categories are an admin-editable dropdown group `expenseCategories` seeded with: Flowers, Props & rental, Labour, Transport, Vendor / outsourced, Misc. (Use the existing dropdowns system so they appear in Settings → Dropdowns.)
- Edit / delete an expense (delete asks to confirm; deleting also deletes its bill photo).
- Summary card: **Charged** (from `financial/summary.totalCost`) − **Expenses** = **Profit**, and **Margin %**. If no total cost: show expenses only and "Add the booking amount to see profit".
- **Cancelled bookings** can also hold expenses (money already spent): Expenses section stays visible on `cancelled` if any expense exists or the booking was ever approved (`approvedAt` set). Their profit is negative (loss) and counts in analytics.
- **Nudge:** on a Completed booking with zero expenses, admin sees a banner "No expenses recorded for this event — add them" (dismissible per booking: `expensesNotNeeded: true` on `financial/summary`).

### Data
```
enquiries/{id}/expenses/{expenseId}
  amount: number, category: string, paidTo?, date: Timestamp, mode, note?,
  billPath?: string (storage path, not a URL), createdAt, createdBy, updatedAt, updatedBy

enquiries/{id}/financial/summary   (existing, admin-only)
  + expenseTotal: number, expenseCount: number,
    expenseByCategory: map<category, number>,
    profit: number | null   // totalCost − expenseTotal, null when no totalCost
    expensesUpdatedAt
```
- Function trigger `onExpenseWritten` (`onDocumentWritten("enquiries/{id}/expenses/{eid}")`) recomputes the totals from all expenses of that enquiry (idempotent, ≤ 300 docs) and merges into `financial/summary`. Also recompute `profit` when `financial/summary.totalCost` changes (guard against loops: only write when values differ).
- Bill photos: `storage.rules` path `enquiries/{enquiryId}/expenses/{fileName}` — **admin read/write only**, image types only, ≤ 5 MB. Show via a short-lived download (getDownloadURL is fine for admins; don't store the URL in Firestore).

### Rules
- `enquiries/{id}/expenses/*`: read/write **admin only**; validate keys `hasOnly`, `amount is number && amount > 0 && amount <= 1000000`, `mode in [...]`, string sizes, `createdBy/updatedBy == request.auth.uid`.
- `financial/summary` stays admin-only; the new fields are written by the function (Admin SDK). Client may write `expensesNotNeeded` only (admin).

### Analytics (admin Analytics screen — new "Profit" tab)
Over the selected date range (by event date), bookings that are completed, approved or cancelled-with-expenses:
- Total charged, total expenses, total profit, average margin %.
- Profit per month (bar), margin % by event type (bar, min 3 bookings to show), expenses by category (bar).
- "Bookings with no expenses recorded: N" (tap → list) so the numbers aren't silently flattering.
- Read from `financial/summary` (collection-group query on `financial`, admin only — check existing `/{path=**}/financial/{docId}` rule covers it) joined with the analytics enquiry cache. Follow the existing analytics data layer and incremental cache; add indexes if needed.

---

## Tests (all must pass)
- **Functions:** expense totals/profit recompute (add/edit/delete, no totalCost, cancelled loss, loop guard), checklist counters + unreturned after event day (IST boundary).
- **Rules:** staff cannot read/write expenses, bill photos or `financial/*`; assignee can read/write checklist of own booking but not others'; checklist only on bookings; templates admin-write; `eventDay` validation; server-only counters not client-writable.
- **Flutter:** checklist prefill from template / default, status cycling, return-check badge, save-as-template; event-day form + share text builder (pure function, golden string test, never contains money); expenses form validation, profit card (with/without total), nudge banner, staff sees no Expenses section; Profit analytics aggregations (pure functions).
- Run until green: `cd functions && npm run build && npm test`, rules tests, `flutter analyze` (0 issues), `flutter test`.

## Final summary I expect
1. What was built per part, files, and any choice you made where this prompt was unclear.
2. New collections, rules, storage paths, indexes, triggers.
3. Seed steps: create the `expenseCategories` dropdown group (script or first-run seed) and an initial "default" checklist template.
4. Deploy order: indexes → firestore + storage rules → functions → seed → app build.
5. A two-phone manual test (admin + staff): template → booking checklist → staff ticks → share to crew → return check; admin adds expenses with a bill photo → profit → Profit tab; staff confirms no money visible anywhere.
