import { timingSafeEqual } from "crypto";
import { logger } from "firebase-functions/v2";
import { onRequest } from "firebase-functions/v2/https";
import { defineSecret } from "firebase-functions/params";
import { getFirestore, FieldValue, Timestamp } from "firebase-admin/firestore";
import { consumeRateLimit, RATE_LIMITS } from "./rateLimit";
import { normalizePhone } from "./customers";
import { IST_OFFSET_MS, istDayStart, istShortDate } from "./istTime";
import { notificationExpireAt } from "./notificationTtl";

/**
 * Website → app enquiries.
 *
 * wedecorevents.com (Next.js, lib/services/leads/notifications.ts) POSTs every
 * contact-form lead to `websiteLead` with the shared secret in `X-Lead-Secret`,
 * and reads the event-type list from `websiteFormOptions` so the website form
 * always offers the app's own event types.
 *
 * Secret: `firebase functions:secrets:set WEBSITE_LEAD_SECRET` — the same value
 * goes into Vercel as LEAD_WEBHOOK_SECRET.
 */
const WEBSITE_LEAD_SECRET = defineSecret("WEBSITE_LEAD_SECRET");

export const WEBSITE_LEAD_CREATED_BY = "system:website";
const CREATED_BY = WEBSITE_LEAD_CREATED_BY;
const SOURCE_VALUE = "google_website";
const SOURCE_LABEL_FALLBACK = "Google / Website";
const SOURCE_LABEL_FALLBACKS: Record<string, string> = {
  google_website: SOURCE_LABEL_FALLBACK,
  facebook: "Facebook",
  instagram: "Instagram",
};
const PAID_MEDIUMS = new Set(["paid", "cpc", "ppc", "ads", "paid_social", "paidsocial", "social_paid"]);
const OTHER_EVENT_TYPE = { value: "others", label: "Others" };

/** Same list as DropdownDefaults.eventTypes (lib/core/constants/dropdown_defaults.dart). */
const DEFAULT_EVENT_TYPES: EventTypeOption[] = [
  { value: "wedding", label: "Wedding", aliases: [] },
  { value: "birthday", label: "Birthday", aliases: [] },
  { value: "corporate_event", label: "Corporate Event", aliases: [] },
  { value: "haldi", label: "Haldi", aliases: ["halad", "pithi", "turmeric"] },
  { value: "anniversary", label: "Anniversary", aliases: [] },
  { value: "others", label: "Others", aliases: [] },
];

export type EventTypeOption = { value: string; label: string; aliases?: string[] };

export type WebsitePlacePayload = {
  placeId?: unknown;
  address?: unknown;
  lat?: unknown;
  lng?: unknown;
  area?: unknown;
  city?: unknown;
};

/** Payload shape of buildCrmPayload() in the website repo. */
export type WebsiteLeadPayload = {
  externalId?: unknown;
  contact?: { name?: unknown; phone?: unknown; email?: unknown };
  event?: {
    type?: unknown;
    date?: unknown;
    budget?: unknown;
    notes?: unknown;
    area?: unknown;
    location?: unknown;
    place?: WebsitePlacePayload;
  };
  metadata?: { pageUrl?: unknown; attribution?: unknown };
};

/** Campaign tags the website stores on the lead. Every field is a string or null. */
export type WebsiteAttribution = {
  landingPage: string | null;
  referrer: string | null;
  utmSource: string | null;
  utmMedium: string | null;
  utmCampaign: string | null;
  utmTerm: string | null;
  utmContent: string | null;
  gclid: string | null;
  fbclid: string | null;
};

export type ParsedPlace = {
  placeId: string;
  address: string | null;
  lat: number | null;
  lng: number | null;
  area: string | null;
  city: string | null;
};

export type ParsedWebsiteLead = {
  externalId: string;
  name: string;
  phone: string;
  phoneNormalized: string;
  email: string | null;
  eventType: string;
  /** IST midnight of the event day. */
  eventDate: Date;
  budget: string | null;
  message: string;
  area: string | null;
  place: ParsedPlace | null;
  pageUrl: string | null;
  attribution: WebsiteAttribution | null;
};

