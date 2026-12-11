import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { Timestamp } from "firebase-admin/firestore";
import { runAutoExpire } from "../src/autoExpireEnquiries";
import { applyFollowUpOnWrite, runFollowUpReminders } from "../src/followUps";
import { DEFAULT_FOLLOW_UP_CONFIG } from "../src/followUpsLogic";
import { LOST_REASON_DATE_PASSED } from "../src/lostReasonVocabulary";
import { clearEmulator, hasEmulator, inbox, seedUsers, testDb } from "./helpers";

const ist = (s: string) => new Date(`${s}:00+05:30`);

describe("autoExpireEnquiries (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const ref = (id: string) => db.collection("enquiries").doc(id);
  const NOW = ist("2026-11-10T12:00");

  const base = (over: Record<string, unknown>) => ({
    customerName: "Priya Sharma",
    eventTypeLabel: "Birthday",
    assignedTo: "staff1",
    createdAt: Timestamp.fromDate(ist("2026-10-20T10:00")),
    eventDate: Timestamp.fromDate(ist("2026-11-08T00:00")),
    ...over,
  });

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    await db.collection("app_config").doc("followups_state").set({ backfilledAt: Timestamp.now() });
  });

  it("undecided past-event New / In Talks → closed_lost date_passed; summary notify once", async () => {
    await ref("new1").set(base({ statusValue: "new" }));
    await ref("talk1").set(base({ statusValue: "quote_sent" })); // legacy alias of In Talks
    const first = await runAutoExpire(db, NOW);
    const second = await runAutoExpire(db, new Date(NOW.getTime() + 4 * 60 * 60 * 1000));

    assert.equal(first.changed, 2);
    assert.equal(first.closedUndecided, 2);
    assert.equal(second.changed, 0, "idempotent");
    assert.equal(second.closedUndecided, 0);
    for (const id of ["new1", "talk1"]) {
      const doc = await ref(id).get();
      assert.equal(doc.get("statusValue"), "closed_lost");
      assert.equal(doc.get("lostReason"), LOST_REASON_DATE_PASSED);
      assert.equal(doc.get("lostReasonNote"), null);
      assert.equal(doc.get("statusUpdatedBy"), "system:auto-close");
      assert.ok(doc.get("lostAt"));
      assert.equal(doc.get("pastEventReviewAt"), undefined);
      const history = (await ref(id).collection("history").get()).docs.map((d) => d.data());
      assert.ok(history.some((h) => h.field_changed === "statusValue" && h.new_value === "closed_lost"));
      assert.equal(history[0].user_id, "system");
    }
    // One summary push per admin per run — not per enquiry.
    const adminItems = (await inbox(db, "admin1")).filter(
      (n) => n.data?.reason === "date_passed_summary",
    );
    assert.equal(adminItems.length, 1);
    assert.match(String(adminItems[0].body), /2 undecided enquiries auto-closed/);
    assert.equal((await inbox(db, "staff1")).length, 0);
    assert.equal((await inbox(db, "adminOff")).length, 0);
  });

  it("approved past-event enquiries still auto-complete with history and notifications", async () => {
    await ref("booked").set(base({ statusValue: "approved" }));
    const res = await runAutoExpire(db, NOW);
    assert.equal(res.changed, 1);
    assert.equal(res.closedUndecided, 0);
    const doc = await ref("booked").get();
    assert.equal(doc.get("statusValue"), "completed");
    assert.equal(doc.get("statusUpdatedBy"), "system:auto-complete");
    assert.ok(doc.get("completedAt"));
    const history = (await ref("booked").collection("history").get()).docs.map((d) => d.data());
    assert.ok(history.some((h) => h.field_changed === "statusValue" && h.new_value === "completed"));
    assert.equal((await inbox(db, "staff1")).filter((n) => n.title === "Enquiry Auto-Completed").length, 1);
    assert.equal((await runAutoExpire(db, NOW)).changed, 0, "idempotent");
  });

  it("multi-function bookings close only after the LAST function day", async () => {
    await ref("multi").set(
      base({
        statusValue: "in_talks",
        eventDate: Timestamp.fromDate(ist("2026-11-09T00:00")),
        functions: [
          { id: "a", eventType: "haldi", date: Timestamp.fromDate(ist("2026-11-07T00:00")) },
          { id: "b", eventType: "wedding", date: Timestamp.fromDate(ist("2026-11-12T00:00")) },
        ],
      }),
    );
    const res = await runAutoExpire(db, NOW);
    assert.equal(res.closedUndecided, 0);
    assert.equal((await ref("multi").get()).get("statusValue"), "in_talks");
  });

  it("terminal, future and merged enquiries are left alone", async () => {
    await ref("lost").set(base({ statusValue: "closed_lost" }));
    await ref("future").set(
      base({ statusValue: "new", eventDate: Timestamp.fromDate(ist("2026-12-01T00:00")) }),
    );
    await ref("merged").set(base({ statusValue: "new", mergedInto: "x" }));
    const res = await runAutoExpire(db, NOW);
    assert.equal(res.closedUndecided, 0);
    assert.equal(res.changed, 0);
  });

  it("after auto-close, daily follow-up job does not match the enquiry", async () => {
    await ref("e1").set(
      base({ statusValue: "in_talks", createdAt: Timestamp.fromDate(ist("2026-11-05T09:00")) }),
    );
    await applyFollowUpOnWrite(db, "e1", null, DEFAULT_FOLLOW_UP_CONFIG, ist("2026-11-05T09:00"));
    await runAutoExpire(db, NOW);
    const doc = (await ref("e1").get()).data()!;
    assert.equal(doc.statusValue, "closed_lost");
    assert.equal(doc.lostReason, LOST_REASON_DATE_PASSED);
    const stats = await runFollowUpReminders(db, NOW);
    assert.equal(stats.matched, 0);
  });
});
