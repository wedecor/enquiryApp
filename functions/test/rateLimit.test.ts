import { describe, it, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { HttpsError } from "firebase-functions/v2/https";
import { Timestamp } from "firebase-admin/firestore";
import {
  RATE_LIMITS,
  RATE_LIMIT_MESSAGE,
  RATE_LIMITS_COLLECTION,
  clientIp,
  consumeRateLimit,
  enforceRateLimit,
  rateLimitDocId,
} from "../src/rateLimit";
import { clearEmulator, hasEmulator, testDb } from "./helpers";

describe("rateLimit (pure)", () => {
  it("limits match the agreed numbers", () => {
    assert.deepEqual(RATE_LIMITS.searchEnquiries, { max: 60, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.lookupCustomer, { max: 60, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.approvedOnDate, { max: 60, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.placesAutocomplete, { max: 60, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.placeDetails, { max: 60, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.mergeDuplicateEnquiry, { max: 20, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.setReengagementPref, { max: 30, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.userAdmin, { max: 20, windowSec: 60 });
    assert.deepEqual(RATE_LIMITS.websiteLead, { max: 5, windowSec: 600 });
    assert.deepEqual(RATE_LIMITS.websiteLeadGlobal, { max: 200, windowSec: 600 });
  });

  it("doc ids are {key}_{bucket} with unsafe characters replaced", () => {
    assert.equal(rateLimitDocId("uid1", "searchEnquiries"), "uid1_searchEnquiries");
    assert.equal(rateLimitDocId("ip:2001:db8::1", "websiteLead"), "ip:2001:db8::1_websiteLead");
    assert.equal(rateLimitDocId("a/b c", "x"), "a_b_c_x");
  });

  it("clientIp takes the last X-Forwarded-For entry (the one Google appended)", () => {
    assert.equal(clientIp("1.1.1.1, 203.0.113.9"), "203.0.113.9");
    assert.equal(clientIp("203.0.113.9"), "203.0.113.9");
    assert.equal(clientIp(["1.1.1.1", "203.0.113.9"]), "203.0.113.9");
    assert.equal(clientIp(undefined, "10.0.0.1"), "10.0.0.1");
    assert.equal(clientIp("", undefined), "unknown");
  });
});

describe("rateLimit (emulator)", { skip: !hasEmulator }, () => {
  const db = hasEmulator ? testDb() : (null as unknown as FirebaseFirestore.Firestore);
  const opts = { max: 3, windowSec: 60 };
  const t0 = new Date("2026-12-11T10:00:00Z");
  const at = (sec: number) => new Date(t0.getTime() + sec * 1000);

  beforeEach(async () => {
    await clearEmulator();
  });

  it("allows max requests in a window, then refuses with resource-exhausted", async () => {
    for (let i = 0; i < 3; i++) {
      await enforceRateLimit(db, "u1", "searchEnquiries", opts, at(i));
    }
    await assert.rejects(
      enforceRateLimit(db, "u1", "searchEnquiries", opts, at(10)),
      (err: unknown) =>
        err instanceof HttpsError && err.code === "resource-exhausted" && err.message === RATE_LIMIT_MESSAGE,
    );
    const doc = await db.collection(RATE_LIMITS_COLLECTION).doc("u1_searchEnquiries").get();
    assert.equal(doc.get("count"), 3, "a refused request is not counted");
    assert.equal(doc.get("bucket"), "searchEnquiries");
    const expireAt = doc.get("expireAt");
    assert.ok(expireAt instanceof Timestamp, "expireAt must be a Firestore Timestamp (TTL field)");
    assert.equal(expireAt.toMillis(), t0.getTime() + 60_000);
  });

  it("a new window starts once the old one has passed", async () => {
    for (let i = 0; i < 3; i++) assert.equal(await consumeRateLimit(db, "u1", "b", opts, at(i)), true);
    assert.equal(await consumeRateLimit(db, "u1", "b", opts, at(59)), false);
    assert.equal(await consumeRateLimit(db, "u1", "b", opts, at(60)), true);
    const doc = await db.collection(RATE_LIMITS_COLLECTION).doc("u1_b").get();
    assert.equal(doc.get("count"), 1);
    assert.equal(doc.get("windowStartMs"), at(60).getTime());
    const expireAt = doc.get("expireAt");
    assert.ok(expireAt instanceof Timestamp, "expireAt must be a Firestore Timestamp (TTL field)");
    assert.equal(expireAt.toMillis(), at(120).getTime());
  });

  it("expireAt is never written as a number or string", async () => {
    assert.equal(await consumeRateLimit(db, "u1", "ttl", opts, t0), true);
    const data = (await db.collection(RATE_LIMITS_COLLECTION).doc("u1_ttl").get()).data()!;
    assert.equal(typeof data.expireAt, "object");
    assert.ok(data.expireAt instanceof Timestamp);
    assert.notEqual(typeof data.expireAt, "number");
    assert.notEqual(typeof data.expireAt, "string");
  });

  it("buckets and callers are counted independently", async () => {
    for (let i = 0; i < 3; i++) await consumeRateLimit(db, "u1", "a", opts, at(i));
    assert.equal(await consumeRateLimit(db, "u1", "a", opts, at(5)), false);
    assert.equal(await consumeRateLimit(db, "u1", "other", opts, at(5)), true);
    assert.equal(await consumeRateLimit(db, "u2", "a", opts, at(5)), true);
  });

  it("concurrent requests never exceed max", async () => {
    const results = await Promise.all(
      Array.from({ length: 6 }, () => consumeRateLimit(db, "u1", "burst", opts, at(1))),
    );
    assert.equal(results.filter(Boolean).length, 3);
  });
});
