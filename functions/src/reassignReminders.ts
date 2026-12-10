import { logger } from "firebase-functions/v2";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore } from "firebase-admin/firestore";
import { movePendingRemindersAssignee } from "./skipReminders";

function str(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

/** Pure before/after check — exported for tests. */
export function assigneeChanged(
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined,
): { changed: boolean; newAssignee: string | null } {
  if (!after) return { changed: false, newAssignee: null };
  const beforeAssignee = str(before?.assignedTo) ?? null;
  const afterAssignee = str(after.assignedTo) ?? null;
  return {
    changed: beforeAssignee !== afterAssignee,
    newAssignee: afterAssignee,
  };
}

/** Trigger core: move pending `reminders` when `assignedTo` changes. */
export async function handleEnquiryAssigneeChange(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined,
): Promise<number> {
  const { changed, newAssignee } = assigneeChanged(before, after);
  if (!changed || !before) return 0; // create / delete: nothing to move
  return movePendingRemindersAssignee(db, enquiryId, newAssignee);
}

export const onEnquiryWrittenReassignReminders = onDocumentWritten(
  { document: "enquiries/{id}", region: "asia-south1" },
  async (event) => {
    const before = event.data?.before.exists ? event.data.before.data() : undefined;
    const after = event.data?.after.exists ? event.data.after.data() : undefined;
    try {
      const moved = await handleEnquiryAssigneeChange(
        getFirestore(),
        event.params.id,
        before,
        after,
      );
      if (moved > 0) {
        logger.info("onEnquiryWrittenReassignReminders", {
          enquiryId: event.params.id,
          moved,
        });
      }
    } catch (error: any) {
      logger.error("onEnquiryWrittenReassignReminders failed", {
        enquiryId: event.params.id,
        error: error?.message,
      });
      throw error;
    }
  },
);
