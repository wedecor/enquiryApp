import { FieldValue, Timestamp } from "firebase-admin/firestore";
import { logger } from "firebase-functions/v2";
import { istDayStart } from "./istTime";

/** Max docs per Firestore batch write. */
const BATCH_LIMIT = 400;

export type SkipReminderReason = "opted_out" | "enquiry_deleted" | "cancelled" | "merged";

/**
 * Marks pending `reminders` docs skipped. Filter by phoneNormalized and/or
 * enquiryId (at least one required). Batches of [BATCH_LIMIT].
 */
export async function skipPendingReminders(
  db: FirebaseFirestore.Firestore,
  filter: { phoneNormalized?: string; enquiryId?: string },
  reason: SkipReminderReason,
  skippedBy?: string,
): Promise<number> {
  const phone = filter.phoneNormalized?.trim() || null;
  const enquiryId = filter.enquiryId?.trim() || null;
  if (!phone && !enquiryId) return 0;

  let query: FirebaseFirestore.Query = db.collection("reminders").where("status", "==", "pending");
  if (phone) query = query.where("phoneNormalized", "==", phone);
  if (enquiryId) query = query.where("enquiryId", "==", enquiryId);

  const snap = await query.get();
  if (snap.empty) return 0;

  let skipped = 0;
  for (let i = 0; i < snap.docs.length; i += BATCH_LIMIT) {
    const chunk = snap.docs.slice(i, i + BATCH_LIMIT);
    const batch = db.batch();
    for (const doc of chunk) {
      batch.update(doc.ref, {
        status: "skipped",
        skippedReason: reason,
        skippedAt: FieldValue.serverTimestamp(),
        ...(skippedBy ? { skippedBy } : {}),
      });
    }
    await batch.commit();
    skipped += chunk.length;
  }
  logger.info("skipPendingReminders", { reason, phone, enquiryId, skipped });
  return skipped;
}

/** Reasons that can be undone. `cancelled` and `merged` stay skipped forever. */
export type UnskipReminderReason = Extract<SkipReminderReason, "opted_out" | "enquiry_deleted">;

export type UnskipResult = { unskipped: number; reskipped: number };

/**
 * Puts `skipped` reminders with [reason] back to `pending` (skipped fields cleared)
 * when their occasionDate is today (IST) or later. Filter by phoneNormalized and/or
 * enquiryId (at least one required).
 *
 * A reminder only goes back to pending when its enquiry exists, passes
 * [enquiryEligible] and the customer has not opted out. Otherwise it stays skipped
 * under the reason that still applies (enquiry gone → `enquiry_deleted`,
 * opted out → `opted_out`), so the other undo path can revive it later.
 */
export async function unskipReminders(
  db: FirebaseFirestore.Firestore,
  filter: { phoneNormalized?: string; enquiryId?: string },
  reason: UnskipReminderReason,
  opts: {
    now?: Date;
    enquiryEligible?: (enquiry: FirebaseFirestore.DocumentData) => boolean;
  } = {},
): Promise<UnskipResult> {
  const phone = filter.phoneNormalized?.trim() || null;
  const enquiryId = filter.enquiryId?.trim() || null;
  if (!phone && !enquiryId) return { unskipped: 0, reskipped: 0 };

  // skippedReason / occasionDate filtered in memory: same indexes as skipPendingReminders.
  let query: FirebaseFirestore.Query = db.collection("reminders").where("status", "==", "skipped");
  if (phone) query = query.where("phoneNormalized", "==", phone);
  if (enquiryId) query = query.where("enquiryId", "==", enquiryId);

  const snap = await query.get();
  const todayStart = istDayStart(opts.now ?? new Date());
  const upcoming = snap.docs.filter((d) => {
    if (d.get("skippedReason") !== reason) return false;
    const date = d.get("occasionDate");
    return date instanceof Timestamp && date.toDate().getTime() >= todayStart.getTime();
  });
  if (upcoming.length === 0) return { unskipped: 0, reskipped: 0 };

  const enquiries = new Map<string, FirebaseFirestore.DocumentData | null>();
  const loadEnquiry = async (id: string) => {
    if (!enquiries.has(id)) {
      const s = await db.collection("enquiries").doc(id).get();
      enquiries.set(id, s.exists ? s.data()! : null);
    }
    return enquiries.get(id)!;
  };
  const optedOut = new Map<string, boolean>();
  const isOptedOut = async (p: string) => {
    if (!optedOut.has(p)) {
      const s = await db.collection("customer_prefs").doc(p).get();
      optedOut.set(p, s.exists && s.get("noReminders") === true);
    }
    return optedOut.get(p)!;
  };

  const updates: Array<{ ref: FirebaseFirestore.DocumentReference; data: Record<string, unknown> }> = [];
  let unskipped = 0;
  let reskipped = 0;
  for (const doc of upcoming) {
    const eid = typeof doc.get("enquiryId") === "string" ? (doc.get("enquiryId") as string) : "";
    const enquiry = eid ? await loadEnquiry(eid) : null;
    if (!enquiry) {
      if (reason !== "enquiry_deleted") {
        updates.push({ ref: doc.ref, data: { skippedReason: "enquiry_deleted" } });
        reskipped++;
      }
      continue;
    }
    if (opts.enquiryEligible && !opts.enquiryEligible(enquiry)) continue;
    const p = typeof doc.get("phoneNormalized") === "string" ? (doc.get("phoneNormalized") as string) : "";
    if (p && (await isOptedOut(p))) {
      if (reason !== "opted_out") {
        updates.push({ ref: doc.ref, data: { skippedReason: "opted_out" } });
        reskipped++;
      }
      continue;
    }
    updates.push({
      ref: doc.ref,
      data: {
        status: "pending",
        skippedReason: FieldValue.delete(),
        skippedAt: FieldValue.delete(),
        skippedBy: FieldValue.delete(),
        // Skipped reminders do not follow reassignments; catch up with the enquiry.
        assignedTo: typeof enquiry.assignedTo === "string" && enquiry.assignedTo ? enquiry.assignedTo : null,
        updatedAt: FieldValue.serverTimestamp(),
      },
    });
    unskipped++;
  }

  for (let i = 0; i < updates.length; i += BATCH_LIMIT) {
    const batch = db.batch();
    for (const u of updates.slice(i, i + BATCH_LIMIT)) batch.update(u.ref, u.data);
    await batch.commit();
  }
  logger.info("unskipReminders", { reason, phone, enquiryId, unskipped, reskipped });
  return { unskipped, reskipped };
}

/**
 * After an enquiry is reassigned, pending yearly-reminder docs for that enquiry
 * follow the new assignee (or become unassigned when [newAssignee] is null).
 */
export async function movePendingRemindersAssignee(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
  newAssignee: string | null,
): Promise<number> {
  const id = enquiryId.trim();
  if (!id) return 0;

  const snap = await db
    .collection("reminders")
    .where("enquiryId", "==", id)
    .where("status", "==", "pending")
    .get();
  if (snap.empty) return 0;

  let moved = 0;
  for (let i = 0; i < snap.docs.length; i += BATCH_LIMIT) {
    const chunk = snap.docs.slice(i, i + BATCH_LIMIT);
    const batch = db.batch();
    for (const doc of chunk) {
      batch.update(doc.ref, {
        assignedTo: newAssignee,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
    moved += chunk.length;
  }
  logger.info("movePendingRemindersAssignee", { enquiryId: id, newAssignee, moved });
  return moved;
}
