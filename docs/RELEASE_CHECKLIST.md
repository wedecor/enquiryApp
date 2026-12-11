# Release Checklist - We Decor Enquiries

## Pre-Release Verification

### 1. Code Quality Gates
```bash
# Analyze code (should have 0 errors)
flutter analyze

# Run all unit tests (should be 105+ passing)
flutter test

# Check test coverage (should be ≥30% for domain logic)
bash test/coverage.sh
```

### 2. Environment-Specific Builds

#### Development Build
```bash
flutter build apk --dart-define=APP_ENV=dev --dart-define=ENABLE_DEBUG_LOGS=true
```

#### Staging Build
```bash
flutter build apk --release \
  --dart-define=APP_ENV=staging \
  --dart-define=ENABLE_CRASHLYTICS=true \
  --dart-define=ENABLE_ANALYTICS=true
```

#### Production Build
```bash
flutter build apk --release \
  --dart-define=APP_ENV=prod \
  --dart-define=ENABLE_CRASHLYTICS=true \
  --dart-define=ENABLE_PERFORMANCE=true \
  --dart-define=ENABLE_ANALYTICS=true \
  --obfuscate \
  --split-debug-info=build/debug-info/
```

### 3. Platform-Specific Builds

#### Android
```bash
# APK for direct distribution
flutter build apk --release --dart-define=APP_ENV=prod

# App Bundle for Play Store (recommended)
flutter build appbundle --release --dart-define=APP_ENV=prod

# Verify signing
jarsigner -verify -verbose build/app/outputs/flutter-apk/app-release.apk
```

#### iOS (requires macOS)
```bash
# iOS release build
flutter build ios --release --dart-define=APP_ENV=prod

# Archive for App Store (in Xcode)
# 1. Open ios/Runner.xcworkspace in Xcode
# 2. Select "Any iOS Device" 
# 3. Product > Archive
# 4. Upload to App Store Connect
```

#### Web PWA
```bash
# Web build
flutter build web --release --dart-define=APP_ENV=prod

# Serve locally for testing
npx http-server build/web -p 3000

# Run Lighthouse audit
npx lighthouse http://localhost:3000 \
  --output html \
  --output-path build/lighthouse-report.html \
  --chrome-flags="--no-sandbox --headless"
```

### 4. Firebase Emulator Integration Tests
```bash
# Terminal 1: Start emulators
firebase emulators:start --only auth,firestore

# Terminal 2: Run integration tests
flutter test test/emulator/
```

### 5. Security Verification

#### Firestore Security Rules
```bash
# Test rules with emulator
firebase emulators:exec --only firestore "npm test" --project=your-project-id

# Deploy rules to staging first
firebase deploy --only firestore:rules --project=your-staging-project
```

#### Code Obfuscation Check
```bash
# Build with obfuscation
flutter build apk --release --obfuscate --split-debug-info=build/debug-info/

# Verify symbols are obfuscated (should see mangled names)
aapt dump badging build/app/outputs/flutter-apk/app-release.apk | grep -i activity
```

## Release Deployment

### Android (Google Play Store)

1. **Upload to Play Console**
   ```bash
   # Build app bundle
   flutter build appbundle --release --dart-define=APP_ENV=prod
   
   # Upload build/app/outputs/bundle/release/app-release.aab to Play Console
   ```

2. **Configure Store Listing**
   - App description and screenshots
   - Content rating questionnaire
   - Pricing and distribution
   - Privacy policy URL

3. **Release Management**
   - Internal testing → Closed testing → Open testing → Production
   - Staged rollout (start with 5-10%)

### iOS (Apple App Store)

1. **Archive and Upload**
   - Build in Xcode with Release scheme
   - Archive and upload to App Store Connect
   - Wait for processing completion

2. **App Store Connect Configuration**
   - App information and metadata
   - Screenshots for all device sizes
   - App review information
   - Pricing and availability

3. **Submit for Review**
   - Complete app review questionnaire
   - Submit for Apple review (7-14 days)

### Web (Firebase Hosting)

1. **Deploy to Firebase Hosting**
   ```bash
   # Build web
   flutter build web --release --dart-define=APP_ENV=prod
   
   # Deploy to Firebase
   firebase deploy --only hosting
   ```

2. **Custom Domain (Optional)**
   ```bash
   # Add custom domain in Firebase Console
   firebase hosting:channel:deploy live --only hosting
   ```

## Post-Release Monitoring

### 1. Crashlytics Dashboard
- Monitor crash-free users percentage (target: >99.5%)
- Review top crashes and fix in next release
- Set up alerts for crash rate spikes

### 2. Performance Monitoring
- App startup time (target: <3 seconds)
- Screen rendering performance
- Network request latency

### 3. Analytics Review
- User engagement metrics
- Feature adoption rates
- Conversion funnels

### 4. User Feedback
- App Store/Play Store reviews
- In-app feedback mechanisms
- Support ticket trends

## Backups

### Managed daily schedule (scripted)

`scripts/setup_firestore_backup.sh` creates a **managed** Firestore backup schedule
(`--recurrence=daily --retention=7d`). It does **not** define a GCS bucket name.

```bash
bash scripts/setup_firestore_backup.sh          # uses .firebaserc default or wedecorenquries
bash scripts/setup_firestore_backup.sh <project> # optional override
```

