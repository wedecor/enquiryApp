import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { handleSetReengagementPref } from "../src/customerPrefs";
import { skipPendingReminders } from "../src/skipReminders";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

describe("setReengagementPref (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const pref = () => db.collection("customer_prefs").doc("9876543210").get();

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    await db.collection("enquiries").doc("e1").set({ phoneNormalized: "9876543210", assignedTo: "staff1" });
  });

  it("admin can set the preference for any customer; only the three fields are written", async () => {
    await handleSetReengagementPref(db, "admin1", { phone: "+91 98765 43210", noReminders: true });
    const snap = await pref();
    assert.equal(snap.get("noReminders"), true);
    assert.equal(snap.get("updatedBy"), "admin1");
    assert.deepEqual(Object.keys(snap.data()!).sort(), ["noReminders", "updatedAt", "updatedBy"]);
  });

  it("opting out skips pending reminders for that phone", async () => {
    await db.collection("reminders").doc("9876543210_wedding_anniversary_2027").set({
      phoneNormalized: "9876543210",
      enquiryId: "e1",
      status: "pending",
    });
    await db.collection("reminders").doc("9876543210_birthday_2027").set({
      phoneNormalized: "9876543210",
      enquiryId: "e2",
      status: "sent",
    });
    await handleSetReengagementPref(db, "admin1", { phone: "9876543210", noReminders: true });
    const pending = await db.collection("reminders").doc("9876543210_wedding_anniversary_2027").get();
    assert.equal(pending.get("status"), "skipped");
    assert.equal(pending.get("skippedReason"), "opted_out");
    assert.equal(pending.get("skippedBy"), "admin1");
    assert.equal((await db.collection("reminders").doc("9876543210_birthday_2027").get()).get("status"), "sent");
  });

  it("assigned staff can set it; unassigned staff cannot", async () => {
    await handleSetReengagementPref(db, "staff1", { phone: "9876543210", noReminders: true });
    assert.equal((await pref()).get("updatedBy"), "staff1");
    await assert.rejects(
      handleSetReengagementPref(db, "staff2", { phone: "9876543210", noReminders: false }),
      /Not assigned/,
    );
    assert.equal((await pref()).get("noReminders"), true);
  });

  it("inactive / unknown / signed-out callers and bad input are rejected", async () => {
    await assert.rejects(handleSetReengagementPref(db, "staffOff", { phone: "9876543210", noReminders: true }), /Active account/);
    await assert.rejects(handleSetReengagementPref(db, "nobody", { phone: "9876543210", noReminders: true }), /Active account/);
    await assert.rejects(handleSetReengagementPref(db, undefined, { phone: "9876543210", noReminders: true }), /signed in/);
    await assert.rejects(handleSetReengagementPref(db, "admin1", { phone: "123", noReminders: true }), /too short/);
    await assert.rejects(handleSetReengagementPref(db, "admin1", { phone: "9876543210", noReminders: "yes" }), /true or false/);
    assert.equal((await pref()).exists, false);
  });
});

describe("skipPendingReminders (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);

  beforeEach(async () => {
    await clearEmulator();
  });

  it("skips by enquiryId with enquiry_deleted / cancelled reasons", async () => {
    await db.collection("reminders").doc("r1").set({
      phoneNormalized: "111",
      enquiryId: "e99",
      status: "pending",
    });
    await db.collection("reminders").doc("r2").set({
      phoneNormalized: "222",
      enquiryId: "other",
      status: "pending",
    });
    const n = await skipPendingReminders(db, { enquiryId: "e99" }, "enquiry_deleted");
    assert.equal(n, 1);
    assert.equal((await db.collection("reminders").doc("r1").get()).get("skippedReason"), "enquiry_deleted");
    assert.equal((await db.collection("reminders").doc("r2").get()).get("status"), "pending");

    await skipPendingReminders(db, { enquiryId: "other" }, "cancelled", "system");
    assert.equal((await db.collection("reminders").doc("r2").get()).get("skippedReason"), "cancelled");
  });
});
