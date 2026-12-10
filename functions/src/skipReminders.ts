import { FieldValue } from "firebase-admin/firestore";
import { logger } from "firebase-functions/v2";

/** Max docs per Firestore batch write. */
const BATCH_LIMIT = 400;

export type SkipReminderReason = "opted_out" | "enquiry_deleted" | "cancelled";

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
