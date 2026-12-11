# Cursor prompt — FIX-REMAINING Dec 2026 (We Decor Enquiries)

Repo: We Decor Enquiries (Flutter `lib/`, Functions `functions/src/` asia-south1, rules `firestore.rules`, `storage.rules`, rules tests `rules-tests/`, scripts `scripts/`). `main` is at 2.0.58+90 with FIX-ALL merged.

Branch `fix/remaining-2026-12` from `main`. Read the whole prompt first. Don't ask me questions — follow existing patterns and list choices in the summary. **Do not deploy, do not push, do not rewrite git history, do not touch EventOS files, do not change the Android applicationId.** One commit per item.

---

## 1. Notification trigger missing from the deploy script
`onEnquiryWrittenNotify` is exported from `functions/src/index.ts` but missing from `functions/package.json` `scripts.deploy`.
- Add it.
- Add a unit test `functions/test/deployList.test.ts` that parses `src/index.ts` exports and `package.json` deploy list and fails if any exported function is missing from the deploy list (or vice versa). So this can never drift again.

## 2. Restored enquiries and re-opted-in customers get their wishes back
Today a wish skipped (`enquiry_deleted`, `opted_out`) stays skipped forever, because the scheduler never overwrites an existing reminder doc.
- On restore from trash (enquiry doc re-created; detect with `onDocumentCreated("enquiries/{id}")` where `enquiries_trash/{id}` existed / or a `restoredAt` stamp the restore path writes — pick the cleaner one) → reminders of that enquiry with `status: skipped, skippedReason: enquiry_deleted` and `occasionDate >= today (IST)` go back to `pending` (clear skipped fields).
- In `setReengagementPref` when `noReminders` becomes `false` → reminders for that phone with `skippedReason: opted_out` and `occasionDate >= today` go back to `pending`.
- Never un-skip `cancelled` or `merged`. Shared helper next to `skipPendingReminders` (`unskipReminders`). Emulator tests.

## 3. Foreign phone numbers keep their country code
`normalizePhone` keeps the last 10 digits of anything longer, so `+44 7911 123456` and `+971 50 123 4567` lose their country code and can collide with Indian numbers.
New rule (identical in `functions/src/customers.ts` and `lib/core/utils/phone_normalizer.dart`, shared fixture JSON for both test suites):
1. digits only;
2. strip a leading `00`;
3. if the result has 12 digits starting with `91` → last 10 (Indian, +91);
4. if 11 digits starting with `0` → last 10 (Indian trunk 0);
5. if exactly 10 digits → keep (Indian mobile, unchanged);
6. if the original string started with `+` or `00` and is not covered above → keep all digits **with** the country code (e.g. `447911123456`);
7. anything else (> 10 digits, no `+`/`00`) → keep last 10 as today (legacy safety).
- Update every caller that compares phones (lookup, website leads, reminders, customer_prefs, search, WhatsApp digits — check `repairWhatsAppDigits` still produces the right wa.me number for foreign numbers).
- Migration `scripts/migrations/2026_12_renormalize_foreign_phones.ts` (dry-run default, `--apply`): for enquiries whose `customerPhone`/`whatsappNumber` starts with `+` or `00` and is not Indian, recompute `phoneNormalized`; also move matching `customer_prefs/{old}` → `{new}` and update `reminders.phoneNormalized`. Print every change in dry-run. Indian numbers must produce zero changes — assert that in the script.

## 4. Scripts stop needing the admin key file in the project folder
22 scripts read `serviceAccountKey.json` from the repo folder.
- Create `scripts/lib/adminApp.ts` (and `.mjs` twin for the .mjs scripts): initialise firebase-admin with, in order: `GOOGLE_APPLICATION_CREDENTIALS` if set → Application Default Credentials (`gcloud auth application-default login`) → error with a clear message. **Never** read `./serviceAccountKey.json` implicitly.
- Switch every script in `scripts/` that loads the key to this helper. Keep their CLI flags.
- `docs/SECRET_ROTATION_PLAYBOOK.md`: add "Running scripts" — `gcloud auth application-default login` + `gcloud config set project <id>`, or `export GOOGLE_APPLICATION_CREDENTIALS=~/.config/wedecor/serviceAccountKey.json`.
- In your final summary tell me to move the key out of the project folder to `~/.config/wedecor/` and to rotate it (create new key, delete old one in IAM) — I'll do that by hand.
- Add a check to `scripts/security/exposure_scan.ts` (or the existing secret scan) that fails if `serviceAccountKey.json` exists inside the repo folder.

## 5. Rate limiting on callables
No callable is rate-limited; App Check stays unenforced (the app is sideloaded, so Play Integrity would block real users — do not enforce it).
- `functions/src/rateLimit.ts`: per-uid fixed-window counter in `rate_limits/{uid}_{bucket}` (transaction, TTL field `expireAt`). Helper `await enforceRateLimit(db, uid, bucket, { max, windowSec })` → `HttpsError("resource-exhausted", "Too many requests, try again in a minute")`.
- Limits: `searchEnquiries` 60/min, `lookupCustomer` 60/min, `approvedOnDate` 60/min, places callables 60/min, `mergeDuplicateEnquiry` 20/min, `setReengagementPref` 30/min, `inviteUser` + `adminUpdateUser` 20/min. Unauthenticated `websiteLead`: per-IP 20/10min (it already has the shared secret; keep that).
- Rules: `rate_limits` — no client read/write. Add the TTL field note to the deploy summary (TTL policy on `rate_limits.expireAt`, I set it in console).
- Client: show the error message as a snackbar (existing error handling path).
- Tests: limit hit / window reset / different buckets independent.