function str(value: unknown, max: number): string {
  if (typeof value !== "string") return "";
  // eslint-disable-next-line no-control-regex
  return value.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").trim().slice(0, max);
}

/** "2026-12-12" → IST midnight of that day, or null if not a real date. */
export function parseIstDate(raw: unknown): Date | null {
  const s = str(raw, 32);
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (!m) return null;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const utc = Date.UTC(y, mo - 1, d);
  const check = new Date(utc);
  if (check.getUTCFullYear() !== y || check.getUTCMonth() !== mo - 1 || check.getUTCDate() !== d) return null;
  return new Date(utc - IST_OFFSET_MS);
}

/** Indian mobile (10 digits) or an international number with its country code (11–15). */
function isLeadPhone(phoneNormalized: string): boolean {
  return phoneNormalized.length >= 10 && phoneNormalized.length <= 15;
}

/** Validates the website payload. Returns an error string or the parsed lead. */
export function parseWebsiteLead(body: WebsiteLeadPayload, now: Date = new Date()): ParsedWebsiteLead | string {
  const externalId = str(body.externalId, 64);
  if (!/^[A-Za-z0-9-]{8,64}$/.test(externalId)) return "externalId missing or invalid";

  const name = tidyPersonName(str(body.contact?.name, 120));
  if (!name) return "name required";

  const phone = str(body.contact?.phone, 20);
  const phoneNormalized = normalizePhone(phone);
  // The website validator requires a phone. Reject a number that is present but not usable.
  if (phoneNormalized && !isLeadPhone(phoneNormalized)) return "phone invalid";

  const emailRaw = str(body.contact?.email, 254).toLowerCase();
  const email = emailRaw && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(emailRaw) ? emailRaw : null;

  const eventType = str(body.event?.type, 80);
  if (!eventType) return "event type required";

  const eventDate = parseIstDate(body.event?.date);
  if (!eventDate) return "event date required (YYYY-MM-DD)";
  const todayStart = istDayStart(now);
  if (eventDate.getTime() < todayStart.getTime()) return "event date is in the past";
  const maxDate = new Date(todayStart.getTime());
  maxDate.setUTCFullYear(maxDate.getUTCFullYear() + 5);
  if (eventDate.getTime() > maxDate.getTime()) return "event date is too far in the future";

  const location = str(body.event?.location, 200) || str(body.event?.area, 200);
  if (!location) return "location required";

  return {
    externalId,
    name,
    phone,
    phoneNormalized,
    email,
    eventType,
    eventDate,
    budget: str(body.event?.budget, 64) || null,
    message: str(body.event?.notes, 4000),
    area: location,
    place: parsePlace(body.event?.place),
    pageUrl: safePageUrl(body.metadata?.pageUrl),
    attribution: parseAttribution(body.metadata?.attribution),
  };
}

function attrField(raw: unknown): string | null {
  const value = str(raw, 500);
  return value || null;
}

/** Null when the website sent no attribution object. Non-strings become null. */
export function parseAttribution(raw: unknown): WebsiteAttribution | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const a = raw as Record<string, unknown>;
  return {
    landingPage: attrField(a.landingPage),
    referrer: attrField(a.referrer),
    utmSource: attrField(a.utmSource),
    utmMedium: attrField(a.utmMedium),
    utmCampaign: attrField(a.utmCampaign),
    utmTerm: attrField(a.utmTerm),
    utmContent: attrField(a.utmContent),
    gclid: attrField(a.gclid),
    fbclid: attrField(a.fbclid),
  };
}

function norm(value: string | null): string {
  return (value ?? "").trim().toLowerCase();
}

/** True for a Google click id, or a paid utm_medium. fbclid is not proof of an ad. */
export function isPaidClick(a: WebsiteAttribution | null): boolean {
  if (!a) return false;
  if (a.gclid) return true;
  return PAID_MEDIUMS.has(norm(a.utmMedium));
}

