import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { Timestamp } from "firebase-admin/firestore";
import { handleSetReengagementPref } from "../src/customerPrefs";
import { handleEnquiryRestored } from "../src/reengagement";
import { unskipReminders } from "../src/skipReminders";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

const PHONE = "9876543210";
const NOW = new Date("2026-12-11T06:00:00.000Z"); // 11:30 IST, 11 Dec 2026
const TODAY_IST_MIDNIGHT = new Date("2026-12-10T18:30:00.000Z");

/** Completed, past, non-corporate: wish-eligible. */
const eligibleEnquiry = (extra: Record<string, unknown> = {}) => ({
  customerName: "Asha",
  customerPhone: PHONE,
  phoneNormalized: PHONE,
  eventType: "birthday",
  eventDate: Timestamp.fromDate(new Date("2025-12-20T06:30:00.000Z")),
  statusValue: "completed",
  assignedTo: "staff1",
  ...extra,
});

const skipped = (reason: string, occasionDate: Date, extra: Record<string, unknown> = {}) => ({
  enquiryId: "e1",
  phoneNormalized: PHONE,
  occasionDate: Timestamp.fromDate(occasionDate),
  status: "skipped",
  skippedReason: reason,
  skippedAt: Timestamp.fromDate(new Date("2026-11-01T00:00:00.000Z")),
  skippedBy: "system:reengagement",
  assignedTo: "staffOld",
  ...extra,
});

