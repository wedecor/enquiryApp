#!/usr/bin/env tsx
/**
 * Migration: foreign phone numbers keep their country code in `phoneNormalized`.
 *
 * The old rule kept the last 10 digits of anything longer, so `+44 7911 123456`
 * became `7911123456` and could collide with an Indian mobile. The new rule
 * (functions/src/customers.ts, lib/core/utils/phone_normalizer.dart, cases in
 * test/fixtures/phone_normalize_cases.json) keeps `447911123456`.
 *
 * For enquiries whose identity phone (`customerPhone`, else `whatsappNumber`) was
 * typed with `+` or `00` and is not Indian:
 *   - `enquiries/{id}.phoneNormalized` → new key;
 *   - `customer_prefs/{old}` → `{new}` (copied, and the old doc deleted only when
 *     no other enquiry still uses the old key);
 *   - that enquiry's `reminders` → `phoneNormalized` = new key, and the doc moves
 *     to the new id (`{phone}_{kind}_{year}`) so the scheduler does not queue a
 *     second wish under the new key.
 * Indian numbers must produce zero changes; the script aborts otherwise.
 *
 * Usage:
 *   npx tsx scripts/migrations/2026_12_renormalize_foreign_phones.ts
 *   npx tsx scripts/migrations/2026_12_renormalize_foreign_phones.ts --apply \
 *     --confirm-backup=gs://<bucket>/manual-YYYY-MM-DD
 */

import "dotenv/config";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { adminDb as db } from "../lib/adminApp.js";
import type { DocumentData, DocumentReference, WriteBatch } from "firebase-admin/firestore";
import {
  maskPhone,
  printDryRunSummary,
  requireBackupConfirmation,
} from "./lib/migrationSafety.js";

const firestore = db();
const BATCH_SIZE = 400;
const apply = process.argv.includes("--apply");
const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");

/** Same rule as functions/src/customers.ts normalizePhone (checked against the fixture below). */
function normalizePhone(raw: unknown): string {
  if (typeof raw !== "string") return "";
  let digits = raw.replace(/\D/g, "");
  const international = raw.trim().startsWith("+") || digits.startsWith("00");
  if (digits.startsWith("00")) digits = digits.slice(2);
  if (digits.length === 12 && digits.startsWith("91")) return digits.slice(-10);
  if (digits.length === 13 && digits.startsWith("910")) return digits.slice(-10);
  // Foreign + / 00: keep full digit string before the bare-10 Indian path.
  if (international && !digits.startsWith("91")) return digits;
  if (digits.length === 11 && digits.startsWith("0")) return digits.slice(-10);
  if (digits.length === 10) return digits;
  if (international) return digits;
  return digits.length > 10 ? digits.slice(-10) : digits;
}

/** The rule before this migration (2026_10_backfill_phone_normalized). */
function legacyNormalizePhone(raw: unknown): string {
  if (typeof raw !== "string") return "";
  const digits = raw.replace(/\D/g, "");
  return digits.length > 10 ? digits.slice(-10) : digits;
}

function typedInternational(raw: string): boolean {
  return raw.trim().startsWith("+") || raw.replace(/\D/g, "").startsWith("00");
}

function str(raw: unknown): string {
  return typeof raw === "string" ? raw : "";
}

function assertFixture(): void {
  const cases = JSON.parse(
    readFileSync(join(ROOT, "test", "fixtures", "phone_normalize_cases.json"), "utf8"),
  ) as Array<{ input: string | null; expected: string; note: string }>;
  for (const c of cases) {
    const got = normalizePhone(c.input);
    if (got !== c.expected) {
      throw new Error(`normalizePhone drifted from the fixture: ${JSON.stringify(c.input)} → ${got}, expected ${c.expected}`);
    }
  }
}

type EnquiryChange = { id: string; source: string; from: string; to: string };

