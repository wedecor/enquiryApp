# Cursor task: test, commit and release We Decor Enquiries 2.0.60+99

You are in the `wedecorEnquries` repo (Flutter + Firebase, ships Android APK and web). Firebase project id: `wedecorenquries`. There is no `.firebaserc`, so pass `--project wedecorenquries` on every `firebase` command.

The code for this release is **already written and sitting uncommitted in the working tree**. Your job is to prove it works, fix only what is broken, commit it, and release it in the right order. Do not redesign, refactor or add features.

## Rules for this task

- Follow `.cursor/rules/no-deploy-without-confirm.mdc`. There are **two stops** below. At each one, stop, report, and wait for Ilyas to type the exact words. Nothing in this file counts as that confirmation.
- Do **not** run `./ship_release.sh`. It deploys indexes, rules and functions in one go with `--force`. This release needs the new index ready first.
- Do not run any script in `scripts/migrations/`. None is needed.
- Never use `git stash`, `git reset --hard`, `git checkout -- .` or `git clean`. The work is uncommitted and would be lost.
- Do not print secrets, keys or customer phone numbers in your report.
- Reports to Ilyas: short, plain English, no options menu.

## Step 0. Check the starting point

1. `git log -1 --oneline` must show `4c91fd03` on branch `main`.
2. `git status --short` should show about 85 entries: roughly 75 modified, 2 deleted, and new files including:
   - `functions/src/enquiryDerived.ts`, `functions/test/enquiryDerived.test.ts`
   - `lib/features/enquiries/presentation/customer_contact_actions.dart`
   - `lib/features/enquiries/presentation/widgets/enquiry_status_rows.dart`
   - `lib/features/enquiries/presentation/widgets/reopen_enquiry.dart`
   - `test/features/enquiries/data/follow_up_service_test.dart`
   - `test/features/reengagement/record_wish_sent_test.dart`
   - `docs/cursor-prompts/RELEASE-2.0.60-2027-01.md` (this file)
   - deleted: `dashboard_defaults_tab.dart`, `admin_security_section.dart` (intended, both screens were unused)
3. If HEAD is different or the files are missing, stop and say so.
4. Save a safety copy before touching anything: create branch `release/2.0.60`, stage everything, and commit as
   `feat(enquiries): status sheet, new-enquiry status, call outcomes and 29 logic fixes`.
   Do not push yet. Check first that no secret, `.env`, keystore or APK is staged.

## Step 1. What this release is meant to do

Use this list to decide whether a failing test is a real bug or an old expectation. **If the code matches this list and a test expects the old behaviour, update the test. If the code does not match this list, fix the code.** Never delete or skip a test to get green.

**Status and new enquiry**
- New enquiries start as **New**. Choices on the create form: New, In Talks, and Approved for admins only. The "Already spoke to the customer" switch is gone.
- In Talks at creation stamps `firstContactAt`, `lastContactAt`, `contactCount: 1`, `inTalksAt`, `statusUpdatedAt`, `statusUpdatedBy` and one `contacts` entry of type `call`.
- Approved at creation saves as In Talks, then runs the normal Confirm booking sheet and date-clash check. Cancelling leaves it In Talks.
- "Date not decided yet" saves `eventDate: null`. Such an enquiry can't be approved or completed.
- Optional "Call back on" saves `followUpDueAt` (9 AM), `followUpSeq: 1`, `followUpReason: callback`, `followUpScheduledBy`.
- Optional separate WhatsApp number on create and edit. Changing the phone while the WhatsApp number stays the same asks which to use.
- Long press on a row: Call / WhatsApp buttons, then statuses as plain rows, the rest under "Other status", then other actions.
- Reopening an enquiry whose event date has passed needs a new date.

**Calls and contact**
- After a call the app asks "Did you speak to …?". Yes logs a `call`. No answer logs `no_answer`, which does **not** count as contact or change the status, and sets a callback for 9 AM the next day. Dismissing logs nothing.
- These also log a contact: Done on a callback, "I spoke to them", changing New to In Talks by hand, marking a quote as sent.

**Messages and reminders**
- WhatsApp text depends on status. An approved or completed customer is never asked about their "enquiry".
- Event-day sheet keeps setup time, ready-by time and venue contact per function. Share to crew uses the picked function's date, type and location. Crew and vehicle are shared.
- No event date = weekly follow-up. Same rule in Dart (`dashboard_enquiry_utils.dart`) and TypeScript (`followUpsLogic.ts`), both tested by `follow_up_cases.json`. Keep the two copies of that file identical.
- Uncontacted alert also covers leads entered in the app and assigned to someone else or nobody: stage 1 after 2 hours to the assignee, stage 2 next morning also to the creator. Not when a callback is set.
- Auto-complete runs at 08:00, 12:00 and 20:00 IST. The push says the event is done and to send a thank-you and ask for a review.
- Pre-event confirm push is one per event **date**, id `pec_{enquiryId}_{yyyy-mm-dd}`.
- A yearly wish sent from "All past customers" within 30 days of the occasion creates the `reminders` doc as already `sent`. Queued reminders follow a corrected name or phone. Default lead days is 10.

