# Cursor prompt — website lead attribution (We Decor Enquiries + website)

Two repos. **Enquiries:** this one (Functions `functions/src/` asia-south1, Flutter `lib/`, tests `functions/test/`). **Website:** `~/Desktop/wedecorwebsite` (Next.js 15, lead pipeline in `lib/services/leads/`, unit tests `tests/unit/`, vitest).

Branch `feat/website-attribution` in each repo. Read the whole prompt first. Don't ask me questions — follow existing patterns and list your choices in the summary. **Do not deploy, do not push, do not rewrite git history, do not touch EventOS files.** One commit per item.

Background, already verified — don't re-derive it:

- The website sends campaign tags on every form submission. `buildCrmPayload()` in `lib/services/leads/notifications.ts` passes `metadata: lead.metadata`, and that includes `attribution` with `landingPage`, `referrer`, `utmSource`, `utmMedium`, `utmCampaign`, `utmTerm`, `utmContent`, `gclid`, `fbclid`.
- `functions/src/websiteLeads.ts` throws it away. The payload type at line 64 is `metadata?: { pageUrl?: unknown }` and `parseWebsiteLead` reads only `pageUrl`.
- `SOURCE_VALUE` is hardcoded to `"google_website"` (line 26) and written at lines 375–377, so a lead from a paid Instagram ad is indistinguishable from one that came from a Google search.
- Our Meta ads set `utm_source=facebook`, `utm_medium=paid`, `utm_campaign=occasions_dec26`, and `utm_content` per creative (`haldi`, `engagement`, `reception`, `babyshower`).

---

## 1. Carry attribution through `websiteLead` and derive the source from it

`functions/src/websiteLeads.ts`.

- Widen `WebsiteLeadPayload.metadata` to `{ pageUrl?: unknown; attribution?: unknown }` and parse attribution into `ParsedWebsiteLead` as a typed `WebsiteAttribution | null`. Every field is `string | null`; anything that isn't a string becomes null; cap each at 500 chars with the existing `str()`.
- New exported pure helpers in the same file (they must be unit-testable without Firestore):
  - `isPaidClick(a: WebsiteAttribution | null): boolean` — true when `gclid` or `fbclid` is present, or `utm_medium` (lowercased, trimmed) is one of `paid`, `cpc`, `ppc`, `ads`, `paid_social`, `paidsocial`, `social_paid`.
  - `deriveSourceValue(a: WebsiteAttribution | null): string` — `facebook` when `utm_source` is `facebook`/`fb`; `instagram` when `utm_source` is `instagram`/`ig`/`meta` or `fbclid` is set; otherwise fall back to the referrer host (`instagram.` → `instagram`, `facebook.` → `facebook`); otherwise `google_website`.
  - `describeAttribution(a): string` — one line for humans, e.g. `Paid click · facebook / paid · occasions_dec26 · haldi`, empty string when there is nothing to say.
- **The derived value must already exist in `dropdowns/sources/items`.** Today that is `app, facebook, google_website, instagram, other, referral, walk_in, whatsapp`. Resolve the label the same way `sourceLabel()` does now — look it up by `value`, fall back to a constant. Generalise `sourceLabel(db)` to `sourceLabel(db, value)` rather than adding a second function. If the value isn't in the collection, use `google_website` so the app never shows an unknown chip.
- In `buildEnquiryDoc`, replace the hardcoded `SOURCE_VALUE` with the derived value, and add:
  - `attribution` — the parsed map plus `isPaid: boolean`, omitted entirely when attribution is null (keep the existing `...(x ? {} : {})` style so we don't write nulls).
  - `attributionLabel` — the `describeAttribution` string, omitted when empty.
- Leave `createdBy: "system:website"` and the `web_{externalId}` doc id alone. They're the two things that already work for telling website leads apart.

Tests in `functions/test/` alongside the existing ones: the Meta-ad case above resolves to `facebook` + `isPaid: true`; a bare visit resolves to `google_website` + `isPaid: false`; `fbclid` with no utm tags resolves to `instagram` + paid; organic Instagram referrer resolves to `instagram` + **not** paid; a derived value missing from the dropdown falls back to `google_website`; casing and whitespace don't matter.

## 2. Show it in the app

Flutter, enquiry detail. Where the source chip is rendered, show `attributionLabel` underneath it when the field is present — small, secondary text, no new screen. The point is that someone looking at an enquiry can see it came from an ad and which creative. Follow whatever the existing detail screen does for optional secondary lines. Widget test.

## 3. Fix the event-type lists so the website stops sending values we don't have

Three lists disagree today: `DEFAULT_EVENT_TYPES` in `websiteLeads.ts` has 6, the website's `FALLBACK_EVENT_TYPES` has 19, Firestore `dropdowns/event_types/items` has 44.

`matchEventType` slugs both sides, so these 7 website values currently fall through to **Others**:

| Website sends | We actually have |
|---|---|
| `walima` | `valima` |
| `mehndi` | `mehendi` |
| `housewarming` | `house_warming` |
| `car_decoration` | `car_decor` |
| `bridal_room` | `room_decor` |
| `balloon_decoration` | *(nothing)* |
| `garlands_bouquets` | *(nothing)* |

In the **website** repo, correct the five that have a real equivalent in `lib/services/leads/eventTypeOptions.ts` so the fallback list sends values we recognise. Leave `balloon_decoration` and `garlands_bouquets` as they are — they're genuine services, they just aren't event types, and "Others" with the note is the right outcome. Fix the comment at the top of that constant: it claims to mirror `DropdownDefaults.eventTypes`, which is a 6-item list, so the claim is wrong either way. Say what it actually is — a static fallback for when `LEAD_OPTIONS_URL` is unset.

Add a unit test in the website repo that fails if a fallback value isn't in a checked-in snapshot of our event-type values, so this can't drift again. Put the snapshot next to the test with a comment saying where it came from.

## 4. Stale comment

`functions/src/websiteLeads.ts` line 125 says "Website intake no longer asks for a number". The website's validator requires phone. Correct it.

---

In the final summary: list each change with file and one line, the test results for both repos.

> Correction, 26 Dec 2026: an earlier version said the webhook variables were unset in Vercel. That was wrong. The website already delivers leads to `websiteLead`. The `fbclid` = paid rule in this prompt was also wrong; see `LEAD-FIXES-2026-12.md`.
