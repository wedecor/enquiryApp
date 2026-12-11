#!/usr/bin/env bash
# Create a daily Firestore backup schedule (7-day retention), idempotent.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

PROJECT_ID="${1:-}"
if [[ -z "${PROJECT_ID}" ]]; then
  if [[ -f .firebaserc ]]; then
    PROJECT_ID="$(
      python3 - <<'PY'
import json
try:
    data = json.load(open(".firebaserc"))
    print(data.get("projects", {}).get("default", "") or "")
except Exception:
    print("")
PY
    )"
  fi
fi
if [[ -z "${PROJECT_ID}" ]]; then
  PROJECT_ID="wedecorenquries"
fi

echo "Using project: ${PROJECT_ID}"
gcloud config set project "${PROJECT_ID}" >/dev/null

EXISTING_JSON="$(gcloud firestore backups schedules list --database='(default)' --format=json 2>/dev/null || echo '[]')"
HAS_DAILY="$(
  EXISTING_JSON="${EXISTING_JSON}" python3 - <<'PY'
import json, os
raw = os.environ.get("EXISTING_JSON") or "[]"
try:
    rows = json.loads(raw)
except Exception:
    rows = []
if not isinstance(rows, list):
    rows = []
for row in rows:
    rec = str(row.get("recurrence") or row.get("schedule") or "").upper()
    if "DAILY" in rec:
        print("yes")
        break
else:
    print("no")
PY
)"

if [[ "${HAS_DAILY}" == "yes" ]]; then
  echo "Daily Firestore backup schedule already exists:"
  gcloud firestore backups schedules list --database='(default)'
  exit 0
fi

gcloud firestore backups schedules create \
  --database='(default)' \
  --recurrence=daily \
  --retention=7d

gcloud firestore backups schedules list --database='(default)'
