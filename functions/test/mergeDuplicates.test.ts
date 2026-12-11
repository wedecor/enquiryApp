import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { Timestamp } from "firebase-admin/firestore";
import {
  CONFIRMED_BOOKING_MESSAGE,
  checkMergeGuards,
  functionsToAdd,
  hasMoney,
  mergeDuplicateEnquiries,
  mergeNote,
  mergedFunctionFields,
  moneyOf,
  planMoneyMerge,
  mergeDuplicateEnquiry,
} from "../src/mergeDuplicates";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

type Doc = Record<string, unknown>;

/** Noon IST → a stable "calendar day" for function dates. */
const day = (iso: string) => new Date(`${iso}T00:00:00+05:30`);
const ts = (iso: string) => Timestamp.fromDate(day(iso));

function code(fn: () => unknown): { code: string; message: string } | null {
  try {
    fn();
    return null;
  } catch (e) {
    const err = e as { code?: string; message?: string };
    return { code: err.code ?? "", message: err.message ?? "" };
  }
}

describe("mergeNote (pure)", () => {
  it("matches the Dart format with and without a date", () => {
    assert.equal(
      mergeNote({ customerName: "Priya", sourceCreatedAt: new Date("2026-11-04T10:00:00+05:30"), notes: "Extra flowers" }),
      "Merged from duplicate enquiry Priya 4 Nov 2026: Extra flowers",
    );
    assert.equal(
      mergeNote({ customerName: "Priya", sourceCreatedAt: null, notes: "Extra flowers" }),
      "Merged from duplicate enquiry Priya: Extra flowers",
    );
  });
});

describe("checkMergeGuards (pure)", () => {
  const ok = (over: Partial<Parameters<typeof checkMergeGuards>[0]> = {}) =>
    checkMergeGuards({
      sourceId: "s",
      targetId: "t",
      source: { statusValue: "new" },
      target: { statusValue: "in_talks" },
      ...over,
    });

  it("allows a normal merge", () => {
    assert.deepEqual(ok(), { alreadyMerged: false });
  });

  it("rejects missing ids and source == target (invalid-argument)", () => {
    assert.equal(code(() => ok({ sourceId: "x", targetId: "x" }))?.code, "invalid-argument");
    assert.equal(code(() => ok({ sourceId: "" }))?.code, "invalid-argument");
  });

  it("rejects missing docs (not-found) and trashed ones (failed-precondition)", () => {
    assert.equal(code(() => ok({ source: undefined }))?.code, "not-found");
    assert.equal(code(() => ok({ target: undefined }))?.code, "not-found");
    assert.equal(code(() => ok({ source: undefined, sourceTrashed: true }))?.code, "failed-precondition");
    assert.equal(code(() => ok({ target: undefined, targetTrashed: true }))?.code, "failed-precondition");
    assert.equal(code(() => ok({ target: { statusValue: "new", deletedAt: new Date() } }))?.code, "failed-precondition");
  });

  it("rejects a target that was itself merged, and a source merged elsewhere", () => {
    const e = code(() => ok({ target: { statusValue: "new", mergedInto: "other" } }));
    assert.equal(e?.code, "failed-precondition");
    assert.equal(code(() => ok({ source: { statusValue: "new", mergedInto: "other" } }))?.code, "failed-precondition");
  });

  it("treats source already merged into this target as a retry", () => {
    assert.deepEqual(ok({ source: { statusValue: "closed_lost", mergedInto: "t" } }), { alreadyMerged: true });
  });

  it("refuses a confirmed source unless the target is confirmed too", () => {
    for (const status of ["approved", "completed", "confirmed" /* legacy alias */]) {
      const e = code(() => ok({ source: { statusValue: status }, target: { statusValue: "in_talks" } }));
      assert.equal(e?.code, "failed-precondition", status);
      assert.equal(e?.message, "This is a confirmed booking. Merge the other enquiry into this one instead.");
      assert.equal(e?.message, CONFIRMED_BOOKING_MESSAGE);
    }
    // legacy field fallback
    assert.equal(code(() => ok({ source: { status: "scheduled" } }))?.code, "failed-precondition");
    // target confirmed → allowed
    assert.deepEqual(ok({ source: { statusValue: "approved" }, target: { statusValue: "completed" } }), {
      alreadyMerged: false,
    });
    assert.deepEqual(ok({ source: { statusValue: "completed" }, target: { statusValue: "approved" } }), {
      alreadyMerged: false,
    });
    // a confirmed TARGET with an unconfirmed source is the normal direction
    assert.deepEqual(ok({ source: { statusValue: "new" }, target: { statusValue: "approved" } }), {
      alreadyMerged: false,
    });
  });
});

