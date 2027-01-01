import { logger } from "firebase-functions/v2";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { enforceRateLimit, RATE_LIMITS } from "./rateLimit";
import { requireActiveCaller } from "./auth";
import { normalizePhone } from "./customers";
import { NAME_SEARCH_MAX_CHARS, NAME_SEARCH_MIN_CHARS, nameWords } from "./enquiryDerived";
import { canonicalStatus, statusLabel } from "./statusVocabulary";

/**
 * Server-side enquiry search for the Enquiries tab / dashboard "Older results":
 * the live lists cap closed slices, so older customers are only findable here.
 * Admin: every enquiry; staff: only `assignedTo == uid` (same as the read rules).
 * Merged and deleted enquiries are excluded. Rows carry list fields only — never money.
 */

export const SEARCH_MAX_LIMIT = 30;
const SEARCH_DEFAULT_LIMIT = 20;
const MIN_PHONE_DIGITS = 3;
const MIN_NAME_CHARS = 2;
const MAX_QUERY_LENGTH = 80;
/** Prefix upper bound (same trick as the client prefix queries). */
const PREFIX_END = "\uf8ff";

export type SearchMode = "phone" | "name";

export type SearchPlan = { mode: SearchMode; prefix: string } | null;

export type SearchRow = {
  id: string;
  customerName: string;
  customerPhone: string | null;
  whatsappNumber: string | null;
  eventType: string | null;
  eventTypeValue: string | null;
  eventTypeLabel: string | null;
  eventDate: string | null;
  createdAt: string | null;
  statusValue: string | null;
  statusLabel: string;
  assignedTo: string | null;
  assigneeName: string | null;
  eventLocation: string | null;
  locationArea: string | null;
};

export type SearchEnquiriesResult = { mode: SearchMode | null; results: SearchRow[] };

