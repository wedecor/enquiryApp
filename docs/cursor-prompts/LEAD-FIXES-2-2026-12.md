# Cursor prompt — lead fixes, round 2 (website + We Decor Enquiries)

Continue on `feat/lead-fixes` in both repos. These came out of a review of round 1. Small changes only, one commit per numbered item. **Do not deploy, do not push, do not rewrite git history, do not write to live Firestore, do not touch EventOS files or `.env*`, do not change `firestore.rules`.** Don't ask me questions; list any choice you made in the summary.

## 1. Website: Enter still picks an option nobody chose

`components/contact/LocationField.tsx`, `components/contact/EventTypeCombobox.tsx`. The typed / arrow flags are only reset on focus, so these still fail (each one reproduced in a test):

- Location: type "Ja", delete it, Enter → picks the first area.
- Event: type "Wed", delete it, Enter → picks Haldi.
- Event: type "Wed", Enter (Wedding), tap the field again, Enter → changes Wedding to Haldi.
- Event: pick one, tap the clear ×, Enter → picks Haldi.

Fix: typing counts only while the box has text (`moved || (typed && text.trim() !== '')`), and both flags reset whenever an option is picked or the field is cleared. Add these four cases to `tests/unit/combobox-enter.test.ts`.

## 2. App: "Done" on a callback doesn't clear the reminder

Tapping Done clears the callback, but `isFollowUpDue` ignores `followUpLastCompletedAt`. If the event is within 10 days, or the last contact was 7+ days ago, the lead stays in the Follow Up tab and is pushed again the next morning.

Count `followUpLastCompletedAt` as a touch, alongside `lastContactAt` and `lastReminderSentAt`, in **both** `isOutsideQuietWindow` and `followUpLastTouchAt`, in **both** `functions/src/followUpsLogic.ts` and `dashboard_enquiry_utils.dart`. Leave `isCallbackOpen` alone.

Add to both copies of `follow_up_cases.json`, keeping them identical:

- Done today, event in 5 days → not due, no push.
- Done today, last contact 14 days ago, event in 60 days → not due, no push.
- Done 3 days ago, event in 5 days → due, push.
- Done 7 days ago, event in 60 days → due, push.

## 3. App: a finished callback still shows on the enquiry

`follow_up_section.dart` uses `info.isCallbackSet`, so after the customer has been contacted on or after the callback date the card still says "Call back 27 Dec" with a Done button. Use `isCallbackOpen(enquiryData)` for the card, so a finished callback goes back to the "Call back on…" button.

Also:

- On the event day "Change date" is shown but does nothing. Hide it when there is no later day to choose.
- The date picker allows events more than 400 days away, which the rules reject. Limit the last date to the earlier of the event day and 365 days from today.

Widget tests: contacted after the callback date shows "Call back on…"; an event today with an open callback shows Done but not Change date.

## 4. Functions: reminder order

`reminderGroup` in `functions/src/followUps.ts` re-reads the callback fields itself and counts a finished callback as a due one. Use `isCallbackOpen` plus the due time (export the existing helper) and remove the duplicate date parsing. Test: a finished callback sorts with the normal follow-ups.

## Finish

Run and report real output. Website: `npm run typecheck`, `npm run lint`, `npx vitest run`. Functions: `npm run build`, `npm run test:emulator`. Flutter: `flutter analyze`, `flutter test`. Confirm the two fixture files are identical.
