import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  hasUsableContactPhone,
  isTenAmIstSlot,
  isUncontactedAlertWindow,
  planUncontactedAlert,
  uncontactedClockStart,
  uncontactedNotificationContent,
  uncontactedRecipients,
} from "../src/uncontactedLeads";
import { WEBSITE_LEAD_CREATED_BY } from "../src/websiteLeads";

/** 2026-11-07 12:00 IST = 06:30 UTC */
const NOON_IST = new Date("2026-11-07T06:30:00Z");
/** 2026-11-07 10:00 IST = 04:30 UTC */
const TEN_AM_IST = new Date("2026-11-07T04:30:00Z");
/** 2026-11-07 22:00 IST = 16:30 UTC */
const NIGHT_IST = new Date("2026-11-07T16:30:00Z");

describe("uncontactedNotificationContent", () => {
  it("uses event detail when a usable phone is present", () => {
    const content = uncontactedNotificationContent("e1", {
      customerName: "Priya",
      phoneNormalized: "9876543210",
      eventTypeLabel: "Wedding",
      eventDate: new Date("2026-12-12T00:00:00+05:30"),
    });
    assert.equal(content.title, "No one has contacted Priya yet");
    assert.match(content.body, /Wedding/);
  });

  it("prompts WhatsApp/website reply when there is no usable number", () => {
    assert.equal(hasUsableContactPhone({ phoneNormalized: "" }), false);
    const content = uncontactedNotificationContent("e2", {
      customerName: "Asha",
      phoneNormalized: "",
      customerPhone: "",
    });
    assert.equal(content.body, "No number — reply to their WhatsApp/website message");
  });
});

describe("uncontactedClockStart / window", () => {
  it("daytime creations keep their createdAt as the clock start", () => {
    const created = new Date("2026-11-07T05:00:00Z"); // 10:30 IST
    assert.equal(uncontactedClockStart(created).getTime(), created.getTime());
  });

  it("night creations (21:00–09:00 IST) start at next 09:00 IST", () => {
    const created = new Date("2026-11-06T16:00:00Z"); // 21:30 IST Nov 6
    const start = uncontactedClockStart(created);
    // 09:00 IST Nov 7 = 03:30 UTC
    assert.equal(start.toISOString(), "2026-11-07T03:30:00.000Z");
  });

  it("alert window is 09:00–21:00 IST", () => {
    assert.equal(isUncontactedAlertWindow(NOON_IST), true);
    assert.equal(isUncontactedAlertWindow(TEN_AM_IST), true);
    assert.equal(isUncontactedAlertWindow(NIGHT_IST), false);
    assert.equal(isTenAmIstSlot(TEN_AM_IST), true);
    assert.equal(isTenAmIstSlot(NOON_IST), false);
  });
});