function str(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

/**
 * Phone mode when the query has no letters and at least 3 digits (normalised with
 * `normalizePhone`; a typed +91 / 0091 / leading 0 is dropped so the prefix matches
 * the stored 10 digits, other country codes are kept like the stored foreign key).
 * Otherwise a lowercase prefix on `customerNameLower`, plus later words of the name
 * (`nameSearch`, see enquiryDerived.ts).
 */
export function planSearch(rawQuery: unknown): SearchPlan {
  if (typeof rawQuery !== "string") return null;
  const query = rawQuery.trim();
  if (!query) return null;
  const hasLetters = /\p{L}/u.test(query);
  const digits = query.replace(/\D/g, "");
  if (!hasLetters && digits.length >= MIN_PHONE_DIGITS) {
    let prefix = normalizePhone(query);
    if (prefix.length <= 10) {
      const indianPrefix = /^(\+|00)91/.test(query.replace(/\s/g, ""));
      if (indianPrefix && prefix.startsWith("91")) prefix = prefix.slice(2);
      else if (prefix.startsWith("0")) prefix = prefix.replace(/^0+/, "");
    }
    return prefix.length >= MIN_PHONE_DIGITS ? { mode: "phone", prefix } : null;
  }
  const lower = query.toLowerCase().replace(/\s+/g, " ");
  if (!hasLetters || lower.length < MIN_NAME_CHARS) return null;
  return { mode: "name", prefix: lower };
}

export function clampLimit(raw: unknown): number {
  if (typeof raw !== "number" || !Number.isFinite(raw)) return SEARCH_DEFAULT_LIMIT;
  return Math.max(1, Math.min(SEARCH_MAX_LIMIT, Math.floor(raw)));
}

/** True for rows the search must never return (merged away or soft-deleted). */
export function isHiddenFromSearch(data: FirebaseFirestore.DocumentData): boolean {
  return !!str(data.mergedInto) || data.deletedAt != null;
}

/** List-row fields of an enquiry. No money, notes or internal bookkeeping. */
export function toSearchRow(id: string, data: FirebaseFirestore.DocumentData): SearchRow {
  const status = canonicalStatus(data.statusValue);
  return {
    id,
    customerName: str(data.customerName) ?? "Customer",
    customerPhone: str(data.customerPhone),
    whatsappNumber: str(data.whatsappNumber),
    eventType: str(data.eventType),
    eventTypeValue: str(data.eventTypeValue),
    eventTypeLabel: str(data.eventTypeLabel),
    eventDate: toDate(data.eventDate)?.toISOString() ?? null,
    createdAt: toDate(data.createdAt)?.toISOString() ?? null,
    statusValue: status ?? str(data.statusValue),
    statusLabel: status ? statusLabel(status) : str(data.statusLabel) ?? "Unknown",
    assignedTo: str(data.assignedTo),
    assigneeName: str(data.assigneeName),
    eventLocation: str(data.eventLocation),
    locationArea: str(data.locationArea),
  };
}

/** True when [query] starts at any word of [name] ("sharma" in "Priya Sharma"). Pure. */
export function matchesNameWords(name: unknown, query: string): boolean {
  const wanted = nameWords(query).join(" ");
  return wanted.length > 0 && ` ${nameWords(name).join(" ")}`.includes(` ${wanted}`);
}

/** Names where the query matches a word other than the first (`nameSearch`). */
async function laterWordMatches(
  db: FirebaseFirestore.Firestore,
  caller: { uid: string; role: string },
  query: string,
  limit: number,
): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> {
  const first = Array.from(nameWords(query)[0] ?? "")
    .slice(0, NAME_SEARCH_MAX_CHARS)
    .join("");
  if (first.length < NAME_SEARCH_MIN_CHARS) return [];
  let ref: FirebaseFirestore.Query = db.collection("enquiries");
  if (caller.role !== "admin") ref = ref.where("assignedTo", "==", caller.uid);
  const snap = await ref.where("nameSearch", "array-contains", first).limit(limit).get();
  return snap.docs.filter((d) => matchesNameWords(d.get("customerName"), query));
}

/** Callable core, exported for tests. */
export async function handleSearchEnquiries(
  db: FirebaseFirestore.Firestore,
  callerUid: string | undefined,
  data: unknown,
): Promise<SearchEnquiriesResult> {
  const caller = await requireActiveCaller(db, callerUid, {
    unauthenticatedMessage: "Must be signed in to search enquiries",
  });
  const input = (data ?? {}) as { query?: unknown; limit?: unknown };
  if (typeof input.query !== "string" || input.query.length > MAX_QUERY_LENGTH) {
    throw new HttpsError("invalid-argument", `query must be a string of at most ${MAX_QUERY_LENGTH} characters`);
  }
  const plan = planSearch(input.query);
  if (!plan) return { mode: null, results: [] };
  const limit = clampLimit(input.limit);
  const field = plan.mode === "phone" ? "phoneNormalized" : "customerNameLower";

  let query: FirebaseFirestore.Query = db.collection("enquiries");
  // Staff: assignedTo == uid + range → composite index (assignedTo, field).
  if (caller.role !== "admin") query = query.where("assignedTo", "==", caller.uid);
  // Over-fetch so merged rows filtered below don't shrink the page.
  const snap = await query
    .where(field, ">=", plan.prefix)
    .where(field, "<", plan.prefix + PREFIX_END)
    .orderBy(field)
    .limit(limit * 2)
    .get();

  const docs = [...snap.docs];
  if (plan.mode === "name") {
    docs.push(...(await laterWordMatches(db, caller, plan.prefix, limit * 2)));
  }
  const seen = new Set<string>();
  const results = docs
    .filter((d) => !isHiddenFromSearch(d.data()) && !seen.has(d.id) && seen.add(d.id))
    .slice(0, limit)
    .map((d) => toSearchRow(d.id, d.data()));

  logger.info("searchEnquiries", { by: caller.uid, role: caller.role, mode: plan.mode, results: results.length });
  return { mode: plan.mode, results };
}

export const searchEnquiries = onCall<{ query?: unknown; limit?: unknown }, Promise<SearchEnquiriesResult>>(
  { cors: true, region: "asia-south1", enforceAppCheck: false },
  async (request) => {
    const db = getFirestore();
    if (request.auth?.uid) {
      await enforceRateLimit(db, request.auth.uid, "searchEnquiries", RATE_LIMITS.searchEnquiries);
    }
    return handleSearchEnquiries(db, request.auth?.uid, request.data);
  },
);
