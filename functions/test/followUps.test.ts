import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Timestamp } from "firebase-admin/firestore";
import {
  DEFAULT_FOLLOW_UP_CONFIG,
  FOLLOW_UP_WINDOW_DAYS,
  FOLLOW_UP_QUIET_HOURS,
  FollowUpConfig,
  followUpNotificationId,
  isFollowUpDue,
  followUpNotificationContent,
  isFollowUpPushDue,
  isPreEventConfirmNotified,
  nextAutoDueAt,
  nextIstSlot,
  preEventConfirmNotificationId,
  parseFollowUpConfig,
  planFollowUpOnWrite,
  reminderNotificationId,
  reminderRecipients,
  reminderStageDue,
} from "../src/followUpsLogic";
import { applyFollowUpOnWrite, compareReminderMatches, runFollowUpReminders } from "../src/followUps";
import { clearEmulator, hasEmulator, inbox, seedUsers, testDb } from "./helpers";

/** Old schedule still works when explicitly enabled. */
const cfg: FollowUpConfig = { ...DEFAULT_FOLLOW_UP_CONFIG, enabled: true };
const H = 60 * 60 * 1000;
const ist = (s: string) => new Date(`${s}:00+05:30`);

function enquiry(over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    customerName: "Priya Sharma",
    eventTypeLabel: "Birthday",
    statusValue: "new",
    assignedTo: "staff1",
    createdAt: ist("2026-11-04T08:00"),
    eventDate: ist("2026-12-20T00:00"),
    ...over,
  };
}

function hydrateFixtureData(raw: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = { ...raw };
  for (const key of ["eventDate", "lastContactAt", "lastReminderSentAt", "followUpDueAt", "followUpLastCompletedAt", "pastEventReviewAt", "createdAt", "approvedAt"]) {
    if (typeof out[key] === "string") out[key] = new Date(out[key] as string);
  }
  if (Array.isArray(out.functions)) {
    out.functions = (out.functions as Record<string, unknown>[]).map((f) => ({
      ...f,
      date: typeof f.date === "string" ? new Date(f.date) : f.date,
    }));
  }
  return out;
}

describe("follow-up config (pure)", () => {
  it("defaults: old pipeline OFF; daily reminders ON; window 10 / quiet 48", () => {
    assert.equal(FOLLOW_UP_WINDOW_DAYS, 10);
    assert.equal(FOLLOW_UP_QUIET_HOURS, 48);
    assert.deepEqual(parseFollowUpConfig(undefined), DEFAULT_FOLLOW_UP_CONFIG);
    assert.equal(DEFAULT_FOLLOW_UP_CONFIG.enabled, false);
    assert.equal(DEFAULT_FOLLOW_UP_CONFIG.dailyRemindersEnabled, true);
  });

  it("scheduledFollowUpsEnabled absent/false → old pipeline off; true → on", () => {
    assert.equal(parseFollowUpConfig({}).enabled, false);
    assert.equal(parseFollowUpConfig({ scheduledFollowUpsEnabled: false }).enabled, false);
    assert.equal(parseFollowUpConfig({ scheduledFollowUpsEnabled: true }).enabled, true);
    // Legacy followUpsEnabled must NOT turn the old pipeline on.
    assert.equal(parseFollowUpConfig({ followUpsEnabled: true }).enabled, false);
  });

  it("followUpsEnabled absent/true → daily on; false → off", () => {
    assert.equal(parseFollowUpConfig({}).dailyRemindersEnabled, true);
    assert.equal(parseFollowUpConfig({ followUpsEnabled: true }).dailyRemindersEnabled, true);
    assert.equal(parseFollowUpConfig({ followUpsEnabled: false }).dailyRemindersEnabled, false);
  });

  it("reads admin overrides and ignores out-of-range or terminal values", () => {
    const c = parseFollowUpConfig({
      reminderDaysDefault: 5,
      scheduledFollowUpsEnabled: true,
      followUpDueHourIst: 99,
      followUpEligibleStatuses: ["in_talks", "completed", "not_interested"],
    });
    assert.equal(c.cadenceDays, 5);
    assert.equal(c.enabled, true);
    assert.equal(c.dueHourIst, 10);
    assert.deepEqual(c.eligibleStatuses, ["in_talks"]);
  });
});

