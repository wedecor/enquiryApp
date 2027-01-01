import { logger } from "firebase-functions/v2";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore } from "firebase-admin/firestore";
import { normalizePhone } from "./customers";
import { syncDerivedFields } from "./enquiryDerived";
import { movePendingRemindersAssignee, movePendingRemindersCustomer } from "./skipReminders";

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

function customerOf(data: FirebaseFirestore.DocumentData) {
  return {
    customerName: str(data.customerName) ?? "Customer",
    customerPhone: str(data.customerPhone) ?? str(data.whatsappNumber),
    phoneNormalized: str(data.phoneNormalized) ?? normalizePhone(data.customerPhone),
  };
}

/** New name / phone when either changed on an existing enquiry, else null. Pure. */
export function customerChanged(
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined,
): ReturnType<typeof customerOf> | null {
  if (!before || !after) return null;
  const a = customerOf(before);
  const b = customerOf(after);
  return a.customerName === b.customerName &&
    a.customerPhone === b.customerPhone &&
    a.phoneNormalized === b.phoneNormalized
    ? null
    : b;
}

/** Trigger core: queued wishes follow a corrected customer name or phone number. */
export async function handleEnquiryCustomerChange(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined,
): Promise<number> {
  const customer = customerChanged(before, after);
  return customer ? movePendingRemindersCustomer(db, enquiryId, customer) : 0;
}

/**
 * Keeps what hangs off an enquiry in step with it: queued wishes (assignee, customer
 * name / phone) and the derived search fields (enquiryDerived.ts).
 */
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
      const updated = await handleEnquiryCustomerChange(getFirestore(), event.params.id, before, after);
      if (updated > 0) {
        logger.info("onEnquiryWrittenReassignReminders: customer updated on reminders", {
          enquiryId: event.params.id,
          updated,
        });
      }
      await syncDerivedFields(getFirestore(), event.params.id, before, after);
    } catch (error: any) {
      logger.error("onEnquiryWrittenReassignReminders failed", {
        enquiryId: event.params.id,
        error: error?.message,
      });
      throw error;
    }
  },
);
