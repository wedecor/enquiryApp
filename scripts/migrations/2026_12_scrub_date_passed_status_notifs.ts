#!/usr/bin/env tsx
/**
 * One-time cleanup: delete "Enquiry Status Updated" (status_update) notification
 * docs that were spuriously created for the 297 date_passed auto-closes on
 * 2026-12-11 (onEnquiryWrittenNotify did not skip system writers).
 *
 * Usage:
 *   npx tsx scripts/migrations/2026_12_scrub_date_passed_status_notifs.ts
 *   npx tsx scripts/migrations/2026_12_scrub_date_passed_status_notifs.ts --apply
 */

import "dotenv/config";
import { adminDb } from "../lib/adminApp.js";

const apply = process.argv.includes("--apply");
const DAY_START = new Date("2026-12-11T00:00:00+05:30");
const DAY_END = new Date("2026-12-12T00:00:00+05:30");
const BATCH = 400;

type Hit = { uid: string; notifId: string; enquiryId: string };

function isClosedLostLabel(raw: unknown): boolean {
  const s = String(raw ?? "").trim().toLowerCase();
  return s === "closed lost" || s === "closed_lost";
}

async function main() {
  const db = adminDb();
  console.log(apply ? "=== APPLY MODE ===" : "=== DRY RUN (pass --apply to delete) ===");

  const datePassedIds = new Set<string>();
  const enquiries = await db.collection("enquiries").where("lostReason", "==", "date_passed").get();
  for (const doc of enquiries.docs) datePassedIds.add(doc.id);
  console.log(`date_passed enquiries: ${datePassedIds.size}`);

  const users = await db.collection("users").get();
  const hits: Hit[] = [];
  const byRecipient = new Map<string, number>();

  for (const user of users.docs) {
    const snap = await db
      .collection("users")
      .doc(user.id)
      .collection("notifications")
      .where("createdAt", ">=", DAY_START)
      .where("createdAt", "<", DAY_END)
      .get();
    for (const doc of snap.docs) {
      const d = doc.data();
      if (d.type !== "status_update") continue;
      if (!isClosedLostLabel(d.data?.newStatus ?? d.newStatus)) continue;
      const enquiryId = (d.enquiryId ?? d.data?.enquiryId) as string | undefined;
      if (!enquiryId || !datePassedIds.has(enquiryId)) continue;
      hits.push({ uid: user.id, notifId: doc.id, enquiryId });
      byRecipient.set(user.id, (byRecipient.get(user.id) ?? 0) + 1);
    }
  }

  console.log(`status_update Closed Lost (date_passed) to delete: ${hits.length}`);
  console.log("by recipient:", Object.fromEntries([...byRecipient.entries()].sort((a, b) => b[1] - a[1])));
  for (const h of hits.slice(0, 5)) {
    console.log(`  sample: users/${h.uid}/notifications/${h.notifId} enquiry=${h.enquiryId}`);
  }

  if (!apply) return;
  if (hits.length === 0) {
    console.log("Nothing to delete.");
    return;
  }

  for (let i = 0; i < hits.length; i += BATCH) {
    const chunk = hits.slice(i, i + BATCH);
    const batch = db.batch();
    for (const h of chunk) {
      batch.delete(db.collection("users").doc(h.uid).collection("notifications").doc(h.notifId));
    }
    await batch.commit();
    console.log(`Deleted ${Math.min(i + BATCH, hits.length)} / ${hits.length}`);
  }
  console.log(`Applied. deleted=${hits.length}`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