describe("isFollowUpDue (pure + shared fixture)", () => {
  const fixture = JSON.parse(
    readFileSync(join(process.cwd(), "test", "fixtures", "follow_up_cases.json"), "utf8"),
  ) as {
    now: string;
    cases: { id: string; expectDue: boolean; expectPush: boolean; data: Record<string, unknown> }[];
  };
  const now = new Date(fixture.now);

  for (const c of fixture.cases) {
    it(`${c.id}: tab=${c.expectDue} push=${c.expectPush}`, () => {
      const data = hydrateFixtureData(c.data);
      assert.equal(isFollowUpDue(data, now, { includePastEvent: true }), c.expectDue, "tab");
      assert.equal(isFollowUpPushDue(data, now), c.expectPush, "push");
    });
  }

  it("deterministic id is fu_{id}_{yyyy-mm-dd IST}", () => {
    assert.equal(followUpNotificationId("e1", now), "fu_e1_2026-11-07");
  });
});

describe("pre-event confirm push (pure)", () => {
  const eventDate = ist("2026-11-20T00:00");

  it("counts only a push sent in the days before this event date", () => {
    assert.equal(isPreEventConfirmNotified({}, eventDate), false);
    assert.equal(isPreEventConfirmNotified({ preEventConfirmNotifiedAt: ist("2026-11-18T10:00") }, eventDate), true);
    // Sent for 9 Nov, then the event moved to the 20th: remind again.
    assert.equal(isPreEventConfirmNotified({ preEventConfirmNotifiedAt: ist("2026-11-07T10:00") }, eventDate), false);
  });

  it("id carries the event day, so a moved event gets its own push", () => {
    assert.equal(preEventConfirmNotificationId("e1", eventDate), "pec_e1_2026-11-20");
  });
});

describe("push text without an event date (pure)", () => {
  it("says the date is not decided", () => {
    const content = followUpNotificationContent("e1", enquiry({ eventDate: null }), null, null);
    assert.equal(content.title, "Follow up: date not decided");
    assert.equal(content.body, "Priya Sharma · Birthday");
  });
});

describe("due-time calculation when enabled (pure)", () => {
  const now = ist("2026-11-04T08:05");

  it("first follow-up: 10:00 IST next IST day", () => {
    const r = nextAutoDueAt(enquiry(), cfg, now);
    assert.equal(r.dueAt.toISOString(), ist("2026-11-05T10:00").toISOString());
  });

  it("backfill floor: next 10:00 IST slot", () => {
    const afternoon = ist("2026-11-04T12:00");
    const r = nextAutoDueAt(enquiry({ createdAt: ist("2026-09-01T10:00") }), cfg, afternoon, nextIstSlot(afternoon, cfg.dueHourIst));
    assert.equal(r.dueAt.toISOString(), ist("2026-11-05T10:00").toISOString());
  });
});

describe("planFollowUpOnWrite (pure)", () => {
  const now = ist("2026-11-04T08:05");

  it("old pipeline disabled → trigger plans nothing", () => {
    assert.equal(planFollowUpOnWrite(null, enquiry(), { ...cfg, enabled: false }, now), null);
    assert.equal(planFollowUpOnWrite(null, enquiry(), DEFAULT_FOLLOW_UP_CONFIG, now), null);
  });

  it("when enabled, schedules a new open enquiry", () => {
    const update = planFollowUpOnWrite(null, enquiry(), cfg, now);
    assert.ok(update);
    assert.equal(update.fields.followUpSeq, 1);
  });

  it("terminal statuses cancel the open follow-up", () => {
    const open = { ...enquiry(), followUpDueAt: ist("2026-11-07T10:00"), followUpSeq: 1, followUpReason: "auto" };
    const update = planFollowUpOnWrite(open, { ...open, statusValue: "not_interested" }, cfg, now);
    assert.equal(update?.fields.followUpDueAt, null);
  });
});

