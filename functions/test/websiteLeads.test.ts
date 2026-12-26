import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { handleLookupCustomer } from "../src/customers";
import { RATE_LIMITS } from "../src/rateLimit";
import {
  consumeWebsiteLeadRateLimits,
  deriveSourceValue,
  describeAttribution,
  handleWebsiteLead,
  isPaidClick,
  loadEventTypes,
  matchEventType,
  parseAttribution,
  parseWebsiteLead,
  resolveSourceValue,
  secretMatches,
  websiteLeadIdentityKey,
  WebsiteLeadPayload,
} from "../src/websiteLeads";
import { clearEmulator, hasEmulator, inbox, seedUsers, testDb } from "./helpers";

const NOW = new Date("2026-11-04T06:00:00Z");

function payload(overrides: Partial<{ externalId: string; phone: string; type: string; date: string }> = {}): WebsiteLeadPayload {
  return {
    externalId: overrides.externalId ?? "lead-0001-abcd",
    contact: { name: "priya sharma", phone: overrides.phone ?? "+91 98765 43210", email: "priya@example.com" },
    event: {
      type: overrides.type ?? "Birthday",
      date: overrides.date ?? "2026-12-12",
      budget: "50k-1L",
      notes: "Balloon decor",
      location: "Indiranagar",
    },
    metadata: { pageUrl: "https://www.wedecorevents.com/contact" },
  };
}

describe("website lead parsing (pure)", () => {
  it("accepts the website payload and normalises the phone", () => {
    const parsed = parseWebsiteLead(payload(), NOW);
    assert.notEqual(typeof parsed, "string");
    if (typeof parsed === "string") return;
    assert.equal(parsed.phoneNormalized, "9876543210");
    assert.equal(parsed.name, "Priya Sharma");
  });

  it("foreign numbers keep their country code; too-short numbers are rejected", () => {
    const uk = parseWebsiteLead(payload({ phone: "+44 7911 123456" }), NOW);
    assert.notEqual(typeof uk, "string");
    if (typeof uk !== "string") assert.equal(uk.phoneNormalized, "447911123456");
    assert.equal(parseWebsiteLead(payload({ phone: "98765" }), NOW), "phone invalid");
  });

  it("rejects past dates, dates > 5 years ahead, missing location and bad ids", () => {
    assert.equal(parseWebsiteLead(payload({ date: "2026-11-01" }), NOW), "event date is in the past");
    assert.equal(parseWebsiteLead(payload({ date: "2032-11-05" }), NOW), "event date is too far in the future");
    assert.equal(parseWebsiteLead({ ...payload(), event: { type: "Birthday", date: "2026-12-12" } }, NOW), "location required");
    assert.equal(parseWebsiteLead(payload({ externalId: "x" }), NOW), "externalId missing or invalid");
  });

  it("allows http/https pageUrl and nulls out non-http(s) or invalid urls", () => {
    const valid = parseWebsiteLead(payload(), NOW);
    assert.notEqual(typeof valid, "string");
    if (typeof valid !== "string") {
      assert.equal(valid.pageUrl, "https://www.wedecorevents.com/contact");
    }

    for (const bad of ["javascript:alert(1)", "data:text/html,hi", "not a url", "ftp://example.com/a"]) {
      const parsed = parseWebsiteLead({ ...payload(), metadata: { pageUrl: bad } }, NOW);
      assert.notEqual(typeof parsed, "string");
      if (typeof parsed !== "string") {
        assert.equal(parsed.pageUrl, null, `expected null for ${bad}`);
      }
    }
  });

  it("secret comparison is exact", () => {
    assert.equal(secretMatches("s3cret", "s3cret"), true);
    assert.equal(secretMatches("s3cre", "s3cret"), false);
    assert.equal(secretMatches(undefined, "s3cret"), false);
    assert.equal(secretMatches("", ""), false);
  });

  it("rate-limit identity prefers phone, then email, then externalId", () => {
    assert.equal(
      websiteLeadIdentityKey({ phoneNormalized: "9876543210", email: "a@b.com", externalId: "lead-1" }),
      "phone:9876543210",
    );
    assert.equal(
      websiteLeadIdentityKey({ phoneNormalized: "", email: "a@b.com", externalId: "lead-1" }),
      "email:a@b.com",
    );
    assert.equal(
      websiteLeadIdentityKey({ phoneNormalized: "", email: null, externalId: "lead-1" }),
      "external:lead-1",
    );
  });
});