## 6. Image links stop being permanent
Enquiry images are stored as `getDownloadURL` token URLs in `images[]`, which work forever for anyone who has the link.
- New uploads: store the **storage path** (`enquiries/{id}/images/{file}`) in a new `imagePaths[]` field instead of a URL; keep writing nothing new to `images[]`.
- Display: resolve paths to URLs on demand with `FirebaseStorage.ref(path).getDownloadURL()` behind a small cached provider (cache per session). Storage rules already restrict reads to admin/assignee, so the SDK fetch is authorised per user.
- Reading old docs: if `imagePaths` is empty, fall back to `images[]` URLs.
- Merge callable, edit diff, delete-image, quotation PDF, WhatsApp share and any other place that reads `images` must handle both.
- Migration `scripts/migrations/2026_12_image_urls_to_paths.ts` (dry-run default, `--apply`): derive the path from each URL (`/o/<encoded path>?`), write `imagePaths`, keep `images` untouched for now. Then **revoke the old tokens** only when run with `--revoke-tokens` (set new `firebaseStorageDownloadTokens` metadata per file) — separate flag, I'll run it after the app update is installed on every phone.
- Rules: `imagePaths` added to staff editable fields (both places) with validation (list, ≤ 30, each string ≤ 300, starts with `enquiries/` + this id). Rules tests.

## 7. Staff can create and edit enquiries (their own)
Decision: staff can log enquiries they take and fix details on their own enquiries.
- Create: rules allow staff to create when `assignedTo == request.auth.uid`, `createdBy == request.auth.uid`, status `new`, no money fields, no `financial` writes, keys limited to the create allowlist the admin form uses minus money/quote fields. App: staff see the "+" button; the form hides money, assignee (forced to self), source of truth for status (New only).
- Edit: staff get the edit form on enquiries assigned to them, without money, assignee, quote fields; save path = the Section D diff save, which already writes only changed fields; rules already restrict to `staffEditableFields()` — add any missing non-money fields the form edits (check name, phone, email, whatsapp, location + place fields, functions, guests, budget, notes, images/imagePaths, occasion fields) and mirror in `staff_editable_fields.dart`.
- Staff still cannot delete, merge, change assignee or touch money.
- Notifications: a staff-created enquiry notifies admins ("New enquiry by <name>").
- Rules tests: staff create self-assigned OK; staff create assigned to someone else / with money / status approved → denied; staff edit own OK, others denied, money denied.

## 8. Repo size
- `git gc --prune=now` (garbage tmp objects ~59 MB exist). Report `.git` size before/after.
- Report the 20 largest blobs in history (`git rev-list --objects --all | git cat-file --batch-check …`) with paths. **Do not rewrite history** — just give me the list and the exact `git filter-repo` command you'd recommend, with the warning that it needs a force-push.
- Make sure `build/`, `releases/`, `coverage/`, `*.apk`, `*.aab`, `backups/`, `serviceAccountKey*.json` are in `.gitignore`.

## 9. Daily backup script
Add `scripts/setup_firestore_backup.sh` that runs (with `set -euo pipefail`, project id from `.firebaserc` or `$1`):
```
gcloud firestore backups schedules create --database='(default)' --recurrence=daily --retention=7d
gcloud firestore backups schedules list --database='(default)'
```
It must be idempotent: if a daily schedule already exists, print it and exit 0. Add a "Backups" section to `docs/RELEASE_CHECKLIST.md` with this script and how to restore (`gcloud firestore databases restore …`).

---

## Not in scope (leave as is, mention in summary)
- Android applicationId `com.example.we_decor_enquiries`: changing it makes every phone install a second app and needs a new Firebase Android app + google-services.json. Separate planned change.
- App Check enforcement (sideloaded APK — see item 5).

## Tests (all must pass before you stop)
- `cd functions && npm test` and `npm run test:emulator`
- `cd rules-tests && npm run test:emulator` (+ storage suite)
- `flutter analyze` (0 issues), `flutter test`

## Final summary I expect
1. Per item: done / approach / files.
2. New functions + deploy list check result, new indexes, new collections (`rate_limits`) and TTL policy to set.
3. Migrations in run order, each dry-run first: foreign phones → image paths (no `--revoke-tokens` yet).
4. My manual steps: move + rotate the service-account key, `gcloud auth application-default login`, run the backup script, set TTL on `rate_limits.expireAt`, later run `--revoke-tokens`.
5. Deploy order: indexes → firestore + storage rules → functions → migrations → app build. Bump build number.
6. Two-phone checks for items 2, 3, 5, 6, 7.