function referrerHost(referrer: string | null): string {
  const raw = norm(referrer);
  if (!raw) return "";
  try {
    const url = raw.includes("://") ? new URL(raw) : new URL(`https://${raw}`);
    return url.hostname;
  } catch {
    return raw;
  }
}

/**
 * Lead source stored on the enquiry. Known utm_source first, then the referrer
 * host, then fbclid as a last guess (`instagram`), then google_website.
 * Must be one of the app's source values when that value exists in
 * dropdowns/sources/items; otherwise the writer falls back to google_website.
 */
export function deriveSourceValue(a: WebsiteAttribution | null): string {
  if (!a) return SOURCE_VALUE;
  const source = norm(a.utmSource);
  if (source === "facebook" || source === "fb") return "facebook";
  if (source === "instagram" || source === "ig" || source === "meta") return "instagram";
  const host = referrerHost(a.referrer);
  if (host.includes("instagram.")) return "instagram";
  if (host.includes("facebook.")) return "facebook";
  if (a.fbclid) return "instagram";
  return SOURCE_VALUE;
}

/** One line for the enquiry screen. Empty when there is nothing to say. */
export function describeAttribution(a: WebsiteAttribution | null): string {
  if (!a) return "";
  const parts: string[] = [];
  if (isPaidClick(a)) parts.push("Paid click");
  const source = a.utmSource?.trim() ?? "";
  const medium = a.utmMedium?.trim() ?? "";
  if (source || medium) parts.push([source, medium].filter(Boolean).join(" / "));
  if (a.utmCampaign?.trim()) parts.push(a.utmCampaign.trim());
  if (a.utmContent?.trim()) parts.push(a.utmContent.trim());
  if (parts.length === 0) {
    const host = referrerHost(a.referrer);
    if (host) parts.push(`From ${host}`);
  }
  return parts.join(" · ");
}

/** Keep a derived source only when the dropdown has that value. */
export function resolveSourceValue(derived: string, knownValues: readonly string[]): string {
  return knownValues.includes(derived) ? derived : SOURCE_VALUE;
}

function safePageUrl(raw: unknown): string | null {
  const s = str(raw, 500);
  if (!s) return null;
  try {
    const parsed = new URL(s);
    return parsed.protocol === "http:" || parsed.protocol === "https:" ? s : null;
  } catch {
    return null;
  }
}

function finiteOrNull(raw: unknown): number | null {
  return typeof raw === "number" && Number.isFinite(raw) ? raw : null;
}

function parsePlace(raw: WebsitePlacePayload | undefined): ParsedPlace | null {
  if (!raw || typeof raw !== "object") return null;
  const placeId = str(raw.placeId, 512);
  if (!placeId) return null;
  const lat = finiteOrNull(raw.lat);
  const lng = finiteOrNull(raw.lng);
  return {
    placeId,
    address: str(raw.address, 300) || null,
    lat: lat !== null && lng !== null ? lat : null,
    lng: lat !== null && lng !== null ? lng : null,
    area: str(raw.area, 120) || null,
    city: str(raw.city, 80) || null,
  };
}

/**
 * "priya sharma" → "Priya Sharma"; words that already have a capital are kept
 * as typed. Same rule as tidyPersonName in lib/core/utils/name_case.dart.
 */
export function tidyPersonName(raw: string): string {
  return raw
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .map((w) => (w === w.toLowerCase() ? w.charAt(0).toUpperCase() + w.slice(1) : w))
    .join(" ");
}

function slug(value: string): string {
  return value.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_+|_+$/g, "");
}

/** Lowercased, trimmed aliases. Non-strings and blanks are dropped. */
export function readEventTypeAliases(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of raw) {
    if (typeof item !== "string") continue;
    const alias = item.trim().toLowerCase();
    if (!alias || seen.has(alias)) continue;
    seen.add(alias);
    out.push(alias);
  }
  return out;
}