describe("website event type aliases (pure)", () => {
  const types = [
    { value: "valima", label: "Valima", aliases: ["walima", "waleema"] },
    { value: "baby_shower", label: "Baby Shower", aliases: ["godh bharai", "godbharai"] },
    { value: "haldi", label: "Haldi", aliases: ["halad"] },
  ];

  it("an alias resolves to its canonical type", () => {
    assert.equal(matchEventType("walima", types)?.value, "valima");
    assert.equal(matchEventType("godh bharai", types)?.value, "baby_shower");
    assert.equal(matchEventType("godh_bharai", types)?.value, "baby_shower");
  });

  it("aliases are case- and whitespace-insensitive", () => {
    assert.equal(matchEventType("  WALIMA  ", types)?.value, "valima");
    assert.equal(matchEventType("Godh Bharai", types)?.value, "baby_shower");
  });

  it("an unknown word does not match", () => {
    assert.equal(matchEventType("kitty party", types), null);
  });
});

describe("website lead attribution (pure)", () => {
  const metaAd = parseAttribution({
    utmSource: "facebook",
    utmMedium: "paid",
    utmCampaign: "occasions_dec26",
    utmContent: "haldi",
  });

  it("a Meta ad resolves to facebook and a paid click", () => {
    assert.equal(deriveSourceValue(metaAd), "facebook");
    assert.equal(isPaidClick(metaAd), true);
    assert.equal(describeAttribution(metaAd), "Paid click · facebook / paid · occasions_dec26 · haldi");
  });

  it("a bare visit resolves to google_website and is not paid", () => {
    assert.equal(deriveSourceValue(null), "google_website");
    assert.equal(isPaidClick(null), false);
    const bare = parseWebsiteLead(payload(), NOW);
    assert.notEqual(typeof bare, "string");
    if (typeof bare !== "string") assert.equal(bare.attribution, null);
  });

  it("fbclid with no utm tags resolves to instagram and is not paid", () => {
    const click = parseAttribution({ fbclid: "IwAR0abc" });
    assert.equal(deriveSourceValue(click), "instagram");
    assert.equal(isPaidClick(click), false);
  });

  it("fbclid with a Facebook referrer is facebook and not paid", () => {
    const click = parseAttribution({ fbclid: "IwAR0abc", referrer: "https://l.facebook.com/" });
    assert.equal(deriveSourceValue(click), "facebook");
    assert.equal(isPaidClick(click), false);
  });

  it("fbclid with an Instagram referrer is instagram and not paid", () => {
    const click = parseAttribution({ fbclid: "IwAR0abc", referrer: "https://l.instagram.com/" });
    assert.equal(deriveSourceValue(click), "instagram");
    assert.equal(isPaidClick(click), false);
  });

  it("fbclid with utm_source=fb and paid medium is facebook and paid", () => {
    const click = parseAttribution({ fbclid: "IwAR0abc", utmSource: "fb", utmMedium: "paid" });
    assert.equal(deriveSourceValue(click), "facebook");
    assert.equal(isPaidClick(click), true);
  });

  it("fbclid with utm_source=ig and paid medium is instagram and paid", () => {
    const click = parseAttribution({ fbclid: "IwAR0abc", utmSource: "ig", utmMedium: "paid" });
    assert.equal(deriveSourceValue(click), "instagram");
    assert.equal(isPaidClick(click), true);
  });

  it("fbclid with utm_source=an and paid medium is instagram and paid", () => {
    const click = parseAttribution({ fbclid: "IwAR0abc", utmSource: "an", utmMedium: "paid" });
    assert.equal(deriveSourceValue(click), "instagram");
    assert.equal(isPaidClick(click), true);
  });

  it("a Google referrer with no click id is google_website and not paid", () => {
    const visit = parseAttribution({ referrer: "https://www.google.com/" });
    assert.equal(deriveSourceValue(visit), "google_website");
    assert.equal(isPaidClick(visit), false);
  });

  it("an organic Instagram referrer resolves to instagram and is not paid", () => {
    const organic = parseAttribution({ referrer: "https://l.instagram.com/" });
    assert.equal(deriveSourceValue(organic), "instagram");
    assert.equal(isPaidClick(organic), false);
  });

  it("a derived value missing from the dropdown falls back to google_website", () => {
    assert.equal(resolveSourceValue("facebook", ["google_website", "instagram"]), "google_website");
    assert.equal(resolveSourceValue("facebook", ["facebook", "google_website"]), "facebook");
  });

  it("casing and whitespace do not change the source or the paid flag", () => {
    const messy = parseAttribution({
      utmSource: " FaceBook ",
      utmMedium: " Paid ",
      utmCampaign: "occasions_dec26",
      utmContent: "haldi",
    });
    assert.equal(deriveSourceValue(messy), "facebook");
    assert.equal(isPaidClick(messy), true);
    const ig = parseAttribution({ utmSource: " IG ", utmMedium: "CPC" });
    assert.equal(deriveSourceValue(ig), "instagram");
    assert.equal(isPaidClick(ig), true);
  });

  it("non-string attribution fields become null and long strings are capped", () => {
    const parsed = parseAttribution({ utmSource: 12, utmCampaign: "x".repeat(600), gclid: "  " });
    assert.equal(parsed?.utmSource, null);
    assert.equal(parsed?.utmCampaign?.length, 500);
    assert.equal(parsed?.gclid, null);
    assert.equal(parseAttribution("facebook"), null);
  });
});

