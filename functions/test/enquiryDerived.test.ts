import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { nameSearchPrefixes, planDerivedFields, syncDerivedFields } from "../src/enquiryDerived";
import { matchesNameWords } from "../src/searchEnquiries";
import { eventDoneContent } from "../src/autoExpireEnquiries";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

describe("nameSearchPrefixes (pure)", () => {
  it("prefixes of every word but the first", () => {
    assert.deepEqual(nameSearchPrefixes("Priya Rao"), ["ra", "rao"]);
    assert.deepEqual(nameSearchPrefixes("Mohammed  Ilyas (Blr)"), ["il", "ily", "ilya", "ilyas", "bl", "blr"]);
  });

  it("one word, one letter or nothing → empty", () => {
    assert.deepEqual(nameSearchPrefixes("Priya"), []);
    assert.deepEqual(nameSearchPrefixes("Priya K"), []);
    assert.deepEqual(nameSearchPrefixes(undefined), []);
  });
});

describe("matchesNameWords (pure)", () => {
  it("matches from the start of any word, across words", () => {
    assert.equal(matchesNameWords("Priya Kumar Sharma", "sharma"), true);
    assert.equal(matchesNameWords("Priya Kumar Sharma", "kumar sh"), true);
    assert.equal(matchesNameWords("Priya Kumar Sharma", "harma"), false);
    assert.equal(matchesNameWords("Priya Kumar Sharma", "kumar rao"), false);
    assert.equal(matchesNameWords("Priya", ""), false);
  });
});

describe("planDerivedFields (pure)", () => {
  const settled = { customerName: "Priya Rao", nameSearch: ["ra", "rao"], assignedTo: "u1", assigneeName: "Zakir" };

  it("nothing to do once in step (the trigger can not loop)", () => {
    assert.deepEqual(planDerivedFields(settled, settled), { nameSearch: null, assignee: null });
  });

  it("renamed, reassigned and unassigned", () => {
    assert.deepEqual(planDerivedFields(settled, { ...settled, customerName: "Priya Das" }).nameSearch, ["da", "das"]);
    assert.deepEqual(planDerivedFields(settled, { ...settled, assignedTo: "u2" }).assignee, { uid: "u2" });
    assert.equal(planDerivedFields(settled, { ...settled, assignedTo: null }).assignee, "clear");
  });

  it("new enquiry without a stored assignee name looks it up", () => {
    assert.deepEqual(planDerivedFields(undefined, { customerName: "Asha", assignedTo: "u1" }), {
      nameSearch: null,
      assignee: { uid: "u1" },
    });
  });
});

describe("eventDoneContent (pure)", () => {
  it("says what to do next", () => {
    assert.deepEqual(eventDoneContent("Priya", "Wedding"), {
      title: "Priya's Wedding is done",
      body: "Send a thank-you and ask for a Google review",
    });
  });
});

describe("syncDerivedFields (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);

  beforeEach(async () => {
    await clearEmulator();
    await seedUsers(db);
  });

  it("writes the fields once", async () => {
    const ref = db.collection("enquiries").doc("e1");
    await ref.set({ customerName: "Priya Rao", assignedTo: "staff1" });
    await syncDerivedFields(db, "e1", undefined, (await ref.get()).data());
    const after = (await ref.get()).data()!;
    assert.deepEqual(after.nameSearch, ["ra", "rao"]);
    assert.equal(after.assigneeName, "Staff One");
    assert.deepEqual(await syncDerivedFields(db, "e1", after, after), []);
  });
});
