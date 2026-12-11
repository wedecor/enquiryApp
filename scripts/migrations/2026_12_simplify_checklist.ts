#!/usr/bin/env tsx
/**
 * Migration: simplify event checklist → items (name + qty only).
 *
 *   - checklist_templates/default.items → [] (keep the doc)
 *   - strip `note` from every checklist_templates/{id}.items[] entry
 *   - remove enquiry counter stamps: checklistTotal, checklistDone, checklistOut,
 *     checklistUnreturned, checklistCountersUpdatedAt
 *
 * Does not delete legacy status/note on live checklist item docs (rules allow them
 * to remain untouched).
 *
 * Usage:
 *   npx tsx scripts/migrations/2026_12_simplify_checklist.ts
 *   npx tsx scripts/migrations/2026_12_simplify_checklist.ts --apply \
 *     --confirm-backup=gs://<bucket>/manual-YYYY-MM-DD
 */

import "dotenv/config";
import { FieldValue } from "firebase-admin/firestore";
import { adminDb } from "../lib/adminApp.js";
import { requireBackupConfirmation } from "./lib/migrationSafety.js";

const apply = process.argv.includes("--apply");
const COUNTER_FIELDS = [
  "checklistTotal",
  "checklistDone",
  "checklistOut",
  "checklistUnreturned",
  "checklistCountersUpdatedAt",
] as const;

type Plan = {
  templatesClearedDefault: boolean;
  templatesNoteStripped: string[];
  enquiriesCountersCleared: string[];
};

function stripNotes(
  items: unknown,
): { next: Array<Record<string, unknown>>; changed: boolean } {
  if (!Array.isArray(items)) return { next: [], changed: false };
  let changed = false;
  const next: Array<Record<string, unknown>> = [];
  for (const raw of items) {
    if (!raw || typeof raw !== "object") continue;
    const item = { ...(raw as Record<string, unknown>) };
    if ("note" in item) {
      delete item.note;
      changed = true;
    }
    next.push(item);
  }
  return { next, changed };
}

async function planAll(): Promise<Plan> {
  const db = adminDb();
  const plan: Plan = {
    templatesClearedDefault: false,
    templatesNoteStripped: [],
    enquiriesCountersCleared: [],
  };

  const templates = await db.collection("checklist_templates").get();
  for (const doc of templates.docs) {
    const data = doc.data();
    if (doc.id === "default") {
      const items = Array.isArray(data.items) ? data.items : [];
      if (items.length > 0) plan.templatesClearedDefault = true;
      continue;
    }
    const { changed } = stripNotes(data.items);
    if (changed) plan.templatesNoteStripped.push(doc.id);
  }

  const enquiries = await db.collection("enquiries").get();
  for (const doc of enquiries.docs) {
    const data = doc.data();
    if (COUNTER_FIELDS.some((f) => f in data)) {
      plan.enquiriesCountersCleared.push(doc.id);
    }
  }
  return plan;
}

async function applyPlan(plan: Plan): Promise<void> {
  const db = adminDb();
  if (plan.templatesClearedDefault) {
    await db.collection("checklist_templates").doc("default").set(
      {
        items: [],
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: "migration:2026_12_simplify_checklist",
      },
      { merge: true },
    );
  }

  for (const id of plan.templatesNoteStripped) {
    const ref = db.collection("checklist_templates").doc(id);
    const snap = await ref.get();
    if (!snap.exists) continue;
    const { next } = stripNotes(snap.data()?.items);
    await ref.set(
      {
        items: next,
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: "migration:2026_12_simplify_checklist",
      },
      { merge: true },
    );
  }

  const BATCH = 400;
  for (let i = 0; i < plan.enquiriesCountersCleared.length; i += BATCH) {
    const batch = db.batch();
    for (const id of plan.enquiriesCountersCleared.slice(i, i + BATCH)) {
      const patch: Record<string, unknown> = {};
      for (const f of COUNTER_FIELDS) patch[f] = FieldValue.delete();
      batch.update(db.collection("enquiries").doc(id), patch);
    }
    await batch.commit();
  }
}

async function main() {
  requireBackupConfirmation({ apply });
  console.log(apply ? "=== APPLY MODE ===" : "=== DRY RUN (pass --apply --confirm-backup=gs://… to write) ===");
  const plan = await planAll();
  console.log(`default template clear items: ${plan.templatesClearedDefault ? "yes" : "no (already empty or missing)"}`);
  console.log(`templates strip note: ${plan.templatesNoteStripped.length}`);
  if (plan.templatesNoteStripped.length) {
    console.log(`  sample: ${plan.templatesNoteStripped.slice(0, 5).join(", ")}`);
  }
  console.log(`enquiries clear counters: ${plan.enquiriesCountersCleared.length}`);
  if (plan.enquiriesCountersCleared.length) {
    console.log(`  sample: ${plan.enquiriesCountersCleared.slice(0, 5).join(", ")}`);
  }

  const wouldChange =
    (plan.templatesClearedDefault ? 1 : 0) +
    plan.templatesNoteStripped.length +
    plan.enquiriesCountersCleared.length;
  console.log(`would-change units: ${wouldChange}`);

  if (!apply) return;
  if (wouldChange === 0) {
    console.log("Nothing to write.");
    return;
  }
  await applyPlan(plan);
  console.log("Applied.");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