describe("money planning (pure)", () => {
  it("reads the summary when present, else legacy parent fields", () => {
    assert.deepEqual(moneyOf({ totalCost: 1 }, { totalCost: 2, advancePaid: 0, other: 9 }), {
      totalCost: 2,
      advancePaid: 0,
    });
    assert.deepEqual(moneyOf({ totalCost: 1, notes: "x" }, undefined), { totalCost: 1 });
  });

  it("hasMoney needs a non-zero amount", () => {
    assert.equal(hasMoney({}), false);
    assert.equal(hasMoney({ totalCost: 0, advancePaid: 0 }), false);
    assert.equal(hasMoney({ quotedAmount: 500 }), true);
  });

  it("copies when the target has none, notes when both have, nothing when source has none", () => {
    assert.deepEqual(planMoneyMerge({}, { totalCost: 10 }), { action: "none" });
    assert.deepEqual(planMoneyMerge({ totalCost: 50000, advancePaid: 10000 }, {}), {
      action: "copy",
      fields: { totalCost: 50000, advancePaid: 10000 },
    });
    const plan = planMoneyMerge(
      { totalCost: 50000, advancePaid: 10000, quotedAmount: 45000, paymentStatusLabel: "Partial" },
      { totalCost: 80000 },
    );
    assert.equal(plan.action, "note");
    assert.equal(
      plan.action === "note" && plan.text,
      "amounts on that enquiry (not added to this booking): total 50000, advance 10000, quoted 45000, payment Partial",
    );
  });
});

describe("event function merge (pure)", () => {
  const fn = (id: string, eventType: string, iso: string, extra: Doc = {}) => ({
    id,
    eventType,
    eventTypeLabel: eventType[0].toUpperCase() + eventType.slice(1),
    date: ts(iso),
    ...extra,
  });

  it("adds only functions not already on the target (same type + IST day)", () => {
    const target = { functions: [fn("a", "wedding", "2026-12-12")] };
    const source = {
      functions: [fn("x", "wedding", "2026-12-12"), fn("y", "haldi", "2026-12-10"), fn("z", "wedding", "2026-12-13")],
    };
    assert.deepEqual(
      functionsToAdd(source, target).map((f) => f.id),
      ["y", "z"],
    );
  });

  it("matches a legacy single-event source against the target's functions", () => {
    const target = { functions: [fn("a", "wedding", "2026-12-12")] };
    const legacy = { eventType: "wedding", eventTypeLabel: "Wedding", eventDate: ts("2026-12-12") };
    assert.equal(functionsToAdd(legacy, target).length, 0);
    const other = { eventType: "reception", eventDate: ts("2026-12-14") };
    assert.equal(functionsToAdd(other, target).length, 1);
  });

  it("ignores the 1970 placeholder date", () => {
    const placeholder = { eventType: "wedding", eventDate: Timestamp.fromDate(new Date("1970-01-01T00:00:00Z")) };
    assert.equal(functionsToAdd(placeholder, { eventDate: ts("2026-12-12") }).length, 0);
  });

  it("builds sync fields: sorted functions, first/last day, main function, fresh ids", () => {
    const target = { eventType: "wedding", eventTypeLabel: "Wedding", eventDate: ts("2026-12-12"), eventLocation: "Hall" };
    const added = functionsToAdd({ functions: [fn("main", "haldi", "2026-12-10"), fn("q", "reception", "2026-12-14")] }, target);
    const merged = mergedFunctionFields(target, added)!;
    const list = merged.fields.functions as Array<Doc>;
    assert.deepEqual(
      list.map((f) => f.eventType),
      ["haldi", "wedding", "reception"],
    );
    assert.equal(new Set(list.map((f) => f.id)).size, 3);
    assert.ok(list.every((f) => f.id !== "main"), "legacy/colliding 'main' ids are replaced");
    assert.equal(merged.fields.functionCount, 3);
    assert.equal((merged.fields.eventStartDate as Date).getTime(), day("2026-12-10").getTime());
    assert.equal((merged.fields.eventDate as Date).getTime(), day("2026-12-14").getTime());
    assert.equal(merged.fields.eventType, "wedding");
    assert.equal(mergedFunctionFields(target, []), null);
  });
});

