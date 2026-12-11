import { logger } from "firebase-functions/v2";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { enforceRateLimit, RATE_LIMITS } from "./rateLimit";
import { canonicalStatus, CanonicalStatus, statusLabel } from "./statusVocabulary";
import { requireActiveCaller } from "./auth";

/**
 * Customer identity = normalized phone. MUST match `normalizePhone` in
 * lib/core/utils/phone_normalizer.dart (shared cases:
 * test/fixtures/phone_normalize_cases.json):
 *   1. keep digits only;
 *   2. strip a leading `00`;
 *   3. 12 digits starting `91` → last 10 (Indian, +91);
 *      13 digits starting `910` → last 10 (+91 with trunk 0);
 *   4. typed with `+` / `00` and digits do NOT start with `91` → keep all
 *      digits even when there are exactly 10 (`+65 9123 4567` → `6591234567`);
 *   5. 11 digits starting `0` → last 10 (Indian trunk 0);
 *   6. exactly 10 digits → kept (Indian mobile / bare local);
 *   7. typed with `+` or `00` → all digits, country code included
 *      (`+44 7911 123456` → `447911123456`);
 *   8. otherwise more than 10 digits → last 10 (legacy).
 * Shorter numbers (landlines) are kept as-is.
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

/** Below this many digits a number is too ambiguous to identify a customer. */
const MIN_LOOKUP_DIGITS = 7;
const MAX_RESULTS = 50;
const OPEN_STATUSES: ReadonlySet<CanonicalStatus> = new Set(["new", "in_talks", "approved"]);

type LookupCustomerRequest = {
  phone: string;
  excludeEnquiryId?: string;
};

type LookupCustomerEvent = {
  id: string;
  eventType: string;
  eventDate: string | null;
  status: CanonicalStatus | null;
  statusLabel: string;
  /** Assignee uid when set (for form pre-select of prior handler). */
  assignedTo: string | null;
  assignedToName: string | null;
  /** True when the caller is the assignee (lets staff open their own enquiries). */
  assignedToMe: boolean;
  /** False when the assignee user is missing or inactive. */
  assigneeActive: boolean;
  createdAt: string | null;
  isOpen: boolean;
};

type LookupCustomerResponse = {
  customer: {
    name: string;
    email: string | null;
    whatsappNumber: string | null;
    phone: string | null;
  } | null;
  events: LookupCustomerEvent[];
  totalEvents: number;
  openEvents: number;
};

function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

