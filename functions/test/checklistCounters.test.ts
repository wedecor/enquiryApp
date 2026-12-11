import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { planChecklistCounters, istCalendarDay } from "../src/checklistCounters";

describe("planChecklistCounters", () => {
  const beforeEvent = new Date("2026-12-10T06:00:00Z"); // 11:30 IST Dec 10
  const afterEvent = new Date("2026-12-12T06:00:00Z"); // Dec 12 IST
  const eventDate = new Date("2026-12-11T00:00:00+05:30"); // event day Dec 11 IST

  it("counts total and done (returned/skipped)", () => {
    const plan = planChecklistCounters(
      [
        { status: "todo" },
        { status: "packed" },
        { status: "returned" },
        { status: "skipped" },
      ],
      eventDate,
      beforeEvent,
    );
    assert.equal(plan.checklistTotal, 4);
    assert.equal(plan.checklistDone, 2);
    assert.equal(plan.checklistUnreturned, 0, "before event day: no unreturned");
  });

  it("unreturned only after event day for setup/loaded", () => {
    const items = [
      { status: "setup" },
      { status: "loaded" },
      { status: "packed" },
      { status: "returned" },
      { status: "skipped" },
    ];
    const before = planChecklistCounters(items, eventDate, beforeEvent);
    assert.equal(before.checklistUnreturned, 0);
    const after = planChecklistCounters(items, eventDate, afterEvent);
    assert.equal(after.checklistUnreturned, 2);
    assert.equal(after.checklistDone, 2);
  });

  it("IST day boundary: still event day → not unreturned", () => {
    // 2026-12-11 20:00 IST = 14:30 UTC — same IST calendar day as event
    const sameDayEvening = new Date("2026-12-11T14:30:00Z");
    assert.equal(istCalendarDay(sameDayEvening), "2026-12-11");
    const plan = planChecklistCounters([{ status: "setup" }], eventDate, sameDayEvening);
    assert.equal(plan.checklistUnreturned, 0);
  });

  it("empty list → zeros", () => {
    assert.deepEqual(planChecklistCounters([], eventDate, afterEvent), {
      checklistTotal: 0,
      checklistDone: 0,
      checklistUnreturned: 0,
    });
  });
});
