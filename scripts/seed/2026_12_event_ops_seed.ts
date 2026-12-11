#!/usr/bin/env tsx
/**
 * Idempotent seed for event-ops (Dec 2026):
 *   - dropdowns/expenseCategories + default items
 *   - checklist_templates/default (only if missing)
 *
 * Dry-run by default; pass --apply to write.
 *
 *   npx tsx scripts/seed/2026_12_event_ops_seed.ts
 *   npx tsx scripts/seed/2026_12_event_ops_seed.ts --apply
 */

import { FieldValue } from "firebase-admin/firestore";
import { adminDb } from "../lib/adminApp.js";

const apply = process.argv.includes("--apply");
const db = adminDb();

const EXPENSE_CATEGORIES: Array<{ value: string; label: string; order: number }> = [
  { value: "flowers", label: "Flowers", order: 10 },
  { value: "props_rental", label: "Props & rental", order: 20 },
  { value: "labour", label: "Labour", order: 30 },
  { value: "transport", label: "Transport", order: 40 },
  { value: "vendor_outsourced", label: "Vendor / outsourced", order: 50 },
  { value: "misc", label: "Misc", order: 60 },
];

const DEFAULT_CHECKLIST_ITEMS = [
  { name: "Balloon arch", qty: 1, note: "" },
  { name: "LED letters", qty: 1, note: "" },
  { name: "Extension cords", qty: 2, note: "" },
  { name: "Tape / ties", qty: 1, note: "" },
];

async function seedExpenseCategories(): Promise<string[]> {
  const actions: string[] = [];
  const groupRef = db.collection("dropdowns").doc("expenseCategories");
  const groupSnap = await groupRef.get();
  if (!groupSnap.exists) {
    actions.push("create dropdowns/expenseCategories");
    if (apply) {
      await groupRef.set({
        defaultsSeeded: true,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
  } else {
    actions.push("skip dropdowns/expenseCategories (exists)");
  }

  for (const item of EXPENSE_CATEGORIES) {
    const itemRef = groupRef.collection("items").doc(item.value);
    const snap = await itemRef.get();
    if (snap.exists) {
      actions.push(`skip expenseCategories/${item.value}`);
      continue;
    }
    actions.push(`create expenseCategories/${item.value}`);
    if (apply) {
      const now = FieldValue.serverTimestamp();
      await itemRef.set({
        value: item.value,
        label: item.label,
        order: item.order,
        active: true,
        createdAt: now,
        updatedAt: now,
      });
    }
  }
  return actions;
}

async function seedDefaultChecklistTemplate(): Promise<string[]> {
  const actions: string[] = [];
  const ref = db.collection("checklist_templates").doc("default");
  const snap = await ref.get();
  if (snap.exists) {
    actions.push("skip checklist_templates/default (exists)");
    return actions;
  }
  actions.push("create checklist_templates/default");
  if (apply) {
    await ref.set({
      items: DEFAULT_CHECKLIST_ITEMS,
      updatedAt: FieldValue.serverTimestamp(),
      updatedBy: "seed:2026_12_event_ops",
    });
  }
  return actions;
}

async function main() {
  console.log(apply ? "APPLY mode" : "DRY-RUN (pass --apply to write)");
  const a = await seedExpenseCategories();
  const b = await seedDefaultChecklistTemplate();
  for (const line of [...a, ...b]) console.log(`  ${line}`);
  console.log("Done.");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
