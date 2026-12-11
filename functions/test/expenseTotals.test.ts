import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { planExpenseTotals } from "../src/expenseTotals";

describe("planExpenseTotals", () => {
  it("sums expenses and profit when totalCost set", () => {
    const plan = planExpenseTotals(
      [
        { amount: 1000, category: "Flowers" },
        { amount: 500.555, category: "Labour" },
        { amount: 1000, category: "Flowers" },
      ],
      10000,
    );
    assert.equal(plan.expenseCount, 3);
    assert.equal(plan.expenseTotal, 2500.56);
    assert.equal(plan.expenseByCategory.Flowers, 2000);
    assert.equal(plan.expenseByCategory.Labour, 500.56);
    assert.equal(plan.profit, 7499.44);
  });

  it("profit null when no totalCost", () => {
    const plan = planExpenseTotals([{ amount: 100, category: "Misc" }], null);
    assert.equal(plan.expenseTotal, 100);
    assert.equal(plan.profit, null);
  });

  it("cancelled loss: expenses exceed charged", () => {
    const plan = planExpenseTotals([{ amount: 3000, category: "Transport" }], 1000);
    assert.equal(plan.profit, -2000);
  });

  it("skips non-positive amounts", () => {
    const plan = planExpenseTotals(
      [{ amount: 0, category: "X" }, { amount: -5, category: "Y" }, { amount: 10, category: "Z" }],
      50,
    );
    assert.equal(plan.expenseCount, 1);
    assert.equal(plan.expenseTotal, 10);
    assert.equal(plan.profit, 40);
  });

  it("loop guard inputs: identical plans compare equal for callers", () => {
    const a = planExpenseTotals([{ amount: 10, category: "Misc" }], 100);
    const b = planExpenseTotals([{ amount: 10, category: "Misc" }], 100);
    assert.deepEqual(a, b);
  });
});
