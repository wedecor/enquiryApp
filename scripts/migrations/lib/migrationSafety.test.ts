import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  maskPhone,
  parseConfirmBackupFlag,
  requireBackupConfirmation,
} from "./migrationSafety.js";

describe("migrationSafety", () => {
  it("maskPhone keeps only the last 4 digits", () => {
    assert.equal(maskPhone("+44 7911 123456"), "********3456");
    assert.equal(maskPhone("9876543210"), "******3210");
    assert.equal(maskPhone("12"), "**");
    assert.equal(maskPhone(""), "(empty)");
    assert.equal(maskPhone(null), "(empty)");
  });

  it("parseConfirmBackupFlag reads --confirm-backup=", () => {
    assert.equal(parseConfirmBackupFlag(["--confirm-backup=gs://b/manual-2026-12-11"]), "gs://b/manual-2026-12-11");
    assert.equal(parseConfirmBackupFlag(["--apply"]), null);
    assert.equal(parseConfirmBackupFlag(["--confirm-backup="]), null);
  });

  it("requireBackupConfirmation is a no-op on dry-run", () => {
    assert.equal(requireBackupConfirmation({ apply: false, argv: [] }), null);
  });

  it("requireBackupConfirmation refuses apply without a gs:// path", () => {
    assert.throws(
      () => requireBackupConfirmation({ apply: true, argv: ["--apply"] }),
      /confirm-backup/,
    );
    assert.throws(
      () => requireBackupConfirmation({ apply: true, argv: ["--apply", "--confirm-backup=not-gs"] }),
      /confirm-backup/,
    );
  });

  it("requireBackupConfirmation accepts a gs:// attestation", () => {
    assert.equal(
      requireBackupConfirmation({
        apply: true,
        argv: ["--apply", "--confirm-backup=gs://my-bucket/manual-2026-12-11"],
      }),
      "gs://my-bucket/manual-2026-12-11",
    );
  });
});
