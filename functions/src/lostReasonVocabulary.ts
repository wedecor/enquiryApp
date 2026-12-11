/**
 * Lost-reason values stored in `lostReason`. Mirrors
 * `lib/features/enquiries/domain/enquiry_lifecycle.dart` LostReason.
 *
 * System-only reasons (not offered in the client sheet):
 *   - duplicate — merge
 *   - date_passed — autoExpireEnquiries / migration when event date passed undecided
 */

export const LOST_REASON_LABELS: Readonly<Record<string, string>> = {
  price_too_high: "Price too high",
  booked_other_vendor: "Booked another vendor",
  date_unavailable: "Date not available",
  no_response: "No response",
  event_cancelled: "Event cancelled / postponed",
  out_of_scope: "Not something we do",
  other: "Other",
  date_passed: "Event date passed (no decision)",
  duplicate: "Duplicate enquiry",
};

/** Auto-close / migration when last function day (IST) is before today. */
export const LOST_REASON_DATE_PASSED = "date_passed";

export function lostReasonLabel(raw: unknown): string {
  if (typeof raw !== "string" || !raw.trim()) return "Not recorded";
  const key = raw.trim();
  return LOST_REASON_LABELS[key] ?? key.replace(/_/g, " ");
}