async function main() {
  assertFixture();
  requireBackupConfirmation({ apply });
  console.log(apply ? "=== APPLY MODE ===" : "=== DRY RUN (pass --apply --confirm-backup=gs://… to write) ===");

  const snap = await firestore.collection("enquiries").get();
  const changes: EnquiryChange[] = [];
  const keyAfter = new Map<string, string>(); // enquiryId → phoneNormalized after migration
  let indianChecked = 0;

  for (const doc of snap.docs) {
    const data = doc.data();
    let source = str(data.customerPhone);
    if (!normalizePhone(source)) source = str(data.whatsappNumber);
    const current = str(data.phoneNormalized);
    const next = normalizePhone(source);
    const legacy = legacyNormalizePhone(source);
    keyAfter.set(doc.id, current);

    if (next === legacy) {
      indianChecked++;
      continue;
    }
    // Only + / 00 input may change, and never to an Indian 10-digit key.
    if (!typedInternational(source) || next.length === 10) {
      throw new Error(
        `Indian/legacy number would change: ${doc.id} ${maskPhone(source)} ${maskPhone(legacy)} → ${maskPhone(next)}`,
      );
    }
    if (current === next) continue; // already migrated
    changes.push({ id: doc.id, source, from: current, to: next });
    keyAfter.set(doc.id, next);
  }

  printDryRunSummary({
    scanned: snap.size,
    wouldChange: changes.length,
    label: "Enquiries",
    samples: changes.map((c) => ({
      id: c.id,
      before: `phoneNormalized=${maskPhone(c.from)} (source ${maskPhone(c.source)})`,
      after: maskPhone(c.to),
    })),
  });
  console.log(`  unchanged by the new rule (Indian / legacy): ${indianChecked}`);

  const stillUsed = new Set(keyAfter.values());
  const prefOps: Array<{ from: string; to: string; data: DocumentData; deleteOld: boolean }> = [];
  const reminderOps: Array<{ ref: DocumentReference; newId: string | null; to: string; data: DocumentData }> = [];
  const pairs = new Map<string, { from: string; to: string; enquiryIds: Set<string> }>();
  for (const c of changes) {
    if (!c.from) continue;
    const key = `${c.from}→${c.to}`;
    const pair = pairs.get(key) ?? { from: c.from, to: c.to, enquiryIds: new Set<string>() };
    pair.enquiryIds.add(c.id);
    pairs.set(key, pair);
  }

  for (const { from, to, enquiryIds } of pairs.values()) {
    const pref = await firestore.collection("customer_prefs").doc(from).get();
    if (pref.exists) {
      const target = await firestore.collection("customer_prefs").doc(to).get();
      if (target.exists) {
        console.log(`  customer_prefs/${maskPhone(to)} already exists; leaving ${maskPhone(from)} as is`);
      } else {
        const deleteOld = !stillUsed.has(from);
        prefOps.push({ from, to, data: pref.data()!, deleteOld });
        console.log(
          `  customer_prefs/${maskPhone(from)} → customer_prefs/${maskPhone(to)}` +
            (deleteOld ? "" : ` (copy; ${maskPhone(from)} is still used by another enquiry)`),
        );
      }
    }

    const reminders = await firestore.collection("reminders").where("phoneNormalized", "==", from).get();
    for (const r of reminders.docs) {
      if (!enquiryIds.has(str(r.get("enquiryId")))) continue;
      const newId = r.id.startsWith(`${from}_`) ? `${to}${r.id.slice(from.length)}` : null;
      const exists = newId ? (await firestore.collection("reminders").doc(newId).get()).exists : false;
      reminderOps.push({ ref: r.ref, newId: exists ? null : newId, to, data: r.data() });
      console.log(
        `  reminders/${r.id}: phoneNormalized ${maskPhone(from)} → ${maskPhone(to)}` +
          (newId && !exists ? `, would move id` : ""),
      );
    }
  }

  console.log(`  customer_prefs that would change: ${prefOps.length}`);
  console.log(`  reminders that would change: ${reminderOps.length}`);

  if (!apply) return;

  let batch: WriteBatch = firestore.batch();
  let writes = 0;
  const add = async (n: number, fn: (b: WriteBatch) => void) => {
    if (writes + n > BATCH_SIZE) {
      await batch.commit();
      batch = firestore.batch();
      writes = 0;
    }
    fn(batch);
    writes += n;
  };

  for (const c of changes) {
    await add(1, (b) => b.update(firestore.collection("enquiries").doc(c.id), { phoneNormalized: c.to }));
  }
  for (const p of prefOps) {
    await add(2, (b) => {
      b.set(firestore.collection("customer_prefs").doc(p.to), p.data);
      if (p.deleteOld) b.delete(firestore.collection("customer_prefs").doc(p.from));
    });
  }
  for (const r of reminderOps) {
    await add(2, (b) => {
      if (r.newId) {
        b.set(firestore.collection("reminders").doc(r.newId), { ...r.data, phoneNormalized: r.to });
        b.delete(r.ref);
      } else {
        b.update(r.ref, { phoneNormalized: r.to });
      }
    });
  }
  if (writes > 0) await batch.commit();
  console.log(
    `  Applied: ${changes.length} enquiries, ${prefOps.length} customer_prefs, ${reminderOps.length} reminders.`,
  );
}

main().catch((error) => {
  console.error("foreign phone re-normalization failed:", error);
  process.exit(1);
});
