# Cursor prompt — lead fixes (website + We Decor Enquiries)

Two repos. **Enquiries:** this one (Functions `functions/src/`, Flutter `lib/`). **Website:** `~/Desktop/wedecorwebsite`.

Branch `feat/lead-fixes` from `feat/event-type-aliases` in each repo. Read the whole prompt first. Follow existing patterns, don't ask me questions, and list any choice you made in the summary. **Do not deploy, do not push, do not rewrite git history, do not write to live Firestore, do not touch EventOS files, do not touch `.env*`.** One commit per numbered item.

This replaces `SHORTEN-CONTACT-FORM-2026-12.md`. Ignore that file.

If the code doesn't match something written here, trust the code, and say so in the summary.

## Must not change

- The website event date stays a **mandatory date picker**.
- Every field the Flutter enquiry form makes mandatory stays mandatory. Nothing here relaxes app validation; item 5 tightens it.
- `functions/src/websiteLeads.ts` keeps rejecting a lead with no location. The website always sends one.
- "Bangalore" already counts as "location not known" in `enquiry_location.dart` and `firestore.rules`, so approval still asks for the real area. Leave both alone.
- Don't turn on `scheduledFollowUpsEnabled`. That old pipeline stays off.

---

# Part A — Website

## 1. Three things that wrongly reject an enquiry

`lib/services/leads/validators.ts` and `app/api/contact/route.ts`.

**a) Line breaks in the message.** `CONTROL_CHARS` includes `\n`, so pressing Enter in the message box fails with "Invalid characters". For `message` only, allow tab, `\n` and `\r`, and keep rejecting every other control character. All other fields keep the strict check.

**b) Blank location.** Make `location` optional in the schema (null, missing, empty or only spaces becomes null) and keep the length, control-character and script checks. In the route, use `data.location || data.area || 'Bangalore'`, so an older client that sends only `area` still works.

- `ContactForm` keeps sending null when it is blank, so the GA4 `event_area` stays undefined rather than becoming `other`.
- `LocationField`: label "Area or venue (optional)", drop `aria-required`, and change the hint to "Where in Bangalore is the event? Not sure yet? Leave it blank."

**c) Long page address.** A `pageUrl` over 500 characters (long `fbclid` or utm tags) rejects the whole enquiry, and the visitor only sees "Validation failed". Over the limit must become `undefined`, not an error. A short off-site URL is still rejected, as the existing test expects.

Tests: a multi-line message survives unchanged into the CRM payload; a NUL character is still rejected; null, `''`, spaces and missing location all reach the CRM payload as `Bangalore`; `area` alone is still used; a 900-character same-site URL is accepted. Update the existing test `requires a location`, which now describes the old behaviour.

## 2. Enter picks an option nobody chose

`components/contact/LocationField.tsx` and `components/contact/EventTypeCombobox.tsx`. Focusing the field opens the full list with `active = 0`, and Enter picks `options[active]`. So Enter, or "Go" on a phone keyboard, in an **empty** field picks the first area, or Haldi. The event field also does this when it is reopened with an event already chosen, because `effectiveQuery` becomes `''`.

Enter may pick a row only if the visitor has typed since focusing, or moved with the arrow keys. Otherwise Enter closes the list, changes nothing and does not submit the form. Mouse and touch picking stay as they are.

Tests, for both fields: Enter on an empty field selects nothing; Enter on the reopened event field keeps the current event; typing then Enter picks the first match; ArrowDown then Enter picks that row.

## 3. Check the date before sending

`ContactForm.tsx` checks name, phone and event in the browser, but a missing date is only caught by the server, and that uses up one of the visitor's 5 tries per 15 minutes. Add the date to `clientErrors` with the same text the server uses, "Choose your event date". Focus the first field with an error in form order; the date's id is `eventDate-trigger`.

---

# Part B — Enquiries

## 4. Free Facebook and Instagram clicks are marked as paid

`functions/src/websiteLeads.ts`. Facebook and Instagram add `fbclid` to ordinary clicks too, so it does not prove an ad.

- `isPaidClick`: true only for `gclid` or a paid `utm_medium`. Remove `fbclid`.
- `deriveSourceValue` order: known `utm_source`, then the referrer host, then `fbclid` as a last guess (`instagram`), then `google_website`.
- Fix the doc comments to match.

| Visit | Source | Paid |
|---|---|---|
| `fbclid`, referrer `l.facebook.com` | facebook | no |
| `fbclid`, referrer `l.instagram.com` | instagram | no |
| `fbclid` only | instagram | no |
| `fbclid`, `utm_source=fb`, `utm_medium=paid` | facebook | yes |
| `fbclid`, `utm_source=ig`, `utm_medium=paid` | instagram | yes |
| `fbclid`, `utm_source=an`, `utm_medium=paid` | instagram | yes |
| referrer `www.google.com` | google_website | no |

Test every row. The existing test "fbclid with no utm tags resolves to instagram and paid" is the bug; change it to not paid.

## 5. Lead Source starts empty

`lib/features/enquiries/presentation/widgets/form/enquiry_form_persistence.dart` starts with `_selectedSource = 'instagram'`, so any lead where nobody changes it is counted as Instagram. Make it `String?` starting as null. The dropdown already has a "Please select a lead source" validator; make sure it blocks saving.

