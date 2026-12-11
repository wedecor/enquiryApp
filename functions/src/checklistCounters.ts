import { logger } from "firebase-functions/v2";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { IST_OFFSET_MS, istDayStart } from "./istTime";
import { canonicalStatus } from "./statusVocabulary";

/** Statuses that count as finished for checklistDone. */
const DONE = new Set(["returned", "skipped"]);
/** After event day: still out (not returned). */
const UNRETURNED = new Set(["setup", "loaded"]);

export type ChecklistCounterPlan = {
  checklistTotal: number;
  checklistDone: number;
  checklistUnreturned: number;
};

export function planChecklistCounters(
  items: Array<{ status?: unknown }>,
  eventDate: Date | null,
  now: Date = new Date(),
): ChecklistCounterPlan {
  let total = 0;
  let done = 0;
  let unreturned = 0;
  const eventDayPassed =
    eventDate != null && istDayStart(now).getTime() > istDayStart(eventDate).getTime();
  for (const item of items) {
    total += 1;
    const status = typeof item.status === "string" ? item.status : "";
    if (DONE.has(status)) done += 1;
    if (eventDayPassed && UNRETURNED.has(status)) unreturned += 1;
  }
  return { checklistTotal: total, checklistDone: done, checklistUnreturned: unreturned };
}

function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

/** Pure helper for tests: IST calendar day of [d] as YYYY-MM-DD. */
export function istCalendarDay(d: Date): string {
  const ist = new Date(d.getTime() + IST_OFFSET_MS);
  const y = ist.getUTCFullYear();
  const m = String(ist.getUTCMonth() + 1).padStart(2, "0");
  const day = String(ist.getUTCDate()).padStart(2, "0");
  return `${y}-${m}-${day}`;
}

export async function recomputeChecklistCounters(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
  now: Date = new Date(),
): Promise<ChecklistCounterPlan | null> {
  const enquiryRef = db.collection("enquiries").doc(enquiryId);
  const [enquirySnap, itemsSnap] = await Promise.all([
    enquiryRef.get(),
    enquiryRef.collection("checklist").limit(300).get(),
  ]);
  if (!enquirySnap.exists) return null;
  const data = enquirySnap.data() ?? {};
  const status = canonicalStatus(data.statusValue);
  if (status !== "approved" && status !== "completed") {
    // Still stamp zeros so list badges clear if status moved away from booking.
  }
  const eventDate = toDate(data.eventDate) ?? toDate(data.eventStartDate);
  const plan = planChecklistCounters(
    itemsSnap.docs.map((d) => d.data()),
    eventDate,
    now,
  );
  const prevTotal = typeof data.checklistTotal === "number" ? data.checklistTotal : null;
  const prevDone = typeof data.checklistDone === "number" ? data.checklistDone : null;
  const prevUn =
    typeof data.checklistUnreturned === "number" ? data.checklistUnreturned : null;
  if (
    prevTotal === plan.checklistTotal &&
    prevDone === plan.checklistDone &&
    prevUn === plan.checklistUnreturned
  ) {
    return plan;
  }
  await enquiryRef.update({
    checklistTotal: plan.checklistTotal,
    checklistDone: plan.checklistDone,
    checklistUnreturned: plan.checklistUnreturned,
    checklistCountersUpdatedAt: FieldValue.serverTimestamp(),
  });
  return plan;
}

export const onChecklistWritten = onDocumentWritten(
  "enquiries/{enquiryId}/checklist/{itemId}",
  async (event) => {
    const enquiryId = event.params.enquiryId;
    try {
      await recomputeChecklistCounters(getFirestore(), enquiryId);
    } catch (error: any) {
      logger.error("onChecklistWritten failed", { enquiryId, error: error?.message });
    }
  },
);
