import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { FieldValue, Timestamp } from "firebase-admin/firestore";
import { DEFAULT_FOLLOW_UP_CONFIG, FollowUpConfig, planFollowUpOnWrite } from "../src/followUpsLogic";
import { applyFollowUpOnWrite } from "../src/followUps";
import { deriveEnquiryNotificationEvents } from "../src/notifications";
import { assigneeChanged } from "../src/reassignReminders";
import { stampFields } from "../src/occasionStamping";
import { flagPastEventOpenEnquiries } from "../src/autoExpireEnquiries";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

/** Item 24: server writes stamp `updatedAt`; triggers ignore updatedAt-only changes. */

const cfg: FollowUpConfig = { ...DEFAULT_FOLLOW_UP_CONFIG, enabled: true };
const ist = (s: string) => new Date(`${s}:00+05:30`);
const NOW = ist("2026-11-04T08:05");

function enquiry(over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    customerName: "Priya Sharma",
    eventTypeLabel: "Birthday",
    statusValue: "in_talks",
    assignedTo: "staff1",
    createdAt: ist("2026-11-01T08:00"),
    eventDate: ist("2026-12-20T00:00"),
    updatedAt: Timestamp.fromDate(ist("2026-11-04T08:00")),
    updatedBy: "staff1",
    ...over,
  };
}

describe("updatedAt-only changes are ignored by triggers (pure)", () => {
  const before = enquiry();
  const after = { ...before, updatedAt: Timestamp.fromDate(NOW) };

  it("notify trigger: no notification", () => {
    assert.deepEqual(deriveEnquiryNotificationEvents(before, after, NOW), []);
  });

  it("reassign trigger: nothing to move", () => {
    assert.equal(assigneeChanged(before, after).changed, false);
  });

  it("follow-up trigger: no write (even with the old pipeline on)", () => {
    const scheduled = { ...before, ...planFollowUpOnWrite(null, before, cfg, NOW)!.fields };
    assert.equal(planFollowUpOnWrite(scheduled, { ...scheduled, updatedAt: Timestamp.fromDate(NOW) }, cfg, NOW), null);
    assert.equal(planFollowUpOnWrite(before, after, DEFAULT_FOLLOW_UP_CONFIG, NOW), null);
  });

  it("follow-up trigger does not loop on its own write (fields + updatedAt)", () => {
    const fresh = enquiry({ statusValue: "new" });
    const update = planFollowUpOnWrite(null, fresh, cfg, NOW);
    assert.ok(update);
    const written = { ...fresh, ...update.fields, updatedAt: Timestamp.fromDate(NOW) };
    assert.equal(planFollowUpOnWrite(fresh, written, cfg, NOW), null);
  });

  it("occasion stamps carry updatedAt", () => {
    const fields = stampFields({
      occasionKind: "birthday",
      occasionDate: ist("2026-03-01T00:00"),
      occasionMonthDay: "03-01",
    } as Parameters<typeof stampFields>[0]);
    assert.ok(fields.updatedAt instanceof FieldValue);
  });
});

describe("server writes set updatedAt (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const ref = (id: string) => db.collection("enquiries").doc(id);

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
  });

  it("follow-up bookkeeping stamps updatedAt", async () => {
    const stale = Timestamp.fromDate(ist("2026-10-01T00:00"));
    await ref("e1").set(enquiry({ statusValue: "new", updatedAt: stale }));
    const update = await applyFollowUpOnWrite(db, "e1", null, cfg, NOW);
    assert.ok(update);
    const doc = (await ref("e1").get()).data()!;
    assert.ok((doc.updatedAt as Timestamp).toMillis() > stale.toMillis());
  });

  it("past-event flag stamps updatedAt", async () => {
    const stale = Timestamp.fromDate(ist("2026-10-01T00:00"));
    await ref("p1").set(
      enquiry({ statusValue: "new", eventDate: Timestamp.fromDate(ist("2026-11-01T00:00")), updatedAt: stale }),
    );
    const flagged = await flagPastEventOpenEnquiries(db, NOW, ["admin1"]);
    assert.equal(flagged, 1);
    const doc = (await ref("p1").get()).data()!;
    assert.ok(doc.pastEventReviewAt);
    assert.ok((doc.updatedAt as Timestamp).toMillis() > stale.toMillis());
  });
});