describe("websiteLead rate limits (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const t0 = new Date("2026-12-11T10:00:00Z");

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    await db.collection("app_config").doc("notifications").set({ websiteAssigneeUid: "staff1" });
  });

  it("allows 5 leads per phone per 10 min, then 429", async () => {
    for (let i = 0; i < 5; i++) {
      const res = await handleWebsiteLead(
        db,
        payload({ externalId: `lead-rate-${i}xxxx` }),
        t0,
        { enforceRateLimit: true },
      );
      assert.equal(res.status, 201, `attempt ${i}`);
    }
    const blocked = await handleWebsiteLead(
      db,
      payload({ externalId: "lead-rate-blockxx" }),
      t0,
      { enforceRateLimit: true },
    );
    assert.equal(blocked.status, 429);
    assert.equal(blocked.json.error, "too many requests");
  });

  it("email-only leads are limited per email; different emails stay independent", async () => {
    const noPhone = (email: string, externalId: string): WebsiteLeadPayload => ({
      ...payload({ externalId }),
      contact: { name: "No Phone", phone: "", email },
    });
    for (let i = 0; i < 5; i++) {
      const res = await handleWebsiteLead(db, noPhone("same@ex.com", `lead-em-a-${i}xxxx`), t0, {
        enforceRateLimit: true,
      });
      assert.equal(res.status, 201);
    }
    assert.equal(
      (await handleWebsiteLead(db, noPhone("same@ex.com", "lead-em-a-blockx"), t0, { enforceRateLimit: true })).status,
      429,
    );
    assert.equal(
      (await handleWebsiteLead(db, noPhone("other@ex.com", "lead-em-b-okxxxx"), t0, { enforceRateLimit: true })).status,
      201,
    );
  });

  it("global cap is 200 per 10 min independent of identity", async () => {
    assert.equal(RATE_LIMITS.websiteLeadGlobal.max, 200);
    // Fill global without exhausting any single identity (use consume helper).
    for (let i = 0; i < 200; i++) {
      assert.equal(
        await consumeWebsiteLeadRateLimits(
          db,
          { phoneNormalized: `9${String(i).padStart(9, "0")}`, email: null, externalId: `x${i}` },
          t0,
        ),
        true,
      );
    }
    assert.equal(
      await consumeWebsiteLeadRateLimits(
        db,
        { phoneNormalized: "9111111111", email: null, externalId: "overflow" },
        t0,
      ),
      false,
    );
  });
});

