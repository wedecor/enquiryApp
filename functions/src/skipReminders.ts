import { FieldValue } from "firebase-admin/firestore";
import { logger } from "firebase-functions/v2";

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
