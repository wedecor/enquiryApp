import { logger } from "firebase-functions/v2";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { FieldValue, getFirestore, Timestamp } from "firebase-admin/firestore";
import { isActiveUserData } from "./auth";
import { isCallbackOpen } from "./followUpsLogic";
import { IST_OFFSET_MS, IST_TIME_ZONE, istDayStart } from "./istTime";
import { notificationExpireAt } from "./notificationTtl";
import { canonicalStatus, rawStatusValuesFor } from "./statusVocabulary";
import { WEBSITE_LEAD_CREATED_BY } from "./websiteLeads";

const QUERY_LIMIT = 500;
const TWO_H_MS = 2 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;
const THREE_DAYS_MS = 3 * DAY_MS;
/** Stage 2 requires alert 1 to have been stamped at least this long ago. */
const ALERT1_MIN_AGE_MS = 12 * 60 * 60 * 1000;

function str(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return Number.isNaN(raw.getTime()) ? null : raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

/** IST hour (0–23) and minute for [now]. */
export function istHourMinute(now: Date): { hour: number; minute: number } {
  const ist = new Date(now.getTime() + IST_OFFSET_MS);
  return { hour: ist.getUTCHours(), minute: ist.getUTCMinutes() };
}

/** True inside the 09:00–21:00 IST alert window (inclusive of 21:00 :00). */
export function isUncontactedAlertWindow(now: Date): boolean {
  const { hour, minute } = istHourMinute(now);
  if (hour > 9 && hour < 21) return true;
  if (hour === 9) return true;
  if (hour === 21) return minute === 0;
  return false;
}

/** True on the 10:00 IST half-hour slot (second-alert run). */
export function isTenAmIstSlot(now: Date): boolean {
  const { hour, minute } = istHourMinute(now);
  return hour === 10 && minute < 30;
}

/**
 * Night-created leads (21:00–09:00 IST) start their 2h clock at the next 09:00 IST.
 * Daytime creations use [createdAt] as-is.
 */
export function uncontactedClockStart(createdAt: Date): Date {
  const ist = new Date(createdAt.getTime() + IST_OFFSET_MS);
  const hour = ist.getUTCHours();
  if (hour >= 21 || hour < 9) {
    let day = istDayStart(createdAt);
    if (hour >= 21) day = new Date(day.getTime() + DAY_MS);
    return new Date(day.getTime() + 9 * 60 * 60 * 1000);
  }
  return createdAt;
}

function isWebsiteLead(data: Record<string, unknown>): boolean {
  return str(data.createdBy) === WEBSITE_LEAD_CREATED_BY;
}

/**
 * Website leads: every active admin + the assignee. App leads: first the assignee alone,
 * the next morning also the person who entered it (who is told first when nobody active
 * is assigned).
 */
export function uncontactedRecipients(
  data: Record<string, unknown>,
  stage: UncontactedAlertStage,
  activeIds: ReadonlySet<string>,
  adminIds: readonly string[],
): string[] {
  const assignee = str(data.assignedTo);
  const activeAssignee = assignee && activeIds.has(assignee) ? assignee : null;
  const out = new Set<string>(isWebsiteLead(data) ? adminIds : []);
  if (activeAssignee) out.add(activeAssignee);
  if (!isWebsiteLead(data) && (stage === 2 || !activeAssignee)) {
    const creator = str(data.createdBy);
    if (creator && activeIds.has(creator)) out.add(creator);
  }
  return [...out];
}

export type UncontactedAlertStage = 1 | 2;

/**
 * Which uncontacted alert (if any) is owed now. Pure — no I/O.
 * Stage 1: effective age ∈ [2h, 24h), once.
 * Stage 2: only at 10:00 IST, created previous calendar day or earlier, ≤ 3 days
 * old, once — and only if `uncontactedAlert1At` is set and ≥ 12h old (avoids a
 * 09:00 alert-1 + 10:00 alert-2 double for evening leads).
 */
export function planUncontactedAlert(
  data: Record<string, unknown>,
  now: Date,
  opts: { tenAmSlot?: boolean } = {},
): UncontactedAlertStage | null {
  if (data.mergedInto) return null;
  if (canonicalStatus(data.statusValue) !== "new") return null;
  if (data.firstContactAt != null || data.lastContactAt != null) return null;
  // Website leads, and leads entered in the app for someone else to call (or for nobody
  // yet). A lead its own creator keeps is not chased, nor one with a callback planned.
  if (!isWebsiteLead(data)) {
    const creator = str(data.createdBy);
    if (!creator || str(data.assignedTo) === creator) return null;
    if (isCallbackOpen(data)) return null;
  }

  const createdAt = toDate(data.createdAt);
  if (!createdAt) return null;

  const clockStart = uncontactedClockStart(createdAt);
  const ageMs = now.getTime() - clockStart.getTime();
  if (ageMs < TWO_H_MS) return null;

  const tenAm = opts.tenAmSlot === true;
  if (tenAm && !data.uncontactedAlert2At) {
    const alert1At = toDate(data.uncontactedAlert1At);
    const alert1OldEnough =
      alert1At != null && now.getTime() - alert1At.getTime() >= ALERT1_MIN_AGE_MS;
    const createdDay = istDayStart(createdAt).getTime();
    const today = istDayStart(now).getTime();
    const absoluteAge = now.getTime() - createdAt.getTime();
    if (alert1OldEnough && createdDay < today && absoluteAge <= THREE_DAYS_MS) {
      return 2;
    }
  }

  if (!data.uncontactedAlert1At && ageMs < DAY_MS) {
    return 1;
  }
  return null;
}

function eventTypeLabelOf(data: Record<string, unknown>): string {
  const label = str(data.eventTypeLabel);
  if (label) return label;
  const value = str(data.eventTypeValue) ?? str(data.eventType);
  return value ? value.replace(/_/g, " ").replace(/\b\w/g, (c) => c.toUpperCase()) : "Event";
}

function truncate(value: string, max: number): string {
  return value.length <= max ? value : `${value.slice(0, max - 1)}…`;
}

/** True when the enquiry has a phone we can dial or WhatsApp (≥7 digits). */
export function hasUsableContactPhone(data: Record<string, unknown>): boolean {
  const norm = str(data.phoneNormalized) ?? "";
  if (norm.length >= 7) return true;
  const raw = `${str(data.customerPhone) ?? ""}${str(data.whatsappNumber) ?? ""}`;
  return raw.replace(/\D/g, "").length >= 7;
}

export function uncontactedNotificationContent(
  enquiryId: string,
  data: Record<string, unknown>,
): { title: string; body: string; type: string; data: Record<string, string> } {
  const customer = str(data.customerName) ?? "Customer";
  let body = "No number — reply to their WhatsApp/website message";
  if (hasUsableContactPhone(data)) {
    const typeLabel = eventTypeLabelOf(data);
    const eventDate = toDate(data.eventDate);
    const dateLabel = eventDate
      ? new Intl.DateTimeFormat("en-IN", {
          timeZone: "Asia/Kolkata",
          day: "numeric",
          month: "short",
          year: "numeric",
        }).format(eventDate)
      : "";
    body = truncate([typeLabel, dateLabel].filter(Boolean).join(", ") || "New enquiry waiting", 500);
  }
  return {
    title: `No one has contacted ${customer} yet`,
    body,
    type: "lead_uncontacted",
    data: { type: "lead_uncontacted", enquiryId },
  };
}

export type UncontactedRunStats = {
  candidates: number;
  alert1: number;
  alert2: number;
  skipped: number;
};

/** Core of the every-30-min job. Exported for tests. */
export async function runUncontactedLeadAlerts(
  db: FirebaseFirestore.Firestore,
  now: Date = new Date(),
): Promise<UncontactedRunStats> {
  const stats: UncontactedRunStats = { candidates: 0, alert1: 0, alert2: 0, skipped: 0 };
  if (!isUncontactedAlertWindow(now)) return stats;

  const tenAmSlot = isTenAmIstSlot(now);
  const usersSnap = await db.collection("users").get();
  const activeIds = new Set(usersSnap.docs.filter((d) => isActiveUserData(d.data())).map((d) => d.id));
  const adminIds = usersSnap.docs
    .filter((d) => d.get("role") === "admin" && activeIds.has(d.id))
    .map((d) => d.id);

  const oldest = new Date(now.getTime() - THREE_DAYS_MS);
  const rawValues = rawStatusValuesFor("new");

  const matches: { id: string; data: Record<string, unknown>; stage: UncontactedAlertStage }[] = [];
  let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
  while (true) {
    let query = db
      .collection("enquiries")
      .where("statusValue", "in", rawValues)
      .where("createdAt", ">=", Timestamp.fromDate(oldest))
      .orderBy("createdAt", "asc")
      .limit(QUERY_LIMIT);
    if (last) query = query.startAfter(last);
    const page = await query.get();
    stats.candidates += page.size;
    for (const doc of page.docs) {
      const data = doc.data() as Record<string, unknown>;
      const stage = planUncontactedAlert(data, now, { tenAmSlot });
      if (stage) matches.push({ id: doc.id, data, stage });
    }
    if (page.size < QUERY_LIMIT) break;
    last = page.docs[page.docs.length - 1];
  }

  for (const m of matches) {
    const stampField = m.stage === 1 ? "uncontactedAlert1At" : "uncontactedAlert2At";
    const content = uncontactedNotificationContent(m.id, m.data);
    const recipients = uncontactedRecipients(m.data, m.stage, activeIds, adminIds);

    try {
      await db.collection("enquiries").doc(m.id).update({
        [stampField]: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    } catch (error: any) {
      logger.warn("uncontactedLeads: stamp failed", { enquiryId: m.id, error: error?.message });
      stats.skipped += 1;
      continue;
    }

    let anySent = false;
    for (const uid of recipients) {
      const notifId = `uc${m.stage}_${m.id}`.slice(0, 1400);
      try {
        await db.collection("users").doc(uid).collection("notifications").doc(notifId).create({
          title: content.title,
          body: content.body,
          type: content.type,
          enquiryId: m.id,
          data: content.data,
          read: false,
          createdBy: "system:uncontacted",
          createdAt: FieldValue.serverTimestamp(),
          expireAt: notificationExpireAt(now),
        });
        anySent = true;
      } catch (error: any) {
        if (error?.code !== 6) {
          logger.warn("uncontactedLeads: notify failed", {
            uid,
            enquiryId: m.id,
            error: error?.message,
          });
        }
      }
    }
    if (anySent) {
      if (m.stage === 1) stats.alert1 += 1;
      else stats.alert2 += 1;
    } else {
      stats.skipped += 1;
    }
  }

  return stats;
}

/** Every 30 minutes; no-ops outside 09:00–21:00 IST. */
export const uncontactedLeadAlerts = onSchedule(
  {
    schedule: "*/30 * * * *",
    timeZone: IST_TIME_ZONE,
    retryCount: 1,
    timeoutSeconds: 240,
  },
  async () => {
    const stats = await runUncontactedLeadAlerts(getFirestore());
    logger.info("uncontactedLeadAlerts run", stats);
  },
);