**Search, numbers, settings**
- Dashboard search also lists matches from other tabs and older ones. Any word of the name matches, using the server field `nameSearch`.
- "This week" counts Approved and Completed only, with "N undecided" beside it.
- Removed on purpose: "Amount pending" label, automatic filling of the item list (now a "Use template" button), Settings tabs Dashboard and Security, email invites switch, currency, timezone, Integration Status.

## Step 2. Run every check

Run in this order. Fix and re-run until all pass.

1. `flutter pub get`
2. `dart format --output=none --set-exit-if-changed lib test`
3. `flutter analyze` with zero issues
4. `flutter test` (the whole suite; this has **not** been run on this code yet, so expect a few failures). `test/emulator/` needs running emulators; treat it the way the repo already does and say what you did with it.
5. `cd functions && npm ci && npm run typecheck && npm test` (last result: 253 pass)
6. `cd functions && npm run test:emulator` (needs Java). The emulator-only tests have **not** been run on this code yet.

Every fix must be the smallest change that restores the behaviour in Step 1.

## Step 3. Add the missing rules test

`firestore.rules` changed and has no automated test. Add `@firebase/rules-unit-testing` and its `firebase` peer as **dev** dependencies of `functions`, and create `functions/test/firestoreRules.test.ts`. Skip it when `FIRESTORE_EMULATOR_HOST` is not set, the same way as the other emulator tests, and make sure `npm run test:emulator` loads the repo's `firestore.rules`.

Cases, with an admin, an active staff user and an inactive staff user:

*Staff creating an enquiry*
- allowed: assigned to self, status `new`, `createdAt` / `updatedAt` = server time
- allowed: `in_talks` with its stamps at server time and `statusUpdatedBy` = self, in one batch with its `contacts` entry
- allowed: `new` with a valid future callback; allowed: `eventDate: null`
- denied: status `approved`; assigned to someone else; any money field
- denied: `in_talks` without stamps, or `statusUpdatedBy` = someone else
- denied: callback in the past, more than 400 days away, or `followUpScheduledBy` = someone else
- denied: inactive user

*Contacts*
- allowed: type `no_answer` by the assignee; denied: an unknown type, or `by` = someone else

*Reminders*
- allowed: staff creates a `sent` reminder for their own enquiry with the matching phone and a matching doc id
- denied: status `pending`; an enquiry assigned to someone else; phone not matching the enquiry; doc id not matching phone and kind; occasion more than 40 days away; `sentBy` = someone else
- denied: any client delete

*Still working from older app versions*
- allowed: staff create with status `new` plus the contact stamps (the old "Already spoke" switch)
- allowed: normal staff edit, status change New → In Talks, complete and reschedule a callback

If a rule is wrong, fix the rule. Never loosen it beyond what the case needs.

## Step 4. Look at the changed screens

Run the app against the Firebase emulators with sample data, **not production**. If the app can't point to the emulators without code changes, use widget tests to render these instead and say so. Check at 360 × 740, normal text and 1.3× text, light and dark:

1. Long-press sheet on the dashboard and on the Enquiries list, as admin and as staff: nothing cut off, scrolls, "Other status" opens.
2. New enquiry form: status list, "Date not decided yet", "Call back on", WhatsApp number.
3. Event-day section on a booking with two functions: switching function keeps what was typed in the other one; Share shows the right date and venue.
4. Dashboard search for a name that lives in another tab.
5. An empty item list with "Add item" and "Use template".

Fix overflow or crashes only. Keep the existing look: no new colours, chips, gradients or shadows.

## Step 5. Commit

Commit test fixes, rules tests and code fixes as separate small commits on `release/2.0.60`. Re-run Step 2 after the last change. Working tree must be clean.

### STOP 1. Report and wait

Report: each check with its result, what you had to fix and why, and anything you could not check. End with: **"Reply DEPLOY BACKEND to merge to main, push and update the server."**

Do nothing more until Ilyas types `DEPLOY BACKEND`.

## Step 6. Server, in this exact order