describe("mergeDuplicateEnquiries (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const admin = { uid: "admin1", email: "admin@example.com" };
  const merge = (sourceId: string, targetId: string) => mergeDuplicateEnquiries(db, { sourceId, targetId }, admin);
  const enq = (id: string) => db.collection("enquiries").doc(id);
  const reject = async (p: Promise<unknown>, wanted: string) => {
    await assert.rejects(p, (e: { code?: string }) => e.code === wanted);
  };

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
  });

  async function seedPair(source: Doc = {}, target: Doc = {}) {
    await enq("src").set({
      customerName: "Priya Sharma",
      customerPhone: "9876543210",
      statusValue: "new",
      createdAt: Timestamp.fromDate(new Date("2026-11-01T10:00:00+05:30")),
      ...source,
    });
    await enq("tgt").set({
      customerName: "Priya Sharma",
      customerPhone: "9876543210",
      statusValue: "in_talks",
      ...target,
    });
  }

  it("guards: self, missing, trashed, merged target, confirmed source", async () => {
    await reject(merge("a", "a"), "invalid-argument");
    await reject(merge("missing", "tgt"), "not-found");
    await seedPair();
    await reject(merge("src", "missing"), "not-found");

    await db.collection("enquiries_trash").doc("gone").set({ enquiry: { customerName: "G" }, deletedAt: Timestamp.now() });
    await reject(merge("src", "gone"), "failed-precondition");

    await enq("mt").set({ customerName: "M", mergedInto: "other" });
    await reject(merge("src", "mt"), "failed-precondition");

    await enq("conf").set({ customerName: "C", statusValue: "approved" });
    await assert.rejects(merge("conf", "tgt"), {
      code: "failed-precondition",
      message: "This is a confirmed booking. Merge the other enquiry into this one instead.",
    });
    // nothing was touched by any refused merge
    assert.equal((await enq("conf").get()).get("mergedInto"), undefined);
    assert.equal((await enq("tgt").collection("history").get()).size, 0);
  });

  it("allows a confirmed source into a confirmed target", async () => {
    await seedPair({ statusValue: "approved" }, { statusValue: "completed" });
    await merge("src", "tgt");
    assert.equal((await enq("src").get()).get("mergedInto"), "tgt");
  });

  it("closes the source as duplicate and merges notes + images into the target", async () => {
    await seedPair(
      { notes: "Stage + entrance", images: ["a.jpg", "b.jpg"] },
      { notes: "Initial call", images: ["a.jpg"] },
    );
    const result = await merge("src", "tgt");
    assert.equal(result.notesMerged, true);
    assert.equal(result.imagesAdded, 1);

    const src = (await enq("src").get()).data()!;
    assert.equal(src.statusValue, "closed_lost");
    assert.equal(src.statusLabel, "Closed Lost");
    assert.equal(src.lostReason, "duplicate");
    assert.equal(src.mergedInto, "tgt");
    assert.ok(src.lostAt && src.updatedAt && src.statusUpdatedAt);
    assert.equal(src.statusUpdatedBy, "admin1");

    const tgt = (await enq("tgt").get()).data()!;
    assert.equal(
      tgt.notes,
      "Initial call\n\nMerged from duplicate enquiry Priya Sharma 1 Nov 2026: Stage + entrance",
    );
    assert.equal(tgt.description, tgt.notes);
    assert.deepEqual([...(tgt.images as string[])].sort(), ["a.jpg", "b.jpg"]);
    assert.ok(tgt.updatedAt);
    assert.match(tgt.textIndex as string, /stage \+ entrance/);

    const srcHistory = (await enq("src").collection("history").get()).docs.map((d) => d.get("field_changed"));
    assert.deepEqual(srcHistory.sort(), ["lostReason", "mergedInto", "statusValue"]);
    const tgtHistory = (await enq("tgt").collection("history").get()).docs.map((d) => d.get("field_changed"));
    assert.deepEqual(tgtHistory.sort(), ["images", "mergedFrom", "notes"]);
  });

  it("copies Storage images into the target's folder and lists them in imagePaths", async () => {
    const url = (path: string) =>
      `https://firebasestorage.googleapis.com/v0/b/demo.appspot.com/o/${encodeURIComponent(path)}?alt=media&token=t`;
    await seedPair(
      {
        imagePaths: ["enquiries/src/images/1_new.jpg"],
        images: [url("enquiries/src/images/0_old.jpg"), url("enquiries/src/images/1_new.jpg"), "https://example.com/x.png"],
      },
      { imagePaths: ["enquiries/tgt/images/0_old.jpg"], images: [] },
    );
    const copies: Array<[string, string]> = [];
    const result = await mergeDuplicateEnquiries(db, { sourceId: "src", targetId: "tgt" }, admin, {
      copyImage: async (from, to) => {
        copies.push([from, to]);
      },
    });

    // 0_old.jpg already sits in the target's folder (an earlier, partly failed run): not copied again.
    assert.deepEqual(copies, [["enquiries/src/images/1_new.jpg", "enquiries/tgt/images/1_new.jpg"]]);
    assert.equal(result.imagesAdded, 2);
    const tgt = (await enq("tgt").get()).data()!;
    assert.deepEqual(tgt.imagePaths, ["enquiries/tgt/images/0_old.jpg", "enquiries/tgt/images/1_new.jpg"]);
    assert.deepEqual(tgt.images, ["https://example.com/x.png"]);
  });

  it("skips an image whose copy fails, and still merges", async () => {
    await seedPair({ imagePaths: ["enquiries/src/images/a.jpg", "enquiries/src/images/b.jpg"] });
    const result = await mergeDuplicateEnquiries(db, { sourceId: "src", targetId: "tgt" }, admin, {
      copyImage: async (from) => {
        if (from.endsWith("a.jpg")) throw new Error("not found");
      },
    });
    assert.equal(result.imagesAdded, 1);
    assert.deepEqual((await enq("tgt").get()).get("imagePaths"), ["enquiries/tgt/images/b.jpg"]);
    assert.equal((await enq("src").get()).get("mergedInto"), "tgt");
  });

  it("copies contacts, quotations and history to the target (tagged mergedFrom), keeping the source's", async () => {
    await seedPair();
    await enq("src").collection("contacts").doc("c1").set({ type: "call", by: "staff1", at: Timestamp.now() });
    await enq("src").collection("quotations").doc("q1").set({ total: 1000, items: [{ name: "Stage" }] });
    await enq("src").collection("history").doc("h1").set({ field_changed: "notes", old_value: "a", new_value: "b" });

    await merge("src", "tgt");

    const c = await enq("tgt").collection("contacts").get();
    assert.equal(c.size, 1);
    assert.equal(c.docs[0].get("type"), "call");
    assert.equal(c.docs[0].get("mergedFrom"), "src");
    const q = await enq("tgt").collection("quotations").get();
    assert.equal(q.size, 1);
    assert.equal(q.docs[0].get("total"), 1000);
    assert.equal(q.docs[0].get("mergedFrom"), "src");
    const h = (await enq("tgt").collection("history").get()).docs.filter((d) => d.get("mergedFrom") === "src");
    assert.equal(h.length, 1);
    assert.equal(h[0].get("field_changed"), "notes");
    // source keeps its own docs
    assert.equal((await enq("src").collection("contacts").get()).size, 1);
  });

  it("adds event functions the target lacks, once, and syncs top-level dates", async () => {
    await seedPair(
      {
        functions: [
          { id: "m1", eventType: "wedding", eventTypeLabel: "Wedding", date: ts("2026-12-12") },
          { id: "h1", eventType: "haldi", eventTypeLabel: "Haldi", date: ts("2026-12-10") },
        ],
      },
      {
        eventType: "wedding",
        eventTypeLabel: "Wedding",
        eventDate: ts("2026-12-12"),
      },
    );
    const result = await merge("src", "tgt");
    assert.equal(result.functionsAdded, 1);
    const tgt = (await enq("tgt").get()).data()!;
    const list = tgt.functions as Array<Doc>;
    assert.deepEqual(list.map((f) => f.eventType), ["haldi", "wedding"]);
    assert.equal(tgt.functionCount, 2);
    assert.equal((tgt.eventStartDate as Timestamp).toMillis(), day("2026-12-10").getTime());
    assert.equal((tgt.eventDate as Timestamp).toMillis(), day("2026-12-12").getTime());
    assert.match(tgt.textIndex as string, /haldi/);
  });

  it("copies the source's money when the target has none", async () => {
    await seedPair();
    await enq("src").collection("financial").doc("summary").set({ totalCost: 50000, advancePaid: 10000, paymentStatusValue: "partial" });
    const result = await merge("src", "tgt");
    assert.equal(result.money, "copy");
    const summary = (await enq("tgt").collection("financial").doc("summary").get()).data()!;
    assert.equal(summary.totalCost, 50000);
    assert.equal(summary.advancePaid, 10000);
    assert.equal(summary.paymentStatusValue, "partial");
    assert.ok(summary.updatedAt);
    // money history is admin-only (financial_history)
    const fh = await enq("tgt").collection("financial_history").get();
    assert.deepEqual(fh.docs.map((d) => d.get("field_changed")).sort(), ["advancePaid", "totalCost"]);
  });

  it("keeps the target's money and appends the source amounts to notes when both have money", async () => {
    await seedPair({ notes: "Wants roses" });
    await enq("src").collection("financial").doc("summary").set({ totalCost: 50000, advancePaid: 10000 });
    await enq("tgt").collection("financial").doc("summary").set({ totalCost: 80000, advancePaid: 5000 });
    const result = await merge("src", "tgt");
    assert.equal(result.money, "note");
    const summary = (await enq("tgt").collection("financial").doc("summary").get()).data()!;
    assert.equal(summary.totalCost, 80000, "never summed");
    assert.equal(summary.advancePaid, 5000);
    const notes = (await enq("tgt").get()).get("notes") as string;
    assert.match(notes, /Wants roses/);
    assert.match(notes, /amounts on that enquiry \(not added to this booking\): total 50000, advance 10000/);
  });

  it("does not touch money when the source has none", async () => {
    await seedPair();
    await enq("tgt").collection("financial").doc("summary").set({ totalCost: 80000 });
    const result = await merge("src", "tgt");
    assert.equal(result.money, "none");
    assert.equal((await enq("tgt").collection("financial").doc("summary").get()).get("totalCost"), 80000);
  });

  it("repoints enquiries merged into the source, and skips the source's pending reminders as merged", async () => {
    await seedPair();
    await enq("old1").set({ customerName: "Old", mergedInto: "src", statusValue: "closed_lost" });
    await enq("old2").set({ customerName: "Old 2", mergedInto: "src", statusValue: "closed_lost" });
    await enq("unrelated").set({ customerName: "U", mergedInto: "elsewhere" });
    await db.collection("reminders").doc("r1").set({ enquiryId: "src", status: "pending" });
    await db.collection("reminders").doc("r2").set({ enquiryId: "src", status: "sent" });
    await db.collection("reminders").doc("r3").set({ enquiryId: "tgt", status: "pending" });

    const result = await merge("src", "tgt");
    assert.equal(result.repointed, 2);
    assert.equal(result.remindersSkipped, 1);
    assert.equal((await enq("old1").get()).get("mergedInto"), "tgt");
    assert.equal((await enq("old2").get()).get("mergedInto"), "tgt");
    assert.equal((await enq("unrelated").get()).get("mergedInto"), "elsewhere");

    const r1 = await db.collection("reminders").doc("r1").get();
    assert.equal(r1.get("status"), "skipped");
    assert.equal(r1.get("skippedReason"), "merged");
    assert.equal((await db.collection("reminders").doc("r2").get()).get("status"), "sent");
    assert.equal((await db.collection("reminders").doc("r3").get()).get("status"), "pending");
  });

  it("is safe to retry: a second run does not duplicate notes, history or copies", async () => {
    await seedPair({ notes: "Once" });
    await enq("src").collection("contacts").doc("c1").set({ type: "call", by: "staff1", at: Timestamp.now() });
    await merge("src", "tgt");
    const again = await merge("src", "tgt");
    assert.equal(again.alreadyMerged, true);
    const notes = (await enq("tgt").get()).get("notes") as string;
    assert.equal(notes.split("Merged from").length - 1, 1);
    assert.equal((await enq("tgt").collection("contacts").get()).size, 1);
    assert.equal((await enq("tgt").collection("history").get()).docs.filter((d) => d.get("field_changed") === "mergedFrom").length, 1);
  });
});

