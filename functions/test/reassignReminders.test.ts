import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import {
  assigneeChanged,
  customerChanged,
  handleEnquiryAssigneeChange,
  handleEnquiryCustomerChange,
} from "../src/reassignReminders";
import { reminderIdForPhone } from "../src/skipReminders";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

describe("assigneeChanged (pure)", () => {
  it("detects assign, reassign, and unassign", () => {
    assert.deepEqual(assigneeChanged({ assignedTo: "a" }, { assignedTo: "b" }), {
      changed: true,
      newAssignee: "b",
    });
    assert.deepEqual(assigneeChanged({}, { assignedTo: "a" }), {
      changed: true,
      newAssignee: "a",
    });
    assert.deepEqual(assigneeChanged({ assignedTo: "a" }, {}), {
      changed: true,
      newAssignee: null,
    });
    assert.deepEqual(assigneeChanged({ assignedTo: "a" }, { assignedTo: "a" }), {
      changed: false,
      newAssignee: "a",
    });
  });
});

describe("customerChanged / reminderIdForPhone (pure)", () => {
  const before = { customerName: "Priya", customerPhone: "98765 43210", phoneNormalized: "9876543210" };

  it("only a new name or phone counts", () => {
    assert.equal(customerChanged(before, { ...before, notes: "x" }), null);
    assert.equal(customerChanged(undefined, before), null);
    assert.equal(customerChanged(before, { ...before, customerName: "Priya R" })?.customerName, "Priya R");
    const moved = { ...before, customerPhone: "9123456789", phoneNormalized: "9123456789" };
    assert.equal(customerChanged(before, moved)?.phoneNormalized, "9123456789");
  });

  it("the reminder id follows the phone", () => {
    const id = "9876543210_wedding_anniversary_2027";
    assert.equal(reminderIdForPhone(id, "9876543210", "9123456789"), "9123456789_wedding_anniversary_2027");
    assert.equal(reminderIdForPhone(id, "9876543210", "9876543210"), null);
    assert.equal(reminderIdForPhone(id, "9876543210", ""), null);
  });
});

describe("handleEnquiryAssigneeChange (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
  });

  it("moves pending reminders to the new assignee", async () => {
    await db.collection("reminders").doc("r1").set({
      enquiryId: "e1",
      status: "pending",
      assignedTo: "staff1",
    });
    await db.collection("reminders").doc("r2").set({
      enquiryId: "e1",
      status: "sent",
      assignedTo: "staff1",
    });
    await db.collection("reminders").doc("r3").set({
      enquiryId: "other",
      status: "pending",
      assignedTo: "staff1",
    });

    const moved = await handleEnquiryAssigneeChange(
      db,
      "e1",
      { assignedTo: "staff1" },
      { assignedTo: "staff2" },
    );
    assert.equal(moved, 1);
    assert.equal((await db.collection("reminders").doc("r1").get()).get("assignedTo"), "staff2");
    assert.equal((await db.collection("reminders").doc("r2").get()).get("assignedTo"), "staff1");
    assert.equal((await db.collection("reminders").doc("r3").get()).get("assignedTo"), "staff1");
  });

  it("a corrected phone moves the queued wish to the new number", async () => {
    await db.collection("reminders").doc("9876543210_birthday_2027").set({
      enquiryId: "e1",
      status: "pending",
      phoneNormalized: "9876543210",
      customerPhone: "9876543210",
      customerName: "Priya",
    });
    const before = { customerName: "Priya", customerPhone: "9876543210", phoneNormalized: "9876543210" };
    const after = { ...before, customerPhone: "9123456789", phoneNormalized: "9123456789" };
    assert.equal(await handleEnquiryCustomerChange(db, "e1", before, after), 1);
    assert.equal((await db.collection("reminders").doc("9876543210_birthday_2027").get()).exists, false);
    const moved = await db.collection("reminders").doc("9123456789_birthday_2027").get();
    assert.equal(moved.get("customerPhone"), "9123456789");
    assert.equal(moved.get("status"), "pending");
  });

  it("no-ops on create (no before)", async () => {
    await db.collection("reminders").doc("r1").set({
      enquiryId: "e1",
      status: "pending",
      assignedTo: null,
    });
    const moved = await handleEnquiryAssigneeChange(db, "e1", undefined, { assignedTo: "staff1" });
    assert.equal(moved, 0);
  });
});