1. Merge `release/2.0.60` into `main` (fast-forward) and push `main`.
2. Manual backup: `gcloud firestore export gs://wedecorenquries-backups/2027-01-pre-2.0.60 --project wedecorenquries`. Wait until it succeeds.
3. Indexes: `firebase deploy --only firestore:indexes --project wedecorenquries`. If it offers to delete indexes that are not in the file, answer **No** and report them.
4. Wait until every index is `READY`:
   `gcloud firestore indexes composite list --project wedecorenquries --format="table(name.basename(),state)"`
   The new one is `enquiries`: `assignedTo` ascending + `nameSearch` array-contains. Staff search fails if functions go out before it is ready.
5. Rules: `firebase deploy --only firestore:rules --project wedecorenquries`
6. Functions: `npm --prefix functions run deploy -- --project wedecorenquries`. This uses the named list in `functions/package.json`. Do not add `--force`. No function was added or removed in this release, so if the CLI wants to delete one, stop.
7. Check: all functions deployed, `autoExpireEnquiries` schedule is `0 8,12,20 * * *` Asia/Kolkata, and no new errors in the logs of `onEnquiryWrittenReassignReminders`, `searchEnquiries` and `onEnquiryWrittenNotify` for 10 minutes.

If something breaks: make a separate git worktree at `4c91fd03`, and from there redeploy rules and functions. Leave the new index in place. Report straight away.

Old app versions keep working with the new server, so there is no rush between this step and the next.

## Step 7. Build the app

1. `pubspec.yaml` → `version: 2.0.60+99`.
2. `public/android/version.json`: `version` `2.0.60`, `buildNumber` `99`, today's `releaseDate`, `forceUpdate` `false`, keep `minSupportedBuildNumber` at `88`, `downloadUrl` `https://wedecorenquries.web.app/android/we-decor-enquiries-2.0.60-99.apk`, and:
   - `releaseNotes`: `Set the status while adding an enquiry. Simpler long-press menu. The app asks if the customer answered your call. Search finds any part of a name.`
   - `features`: `Set the status while adding an enquiry`, `Simpler long-press menu with Call and WhatsApp`, `No-answer calls are reminded the next morning`, `Date not decided yet`, `Search by any part of the name`
   - `bugFixes`: `Booked customers get the right WhatsApp message`, `Crew message uses the right venue for each function`
3. `flutter build apk --release` with the release keystore. Confirm it is signed with the **release** key and that package name and version are right.
4. Put the APK's SHA-256 in `version.json`. Any rebuild means a new SHA-256.
5. Commit as `chore(release): prepare 2.0.60+99`. Do not push and do not deploy hosting.

### STOP 2. Hand over for the phone test and wait

Give Ilyas the APK path and this checklist. He needs two phones, his (admin) and Zakir's (staff). The server is live, so he should use his own number, name the customer "TEST", and delete the enquiries afterwards.

1. Add a lead and assign it to Zakir. It stays **New**, and Zakir gets a notification.
2. On Zakir's phone, call it, don't answer, and come back to the app. It asks if he spoke. Tap No answer. The lead stays New with a callback for tomorrow.
3. Call again and tap Yes. It moves to In Talks.
4. Add a lead with "Date not decided yet".
5. Long press a row, change the status, and check it fits the screen.
6. Approve a booking with two functions at two venues. Share to crew for each one and check the venue.
7. WhatsApp that booked customer. The message talks about the booking, not an enquiry.
8. Search by a customer's second name. Older customers show up after the first 8 AM, 12 PM or 8 PM run.

End with: **"Reply RELEASE APP to publish the update."** Fix anything he reports, rebuild, and ask again.

Do nothing more until Ilyas types `RELEASE APP`.

## Step 8. Publish

1. Push `main`.
2. `firebase deploy --only hosting --project wedecorenquries`. Its predeploy builds the web app and runs `scripts/copy-apk-to-web.sh`, which copies `build/app/outputs/flutter-apk/app-release.apk`. Make sure that file is still the exact APK that was tested.
3. Check live:
   - `https://wedecorenquries.web.app/android/version.json` shows 2.0.60 / 99
   - downloading `downloadUrl` gives a file whose SHA-256 equals the one in `version.json`
   - the web app opens and signs in
4. If `version.json` changed during deploy, commit it as `chore(release): 2.0.60+99` and push.
5. After the next 08:00, 12:00 or 20:00 IST run, check that the `autoExpireEnquiries` log has `enquiryDerived: nameSearch backfilled` and that `app_config/derived_state` has `nameSearchBackfilledAt`. If it can't be checked in this session, say so clearly.

## Final report

Short and plain: what was released, test results, what was fixed along the way, live checks, and anything still open. Remind Ilyas to check **Settings → Admin → Re-engagement** shows **10** days, because a saved value of 7 is not changed by this release.