describe("unskipReminders (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const reminder = (id: string) => db.collection("reminders").doc(id).get();

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
  });

  it("enquiry restore: upcoming enquiry_deleted reminders go back to pending, skipped fields cleared", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    await db.collection("reminders").doc("today").set(skipped("enquiry_deleted", TODAY_IST_MIDNIGHT));
    await db.collection("reminders").doc("future").set(skipped("enquiry_deleted", new Date("2027-01-05T00:00:00Z")));
    await db.collection("reminders").doc("past").set(skipped("enquiry_deleted", new Date("2026-12-10T18:29:00Z")));

    const result = await handleEnquiryRestored(db, "e1", { ...eligibleEnquiry(), restoredAt: Timestamp.now() }, NOW);
    assert.deepEqual(result, { unskipped: 2, reskipped: 0 });

    for (const id of ["today", "future"]) {
      const r = await reminder(id);
      assert.equal(r.get("status"), "pending", id);
      assert.equal(r.get("skippedReason"), undefined);
      assert.equal(r.get("skippedAt"), undefined);
      assert.equal(r.get("skippedBy"), undefined);
      assert.equal(r.get("assignedTo"), "staff1", "follows the enquiry's current assignee");
    }
    assert.equal((await reminder("past")).get("status"), "skipped");
  });

  it("enquiry restore never un-skips cancelled, merged or opted_out reminders", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    const future = new Date("2027-02-01T00:00:00Z");
    await db.collection("reminders").doc("c").set(skipped("cancelled", future));
    await db.collection("reminders").doc("m").set(skipped("merged", future));
    await db.collection("reminders").doc("o").set(skipped("opted_out", future));

    await handleEnquiryRestored(db, "e1", { ...eligibleEnquiry(), restoredAt: Timestamp.now() }, NOW);
    assert.equal((await reminder("c")).get("skippedReason"), "cancelled");
    assert.equal((await reminder("m")).get("skippedReason"), "merged");
    assert.equal((await reminder("o")).get("skippedReason"), "opted_out");
  });

  it("a plain create (no restoredAt) does nothing", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    await db.collection("reminders").doc("r").set(skipped("enquiry_deleted", new Date("2027-01-05T00:00:00Z")));
    assert.equal(await handleEnquiryRestored(db, "e1", eligibleEnquiry(), NOW), null);
    assert.equal((await reminder("r")).get("status"), "skipped");
  });

  it("restored enquiry that is cancelled / reminders off keeps its wishes skipped", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry({ statusValue: "cancelled" }));
    await db.collection("reminders").doc("r").set(skipped("enquiry_deleted", new Date("2027-01-05T00:00:00Z")));
    await handleEnquiryRestored(db, "e1", { restoredAt: Timestamp.now() }, NOW);
    assert.equal((await reminder("r")).get("status"), "skipped");
  });

  it("restored enquiry of an opted-out customer: reminder stays skipped as opted_out", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    await db.collection("customer_prefs").doc(PHONE).set({ noReminders: true });
    await db.collection("reminders").doc("r").set(skipped("enquiry_deleted", new Date("2027-01-05T00:00:00Z")));
    const result = await handleEnquiryRestored(db, "e1", { restoredAt: Timestamp.now() }, NOW);
    assert.deepEqual(result, { unskipped: 0, reskipped: 1 });
    const r = await reminder("r");
    assert.equal(r.get("status"), "skipped");
    assert.equal(r.get("skippedReason"), "opted_out");
  });

  it("re-opt-in: setReengagementPref(false) un-skips upcoming opted_out reminders for that phone only", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    await db.collection("customer_prefs").doc(PHONE).set({ noReminders: true });
    const upcoming = new Date(Date.now() + 30 * 86400000);
    await db.collection("reminders").doc("mine").set(skipped("opted_out", upcoming));
    await db.collection("reminders").doc("old").set(skipped("opted_out", new Date("2024-01-01T00:00:00Z")));
    await db.collection("reminders").doc("cancelled").set(skipped("cancelled", upcoming));
    await db.collection("reminders").doc("merged").set(skipped("merged", upcoming));
    await db.collection("reminders").doc("other").set(
      skipped("opted_out", upcoming, { phoneNormalized: "9123456780", enquiryId: "e2" }),
    );

    await handleSetReengagementPref(db, "admin1", { phone: PHONE, noReminders: false });

    assert.equal((await reminder("mine")).get("status"), "pending");
    assert.equal((await reminder("mine")).get("skippedReason"), undefined);
    assert.equal((await reminder("old")).get("status"), "skipped");
    assert.equal((await reminder("cancelled")).get("skippedReason"), "cancelled");
    assert.equal((await reminder("merged")).get("skippedReason"), "merged");
    assert.equal((await reminder("other")).get("status"), "skipped");
  });

  it("re-opt-in for a deleted enquiry: stays skipped, re-labelled enquiry_deleted so a restore revives it", async () => {
    await db.collection("reminders").doc("r").set(skipped("opted_out", new Date("2027-01-05T00:00:00Z")));
    const result = await unskipReminders(db, { phoneNormalized: PHONE }, "opted_out", { now: NOW });
    assert.deepEqual(result, { unskipped: 0, reskipped: 1 });
    assert.equal((await reminder("r")).get("skippedReason"), "enquiry_deleted");

    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    await handleEnquiryRestored(db, "e1", { restoredAt: Timestamp.now() }, NOW);
    assert.equal((await reminder("r")).get("status"), "pending");
  });

  it("opt-out then opt-in round trip", async () => {
    await db.collection("enquiries").doc("e1").set(eligibleEnquiry());
    await db.collection("reminders").doc("r").set({
      enquiryId: "e1",
      phoneNormalized: PHONE,
      occasionDate: Timestamp.fromDate(new Date(Date.now() + 10 * 86400000)),
      status: "pending",
      assignedTo: "staff1",
    });
    await handleSetReengagementPref(db, "staff1", { phone: PHONE, noReminders: true });
    assert.equal((await reminder("r")).get("skippedReason"), "opted_out");
    await handleSetReengagementPref(db, "staff1", { phone: PHONE, noReminders: false });
    assert.equal((await reminder("r")).get("status"), "pending");
  });

  it("requires a filter", async () => {
    assert.deepEqual(await unskipReminders(db, {}, "opted_out"), { unskipped: 0, reskipped: 0 });
  });
});
