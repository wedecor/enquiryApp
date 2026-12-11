#!/usr/bin/env tsx
/**
 * Migration: re-derive paymentStatus* on every enquiries/{id}/financial/summary
 * from totalCost / advancePaid (FIX-ALL D18).
 *
 * Rules (same as app `derivePaymentStatus`):
 *   - no total (null / ≤0) → clear paymentStatus / paymentStatusValue / paymentStatusLabel
 *   - advance ≥ total → paid
 *   - 0 < advance < total → partial
 *   - advance 0 / empty / null → pending
 *
 * Also maps legacy `overdue` → pending when amounts imply pending (or clears when no total).
 *
 * DEFAULT IS DRY-RUN. Prints planned changes; writes nothing unless `--apply`.
 *
 * Usage:
 *   Credentials: gcloud ADC or GOOGLE_APPLICATION_CREDENTIALS (see scripts/lib/adminApp.ts)
 *   npx tsx scripts/migrations/2026_12_rederive_payment_status.ts
 *   npx tsx scripts/migrations/2026_12_rederive_payment_status.ts --apply \
 *     --confirm-backup=gs://<bucket>/manual-YYYY-MM-DD
 */

import "dotenv/config";
import { pathToFileURL } from "node:url";
import { adminDb as db } from "../lib/adminApp.js";
import { FieldValue } from "firebase-admin/firestore";
import { requireBackupConfirmation } from "./lib/migrationSafety.js";

const apply = process.argv.includes("--apply");
const BATCH_SIZE = 400;

const LABELS: Record<string, string> = {
  pending: "Pending",
  partial: "Partial",
  paid: "Paid",
};

export function derivePaymentStatus(total: number | null, advance: number | null): string | null {
  if (total == null || total <= 0) return null;
  const adv = advance ?? 0;
  if (adv <= 0) return "pending";
  if (adv >= total) return "paid";
  return "partial";
}

function asAmount(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

/** Null and absent both read as undefined when comparing status strings. */
function asOptionalString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

export type RederivePlan = {
  id: string;
  before: Record<string, unknown>;
  after: Record<string, unknown>;
};

/** Pure planning: what one summary doc should look like after re-derive. */
export function planRederive(
  id: string,
  summary: Record<string, unknown>,
): RederivePlan | null {
  const total = asAmount(summary.totalCost);
  const advance = asAmount(summary.advancePaid);
  const derived = derivePaymentStatus(total, advance);
  const oldValue =
    asOptionalString(summary.paymentStatusValue) ?? asOptionalString(summary.paymentStatus);
  const oldLabel = asOptionalString(summary.paymentStatusLabel);
  const oldStatus = asOptionalString(summary.paymentStatus);

  const after: Record<string, unknown> = {};
  if (derived == null) {
    // Plan a clear when any status field holds a non-null value OR exists as explicit null.
    const needsClear =
      oldValue != null ||
      oldLabel != null ||
      "paymentStatus" in summary ||
      "paymentStatusValue" in summary ||
      "paymentStatusLabel" in summary;
    if (!needsClear) return null;
    after.paymentStatus = FieldValue.delete();
    after.paymentStatusValue = FieldValue.delete();
    after.paymentStatusLabel = FieldValue.delete();
  } else {
    const label = LABELS[derived];
    if (oldValue === derived && oldLabel === label && oldStatus === derived) {
      return null;
    }
    after.paymentStatus = derived;
    after.paymentStatusValue = derived;
    after.paymentStatusLabel = label;
  }

  return {
    id,
    before: {
      totalCost: summary.totalCost ?? null,
      advancePaid: summary.advancePaid ?? null,
      paymentStatus: summary.paymentStatus ?? null,
      paymentStatusValue: summary.paymentStatusValue ?? null,
      paymentStatusLabel: summary.paymentStatusLabel ?? null,
    },
    after,
  };
}

async function main() {
  requireBackupConfirmation({ apply });
  const firestore = db();
  const snap = await firestore.collectionGroup("financial").get();
  const plans: RederivePlan[] = [];

  for (const doc of snap.docs) {
    if (doc.id !== "summary") continue;
    const enquiryId = doc.ref.parent.parent?.id;
    if (!enquiryId) continue;
    const plan = planRederive(enquiryId, doc.data());
    if (plan) plans.push(plan);
  }

  console.log(`Payment status re-derive: ${plans.length} summary doc(s) to update`);
  console.log(`Mode: ${apply ? "APPLY" : "DRY-RUN (nothing is written)"}`);
  for (const sample of plans.slice(0, 10)) {
    console.log(
      JSON.stringify({
        id: sample.id,
        before: sample.before,
        afterKeys: Object.keys(sample.after),
        deletes: Object.values(sample.after).every(
          (v) =>
            typeof v === "object" &&
            v !== null &&
            typeof (v as { isEqual?: (o: unknown) => boolean }).isEqual === "function" &&
            (v as { isEqual: (o: unknown) => boolean }).isEqual(FieldValue.delete()),
        ),
      }),
    );
  }

  if (!apply || plans.length === 0) return;

  for (let i = 0; i < plans.length; i += BATCH_SIZE) {
    const batch = firestore.batch();
    for (const plan of plans.slice(i, i + BATCH_SIZE)) {
      const ref = firestore
        .collection("enquiries")
        .doc(plan.id)
        .collection("financial")
        .doc("summary");
      batch.set(
        ref,
        { ...plan.after, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    }
    await batch.commit();
  }
  console.log(`Updated ${plans.length} financial/summary doc(s).`);
}

const isDirectRun =
  !!process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isDirectRun) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
