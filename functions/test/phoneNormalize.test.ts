import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { normalizePhone } from "../src/customers";

type Case = { input: string | null; expected: string; note: string };

const FIXTURE = join(process.cwd(), "test", "fixtures", "phone_normalize_cases.json");
/** Flutter suite's copy (lib/core/utils/phone_normalizer.dart reads this one). */
const APP_FIXTURE = join(process.cwd(), "..", "test", "fixtures", "phone_normalize_cases.json");

describe("normalizePhone shared fixture", () => {
  const cases = JSON.parse(readFileSync(FIXTURE, "utf8")) as Case[];

  for (const c of cases) {
    it(`${JSON.stringify(c.input)} → ${JSON.stringify(c.expected)} (${c.note})`, () => {
      assert.equal(normalizePhone(c.input), c.expected);
    });
  }

  it("matches the Flutter suite's copy", { skip: !existsSync(APP_FIXTURE) }, () => {
    assert.deepEqual(JSON.parse(readFileSync(APP_FIXTURE, "utf8")), cases);
  });

  it("non-strings give an empty string", () => {
    assert.equal(normalizePhone(undefined), "");
    assert.equal(normalizePhone(9876543210), "");
  });
});