describe("websiteLead + lookupCustomer (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    // Website assignee comes from Settings (app_config/notifications.websiteAssigneeUid).
    await db.collection("app_config").doc("notifications").set({ websiteAssigneeUid: "staff1" });
  });

  it("(1) the same external id submitted twice creates one enquiry and one set of notifications", async () => {
    const first = await handleWebsiteLead(db, payload(), NOW);
    const second = await handleWebsiteLead(db, payload(), NOW);
    assert.equal(first.status, 201);
    assert.equal(second.status, 200);
    assert.equal(second.json.duplicate, true);
    assert.equal(second.json.enquiryId, first.json.enquiryId);
    const all = await db.collection("enquiries").get();
    assert.equal(all.size, 1);
    assert.equal(all.docs[0].id, "web_lead-0001-abcd");
    assert.equal((await inbox(db, "admin1")).length, 1);
  });

  it("(2) same phone, different external id → a separate enquiry, not marked duplicate", async () => {
    await handleWebsiteLead(db, payload({ externalId: "lead-birthday-01", type: "Birthday" }), NOW);
    const res = await handleWebsiteLead(db, payload({ externalId: "lead-wedding-02", type: "Wedding", date: "2027-02-10" }), NOW);
    assert.equal(res.status, 201);
    const docs = (await db.collection("enquiries").where("phoneNormalized", "==", "9876543210").get()).docs;
    assert.equal(docs.length, 2);
    for (const d of docs) {
      assert.equal(d.get("statusValue"), "new");
      assert.equal(d.get("mergedInto"), undefined);
      assert.notEqual(d.get("lostReason"), "duplicate");
    }
    assert.deepEqual(docs.map((d) => d.get("eventTypeValue")).sort(), ["birthday", "wedding"]);
    const titles = (await inbox(db, "admin1")).map((n) => n.title).sort();
    assert.deepEqual(titles, ["New website enquiry", "New website enquiry · repeat customer"]);
  });

  it("a retried first delivery is not labelled a repeat customer", async () => {
    await handleWebsiteLead(db, payload(), NOW);
    await handleWebsiteLead(db, payload(), NOW);
    const titles = (await inbox(db, "admin1")).map((n) => n.title);
    assert.deepEqual(titles, ["New website enquiry"]);
  });

  it("(3) enquiries sharing a phone stay independently editable", async () => {
    await handleWebsiteLead(db, payload({ externalId: "lead-birthday-01" }), NOW);
    await handleWebsiteLead(db, payload({ externalId: "lead-wedding-02", type: "Wedding" }), NOW);
    await db.collection("enquiries").doc("web_lead-birthday-01").update({ statusValue: "in_talks", notes: "Call back Friday" });
    const other = await db.collection("enquiries").doc("web_lead-wedding-02").get();
    assert.equal(other.get("statusValue"), "new");
    assert.equal(other.get("notes"), "Balloon decor");
  });

  it("(4) lookupCustomer lists related enquiries without merging them", async () => {
    await handleWebsiteLead(db, payload({ externalId: "lead-birthday-01" }), NOW);
    await handleWebsiteLead(db, payload({ externalId: "lead-wedding-02", type: "Wedding" }), NOW);
    const before = (await db.collection("enquiries").get()).docs.map((d) => d.data());

    const result = await handleLookupCustomer(db, "staff1", { phone: "98765 43210", excludeEnquiryId: "web_lead-wedding-02" });
    assert.equal(result.totalEvents, 1);
    assert.equal(result.events[0].id, "web_lead-birthday-01");
    assert.equal(result.events[0].isOpen, true);
    assert.equal(result.customer?.name, "Priya Sharma");
    assert.equal(result.customer?.phone, "+91 98765 43210");
    assert.equal(result.customer?.email, "priya@example.com");

    const unassigned = await handleLookupCustomer(db, "staff2", { phone: "98765 43210" });
    assert.equal(unassigned.customer?.name, "Priya Sharma");
    assert.equal(unassigned.customer?.email, null);
    assert.equal(unassigned.customer?.whatsappNumber, null);
    assert.equal(unassigned.customer?.phone, null);

    const after = (await db.collection("enquiries").get()).docs.map((d) => d.data());
    assert.deepEqual(after, before, "lookup is read-only");
  });

  it("lookupCustomer skips enquiries already merged away and rejects inactive callers", async () => {
    await handleWebsiteLead(db, payload({ externalId: "lead-birthday-01" }), NOW);
    await handleWebsiteLead(db, payload({ externalId: "lead-wedding-02" }), NOW);
    await db.collection("enquiries").doc("web_lead-birthday-01").update({ mergedInto: "web_lead-wedding-02" });
    const result = await handleLookupCustomer(db, "admin1", { phone: "9876543210" });
    assert.deepEqual(result.events.map((e) => e.id), ["web_lead-wedding-02"]);
    await assert.rejects(handleLookupCustomer(db, "staffOff", { phone: "9876543210" }), /Active account/);
  });

  it("(5) no configured / missing / inactive website assignee → unassigned, admins still notified", async () => {
    for (const [i, config] of [{}, { websiteAssigneeUid: "ghost" }, { websiteAssigneeUid: "staffOff" }].entries()) {
      await db.collection("app_config").doc("notifications").set(config);
      const res = await handleWebsiteLead(db, payload({ externalId: `lead-noassign-${i}` }), NOW);
      assert.equal(res.status, 201);
      const doc = await db.collection("enquiries").doc(`web_lead-noassign-${i}`).get();
      assert.equal(doc.get("assignedTo"), null, JSON.stringify(config));
    }
    assert.equal((await inbox(db, "admin1")).length, 3);
    assert.equal((await inbox(db, "staffOff")).length, 0);
  });

  it("repeat customer with active prior assignee uses them instead of default", async () => {
    await db.collection("enquiries").doc("prior-1").set({
      phoneNormalized: "9876543210",
      assignedTo: "staff2",
      createdAt: new Date("2026-10-01T00:00:00Z"),
      statusValue: "completed",
    });
    const res = await handleWebsiteLead(db, payload({ externalId: "lead-repeat-handler" }), NOW);
    assert.equal(res.status, 201);
    const doc = await db.collection("enquiries").doc("web_lead-repeat-handler").get();
    assert.equal(doc.get("assignedTo"), "staff2");
  });

  it("repeat customer with inactive prior assignee falls back to default", async () => {
    await db.collection("enquiries").doc("prior-off").set({
      phoneNormalized: "9876543210",
      assignedTo: "staffOff",
      createdAt: new Date("2026-10-01T00:00:00Z"),
      statusValue: "completed",
    });
    const res = await handleWebsiteLead(db, payload({ externalId: "lead-repeat-fallback" }), NOW);
    assert.equal(res.status, 201);
    const doc = await db.collection("enquiries").doc("web_lead-repeat-fallback").get();
    assert.equal(doc.get("assignedTo"), "staff1");
  });

  it("(15) website integration: attribution, assignee, admin + assignee notifications, validation", async () => {
    const bad = await handleWebsiteLead(db, payload({ date: "2026-10-01" }), NOW);
    assert.equal(bad.status, 400);

    const res = await handleWebsiteLead(db, payload({ type: "Kitty Party" }), NOW);
    assert.equal(res.status, 201);
    const doc = await db.collection("enquiries").doc("web_lead-0001-abcd").get();
    assert.equal(doc.get("sourceValue"), "google_website");
    assert.equal(doc.get("createdBy"), "system:website");
    assert.equal(doc.get("websiteLeadId"), "lead-0001-abcd");
    assert.equal(doc.get("assignedTo"), "staff1");
    // No money on the enquiry: it lives in the admin-only financial summary.
    for (const field of ["totalCost", "advancePaid", "paymentStatus", "paymentStatusValue"]) {
      assert.equal(doc.get(field), undefined, field);
    }
    const summary = await doc.ref.collection("financial").doc("summary").get();
    assert.equal(summary.get("paymentStatusValue"), "pending");
    assert.equal(doc.get("eventTypeValue"), "others", "unknown website types fall back to Others");
    assert.match(String(doc.get("notes")), /Event type on website: Kitty Party/);
    assert.equal((await inbox(db, "admin1")).length, 1);
    assert.equal((await inbox(db, "admin2")).length, 1);
    assert.equal((await inbox(db, "staff1")).length, 1);
    assert.equal((await inbox(db, "adminOff")).length, 0);
  });

  it("writes facebook and the attribution line when the Meta-ad source is in the dropdown", async () => {
    const sources = db.collection("dropdowns").doc("sources").collection("items");
    await sources.doc("facebook").set({ value: "facebook", label: "Facebook" });
    await sources.doc("google_website").set({ value: "google_website", label: "Google / Website" });
    const res = await handleWebsiteLead(db, {
      ...payload({ externalId: "lead-meta-adxx" }),
      metadata: {
        pageUrl: "https://www.wedecorevents.com/contact",
        attribution: {
          utmSource: "facebook",
          utmMedium: "paid",
          utmCampaign: "occasions_dec26",
          utmContent: "haldi",
        },
      },
    }, NOW);
    assert.equal(res.status, 201);
    const doc = await db.collection("enquiries").doc("web_lead-meta-adxx").get();
    assert.equal(doc.get("sourceValue"), "facebook");
    assert.equal(doc.get("sourceLabel"), "Facebook");
    assert.equal(doc.get("createdBy"), "system:website");
    assert.equal(doc.get("attribution")?.isPaid, true);
    assert.equal(doc.get("attribution")?.utmContent, "haldi");
    assert.equal(doc.get("attributionLabel"), "Paid click · facebook / paid · occasions_dec26 · haldi");
  });

  it("falls back to google_website when the derived source is missing from the dropdown", async () => {
    await db.collection("dropdowns").doc("sources").collection("items").doc("google_website").set({
      value: "google_website",
      label: "Google / Website",
    });
    const res = await handleWebsiteLead(db, {
      ...payload({ externalId: "lead-missing-src" }),
      metadata: {
        attribution: { utmSource: "facebook", utmMedium: "paid" },
      },
    }, NOW);
    assert.equal(res.status, 201);
    const doc = await db.collection("enquiries").doc("web_lead-missing-src").get();
    assert.equal(doc.get("sourceValue"), "google_website");
    assert.equal(doc.get("sourceLabel"), "Google / Website");
    assert.equal(doc.get("attribution")?.isPaid, true);
  });

  it("an alias on an active type is stored as that type; an inactive alias is ignored", async () => {
    const items = db.collection("dropdowns").doc("event_types").collection("items");
    await db.collection("dropdowns").doc("event_types").set({ defaultsSeeded: true });
    await items.doc("valima").set({
      value: "valima",
      label: "Valima",
      active: true,
      order: 1,
      aliases: ["walima", "  WALEEMA "],
    });
    await items.doc("retired").set({
      value: "retired",
      label: "Retired",
      active: false,
      order: 2,
      aliases: ["ghosttype"],
    });
    await items.doc("others").set({ value: "others", label: "Others", active: true, order: 3 });

    const loaded = await loadEventTypes(db);
    assert.deepEqual(loaded.map((t) => t.value), ["valima", "others"]);
    assert.deepEqual(loaded[0].aliases, ["walima", "waleema"]);

    const aliasLead = await handleWebsiteLead(db, payload({ externalId: "lead-alias-walima", type: "walima" }), NOW);
    assert.equal(aliasLead.status, 201);
    const aliasDoc = await db.collection("enquiries").doc("web_lead-alias-walima").get();
    assert.equal(aliasDoc.get("eventTypeValue"), "valima");
    assert.equal(aliasDoc.get("eventTypeLabel"), "Valima");

    const inactiveLead = await handleWebsiteLead(db, payload({ externalId: "lead-alias-ghost", type: "ghosttype" }), NOW);
    assert.equal(inactiveLead.status, 201);
    const inactiveDoc = await db.collection("enquiries").doc("web_lead-alias-ghost").get();
    assert.equal(inactiveDoc.get("eventTypeValue"), "others");
    assert.match(String(inactiveDoc.get("notes")), /Event type on website: ghosttype/);
  });

  it("an unknown word still falls to Others with the note", async () => {
    const res = await handleWebsiteLead(db, payload({ externalId: "lead-unknown-type", type: "Kitty Party" }), NOW);
    assert.equal(res.status, 201);
    const doc = await db.collection("enquiries").doc("web_lead-unknown-type").get();
    assert.equal(doc.get("eventTypeValue"), "others");
    assert.match(String(doc.get("notes")), /Event type on website: Kitty Party/);
  });
});