describe("reminder stages when enabled (pure)", () => {
  const due = ist("2026-11-07T10:00");
  const base = { ...enquiry(), followUpDueAt: due, followUpSeq: 3, followUpNotifiedStage: null };

  it("due / overdue stages", () => {
    assert.equal(reminderStageDue(base, cfg, due), "due");
    assert.equal(reminderStageDue({ ...base, followUpNotifiedStage: "due" }, cfg, new Date(due.getTime() + 24 * H)), "overdue");
  });
  it("ids carry the sequence", () => {
    assert.notEqual(reminderNotificationId("e", base, "due"), reminderNotificationId("e", { ...base, followUpSeq: 4 }, "due"));
  });
  it("recipients: active assignee, else all active admins (reads assignedTo at send time)", () => {
    assert.deepEqual(reminderRecipients(base, new Set(["staff1"]), ["admin1"]), ["staff1"]);
    assert.deepEqual(reminderRecipients({ ...base, assignedTo: "staff2" }, new Set(["staff2"]), ["admin1"]), ["staff2"]);
    assert.deepEqual(reminderRecipients({ ...base, assignedTo: null }, new Set(), ["admin1", "admin2"]), ["admin1", "admin2"]);
  });
});

describe("daily follow-up reminders (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const now = ist("2026-11-07T10:00");
  const eventAt5 = ist("2026-11-12T00:00");
  const ref = (id: string) => db.collection("enquiries").doc(id);
  const followUpInbox = async (uid: string) =>
    (await inbox(db, uid)).filter((n) => String(n.type).startsWith("follow_up"));

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
  });

  it("creates one fu_* notification for In Talks in window; idempotent on retry", async () => {
    await ref("e1").set(
      enquiry({ statusValue: "in_talks", eventDate: eventAt5, customerName: "Asha" }),
      { merge: false },
    );
    const first = await runFollowUpReminders(db, now);
    const second = await runFollowUpReminders(db, now);
    assert.equal(first.matched, 1);
    assert.equal(first.sent, 1);
    assert.ok(second.skipped >= 1 || second.sent === 0);
    const items = await followUpInbox("staff1");
    assert.equal(items.length, 1);
    assert.equal(items[0].id, "fu_e1_2026-11-07");
    assert.equal(items[0].title, "Follow up: event in 5 days");
    assert.match(String(items[0].body), /Asha/);
    assert.equal(items[0].data?.enquiryId, "e1");
    assert.equal((await followUpInbox("admin1")).length, 0, "assignee only");
  });

  it("includes New status aliases", async () => {
    await ref("e1").set(
      enquiry({ statusValue: "enquired", eventDate: eventAt5, customerName: "NewLead" }),
      { merge: false },
    );
    const stats = await runFollowUpReminders(db, now);
    assert.equal(stats.matched, 1);
    assert.equal(stats.sent, 1);
  });

  it("skips when contacted within 48h", async () => {
    await ref("e1").set(
      enquiry({
        statusValue: "in_talks",
        eventDate: eventAt5,
        lastContactAt: Timestamp.fromDate(ist("2026-11-05T13:00")),
      }),
      { merge: false },
    );
    const stats = await runFollowUpReminders(db, now);
    assert.equal(stats.matched, 0);
  });

  it("does not push past-event rows (all function days before today)", async () => {
    await ref("e1").set(
      enquiry({
        statusValue: "in_talks",
        eventDate: ist("2026-11-01T00:00"),
        pastEventReviewAt: Timestamp.fromDate(ist("2026-11-02T10:00")),
        followUpReason: "past_event",
      }),
      { merge: false },
    );
    const stats = await runFollowUpReminders(db, now);
    assert.equal(stats.matched, 0);
  });

  it("followUpsEnabled false → no pushes", async () => {
    await ref("e1").set(
      enquiry({ statusValue: "in_talks", eventDate: eventAt5 }),
      { merge: false },
    );
    const off = { ...DEFAULT_FOLLOW_UP_CONFIG, dailyRemindersEnabled: false };
    const stats = await runFollowUpReminders(db, now, off);
    assert.equal(stats.matched, 0);
    assert.equal(stats.sent, 0);
  });

  it("unassigned → every active admin", async () => {
    await ref("e1").set(
      enquiry({ statusValue: "in_talks", eventDate: eventAt5, assignedTo: null }),
      { merge: false },
    );
    await runFollowUpReminders(db, now);
    assert.equal((await followUpInbox("admin1")).length, 1);
    assert.equal((await followUpInbox("admin2")).length, 1);
    assert.equal((await followUpInbox("adminOff")).length, 0);
  });

  it("over 5 matches → 5 individual + 1 summary", async () => {
    for (let i = 0; i < 7; i++) {
      await ref(`e${i}`).set(
        enquiry({ statusValue: "in_talks", eventDate: eventAt5, customerName: `C${i}` }),
        { merge: false },
      );
    }
    const stats = await runFollowUpReminders(db, now);
    assert.equal(stats.matched, 7);
    assert.equal(stats.sent, 5);
    assert.equal(stats.summarised, 1);
    const items = await inbox(db, "staff1");
    assert.equal(items.filter((n) => String(n.id).startsWith("fu_e")).length, 5);
    const summary = items.find((n) => String(n.title).includes("more enquiries need a follow-up"));
    assert.ok(summary);
  });

  it("old pipeline disabled config does not schedule on write", async () => {
    const before = null;
    await ref("e1").set(enquiry(), { merge: false });
    const update = await applyFollowUpOnWrite(db, "e1", before, DEFAULT_FOLLOW_UP_CONFIG, now);
    assert.equal(update, null);
    const doc = (await ref("e1").get()).data()!;
    assert.equal(doc.followUpDueAt, undefined);
  });

  it("an event 60 days away is pushed when last touch is 7 days ago", async () => {
    await ref("e1").set(
      enquiry({
        statusValue: "in_talks",
        eventDate: ist("2027-01-06T00:00"),
        createdAt: ist("2026-10-31T12:00"),
      }),
      { merge: false },
    );
    const stats = await runFollowUpReminders(db, now);
    assert.equal(stats.matched, 1);
    assert.equal(stats.sent, 1);
    const items = await followUpInbox("staff1");
    assert.equal(items.length, 1);
    assert.equal(items[0].id, "fu_e1_2026-11-07");
  });

  it("approved confirmation keeps its own push ahead of 6 near events", async () => {
    for (let i = 0; i < 6; i++) {
      await ref(`near${i}`).set(
        enquiry({
          statusValue: "in_talks",
          eventDate: eventAt5,
          customerName: `Near${i}`,
        }),
        { merge: false },
      );
    }
    await ref("confirm1").set(
      enquiry({
        statusValue: "approved",
        eventDate: ist("2026-11-09T00:00"),
        approvedAt: ist("2026-10-01T10:00"),
        customerName: "Confirm Me",
      }),
      { merge: false },
    );
    const stats = await runFollowUpReminders(db, now);
    assert.equal(stats.matched, 7);
    assert.equal(stats.sent, 5);
    const items = await followUpInbox("staff1");
    assert.ok(items.some((n) => n.id === "pec_confirm1_2026-11-09"));
  });
});

