/**
 * Shared gates for write-mode migrations: require an explicit backup confirmation
 * path, and mask phones in logs (last 4 digits only).
 */

/** Mask a phone for logs: keep last 4 digits, replace the rest with `*`. */
export function maskPhone(raw: unknown): string {
  const s = typeof raw === "string" ? raw.replace(/\D/g, "") : "";
  if (!s) return "(empty)";
  if (s.length <= 4) return "*".repeat(s.length);
  return `${"*".repeat(s.length - 4)}${s.slice(-4)}`;
}

/** `--confirm-backup=gs://…` value from argv, or null if absent / empty. */
export function parseConfirmBackupFlag(argv: readonly string[] = process.argv): string | null {
  for (const arg of argv) {
    if (arg.startsWith("--confirm-backup=")) {
      const value = arg.slice("--confirm-backup=".length).trim();
      return value || null;
    }
  }
  return null;
}

/**
 * Write mode (`--apply`) requires `--confirm-backup=gs://…` (operator attestation
 * that a recent export/backup exists). Dry-run needs no flag.
 */
export function requireBackupConfirmation(options: {
  apply: boolean;
  argv?: readonly string[];
}): string | null {
  if (!options.apply) return null;
  const path = parseConfirmBackupFlag(options.argv);
  if (!path || !path.startsWith("gs://") || path.length < "gs://x".length) {
    throw new Error(
      "Write mode requires --confirm-backup=gs://<bucket>/… (path of a recent " +
        "Firestore export or backup attestation). Dry-run needs no flag. " +
        "See docs/RELEASE_CHECKLIST.md (Backups + Deploy order).",
    );
  }
  console.log(`Backup confirmed by operator: ${path}`);
  return path;
}

/** Print scanned / would-change counts and up to 5 sample before→after lines. */
export function printDryRunSummary(input: {
  scanned: number;
  wouldChange: number;
  samples: Array<{ id: string; before: string; after: string }>;
  label?: string;
}): void {
  const label = input.label ?? "documents";
  console.log(`${label} scanned: ${input.scanned}`);
  console.log(`${label} that would change: ${input.wouldChange}`);
  const samples = input.samples.slice(0, 5);
  if (samples.length === 0) {
    console.log("Sample diffs: (none)");
    return;
  }
  console.log(`Sample diffs (up to ${samples.length}):`);
  for (const s of samples) {
    console.log(`  ${s.id}: ${s.before} → ${s.after}`);
  }
}
