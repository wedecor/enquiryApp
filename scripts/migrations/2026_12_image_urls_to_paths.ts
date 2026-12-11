#!/usr/bin/env tsx
/**
 * Migration: derive `imagePaths` from legacy permanent download URLs in `images[]`.
 *
 * For each enquiry with Firebase Storage download URLs in `images`:
 *   - parse `/o/<url-encoded path>?…` → Storage object path
 *   - write unique paths into `imagePaths` (arrayUnion; merge with existing)
 *   - leave `images[]` untouched (app falls back until tokens are revoked)
 *
 * Token revocation is opt-in (run after every phone has the new app):
 *   --revoke-tokens  rotates `firebaseStorageDownloadTokens` on each object
 *                    so old URL tokens stop working.
 *
 * Usage:
 *   npx tsx scripts/migrations/2026_12_image_urls_to_paths.ts
 *   npx tsx scripts/migrations/2026_12_image_urls_to_paths.ts --apply \
 *     --confirm-backup=gs://<bucket>/manual-YYYY-MM-DD
 *   npx tsx scripts/migrations/2026_12_image_urls_to_paths.ts --apply \
 *     --confirm-backup=gs://<bucket>/manual-YYYY-MM-DD --revoke-tokens
 */

import "dotenv/config";
import { randomUUID } from "node:crypto";
import { getStorage } from "firebase-admin/storage";
import { FieldValue, type DocumentData } from "firebase-admin/firestore";
import { adminApp, adminDb } from "../lib/adminApp.js";
import {
  printDryRunSummary,
  requireBackupConfirmation,
} from "./lib/migrationSafety.js";

const apply = process.argv.includes("--apply");
const revokeTokens = process.argv.includes("--revoke-tokens");
const BATCH_SIZE = 400;

function strings(raw: unknown): string[] {
  return Array.isArray(raw)
    ? raw.map((e) => (typeof e === "string" ? e.trim() : "")).filter(Boolean)
    : [];
}

/** Object path of a Firebase Storage download URL, or null. */
function storagePathFromDownloadUrl(url: string): string | null {
  const match = /\/v0\/b\/[^/]+\/o\/([^?#]+)/.exec(url);
  if (!match) return null;
  try {
    const path = decodeURIComponent(match[1]);
    return path || null;
  } catch {
    return null;
  }
}

type Plan = { id: string; addPaths: string[]; revokePaths: string[]; fromUrls: string[] };

function planEnquiry(id: string, data: DocumentData): Plan | null {
  const existing = new Set(strings(data.imagePaths));
  const addPaths: string[] = [];
  const revokePaths: string[] = [];
  const fromUrls: string[] = [];
  for (const url of strings(data.images)) {
    const path = storagePathFromDownloadUrl(url);
    if (!path) continue;
    fromUrls.push(url);
    if (!revokePaths.includes(path)) revokePaths.push(path);
    if (!existing.has(path) && !addPaths.includes(path)) addPaths.push(path);
  }
  if (addPaths.length === 0 && !(revokeTokens && revokePaths.length > 0)) return null;
  return { id, addPaths, revokePaths, fromUrls };
}

/** Shorten a download URL for logs (no token). */
function shortUrl(url: string): string {
  const path = storagePathFromDownloadUrl(url);
  if (path) return path;
  return url.length > 80 ? `${url.slice(0, 77)}…` : url;
}

async function revokePathTokens(paths: string[]): Promise<number> {
  if (!revokeTokens || paths.length === 0) return 0;
  const bucket = getStorage(adminApp()).bucket();
  let n = 0;
  for (const path of paths) {
    const file = bucket.file(path);
    const [exists] = await file.exists();
    if (!exists) {
      console.warn(`  skip missing Storage object: ${path}`);
      continue;
    }
    if (apply) {
      await file.setMetadata({ metadata: { firebaseStorageDownloadTokens: randomUUID() } });
    }
    console.log(`  ${apply ? "revoked" : "would revoke"} token: ${path}`);
    n += 1;
  }
  return n;
}

async function main(): Promise<void> {
  requireBackupConfirmation({ apply });
  const db = adminDb();
  console.log(
    `Mode: ${apply ? "APPLY" : "DRY-RUN"}${revokeTokens ? " + revoke-tokens" : ""}` +
      (apply ? "" : " (pass --apply --confirm-backup=gs://… to write)"),
  );

  const snap = await db.collection("enquiries").get();
  const plans: Plan[] = [];
  for (const doc of snap.docs) {
    const plan = planEnquiry(doc.id, doc.data());
    if (plan) plans.push(plan);
  }

  printDryRunSummary({
    scanned: snap.size,
    wouldChange: plans.length,
    label: "Enquiries",
    samples: plans.map((p) => ({
      id: p.id,
      before: p.fromUrls.slice(0, 2).map(shortUrl).join(", ") || "(urls→paths)",
      after: p.addPaths.slice(0, 3).join(", ") || `(revoke only: ${p.revokePaths.length} object(s))`,
    })),
  });

  let written = 0;
  let revoked = 0;
  let batch = db.batch();
  let ops = 0;

  for (const plan of plans) {
    if (!apply) continue;

    if (plan.addPaths.length > 0) {
      batch.update(db.collection("enquiries").doc(plan.id), {
        imagePaths: FieldValue.arrayUnion(...plan.addPaths),
        updatedAt: FieldValue.serverTimestamp(),
      });
      ops += 1;
      written += 1;
      if (ops >= BATCH_SIZE) {
        await batch.commit();
        batch = db.batch();
        ops = 0;
      }
    }

    revoked += await revokePathTokens(plan.revokePaths);
  }

  if (apply && ops > 0) await batch.commit();

  console.log(
    `Done. paths written=${apply ? written : 0} (planned ${plans.length}), tokens revoked=${revoked}`,
  );
  if (!apply) {
    console.log(
      "Re-run with --apply --confirm-backup=gs://… to write. Add --revoke-tokens only after every phone has the new app.",
    );
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
