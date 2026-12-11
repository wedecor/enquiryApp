import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { FieldValue } from "firebase-admin/firestore";
import { planRederive } from "./2026_12_rederive_payment_status.js";

function isDelete(value: unknown): boolean {
  return (
    typeof value === "object" &&
    value !== null &&
    typeof (value as { isEqual?: (o: unknown) => boolean }).isEqual === "function" &&
    (value as { isEqual: (o: unknown) => boolean }).isEqual(FieldValue.delete())
  );
}

describe("planRederive", () => {
  it("absent payment fields with no total → no change", () => {
    const plan = planRederive("e1", { totalCost: null, advancePaid: null });
    assert.equal(plan, null);
  });

  it("explicit null payment fields with no total → delete planned", () => {
    const plan = planRederive("e2", {
      totalCost: null,
      advancePaid: null,
      paymentStatus: null,
      paymentStatusValue: null,
      paymentStatusLabel: null,
    });
    assert.ok(plan);
    assert.equal(isDelete(plan!.after.paymentStatus), true);
    assert.equal(isDelete(plan!.after.paymentStatusValue), true);
    assert.equal(isDelete(plan!.after.paymentStatusLabel), true);
  });

  it("after delete (fields absent) with no total → no change", () => {
    const plan = planRederive("e3", {
      totalCost: null,
      advancePaid: null,
      updatedAt: { seconds: 1 },
    });
    assert.equal(plan, null);
  });

  it("treats null the same as absent when derived status already matches", () => {
    const withNullMirror = planRederive("e4", {
      totalCost: 1000,
      advancePaid: 0,
      paymentStatus: null,
      paymentStatusValue: "pending",
      paymentStatusLabel: "Pending",
    });
    // paymentStatus null ≠ derived → still plans to set the mirror
    assert.ok(withNullMirror);
    assert.equal(withNullMirror!.after.paymentStatus, "pending");

    const fullySet = planRederive("e5", {
      totalCost: 1000,
      advancePaid: 0,
      paymentStatus: "pending",
      paymentStatusValue: "pending",
      paymentStatusLabel: "Pending",
    });
    assert.equal(fullySet, null);

    const valueNullFallsThrough = planRederive("e6", {
      totalCost: 1000,
      advancePaid: 0,
      paymentStatus: "pending",
      paymentStatusValue: null,
      paymentStatusLabel: "Pending",
    });
    assert.equal(valueNullFallsThrough, null);
  });
});