List schedules / backups:

```bash
gcloud firestore backups schedules list --database='(default)'
gcloud firestore backups list --database='(default)'
```

Restore from a managed backup (creates a **new** database; does not overwrite `(default)` in place):

```bash
gcloud firestore databases restore \
  --source-backup=projects/PROJECT/locations/LOCATION/backups/BACKUP_ID \
  --destination-database=restored-YYYYMMDD
```

### One-off manual GCS export (before write-mode migrations)

Because the schedule script has no GCS bucket, supply a bucket you control via
`$FIRESTORE_EXPORT_BUCKET` (do not invent a name in docs or scripts):

```bash
# Manual — set the bucket yourself (must already exist and allow firestore export).
: "${FIRESTORE_EXPORT_BUCKET:?Set FIRESTORE_EXPORT_BUCKET to your GCS bucket name}"
gcloud firestore export "gs://${FIRESTORE_EXPORT_BUCKET}/manual-$(date +%Y-%m-%d)"
```

Pass that same `gs://…` path to migrations as `--confirm-backup=…` when applying.

## Deploy order (remaining-2026-12 / production)

Do **not** skip ahead. Marked **manual** vs **scripted**.

1. **Rotate service-account key in IAM + delete the old key** — *manual*  
   IAM → Service Accounts → Keys. Move any local key to `~/.config/wedecor/` (never the repo). See `docs/SECRET_ROTATION_PLAYBOOK.md`.

2. **`gcloud auth application-default login` + set project** — *manual*  
   ```bash
   gcloud auth application-default login
   gcloud config set project wedecorenquries
   ```

3. **Backup setup + one manual export** — *scripted* schedule, *manual* export  
   ```bash
   bash scripts/setup_firestore_backup.sh
   : "${FIRESTORE_EXPORT_BUCKET:?Set FIRESTORE_EXPORT_BUCKET}"
   gcloud firestore export "gs://${FIRESTORE_EXPORT_BUCKET}/manual-$(date +%Y-%m-%d)"
   ```
   (`setup_firestore_backup.sh` has no GCS bucket; you supply `$FIRESTORE_EXPORT_BUCKET`.)

4. **TTL policy on `rate_limits.expireAt`** — *manual* (Console)  
   Firestore → Time-to-live → collection `rate_limits`, field `expireAt`.  
   Writers always set `expireAt` as a Firestore **Timestamp** (`functions/src/rateLimit.ts`).

5. **indexes → firestore + storage rules → functions** — *scripted*  
   ```bash
   firebase deploy --only firestore:indexes
   firebase deploy --only firestore:rules,storage
   cd functions && npm run deploy
   ```

6. **Migrations: dry-run → review → write with `--confirm-backup`** — *scripted*  
   ```bash
   npx tsx scripts/migrations/2026_12_renormalize_foreign_phones.ts
   npx tsx scripts/migrations/2026_12_renormalize_foreign_phones.ts --apply \
     --confirm-backup=gs://${FIRESTORE_EXPORT_BUCKET}/manual-YYYY-MM-DD
   npx tsx scripts/migrations/2026_12_image_urls_to_paths.ts
   npx tsx scripts/migrations/2026_12_image_urls_to_paths.ts --apply \
     --confirm-backup=gs://${FIRESTORE_EXPORT_BUCKET}/manual-YYYY-MM-DD
   ```
   Do **not** pass `--revoke-tokens` yet.

7. **App build (bump past `2.0.58+90`) → update every staff/admin phone** — *scripted* build, *manual* install  
   Bump `pubspec.yaml` version/build, ship APK/AAB, confirm all devices updated.

8. **Later: image migration with `--revoke-tokens`** — *scripted*, only after step 7  
   ```bash
   npx tsx scripts/migrations/2026_12_image_urls_to_paths.ts --apply \
     --confirm-backup=gs://${FIRESTORE_EXPORT_BUCKET}/manual-YYYY-MM-DD \
     --revoke-tokens
   ```

History size / accidental keys: `docs/REPO_HISTORY_CLEANUP.md` (do **not** run `filter-repo` without a force-push plan).

## Emergency Procedures

### Rollback Release
```bash
# Android: Use Play Console to halt rollout or rollback
# iOS: Use App Store Connect to remove from sale
# Web: Deploy previous version
firebase hosting:clone your-project:live your-project:previous-version
firebase deploy --only hosting
```

### Hotfix Process
1. Create hotfix branch from release tag
2. Apply minimal fix
3. Fast-track testing (critical path only)
4. Deploy with expedited review request

## Compliance Checklist

- [ ] Privacy policy updated and accessible
- [ ] Terms of service current
- [ ] GDPR consent mechanisms working
- [ ] App permissions justified and minimal
- [ ] Data retention policies implemented
- [ ] Security vulnerability scan completed
- [ ] Accessibility testing completed
- [ ] Performance benchmarks met

## Sign-off

- [ ] **Engineering Lead**: Code quality and testing complete
- [ ] **Product Manager**: Features and requirements verified  
- [ ] **QA Lead**: Testing strategy executed and passed
- [ ] **Security Team**: Security review completed
- [ ] **Legal Team**: Compliance requirements met
- [ ] **Release Manager**: Deployment plan approved

---

**Release Manager**: _________________ **Date**: _________

**Engineering Lead**: _________________ **Date**: _________