function optionAliases(option: EventTypeOption): string[] {
  return option.aliases ?? [];
}

/** Matches the website's event type (a value, a label, or an alias) to an app event type. */
export function matchEventType(raw: string, options: readonly EventTypeOption[]): EventTypeOption | null {
  const key = slug(raw);
  if (!key) return null;
  return (
    options.find((o) => o.value === raw) ??
    options.find((o) => slug(o.value) === key || slug(o.label) === key) ??
    options.find((o) => optionAliases(o).some((alias) => slug(alias) === key)) ??
    null
  );
}

/** Active event types from dropdowns/event_types/items, in admin order; defaults if none. */
export async function loadEventTypes(db: FirebaseFirestore.Firestore): Promise<EventTypeOption[]> {
  const group = db.collection("dropdowns").doc("event_types");
  const [snap, groupSnap] = await Promise.all([group.collection("items").get(), group.get()]);
  const all = snap.docs.map((d) => {
    const data = d.data();
    const value = typeof data.value === "string" && data.value.trim() ? data.value.trim() : d.id;
    const label = typeof data.label === "string" && data.label.trim() ? data.label.trim() : value;
    return {
      value,
      label,
      aliases: readEventTypeAliases(data.aliases),
      active: data.active !== false,
      order: Number(data.order) || 0,
    };
  });
  const items = all
    .filter((d) => d.active)
    .sort((a, b) => a.order - b.order)
    .map(({ value, label, aliases }) => ({ value, label, aliases }));
  // Until an admin opens Dropdown Manager (which saves the built-ins once and sets
  // `defaultsSeeded`), the built-ins aren't stored: show them alongside saved items.
  if (groupSnap.get("defaultsSeeded") !== true) {
    const saved = new Set(all.map((d) => d.value));
    return [...DEFAULT_EVENT_TYPES.filter((t) => !saved.has(t.value)), ...items];
  }
  return items.length > 0 ? items : DEFAULT_EVENT_TYPES;
}

async function sourceValues(db: FirebaseFirestore.Firestore): Promise<string[]> {
  const snap = await db.collection("dropdowns").doc("sources").collection("items").get();
  return snap.docs
    .map((d) => {
      const value = d.get("value");
      return typeof value === "string" && value.trim() ? value.trim() : d.id;
    })
    .filter(Boolean);
}

async function sourceLabel(db: FirebaseFirestore.Firestore, value: string): Promise<string> {
  const snap = await db
    .collection("dropdowns").doc("sources").collection("items")
    .where("value", "==", value).limit(1).get();
  const label = snap.docs[0]?.get("label");
  if (typeof label === "string" && label) return label;
  return SOURCE_LABEL_FALLBACKS[value] ?? SOURCE_LABEL_FALLBACK;
}

async function activeAdminIds(db: FirebaseFirestore.Firestore): Promise<string[]> {
  const snap = await db.collection("users").where("role", "==", "admin").get();
  return snap.docs
    .filter((d) => (d.get("isActive") ?? d.get("active") ?? true) !== false)
    .map((d) => d.id);
}

function isActiveUser(data: FirebaseFirestore.DocumentData | undefined): boolean {
  return (data?.isActive ?? data?.active ?? true) !== false;
}

/**
 * Website leads go to the user chosen in Settings → Admin → Notifications
 * (`app_config/notifications.websiteAssigneeUid`). When it is unset, or that user
 * is missing or inactive, the enquiry stays unassigned; admins are still notified.
 */
export async function defaultAssigneeId(db: FirebaseFirestore.Firestore): Promise<string | null> {
  const config = await db.collection("app_config").doc("notifications").get();
  const uid = config.get("websiteAssigneeUid");
  if (typeof uid !== "string" || !uid.trim() || uid.includes("/")) return null;
  const user = await db.collection("users").doc(uid.trim()).get();
  return user.exists && isActiveUser(user.data()) ? user.id : null;
}

function toCreatedAtMs(raw: unknown): number {
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate().getTime();
  }
  if (raw instanceof Date) return raw.getTime();
  return 0;
}