describe("mergeDuplicateEnquiry callable (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const call = (uid: string | null, data: Record<string, unknown>) =>
    (mergeDuplicateEnquiry as unknown as { run: (req: unknown) => Promise<unknown> }).run({
      data,
      auth: uid ? { uid, token: { email: "x@example.com" } } : undefined,
      rawRequest: {},
    });

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    await db.collection("enquiries").doc("src").set({ customerName: "A", statusValue: "new" });
    await db.collection("enquiries").doc("tgt").set({ customerName: "A", statusValue: "new" });
  });

  it("rejects signed-out callers, staff and inactive admins", async () => {
    await assert.rejects(call(null, { sourceId: "src", targetId: "tgt" }), { code: "unauthenticated" });
    await assert.rejects(call("staff1", { sourceId: "src", targetId: "tgt" }), { code: "permission-denied" });
    await assert.rejects(call("adminOff", { sourceId: "src", targetId: "tgt" }), { code: "permission-denied" });
    assert.equal((await db.collection("enquiries").doc("src").get()).get("mergedInto"), undefined);
  });

  it("lets an active admin merge and attributes the history to them", async () => {
    await call("admin1", { sourceId: "src", targetId: "tgt" });
    assert.equal((await db.collection("enquiries").doc("src").get()).get("mergedInto"), "tgt");
    const h = await db.collection("enquiries").doc("tgt").collection("history").get();
    assert.equal(h.docs[0].get("user_id"), "admin1");
    assert.equal(h.docs[0].get("user_email"), "x@example.com");
  });

  it("validates arguments", async () => {
    await assert.rejects(call("admin1", { sourceId: "src", targetId: "src" }), { code: "invalid-argument" });
    await assert.rejects(call("admin1", { sourceId: 5 }), { code: "invalid-argument" });
  });
});
