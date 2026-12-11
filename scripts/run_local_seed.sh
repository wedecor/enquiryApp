#!/usr/bin/env sh
set -eu

echo "▶️  Local Firestore Seeding (UID → seed → verify)"

# Credentials: scripts/lib/adminApp.ts (GOOGLE_APPLICATION_CREDENTIALS, else gcloud ADC).
if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
  echo "✅ Using key: $GOOGLE_APPLICATION_CREDENTIALS"
else
  echo "✅ Using Application Default Credentials (gcloud auth application-default login)"
fi

echo "👤 Ensuring admin user + writing .env (ADMIN_UID, ADMIN_EMAIL)…"
npm run admin-uid

echo "🌱 Seeding Firestore…"
npm run seed

echo "🔍 Verifying…"
npm run verify-seed

echo "🎉 Done! Seeding + verification complete."

