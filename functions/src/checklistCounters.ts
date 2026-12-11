import { logger } from "firebase-functions/v2";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { IST_OFFSET_MS } from "./istTime";
import { canonicalStatus } from "./statusVocabulary";

/** Statuses that count as finished for checklistDone. */
const DONE = new Set(["returned", "skipped"]);
/** Still out in the field (loaded or set up) — date gating is client-side. */
const OUT = new Set(["setup", "loaded"]);

export type ChecklistCounterPlan = {
  checklistTotal: number;
  checklistDone: number;
  /** Count of items in loaded/setup — stamped regardless of event date. */
  checklistOut: number;
};

export function planChecklistCounters(
  items: Array<{ status?: unknown }>,
): ChecklistCounterPlan {
  let total = 0;
  let done = 0;
  let out = 0;
  for (const item of items) {
    total += 1;
    const status = typeof item.status === "string" ? item.status : "";
    if (DONE.has(status)) done += 1;
    if (OUT.has(status)) out += 1;
  }
  return { checklistTotal: total, checklistDone: done, checklistOut: out };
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
  const plan = planChecklistCounters(itemsSnap.docs.map((d) => d.data()));
  const prevTotal = typeof data.checklistTotal === "number" ? data.checklistTotal : null;
  const prevDone = typeof data.checklistDone === "number" ? data.checklistDone : null;
  const prevOut = typeof data.checklistOut === "number" ? data.checklistOut : null;
  if (
    prevTotal === plan.checklistTotal &&
    prevDone === plan.checklistDone &&
    prevOut === plan.checklistOut
  ) {
    return plan;
  }
  await enquiryRef.update({
    checklistTotal: plan.checklistTotal,
    checklistDone: plan.checklistDone,
    checklistOut: plan.checklistOut,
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