function stringOrNull(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

function titleCase(value: string): string {
  return value
    .replace(/_/g, " ")
    .split(" ")
    .filter(Boolean)
    .map((w) => w[0].toUpperCase() + w.slice(1))
    .join(" ");
}

function eventTypeLabelOf(data: FirebaseFirestore.DocumentData): string {
  const label = stringOrNull(data.eventTypeLabel);
  if (label) return label;
  const value = stringOrNull(data.eventTypeValue) ?? stringOrNull(data.eventType);
  return value ? titleCase(value) : "Event";
}

/** Callable core of [lookupCustomer], exported for tests. */
export async function handleLookupCustomer(
  db: FirebaseFirestore.Firestore,
  callerUid: string | undefined,
  data: unknown,
): Promise<LookupCustomerResponse> {
  const caller = await requireActiveCaller(db, callerUid, {
    unauthenticatedMessage: "Must be signed in to look up customers",
  });

  const input = (data ?? {}) as Partial<LookupCustomerRequest>;
  if (typeof input.phone !== "string" || input.phone.length > 30) {
    throw new HttpsError("invalid-argument", "phone must be a string of at most 30 characters");
  }
  if (input.excludeEnquiryId !== undefined && typeof input.excludeEnquiryId !== "string") {
    throw new HttpsError("invalid-argument", "excludeEnquiryId must be a string");
  }
  const excludeId = input.excludeEnquiryId?.trim() || null;

  const empty: LookupCustomerResponse = { customer: null, events: [], totalEvents: 0, openEvents: 0 };
  const normalized = normalizePhone(input.phone);
  if (normalized.length < MIN_LOOKUP_DIGITS) {
    return empty;
  }

  // Equality only → served by the automatic single-field index (no composite index).
  const snap = await db
    .collection("enquiries")
    .where("phoneNormalized", "==", normalized)
    .limit(MAX_RESULTS)
    .get();

  if (snap.empty) {
    return empty;
  }

  const docs = [...snap.docs].sort((a, b) => {
    const at = toDate(a.get("createdAt"))?.getTime() ?? 0;
    const bt = toDate(b.get("createdAt"))?.getTime() ?? 0;
    return bt - at;
  });

  const latest = docs[0].data();
  const canSeeContact =
    caller.role === "admin" || docs.some((d) => stringOrNull(d.get("assignedTo")) === caller.uid);
  const customer = {
    name: stringOrNull(latest.customerName) ?? "Customer",
    email: canSeeContact ? stringOrNull(latest.customerEmail) : null,
    whatsappNumber: canSeeContact ? stringOrNull(latest.whatsappNumber) : null,
    phone: canSeeContact ? stringOrNull(latest.customerPhone) : null,
  };

  // Other events: skip the enquiry being viewed and enquiries already merged away.
  const eventDocs = docs.filter((d) => d.id !== excludeId && !d.get("mergedInto"));

  const assigneeIds = Array.from(
    new Set(
      eventDocs
        .map((d) => stringOrNull(d.get("assignedTo")))
        .filter((uid): uid is string => uid !== null)
    )
  );
  const names = new Map<string, string>();
  const activeByUid = new Map<string, boolean>();
  if (assigneeIds.length > 0) {
    try {
      const userSnaps = await db.getAll(...assigneeIds.map((uid) => db.collection("users").doc(uid)));
      for (const u of userSnaps) {
        const name = stringOrNull(u.get("name")) ?? stringOrNull(u.get("email"));
        if (u.exists && name) names.set(u.id, name);
        const active = u.exists && (u.get("isActive") ?? u.get("active") ?? true) !== false;
        activeByUid.set(u.id, active);
      }
    } catch (error: any) {
      logger.warn("lookupCustomer: could not resolve assignee names", { error: error?.message });
    }
  }

  const events: LookupCustomerEvent[] = eventDocs.map((d) => {
    const data = d.data();
    const status = canonicalStatus(data.statusValue);
    const assignedTo = stringOrNull(data.assignedTo);
    return {
      id: d.id,
      eventType: eventTypeLabelOf(data),
      eventDate: toDate(data.eventDate)?.toISOString() ?? null,
      status,
      statusLabel: status ? statusLabel(status) : stringOrNull(data.statusLabel) ?? "Unknown",
      assignedTo,
      assignedToName: assignedTo ? names.get(assignedTo) ?? "a teammate" : null,
      assignedToMe: assignedTo === callerUid,
      assigneeActive: assignedTo ? activeByUid.get(assignedTo) === true : false,
      createdAt: toDate(data.createdAt)?.toISOString() ?? null,
      isOpen: status !== null && OPEN_STATUSES.has(status),
    };
  });

  const openEvents = events.filter((e) => e.isOpen).length;
  logger.info("lookupCustomer completed", {
    by: callerUid,
    matches: docs.length,
    events: events.length,
    openEvents,
  });

  return { customer, events, totalEvents: events.length, openEvents };
}

/**
 * Finds a customer's other enquiries by phone. Runs server-side because staff can only
 * read enquiries assigned to them. Returns contact basics from the most recent enquiry
 * and a minimal summary per event (no money, notes or internal fields). Read-only:
 * related enquiries are listed, never merged.
 */
export const lookupCustomer = onCall<LookupCustomerRequest, Promise<LookupCustomerResponse>>(
  {
    cors: true,
    region: "asia-south1",
    enforceAppCheck: false,
  },
  async (request) => {
    const db = getFirestore();
    if (request.auth?.uid) {
      await enforceRateLimit(db, request.auth.uid, "lookupCustomer", RATE_LIMITS.lookupCustomer);
    }
    return handleLookupCustomer(db, request.auth?.uid, request.data);
  },
);
