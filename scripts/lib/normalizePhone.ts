/**
 * Shared phone normalizer for Admin SDK scripts.
 * Must stay in sync with functions/src/customers.ts and
 * lib/core/utils/phone_normalizer.dart (see test/fixtures/phone_normalize_cases.json).
 */
export function normalizePhone(raw: unknown): string {
  if (typeof raw !== "string") return "";
  let digits = raw.replace(/\D/g, "");
  const international = raw.trim().startsWith("+") || digits.startsWith("00");
  if (digits.startsWith("00")) digits = digits.slice(2);
  if (digits.length === 12 && digits.startsWith("91")) return digits.slice(-10);
  if (digits.length === 13 && digits.startsWith("910")) return digits.slice(-10);
  // Foreign + / 00: keep full digit string before the bare-10 Indian path.
  if (international && !digits.startsWith("91")) return digits;
  if (digits.length === 11 && digits.startsWith("0")) return digits.slice(-10);
  if (digits.length === 10) return digits;
  if (international) return digits;
  return digits.length > 10 ? digits.slice(-10) : digits;
}
