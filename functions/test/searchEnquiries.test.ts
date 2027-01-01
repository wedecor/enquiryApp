import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import {
  SEARCH_MAX_LIMIT,
  clampLimit,
  handleSearchEnquiries,
  isHiddenFromSearch,
  planSearch,
  toSearchRow,
} from "../src/searchEnquiries";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

describe("planSearch (pure)", () => {
  it("3+ digits and no letters → phone prefix via normalizePhone", () => {
    assert.deepEqual(planSearch("987"), { mode: "phone", prefix: "987" });
    assert.deepEqual(planSearch(" 98765 43 "), { mode: "phone", prefix: "9876543" });
    assert.deepEqual(planSearch("+91 98765"), { mode: "phone", prefix: "98765" });
    assert.deepEqual(planSearch("09876"), { mode: "phone", prefix: "9876" });
    assert.deepEqual(planSearch("+91 98765 43210"), { mode: "phone", prefix: "9876543210" });
    assert.deepEqual(planSearch("0091 98765"), { mode: "phone", prefix: "98765" });
  });

  it("foreign numbers search with their country code (same key as phoneNormalized)", () => {
    assert.deepEqual(planSearch("+44 7911 123456"), { mode: "phone", prefix: "447911123456" });
    assert.deepEqual(planSearch("+971 50"), { mode: "phone", prefix: "97150" });
  });

  it("letters → lowercase name prefix", () => {
    assert.deepEqual(planSearch("Priya"), { mode: "name", prefix: "priya" });
    assert.deepEqual(planSearch("  Priya   Sharma "), { mode: "name", prefix: "priya sharma" });
    assert.deepEqual(planSearch("Room 12"), { mode: "name", prefix: "room 12" });
  });

  it("too short or empty → no search", () => {
    assert.equal(planSearch(""), null);
    assert.equal(planSearch("98"), null);
    assert.equal(planSearch("a"), null);
    assert.equal(planSearch("--"), null);
    assert.equal(planSearch(42), null);
  });

  it("limit is clamped to 1..30 (default 20)", () => {
    assert.equal(clampLimit(undefined), 20);
    assert.equal(clampLimit(500), SEARCH_MAX_LIMIT);
    assert.equal(clampLimit(0), 1);
    assert.equal(clampLimit(7.9), 7);
  });

  it("merged / soft-deleted rows are hidden", () => {
    assert.equal(isHiddenFromSearch({ mergedInto: "x" }), true);
    assert.equal(isHiddenFromSearch({ deletedAt: new Date() }), true);
    assert.equal(isHiddenFromSearch({ mergedInto: "" }), false);
  });

  it("rows carry list fields only (no money, notes or internals)", () => {
    const row = toSearchRow("e1", {
      customerName: "Priya",
      customerPhone: "98765 43210",
      statusValue: "enquired",
      eventDate: new Date("2025-01-10T00:00:00+05:30"),
      totalCost: 90000,
      advancePaid: 10000,
      quotedAmount: 95000,
      paymentStatus: "partial",
      notes: "secret",
      followUpDueAt: new Date(),
    });
    assert.equal(row.statusValue, "new");
    assert.equal(row.statusLabel, "New");
    assert.equal(row.eventDate, "2025-01-09T18:30:00.000Z");
    const keys = Object.keys(row);
    for (const banned of ["totalCost", "advancePaid", "quotedAmount", "paymentStatus", "notes", "followUpDueAt"]) {
      assert.ok(!keys.includes(banned), banned);
    }
  });
});

describe("searchEnquiries (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const enq = (id: string) => db.collection("enquiries").doc(id);
  const ids = (r: { results: Array<{ id: string }> }) => r.results.map((x) => x.id).sort();

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
    await Promise.all([
      enq("a1").set({
        customerName: "Priya Sharma",
        customerNameLower: "priya sharma",
        nameSearch: ["sh", "sha", "shar", "sharm", "sharma"],
        phoneNormalized: "9876543210",
        statusValue: "completed",
        assignedTo: "staff1",
      }),
      enq("a2").set({
        customerName: "Priyanka Rao",
        customerNameLower: "priyanka rao",
        phoneNormalized: "9876500000",
        statusValue: "closed_lost",
        assignedTo: "staff2",
      }),
      enq("merged").set({
        customerName: "Priya S",
        customerNameLower: "priya s",
        phoneNormalized: "9876543210",
        statusValue: "closed_lost",
        assignedTo: "staff1",
        mergedInto: "a1",
      }),
      enq("other").set({
        customerName: "Ravi",
        customerNameLower: "ravi",
        phoneNormalized: "9123456789",
        statusValue: "new",
      }),
    ]);
  });

  it("admin finds every matching enquiry by name and phone prefix", async () => {
    assert.deepEqual(ids(await handleSearchEnquiries(db, "admin1", { query: "Priy" })), ["a1", "a2"]);
    assert.deepEqual(ids(await handleSearchEnquiries(db, "admin1", { query: "98765" })), ["a1", "a2"]);
    assert.deepEqual(ids(await handleSearchEnquiries(db, "admin1", { query: "+91 9123" })), ["other"]);
  });

  it("finds a customer by a later word of the name", async () => {
    assert.deepEqual(ids(await handleSearchEnquiries(db, "admin1", { query: "sharma" })), ["a1"]);
    assert.deepEqual(ids(await handleSearchEnquiries(db, "staff1", { query: "Shar" })), ["a1"]);
    assert.deepEqual(ids(await handleSearchEnquiries(db, "staff2", { query: "sharma" })), []);
  });

  it("staff only see enquiries assigned to them", async () => {
    assert.deepEqual(ids(await handleSearchEnquiries(db, "staff1", { query: "priy" })), ["a1"]);
    assert.deepEqual(ids(await handleSearchEnquiries(db, "staff2", { query: "98765" })), ["a2"]);
    assert.deepEqual(ids(await handleSearchEnquiries(db, "staff2", { query: "ravi" })), []);
  });

  it("respects the limit", async () => {
    const r = await handleSearchEnquiries(db, "admin1", { query: "priy", limit: 1 });
    assert.equal(r.results.length, 1);
  });

  it("inactive or signed-out callers are refused; bad input is rejected", async () => {
    await assert.rejects(handleSearchEnquiries(db, "staffOff", { query: "priy" }), (e: { code?: string }) => e.code === "permission-denied");
    await assert.rejects(handleSearchEnquiries(db, undefined, { query: "priy" }), (e: { code?: string }) => e.code === "unauthenticated");
    await assert.rejects(handleSearchEnquiries(db, "admin1", { query: 12 }), (e: { code?: string }) => e.code === "invalid-argument");
  });
});
