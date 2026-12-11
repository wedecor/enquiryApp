import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { normalizePhone } from "./normalizePhone.js";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");

describe("normalizePhone (scripts)", () => {
  it("matches test/fixtures/phone_normalize_cases.json", () => {
    const cases = JSON.parse(
      readFileSync(join(ROOT, "test", "fixtures", "phone_normalize_cases.json"), "utf8"),
    ) as Array<{ input: string | null; expected: string; note: string }>;
    for (const c of cases) {
      assert.equal(
        normalizePhone(c.input),
        c.expected,
        `${c.note}: ${JSON.stringify(c.input)}`,
      );
    }
  });

  it("keeps foreign + / 00 country codes (never last-10)", () => {
    assert.equal(normalizePhone("+44 7911 123456"), "447911123456");
    assert.equal(normalizePhone("+971 50 123 4567"), "971501234567");
    assert.equal(normalizePhone("+1 555 123 4567"), "15551234567");
  });
});
