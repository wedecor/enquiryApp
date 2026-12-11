import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");

describe("ship_release.sh", () => {
  it("does not reference scripts/migrations/ (migrations are run by hand)", () => {
    const src = readFileSync(join(ROOT, "ship_release.sh"), "utf8");
    assert.equal(
      /scripts\/migrations\//.test(src),
      false,
      "ship_release.sh must not reference scripts/migrations/ — run migrations by hand per release",
    );
  });
});