- Prefill ("Add another event") and edit mode still load the stored source.
- An old enquiry with no stored source shows empty and must be chosen on save. Never fill in Instagram.
- Don't change existing records.

Tests: a new form has no source and won't save until one is picked; prefill keeps its source; edit hydrates the stored source; edit with no stored source is empty.

## 6. Weekly reminder for events more than 10 days away

Today `isFollowUpDue` returns false when the event is 11 or more days away, so those leads never appear in the Follow Up tab or the 10:00 push.

The rule exists twice and must stay identical: `functions/src/followUpsLogic.ts` and `lib/features/dashboard/presentation/widgets/dashboard_enquiry_utils.dart`. The shared cases are in `functions/test/fixtures/follow_up_cases.json` and `test/fixtures/follow_up_cases.json`; update both copies identically.

New rule for New / In Talks, after all existing checks:

- Event 0–10 days away: exactly as now.
- Event 11+ days away: due when the last touch was **7 or more IST calendar days ago**. Last touch is the later of `lastContactAt` and `lastReminderSentAt`; if neither exists, `createdAt`; if that is missing too, not due.

It stays in the Follow Up tab until someone contacts the customer. The **push** for these goes out only when the days since last touch are an exact multiple of 7 (7, 14, 21…), so it is weekly and not daily. Put that in a separate pure function and don't add a new Firestore field. Pushes for events within 10 days don't change.

`functions/src/followUps.ts`, daily job:

- The query stops at `FOLLOW_UP_EVENT_QUERY_DAYS = 41` days. Remove the upper limit for New / In Talks. The existing `statusValue` + `eventDate` index covers it.
- Only the first 5 matches per person get their own push, and approved "confirm timing & venue" ones are added **last**, so they can be pushed out of the 5. Order them: approved confirmations, then due callbacks (item 7), then events within 10 days, then far-off events. Nearest event first within each group.
- The summary text says "within 10 days". Make it `N more enquiries need a follow-up`.

App text that becomes wrong:

- `dashboard_today_section.dart`: note `Event in 10 days` → `Due now`.
- `admin_notification_section.dart`: the "Follow-up every" tile describes the old pipeline, which is off. Remove the tile and its dialog, keep the stored `reminderDaysDefault` field, and describe the real rule under "Automatic follow-ups": daily 10 AM within 10 days of the event, weekly before that.

Shared cases to add: 11 and 60 days away with last touch 6 days ago (not due), 7 (due, push), 8 (due, no push), 14 (due, push); no contact so `createdAt` is used; 10 days away unchanged. Emulator tests: an event 60 days away is pushed; with 6 near events and 1 approved confirmation, the confirmation gets its own push. Replace the emulator test "+11 day events are not matched".

## 7. "Call back on" date

The code exists but no screen uses it: `follow_up_section.dart`, `follow_up_service.dart`, `domain/follow_up.dart`, and the rule in `firestore.rules` (`isFollowUpReschedule`, `isFollowUpCompletion`). Reuse it. The rules should need no change; if you think they do, stop and tell me why instead of editing them.

**Screen.** Show the section in `enquiry_details_body.dart` for New / In Talks, to admins and the assigned staff member, right after `EventDetailsSection`.

- No callback set: one button, **Call back on…**
- Callback set: the date, the note, **Done** and **Change date**.
- Date only, no time picker, because the push runs once a day at 10:00. Save it as 09:00 IST on that day. Earliest is tomorrow, latest is the event day. If the event is today, hide the button. Keep the optional note.
- Only `callback` and `manual` count as set. Some old records may hold a leftover `followUpDueAt` with reason `auto`; treat those as not set, or they will show as overdue.

**Rule, in both copies of `isFollowUpDue`:**

- A callback is *open* when `followUpDueAt` is set, the reason is `callback` or `manual`, and there has been no `lastContactAt` or `lastReminderSentAt` at or after `followUpDueAt`.
- Open and in the future: not due. Open and reached: due.
- Check this **before** the 48-hour quiet window. Today the quiet window is checked first, so "call me tomorrow", set during a call, stays hidden for two days.
- Once the customer is contacted after the callback date, the callback is finished and the normal rule applies. Today it would come back every 48 hours forever.
- Merged, closed and past-event enquiries are still never due.

A due callback pushes daily until someone contacts the customer or taps Done. Title `Call back {customer}`, with the note in the body.

Shared cases: contacted today with a callback tomorrow, checked tomorrow (due); callback reached for an event 60 days away (due, push); callback in the future for an event 5 days away (not due); contacted after the callback date (normal rule); leftover `auto` date in the past (normal rule). Widget tests: button hidden for approved and closed enquiries; a leftover `auto` date shows as no callback.

---

## Finish

Run and report real output:

- Website: `npm run typecheck`, `npm run lint`, `npx vitest run`.
- Functions: `npm run build`, `npm run test:emulator`. If the emulator can't run, say which tests were skipped.
- Flutter: `flutter analyze`, `flutter test`.

In the summary: each item with files and one line, test counts, anything you did differently, and anything you could not verify. Then list what is left for me, in this order, without doing any of it:

1. Merge the Enquiries branch and deploy functions.
2. Alias seed script: dry run, then `--apply`.
3. Build and install the new app version on every phone. Until then, reminders for far-off events arrive but the Follow Up tab won't list them.
4. Merge and deploy the website.

No Vercel variables need changing. The website is already connected to the app.