/**
 * Repeat customers: prefer the most recent earlier enquiry's active assignee.
 * Falls back to [defaultAssigneeId] when none is active / present.
 */
export async function resolveWebsiteAssigneeId(
  db: FirebaseFirestore.Firestore,
  previousDocs: FirebaseFirestore.QueryDocumentSnapshot[],
  selfId: string,
): Promise<string | null> {
  const earlier = previousDocs
    .filter((d) => d.id !== selfId)
    .sort((a, b) => toCreatedAtMs(b.get("createdAt")) - toCreatedAtMs(a.get("createdAt")));
  for (const doc of earlier) {
    const uid = doc.get("assignedTo");
    if (typeof uid !== "string" || !uid.trim() || uid.includes("/")) continue;
    const user = await db.collection("users").doc(uid.trim()).get();
    if (user.exists && isActiveUser(user.data())) return user.id;
  }
  return defaultAssigneeId(db);
}

export function secretMatches(given: string | undefined, expected: string): boolean {
  if (!given || !expected) return false;
  const a = Buffer.from(given);
  const b = Buffer.from(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

function truncate(value: string, max: number): string {
  return value.length <= max ? value : `${value.slice(0, max - 1)}…`;
}

/** Fields the app's search uses — same as FirestoreService._searchIndexFields. */
export function searchIndexFields(lead: ParsedWebsiteLead, eventTypeLabel: string): Record<string, unknown> {
  return {
    customerNameLower: lead.name.toLowerCase(),
    phoneNormalized: lead.phoneNormalized,
    ...(lead.email ? { customerEmail: lead.email } : {}),
    textIndex: [lead.name, lead.phone, lead.email ?? "", lead.message, eventTypeLabel].join(" ").toLowerCase(),
  };
}

/** Initial `enquiries/{id}/financial/summary` for a website lead (no amounts yet). */
export const INITIAL_FINANCIALS = {
  paymentStatus: "pending",
  paymentStatusValue: "pending",
  totalCost: null,
  advancePaid: null,
} as const;

/** Enquiry document in the same shape FirestoreService.createEnquiry writes (no money). */
export function buildEnquiryDoc(
  lead: ParsedWebsiteLead,
  eventType: EventTypeOption,
  unmatchedType: string | null,
  sourceValue: string,
  sourceLabelText: string,
  assignedTo: string | null = null,
): Record<string, unknown> {
  const attributionLabel = describeAttribution(lead.attribution);
  const notes = [
    lead.message,
    unmatchedType ? `Event type on website: ${unmatchedType}` : "",
  ].filter(Boolean).join("\n\n");
  return {
    customerName: lead.name,
    customerPhone: lead.phone,
    eventType: eventType.value,
    eventTypeValue: eventType.value,
    eventTypeLabel: eventType.label,
    eventDate: Timestamp.fromDate(lead.eventDate),
    eventLocation: lead.area ?? "",
    guestCount: 0,
    ...(lead.place?.placeId
      ? {
          locationPlaceId: lead.place.placeId,
          ...(lead.place.address ? { locationAddress: lead.place.address } : {}),
          ...(lead.place.lat !== null ? { locationLat: lead.place.lat } : {}),
          ...(lead.place.lng !== null ? { locationLng: lead.place.lng } : {}),
          ...(lead.place.area ? { locationArea: lead.place.area } : {}),
          ...(lead.place.city ? { locationCity: lead.place.city } : {}),
        }
      : lead.area
        ? { locationArea: lead.area }
        : {}),
    ...(lead.budget ? { budgetRange: lead.budget } : {}),
    ...(notes ? { notes, description: notes } : {}),
    statusValue: "new",
    statusLabel: "New",
    assignedTo,
    createdBy: CREATED_BY,
    priority: "medium",
    priorityValue: "medium",
    priorityLabel: "Medium",
    source: sourceValue,
    sourceValue,
    sourceLabel: sourceLabelText,
    websiteLeadId: lead.externalId,
    ...(lead.pageUrl ? { sourcePageUrl: lead.pageUrl } : {}),
    ...(lead.attribution ? { attribution: { ...lead.attribution, isPaid: isPaidClick(lead.attribution) } } : {}),
    ...(attributionLabel ? { attributionLabel } : {}),
    ...searchIndexFields(lead, eventType.label),
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  };
}

export type WebsiteLeadResult = { status: number; json: Record<string, unknown> };

/**
 * Rate-limit key for one lead: phone when present, else email, else externalId.
 * The website server is the only caller, so per-IP would be a global throttle.
 */
export function websiteLeadIdentityKey(lead: Pick<ParsedWebsiteLead, "phoneNormalized" | "email" | "externalId">): string {
  if (lead.phoneNormalized) return `phone:${lead.phoneNormalized}`;
  if (lead.email) return `email:${lead.email}`;
  return `external:${lead.externalId}`;
}

/**
 * Per-identity (5/10 min) then global safety cap (200/10 min). Returns false when
 * either window is full (nothing is counted for the other if the first refuses).
 */
export async function consumeWebsiteLeadRateLimits(
  db: FirebaseFirestore.Firestore,
  lead: Pick<ParsedWebsiteLead, "phoneNormalized" | "email" | "externalId">,
  now: Date = new Date(),
): Promise<boolean> {
  if (!(await consumeRateLimit(db, websiteLeadIdentityKey(lead), "websiteLead", RATE_LIMITS.websiteLead, now))) {
    return false;
  }
  if (!(await consumeRateLimit(db, "global", "websiteLeadGlobal", RATE_LIMITS.websiteLeadGlobal, now))) {
    return false;
  }
  return true;
}

/**
 * Creates the enquiry for one website submission (secret already verified).
 *
 * Repeat enquiries vs duplicate deliveries:
 * - The doc id is `web_{externalId}` and is written with `create()`, so a retried
 *   delivery of the SAME submission returns 200 `{duplicate: true}` and writes nothing.
 * - A NEW externalId always creates a NEW enquiry, even when the phone already exists
 *   (a birthday now and a wedding later are separate enquiries). The phone match only
 *   changes the notification title; nothing is merged or marked as a duplicate. Staff
 *   see the customer's other enquiries via `lookupCustomer`; genuine duplicates are
 *   closed manually with "Mark as duplicate of…" (EnquiryMergeService).
 */
export async function handleWebsiteLead(
  db: FirebaseFirestore.Firestore,
  body: WebsiteLeadPayload,
  now: Date = new Date(),
  options: { enforceRateLimit?: boolean } = {},
): Promise<WebsiteLeadResult> {
  const parsed = parseWebsiteLead(body ?? {}, now);
  if (typeof parsed === "string") {
    logger.warn("websiteLead: rejected", { reason: parsed });
    return { status: 400, json: { ok: false, error: parsed } };
  }

  if (options.enforceRateLimit) {
    if (!(await consumeWebsiteLeadRateLimits(db, parsed, now))) {
      logger.warn("websiteLead: rate limited", {
        identityBucket: websiteLeadIdentityKey(parsed),
      });
      return { status: 429, json: { ok: false, error: "too many requests" } };
    }
  }

  // Doc id from the website's lead id: a retried webhook can't create a second enquiry.
  const ref = db.collection("enquiries").doc(`web_${parsed.externalId}`);
  const derivedSource = deriveSourceValue(parsed.attribution);
  const [eventTypes, knownSources, adminIds, previous] = await Promise.all([
    loadEventTypes(db),
    sourceValues(db),
    activeAdminIds(db),
    isLeadPhone(parsed.phoneNormalized)
      ? db.collection("enquiries").where("phoneNormalized", "==", parsed.phoneNormalized).limit(5).get()
      : Promise.resolve(null),
  ]);
  const sourceValue = resolveSourceValue(derivedSource, knownSources);
  const sourceLabelText = await sourceLabel(db, sourceValue);
  const matched = matchEventType(parsed.eventType, eventTypes);
  const eventType = matched ?? eventTypes.find((t) => t.value === OTHER_EVENT_TYPE.value) ?? OTHER_EVENT_TYPE;
  // The lead's own doc (an earlier delivery of this submission) is not a "previous" enquiry.
  const repeat = !!previous && previous.docs.some((d) => d.id !== ref.id);
  const assignedTo = repeat && previous
    ? await resolveWebsiteAssigneeId(db, previous.docs, ref.id)
    : await defaultAssigneeId(db);

  const batch = db.batch();
  batch.create(
    ref,
    buildEnquiryDoc(parsed, eventType, matched ? null : parsed.eventType, sourceValue, sourceLabelText, assignedTo),
  );
  // Money lives in the admin-only summary (lib/core/services/enquiry_financials.dart).
  batch.create(ref.collection("financial").doc("summary"), {
    ...INITIAL_FINANCIALS,
    updatedAt: FieldValue.serverTimestamp(),
  });

  const title = repeat ? "New website enquiry · repeat customer" : "New website enquiry";
  const notificationBody = truncate(
    [parsed.name, eventType.label, istShortDate(parsed.eventDate), parsed.area].filter(Boolean).join(" · "),
    500,
  );
  const notifyUids = Array.from(new Set([...adminIds, assignedTo].filter((id): id is string => !!id)));
  for (const uid of notifyUids) {
    batch.set(db.collection("users").doc(uid).collection("notifications").doc(), {
      title,
      body: notificationBody,
      type: "new_enquiry",
      enquiryId: ref.id,
      data: {
        type: "new_enquiry",
        enquiryId: ref.id,
        customerName: parsed.name,
        eventType: eventType.label,
        createdBy: CREATED_BY,
      },
      read: false,
      createdAt: FieldValue.serverTimestamp(),
      expireAt: notificationExpireAt(now),
    });
  }

  try {
    await batch.commit();
  } catch (error: any) {
    // gRPC 6 = ALREADY_EXISTS: the same lead was delivered before.
    if (error?.code === 6) {
      return { status: 200, json: { ok: true, enquiryId: ref.id, duplicate: true } };
    }
    logger.error("websiteLead: write failed", { error: error?.message });
    return { status: 500, json: { ok: false, error: "write failed" } };
  }

  logger.info("websiteLead: created", { enquiryId: ref.id, repeat, notified: notifyUids.length });
  return { status: 201, json: { ok: true, enquiryId: ref.id } };
}

export const websiteLead = onRequest(
  { secrets: [WEBSITE_LEAD_SECRET], invoker: "public", cors: false, maxInstances: 3 },
  async (req, res) => {
    if (req.method !== "POST") {
      res.status(405).json({ ok: false, error: "method not allowed" });
      return;
    }
    if (!secretMatches(req.get("x-lead-secret"), WEBSITE_LEAD_SECRET.value())) {
      res.status(401).json({ ok: false, error: "unauthorized" });
      return;
    }
    const result = await handleWebsiteLead(
      getFirestore(),
      (req.body ?? {}) as WebsiteLeadPayload,
      new Date(),
      { enforceRateLimit: true },
    );
    res.status(result.status).json(result.json);
  },
);

/** Event types for the website form (server-to-server; same secret). */
export const websiteFormOptions = onRequest(
  { secrets: [WEBSITE_LEAD_SECRET], invoker: "public", cors: false, maxInstances: 2 },
  async (req, res) => {
    if (req.method !== "GET") {
      res.status(405).json({ ok: false, error: "method not allowed" });
      return;
    }
    if (!secretMatches(req.get("x-lead-secret"), WEBSITE_LEAD_SECRET.value())) {
      res.status(401).json({ ok: false, error: "unauthorized" });
      return;
    }
    const eventTypes = await loadEventTypes(getFirestore());
    res.set("Cache-Control", "private, max-age=300");
    res.status(200).json({ ok: true, eventTypes });
  },
);
