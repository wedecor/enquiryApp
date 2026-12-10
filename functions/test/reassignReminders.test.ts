import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { assigneeChanged, handleEnquiryAssigneeChange } from "../src/reassignReminders";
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
