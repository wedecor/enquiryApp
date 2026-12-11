#!/usr/bin/env tsx
/**
 * One-time migration: close undecided past-event enquiries (new / in_talks)
 * whose last function day (IST) is before today → closed_lost + lostReason date_passed.
 * Also deletes leftover pastEventReviewAt fields on any enquiry.
 *
 * Usage:
 *   npx tsx scripts/migrations/2026_12_close_past_undecided.ts
 *   npx tsx scripts/migrations/2026_12_close_past_undecided.ts --apply \
 *     --confirm-backup=gs://wedecorenquries-backups/<date>-pre-autoclose
 */

import "dotenv/config";
import { FieldValue } from "firebase-admin/firestore";
import { adminDb } from "../lib/adminApp.js";
import { maskPhone, printDryRunSummary, requireBackupConfirmation } from "./lib/migrationSafety.js";

// eslint-disable-next-line @typescript-eslint/no-require-imports
const followUps = require("../../functions/src/followUpsLogic.ts") as typeof import("../../functions/src/followUpsLogic.js");
// eslint-disable-next-line @typescript-eslint/no-require-imports
const statusVocab = require("../../functions/src/statusVocabulary.ts") as typeof import("../../functions/src/statusVocabulary.js");
// eslint-disable-next-line @typescript-eslint/no-require-imports
const lostVocab = require("../../functions/src/lostReasonVocabulary.ts") as typeof import("../../functions/src/lostReasonVocabulary.js");

const apply = process.argv.includes("--apply");
const SYSTEM_USER = "system";
const UPDATED_BY = "system:auto-close";
const BATCH = 200;

type CloseRow = {
  id: string;
  oldStatus: string;
  customerName: string;
  phone: string;
  eventDateLabel: string;
};

type ClearFlagRow = { id: string };

function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return Number.isNaN(raw.getTime()) ? null : raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

function str(raw: unknown): string {
  return typeof raw === "string" ? raw : "";
}

async function main() {
  requireBackupConfirmation({ apply });
  console.log(
    apply
      ? "=== APPLY MODE ==="
      : "=== DRY RUN (pass --apply --confirm-backup=gs://… to write) ===",
  );

  const db = adminDb();
  const now = new Date();
  const snap = await db.collection("enquiries").get();

  const toClose: CloseRow[] = [];
  const clearFlags: ClearFlagRow[] = [];

  for (const doc of snap.docs) {
    const data = doc.data();
    if (data.pastEventReviewAt != null) {
      clearFlags.push({ id: doc.id });
    }

    if (data.mergedInto) continue;
    const canonical = statusVocab.canonicalStatus(data.statusValue);
    if (canonical !== "new" && canonical !== "in_talks") continue;
    if (!followUps.allEventDaysPassed(data, now)) continue;

    const eventDate = toDate(data.eventDate);
    toClose.push({
      id: doc.id,
      oldStatus: canonical,
      customerName: str(data.customerName) || "(unnamed)",
      phone: str(data.customerPhone) || str(data.whatsappNumber),
      eventDateLabel: eventDate ? eventDate.toISOString().slice(0, 10) : "(no date)",
    });
  }

  // Flags on docs that are also closing are cleared in the close write.
  const closeIds = new Set(toClose.map((r) => r.id));
  const flagsOnly = clearFlags.filter((r) => !closeIds.has(r.id));

  printDryRunSummary({
    scanned: snap.size,
    wouldChange: toClose.length,
    label: "undecided past-event closes",
    samples: toClose.slice(0, 5).map((r) => ({
      id: r.id,
      before: `${r.oldStatus} · ${r.customerName} · ${maskPhone(r.phone)} · event ${r.eventDateLabel}`,
      after: `closed_lost (date_passed)`,
    })),
  });
  console.log(`leftover pastEventReviewAt clears (not already closing): ${flagsOnly.length}`);
  if (flagsOnly.length) {
    console.log(`  sample ids: ${flagsOnly.slice(0, 5).map((r) => r.id).join(", ")}`);
  }

  if (!apply) return;
  if (toClose.length === 0 && flagsOnly.length === 0) {
    console.log("Nothing to write.");
    return;
  }

  for (let i = 0; i < toClose.length; i += BATCH) {
    const chunk = toClose.slice(i, i + BATCH);
    const batch = db.batch();
    for (const row of chunk) {
      const ref = db.collection("enquiries").doc(row.id);
      batch.update(ref, {
        statusValue: "closed_lost",
        statusLabel: statusVocab.statusLabel("closed_lost"),
        lostReason: lostVocab.LOST_REASON_DATE_PASSED,
        lostReasonNote: null,
        lostAt: FieldValue.serverTimestamp(),
        statusUpdatedAt: FieldValue.serverTimestamp(),
        statusUpdatedBy: UPDATED_BY,
        updatedAt: FieldValue.serverTimestamp(),
        pastEventReviewAt: FieldValue.delete(),
        status: FieldValue.delete(),
        eventStatus: FieldValue.delete(),
        status_slug: FieldValue.delete(),
      });
      batch.set(ref.collection("history").doc(), {
        field_changed: "statusValue",
        old_value: row.oldStatus,
        new_value: "closed_lost",
        user_id: SYSTEM_USER,
        timestamp: FieldValue.serverTimestamp(),
        user_email: SYSTEM_USER,
      });
    }
    await batch.commit();
    console.log(`Closed ${Math.min(i + BATCH, toClose.length)} / ${toClose.length}`);
  }

  for (let i = 0; i < flagsOnly.length; i += BATCH) {
    const chunk = flagsOnly.slice(i, i + BATCH);
    const batch = db.batch();
    for (const row of chunk) {
      batch.update(db.collection("enquiries").doc(row.id), {
        pastEventReviewAt: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
    console.log(`Cleared flags ${Math.min(i + BATCH, flagsOnly.length)} / ${flagsOnly.length}`);
  }

  console.log(`Applied. closed=${toClose.length} flagClears=${flagsOnly.length}`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
