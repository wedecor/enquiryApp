# Repo history cleanup (do not run lightly)

**Do not run these commands unless you intend to rewrite shared git history and force-push.** Coordinate with every clone first.

## Verified key exposure (2026-12)

Searches on this repository (`git log --all --full-history` for `*serviceAccountKey*`, `*service-account*`, `*adminsdk*.json`, and `git grep` for `BEGIN PRIVATE KEY` / `"private_key"` across revisions):

- **No service-account JSON key file was ever committed** (no path/commit/date hits for key filenames).
- `"private_key"` / `BEGIN PRIVATE KEY` strings that appear in history are **scanner regexes** in `scripts/security/exposure_scan.ts` and acknowledgements in `scripts/security/acknowledge.json`, not credentials.

A local `serviceAccountKey.json` may still exist on a developer machine (gitignored). Move it out of the project folder and rotate it — see `docs/SECRET_ROTATION_PLAYBOOK.md`.

## Recommended `git filter-repo` (APKs + defensive key paths)

Largest historical blobs are release APKs. Even though no key file was found in history, include key globs so a future accidental commit cannot linger:

```bash
# WARNING: rewrites history; requires force-push to every remote.
git filter-repo \
  --path android/app-release.apk \
  --path-glob 'release/*.apk' \
  --path-glob 'public/android/*.apk' \
  --path-glob 'public/internal/rc3/*.apk' \
  --path-glob '*serviceAccountKey*.json' \
  --path-glob '*-firebase-adminsdk-*.json' \
  --invert-paths
```

Scripts and CI must not load `./serviceAccountKey.json`. Use `scripts/lib/adminApp.ts` / `.mjs` (ADC or `GOOGLE_APPLICATION_CREDENTIALS` under `~/.config/wedecor/`).
