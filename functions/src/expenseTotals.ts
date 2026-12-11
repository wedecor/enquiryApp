import { logger } from "firebase-functions/v2";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore, FieldValue } from "firebase-admin/firestore";

export type ExpenseTotalsPlan = {
  expenseTotal: number;
  expenseCount: number;
  expenseByCategory: Record<string, number>;
  profit: number | null;
};

/** Pure recompute from expense docs + optional totalCost. */
export function planExpenseTotals(
  expenses: Array<{ amount?: unknown; category?: unknown }>,
  totalCost: number | null,
): ExpenseTotalsPlan {
  let expenseTotal = 0;
  const expenseByCategory: Record<string, number> = {};
  let expenseCount = 0;
  for (const e of expenses) {
    const amount = typeof e.amount === "number" && Number.isFinite(e.amount) ? e.amount : null;
    if (amount == null || amount <= 0) continue;
    expenseCount += 1;
    expenseTotal += amount;
    const cat =
      typeof e.category === "string" && e.category.trim() ? e.category.trim() : "Misc";
    expenseByCategory[cat] = (expenseByCategory[cat] ?? 0) + amount;
  }
  expenseTotal = Math.round(expenseTotal * 100) / 100;
  for (const k of Object.keys(expenseByCategory)) {
    expenseByCategory[k] = Math.round(expenseByCategory[k] * 100) / 100;
  }
  const profit =
    totalCost == null || !Number.isFinite(totalCost)
      ? null
      : Math.round((totalCost - expenseTotal) * 100) / 100;
  return { expenseTotal, expenseCount, expenseByCategory, profit };
}

function asNumber(raw: unknown): number | null {
  return typeof raw === "number" && Number.isFinite(raw) ? raw : null;
}

function mapsEqual(a: Record<string, number>, b: Record<string, number>): boolean {
  const ak = Object.keys(a);
  const bk = Object.keys(b);
  if (ak.length !== bk.length) return false;
  for (const k of ak) {
    if (a[k] !== b[k]) return false;
  }
  return true;
}

export async function recomputeExpenseTotals(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
): Promise<ExpenseTotalsPlan | null> {
  const enquiryRef = db.collection("enquiries").doc(enquiryId);
  const summaryRef = enquiryRef.collection("financial").doc("summary");
  const [enquirySnap, summarySnap, expensesSnap] = await Promise.all([
    enquiryRef.get(),
    summaryRef.get(),
    enquiryRef.collection("expenses").limit(300).get(),
  ]);
  if (!enquirySnap.exists) return null;

  const summary = summarySnap.data() ?? {};
  const totalCost = asNumber(summary.totalCost);
  const plan = planExpenseTotals(
    expensesSnap.docs.map((d) => d.data()),
    totalCost,
  );

  const prevTotal = asNumber(summary.expenseTotal) ?? 0;
  const prevCount =
    typeof summary.expenseCount === "number" ? summary.expenseCount : 0;
  const prevBy =
    summary.expenseByCategory && typeof summary.expenseByCategory === "object"
      ? (summary.expenseByCategory as Record<string, number>)
      : {};
  const prevProfit = summary.profit === null ? null : asNumber(summary.profit);

  if (
    prevTotal === plan.expenseTotal &&
    prevCount === plan.expenseCount &&
    mapsEqual(prevBy, plan.expenseByCategory) &&
    prevProfit === plan.profit
  ) {
    return plan;
  }

  await summaryRef.set(
    {
      expenseTotal: plan.expenseTotal,
      expenseCount: plan.expenseCount,
      expenseByCategory: plan.expenseByCategory,
      profit: plan.profit,
      expensesUpdatedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  return plan;
}

export const onExpenseWritten = onDocumentWritten(
  "enquiries/{enquiryId}/expenses/{expenseId}",
  async (event) => {
    const enquiryId = event.params.enquiryId;
    try {
      await recomputeExpenseTotals(getFirestore(), enquiryId);
    } catch (error: any) {
      logger.error("onExpenseWritten failed", { enquiryId, error: error?.message });
    }
  },
);

/**
 * When totalCost changes on financial/summary, refresh profit.
 * Loop-safe: recomputeExpenseTotals only writes when values differ.
 */
export const onFinancialSummaryWrittenForExpenses = onDocumentWritten(
  "enquiries/{enquiryId}/financial/{docId}",
  async (event) => {
    if (event.params.docId !== "summary") return;
    const before = event.data?.before?.data() ?? {};
    const after = event.data?.after?.data() ?? {};
    if (!event.data?.after?.exists) return;
    const beforeCost = asNumber(before.totalCost);
    const afterCost = asNumber(after.totalCost);
    if (beforeCost === afterCost) return;
    const enquiryId = event.params.enquiryId;
    try {
      await recomputeExpenseTotals(getFirestore(), enquiryId);
    } catch (error: any) {
      logger.error("onFinancialSummaryWrittenForExpenses failed", {
        enquiryId,
        error: error?.message,
      });
    }
  },
);
