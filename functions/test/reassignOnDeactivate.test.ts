import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import {
  loadReassignTarget,
  openStatusRawValues,
  parseReassignTo,
  reassignOpenEnquiries,
} from "../src/reassignOnDeactivate";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

function errCode(fn: () => unknown): string | null {
  try {
    fn();
    return null;
  } catch (e) {
    return (e as { code?: string }).code ?? "unknown";
  }
}

describe("parseReassignTo (pure)", () => {
  it("absent → no reassignment; null → unassigned; uid → that user", () => {
    assert.equal(parseReassignTo(undefined, { uid: "staff1", deactivating: true }), undefined);
    assert.equal(parseReassignTo(null, { uid: "staff1", deactivating: true }), null);
    assert.equal(parseReassignTo(" staff2 ", { uid: "staff1", deactivating: true }), "staff2");
  });

  it("only with deactivation, never to the same user, must be a string", () => {
    assert.equal(errCode(() => parseReassignTo("staff2", { uid: "staff1", deactivating: false })), "invalid-argument");
    assert.equal(errCode(() => parseReassignTo("staff1", { uid: "staff1", deactivating: true })), "invalid-argument");
    assert.equal(errCode(() => parseReassignTo(42, { uid: "staff1", deactivating: true })), "invalid-argument");
  });

  it("open = new | in_talks | approved incl. legacy aliases (fits one `in` filter)", () => {
    const values = openStatusRawValues();
    for (const v of ["new", "enquired", "in_talks", "quote_sent", "approved", "confirmed"]) assert.ok(values.includes(v), v);
    for (const v of ["completed", "closed_lost", "cancelled", "not_interested"]) assert.ok(!values.includes(v), v);
    assert.ok(values.length <= 30);
  });
});

describe("reassign on deactivate (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const enq = (id: string) => db.collection("enquiries").doc(id);
  const admin = { uid: "admin1", email: "admin@example.com" };

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    await Promise.all([
      enq("open1").set({ customerName: "A", statusValue: "new", assignedTo: "staff1" }),
      enq("open2").set({ customerName: "B", statusValue: "quote_sent", assignedTo: "staff1" }),
      enq("open3").set({ customerName: "C", statusValue: "approved", assignedTo: "staff1" }),
      enq("done").set({ customerName: "D", statusValue: "completed", assignedTo: "staff1" }),
      enq("lost").set({ customerName: "E", statusValue: "closed_lost", assignedTo: "staff1" }),
      enq("merged").set({ customerName: "F", statusValue: "new", assignedTo: "staff1", mergedInto: "open1" }),
      enq("theirs").set({ customerName: "G", statusValue: "new", assignedTo: "staff2" }),
      db.collection("reminders").doc("r1").set({ enquiryId: "open3", status: "pending", assignedTo: "staff1" }),
      db.collection("reminders").doc("r2").set({ enquiryId: "done", status: "pending", assignedTo: "staff1" }),
    ]);
  });

  it("moves only open enquiries to the target, with history and reminders", async () => {
    const target = await loadReassignTarget(db, "staff2");
    const result = await reassignOpenEnquiries(db, "staff1", target, admin);
    assert.equal(result.reassigned, 3);
    assert.equal(result.remindersMoved, 1);

    for (const id of ["open1", "open2", "open3"]) {
      const data = (await enq(id).get()).data()!;
      assert.equal(data.assignedTo, "staff2", id);
      assert.equal(data.assigneeName, "Staff Two");
      assert.equal(data.updatedBy, "admin1");
      assert.ok(data.updatedAt);
      const history = await enq(id).collection("history").get();
      assert.equal(history.size, 1);
      const h = history.docs[0].data();
      assert.equal(h.field_changed, "assignedTo");
      assert.equal(h.old_value, "staff1");
      assert.equal(h.new_value, "staff2");
      assert.equal(h.user_id, "admin1");
    }
    for (const id of ["done", "lost", "merged"]) {
      assert.equal((await enq(id).get()).get("assignedTo"), "staff1", id);
    }
    assert.equal((await enq("theirs").get()).get("assignedTo"), "staff2");
    assert.equal((await db.collection("reminders").doc("r1").get()).get("assignedTo"), "staff2");
    assert.equal((await db.collection("reminders").doc("r2").get()).get("assignedTo"), "staff1");
  });

  it("null target leaves them unassigned", async () => {
    const result = await reassignOpenEnquiries(db, "staff1", await loadReassignTarget(db, null), admin);
    assert.equal(result.reassigned, 3);
    const data = (await enq("open1").get()).data()!;
    assert.equal(data.assignedTo, null);
    assert.equal(data.assigneeName, undefined);
    assert.equal((await db.collection("reminders").doc("r1").get()).get("assignedTo"), null);
  });

  it("inactive or missing target is refused", async () => {
    await assert.rejects(loadReassignTarget(db, "staffOff"), (e: { code?: string }) => e.code === "failed-precondition");
    await assert.rejects(loadReassignTarget(db, "nobody"), (e: { code?: string }) => e.code === "failed-precondition");
  });
});