describe("reminder order (pure)", () => {
  it("a finished callback sorts with the normal follow-ups", () => {
    const now = ist("2026-11-07T12:00");
    const near = {
      id: "near",
      data: { statusValue: "in_talks", eventDate: ist("2026-11-09T00:00") },
      eventDate: ist("2026-11-09T00:00"),
      daysUntil: 2,
      preEvent: false,
    };
    const finished = {
      id: "finished",
      data: {
        statusValue: "in_talks",
        eventDate: ist("2026-11-15T00:00"),
        followUpDueAt: ist("2026-11-07T09:00"),
        followUpReason: "callback",
        lastContactAt: ist("2026-11-07T10:00"),
      },
      eventDate: ist("2026-11-15T00:00"),
      daysUntil: 8,
      preEvent: false,
    };
    const open = {
      id: "open",
      data: {
        statusValue: "in_talks",
        eventDate: ist("2026-11-15T00:00"),
        followUpDueAt: ist("2026-11-07T09:00"),
        followUpReason: "callback",
      },
      eventDate: ist("2026-11-15T00:00"),
      daysUntil: 8,
      preEvent: false,
    };
    assert.ok(compareReminderMatches(near, finished, now) < 0);
    assert.ok(compareReminderMatches(open, near, now) < 0);
    assert.ok(compareReminderMatches(finished, near, now) > 0);
  });
});

describe("cadence smoke (pure)", () => {
  it("marked done: next follow-up 3 days later at 10:00 IST", () => {
    const r = nextAutoDueAt(
      enquiry({ followUpLastCompletedAt: ist("2026-11-08T17:00") }),
      cfg,
      ist("2026-11-08T17:01"),
    );
    assert.equal(r.dueAt.toISOString(), ist("2026-11-11T10:00").toISOString());
  });
});
