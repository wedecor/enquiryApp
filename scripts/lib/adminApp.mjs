/**
 * firebase-admin for .mjs / .js scripts. Keep in sync with adminApp.ts.
 *
 * Credentials, in order:
 *   1. GOOGLE_APPLICATION_CREDENTIALS (path to a key file outside the project,
 *      e.g. ~/.config/wedecor/serviceAccountKey.json);
 *   2. Application Default Credentials (`gcloud auth application-default login`);
 *   3. otherwise a clear error.
 * `./serviceAccountKey.json` in the project folder is never read implicitly.
 * With FIRESTORE_EMULATOR_HOST / FIREBASE_AUTH_EMULATOR_HOST set, no credentials are needed.
 *
 * See docs/SECRET_ROTATION_PLAYBOOK.md → "Running scripts".
 */
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, relative, resolve, isAbsolute } from "node:path";
import { fileURLToPath } from "node:url";
import { applicationDefault, getApp, getApps, initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";

export const DEFAULT_PROJECT_ID = "wedecorenquries";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..");

const HELP = `Firebase admin credentials not found. Use one of:
  1) gcloud auth application-default login
     gcloud config set project ${DEFAULT_PROJECT_ID}
  2) export GOOGLE_APPLICATION_CREDENTIALS=~/.config/wedecor/serviceAccountKey.json
A serviceAccountKey.json in the project folder is never used automatically.
See docs/SECRET_ROTATION_PLAYBOOK.md ("Running scripts").`;

export class AdminCredentialsError extends Error {
  constructor(message) {
    super(message);
    this.name = "AdminCredentialsError";
  }
}

function projectId() {
  return process.env.GOOGLE_CLOUD_PROJECT || process.env.GCLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || DEFAULT_PROJECT_ID;
}

function expandHome(p) {
  return p === "~" || p.startsWith("~/") ? join(homedir(), p.slice(1)) : p;
}

/** gcloud's ADC file (`gcloud auth application-default login`). */
function adcFileExists() {
  const configDir =
    process.env.CLOUDSDK_CONFIG ||
    (process.platform === "win32" ? join(process.env.APPDATA ?? "", "gcloud") : join(homedir(), ".config", "gcloud"));
  return existsSync(join(configDir, "application_default_credentials.json"));
}

/** Google-hosted runtimes provide ADC through the metadata server. */
function onGoogleCloud() {
  return !!(process.env.K_SERVICE || process.env.FUNCTION_TARGET || process.env.CLOUD_SHELL || process.env.GCE_METADATA_HOST);
}

function insideRepo(file) {
  const rel = relative(REPO_ROOT, file);
  return !!rel && !rel.startsWith("..") && !isAbsolute(rel);
}

/** @returns {import("firebase-admin/app").App} */
export function adminApp() {
  if (getApps().length > 0) return getApp();
  const project = projectId();

  if (process.env.FIRESTORE_EMULATOR_HOST || process.env.FIREBASE_AUTH_EMULATOR_HOST) {
    return initializeApp({ projectId: project });
  }

  const keyEnv = process.env.GOOGLE_APPLICATION_CREDENTIALS?.trim();
  if (keyEnv) {
    const keyPath = resolve(expandHome(keyEnv));
    if (!existsSync(keyPath)) {
      throw new AdminCredentialsError(`GOOGLE_APPLICATION_CREDENTIALS points to a missing file: ${keyPath}\n\n${HELP}`);
    }
    if (insideRepo(keyPath)) {
      console.warn(`⚠️  Admin key is inside the project folder (${keyPath}). Move it to ~/.config/wedecor/ and rotate it.`);
    }
    process.env.GOOGLE_APPLICATION_CREDENTIALS = keyPath;
    return initializeApp({ credential: applicationDefault(), projectId: project });
  }

  if (adcFileExists() || onGoogleCloud()) {
    return initializeApp({ credential: applicationDefault(), projectId: project });
  }

  throw new AdminCredentialsError(HELP);
}

export function adminDb() {
  return getFirestore(adminApp());
}

export function adminAuth() {
  return getAuth(adminApp());
}