describe("planUncontactedAlert", () => {
  const base = {
    statusValue: "new",
    createdBy: WEBSITE_LEAD_CREATED_BY,
    createdAt: new Date("2026-11-07T02:00:00Z"), // 07:30 IST → clock starts 09:00 IST = 03:30Z
  };

  it("stage 1 after 2h effective age, before 24h, once", () => {
    // clock start 03:30Z; now 06:00Z → 2.5h
    const now = new Date("2026-11-07T06:00:00Z");
    assert.equal(planUncontactedAlert({ ...base }, now), 1);
    assert.equal(
      planUncontactedAlert({ ...base, uncontactedAlert1At: now }, now),
      null,
    );
  });

  it("no alert under 2h", () => {
    const now = new Date("2026-11-07T05:00:00Z"); // 1.5h after 03:30Z
    assert.equal(planUncontactedAlert({ ...base }, now), null);
  });

  it("skips contacted / non-new / merged", () => {
    const now = new Date("2026-11-07T06:00:00Z");
    assert.equal(planUncontactedAlert({ ...base, lastContactAt: now }, now), null);
    assert.equal(planUncontactedAlert({ ...base, statusValue: "in_talks" }, now), null);
    assert.equal(planUncontactedAlert({ ...base, mergedInto: "x" }, now), null);
  });

  it("app leads alert when someone else (or nobody) is to call, not when kept", () => {
    const now = new Date("2026-11-07T06:00:00Z");
    const app = { ...base, createdBy: "ilyas" };
    assert.equal(planUncontactedAlert({ ...app, assignedTo: "zakir" }, now), 1);
    assert.equal(planUncontactedAlert({ ...app, assignedTo: null }, now), 1);
    assert.equal(planUncontactedAlert({ ...app, assignedTo: "ilyas" }, now), null);
    assert.equal(planUncontactedAlert({ ...base, createdBy: null }, now), null);
  });

  it("app leads with a callback planned are left alone", () => {
    const now = new Date("2026-11-07T06:00:00Z");
    const planned = {
      ...base,
      createdBy: "ilyas",
      assignedTo: "zakir",
      followUpReason: "callback",
      followUpDueAt: new Date("2026-11-10T03:30:00Z"),
    };
    assert.equal(planUncontactedAlert(planned, now), null);
  });

  it("stage 2 only on 10:00 IST slot for prior-day leads ≤ 3 days with alert1 ≥ 12h", () => {
    const created = new Date("2026-11-05T06:00:00Z");
    const alert1 = new Date("2026-11-06T16:00:00Z"); // ≥ 12h before TEN_AM_IST
    const data = {
      statusValue: "new",
      createdBy: WEBSITE_LEAD_CREATED_BY,
      createdAt: created,
      uncontactedAlert1At: alert1,
    };
    assert.equal(planUncontactedAlert(data, TEN_AM_IST, { tenAmSlot: true }), 2);
    assert.equal(planUncontactedAlert(data, NOON_IST, { tenAmSlot: false }), null);
    assert.equal(
      planUncontactedAlert({ ...data, uncontactedAlert2At: TEN_AM_IST }, TEN_AM_IST, {
        tenAmSlot: true,
      }),
      null,
    );
  });

  it("stage 2 skipped when alert1 is missing or less than 12h old", () => {
    const created = new Date("2026-11-05T06:00:00Z");
    assert.equal(
      planUncontactedAlert(
        { statusValue: "new", createdBy: WEBSITE_LEAD_CREATED_BY, createdAt: created },
        TEN_AM_IST,
        { tenAmSlot: true },
      ),
      null,
      "no alert1",
    );
    // Evening lead: alert1 at 09:00 IST (= 03:30Z), then 10:00 IST same morning.
    const freshAlert1 = new Date("2026-11-07T03:30:00Z");
    assert.equal(
      planUncontactedAlert(
        {
          statusValue: "new",
          createdBy: WEBSITE_LEAD_CREATED_BY,
          createdAt: created,
          uncontactedAlert1At: freshAlert1,
        },
        TEN_AM_IST,
        { tenAmSlot: true },
      ),
      null,
      "alert1 < 12h",
    );
  });
});

describe("uncontactedRecipients", () => {
  const active = new Set(["ilyas", "admin2", "zakir"]);
  const admins = ["ilyas", "admin2"];

  it("website leads go to every admin and the assignee", () => {
    const lead = { createdBy: WEBSITE_LEAD_CREATED_BY, assignedTo: "zakir" };
    assert.deepEqual(uncontactedRecipients(lead, 1, active, admins).sort(), ["admin2", "ilyas", "zakir"]);
  });

  it("app leads: the assignee first, then also whoever entered it", () => {
    const lead = { createdBy: "ilyas", assignedTo: "zakir" };
    assert.deepEqual(uncontactedRecipients(lead, 1, active, admins), ["zakir"]);
    assert.deepEqual(uncontactedRecipients(lead, 2, active, admins), ["zakir", "ilyas"]);
  });

  it("nobody active assigned: whoever entered it", () => {
    assert.deepEqual(uncontactedRecipients({ createdBy: "ilyas", assignedTo: null }, 1, active, admins), ["ilyas"]);
    assert.deepEqual(uncontactedRecipients({ createdBy: "ilyas", assignedTo: "gone" }, 1, active, admins), ["ilyas"]);
  });
});
