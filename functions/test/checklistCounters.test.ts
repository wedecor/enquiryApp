import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { planChecklistCounters, istCalendarDay } from "../src/checklistCounters";

describe("planChecklistCounters", () => {
  it("counts total and done (returned/skipped)", () => {
    const plan = planChecklistCounters([
      { status: "todo" },
      { status: "packed" },
      { status: "returned" },
      { status: "skipped" },
    ]);
    assert.equal(plan.checklistTotal, 4);
    assert.equal(plan.checklistDone, 2);
    assert.equal(plan.checklistOut, 0);
  });

  it("checklistOut counts loaded/setup regardless of date", () => {
    const plan = planChecklistCounters([
      { status: "setup" },
      { status: "loaded" },
      { status: "packed" },
      { status: "returned" },
      { status: "skipped" },
    ]);
    assert.equal(plan.checklistOut, 2);
    assert.equal(plan.checklistDone, 2);
    assert.equal(plan.checklistTotal, 5);
  });

  it("istCalendarDay helper still works for client/IST tests", () => {
    const sameDayEvening = new Date("2026-12-11T14:30:00Z"); // 20:00 IST
    assert.equal(istCalendarDay(sameDayEvening), "2026-12-11");
  });

  it("empty list → zeros", () => {
    assert.deepEqual(planChecklistCounters([]), {
      checklistTotal: 0,
      checklistDone: 0,
      checklistOut: 0,
    });
  });
});
