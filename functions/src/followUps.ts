import { logger } from "firebase-functions/v2";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { getFirestore, FieldValue, Timestamp } from "firebase-admin/firestore";
import { notificationExpireAt } from "./notificationTtl";
import { isActiveUserData } from "./auth";
import {
  DEFAULT_FOLLOW_UP_CONFIG,
  FOLLOW_UP_WINDOW_DAYS,
  FollowUpConfig,
  FollowUpUpdate,
  SYSTEM_FOLLOW_UPS,
  PRE_EVENT_CONFIRM_MAX_DAYS,
  PRE_EVENT_CONFIRM_MIN_DAYS,
  daysUntilFollowUpEvent,
  earliestUpcomingFunctionDate,
  followUpNotificationContent,
  followUpNotificationId,
  isFollowUpEligible,
  isFollowUpPushDue,
  isOpenCallbackReached,
  isPreEventConfirmDue,
  isPreEventConfirmNotified,
  nextAutoDueAt,
  nextIstSlot,
  parseFollowUpConfig,
  planFollowUpOnWrite,
  preEventConfirmNotificationContent,
  preEventConfirmNotificationId,
  reminderRecipients,
  scheduleUpdate,
} from "./followUpsLogic";
import { IST_TIME_ZONE, istDayStart } from "./istTime";
import { rawStatusValuesFor } from "./statusVocabulary";

/**
 * Follow-ups (Dec 2026).
 * - Old scheduled due/overdue pipeline: opt-in via server-only
 *   `app_config/notifications.scheduledFollowUpsEnabled === true` (default OFF).
 *   When off, onEnquiryWrittenFollowUp schedules nothing and backfill is skipped.
 * - Settings toggle `followUpsEnabled` (absent = on) gates the daily job only.
 * - Daily job `followUpReminders` at 10:00 IST: New / In Talks enquiries due a
 *   follow-up (within 10 days daily, farther out weekly) plus Approved
 *   pre-event confirm (today+2). Past-event rows are listed in the app but
 *   not pushed here.
 */

const CONFIG_TTL_MS = 5 * 60 * 1000;
const QUERY_LIMIT = 500;
const BACKFILL_PAGE = 300;
const STATE_DOC = "followups_state";
const MAX_INDIVIDUAL = 5;

let cachedConfig: { value: FollowUpConfig; at: number } | null = null;

export async function loadFollowUpConfig(db: FirebaseFirestore.Firestore, fresh = false): Promise<FollowUpConfig> {
  if (!fresh && cachedConfig && Date.now() - cachedConfig.at < CONFIG_TTL_MS) return cachedConfig.value;
  try {
    const snap = await db.collection("app_config").doc("notifications").get();
    const value = parseFollowUpConfig(snap.data());
    cachedConfig = { value, at: Date.now() };
    return value;
  } catch (error: any) {
    logger.warn("followUps: config read failed, using defaults", { error: error?.message });
    return DEFAULT_FOLLOW_UP_CONFIG;
  }
}

function historyDoc(entry: { oldValue: string; newValue: string }) {
  return {
    field_changed: "followUp",
    old_value: entry.oldValue,
    new_value: entry.newValue,
    user_id: "system",
    user_email: SYSTEM_FOLLOW_UPS,
    timestamp: FieldValue.serverTimestamp(),
  };
}

function applyUpdate(
  tx: FirebaseFirestore.Transaction,
  ref: FirebaseFirestore.DocumentReference,
  update: FollowUpUpdate,
): void {
  tx.update(ref, { ...update.fields, updatedAt: FieldValue.serverTimestamp() });
  if (update.history) tx.set(ref.collection("history").doc(), historyDoc(update.history));
}

/** Trigger core, exported for tests. Returns what was written (null = nothing). */
export async function applyFollowUpOnWrite(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
  before: Record<string, unknown> | null,
  config: FollowUpConfig,
  now: Date = new Date(),
): Promise<FollowUpUpdate | null> {
  const ref = db.collection("enquiries").doc(enquiryId);
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return null;
    const update = planFollowUpOnWrite(before, snap.data() ?? {}, config, now);
    if (update) applyUpdate(tx, ref, update);
    return update;
  });
}

export const onEnquiryWrittenFollowUp = onDocumentWritten("enquiries/{id}", async (event) => {
  const after = event.data?.after?.data();
  if (!after) return;
  const before = event.data?.before?.data() ?? null;
  const db = getFirestore();
  const config = await loadFollowUpConfig(db);
  // Cheap pre-check on the event payload; most writes need nothing.
  if (!planFollowUpOnWrite(before, after, config, new Date())) return;
  try {
    const update = await applyFollowUpOnWrite(db, event.params.id, before, config);
    if (update?.history) {
      logger.info("followUps: updated", { enquiryId: event.params.id, change: update.history.newValue });
    }
  } catch (error: any) {
    logger.error("followUps: trigger failed", { enquiryId: event.params.id, error: error?.message });
    throw error;
  }
});

/**
 * One-time schedule for open enquiries written before follow-ups existed.
 * Only runs when the old scheduled pipeline is explicitly enabled.
 */
export async function backfillFollowUps(
  db: FirebaseFirestore.Firestore,
  config: FollowUpConfig,
  now: Date,
): Promise<number> {
  if (!config.enabled) return 0;
  const stateRef = db.collection("app_config").doc(STATE_DOC);
  const state = await stateRef.get();
  if (state.get("backfilledAt")) return 0;

  const floor = nextIstSlot(now, config.dueHourIst);
  const rawValues = config.eligibleStatuses.flatMap(rawStatusValuesFor);
  let scheduled = 0;
  let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
  while (true) {
    let query = db.collection("enquiries").where("statusValue", "in", rawValues).orderBy("__name__").limit(BACKFILL_PAGE);
    if (last) query = query.startAfter(last);
    const page = await query.get();
    for (const doc of page.docs) {
      if (typeof doc.get("followUpSeq") === "number" || doc.get("followUpDueAt")) continue;
      const done = await db.runTransaction(async (tx) => {
        const fresh = await tx.get(doc.ref);
        const data = fresh.data() ?? {};
        if (typeof data.followUpSeq === "number" || data.followUpDueAt || !isFollowUpEligible(data, config)) return false;
        applyUpdate(tx, doc.ref, scheduleUpdate(data, nextAutoDueAt(data, config, now, floor), "scheduled"));
        return true;
      });
      if (done) scheduled += 1;
    }
    if (page.size < BACKFILL_PAGE) break;
    last = page.docs[page.docs.length - 1];
  }
  await stateRef.set({ backfilledAt: FieldValue.serverTimestamp(), backfilledCount: scheduled }, { merge: true });
  return scheduled;
}

export type ReminderRunStats = {
  candidates: number;
  matched: number;
  sent: number;
  summarised: number;
  skipped: number;
  preEvent: number;
};

export type ReminderMatch = {
  id: string;
  data: Record<string, unknown>;
  /** Null = no event date decided yet. */
  eventDate: Date | null;
  daysUntil: number | null;
  preEvent: boolean;
};

function reminderGroup(match: ReminderMatch, now: Date): number {
  if (match.preEvent) return 0;
  if (isOpenCallbackReached(match.data, now)) return 1;
  if (match.daysUntil != null && match.daysUntil <= FOLLOW_UP_WINDOW_DAYS) return 2;
  return match.daysUntil != null ? 3 : 4;
}

export function compareReminderMatches(a: ReminderMatch, b: ReminderMatch, now: Date): number {
  const group = reminderGroup(a, now) - reminderGroup(b, now);
  if (group !== 0) return group;
  const byDays = (a.daysUntil ?? Infinity) - (b.daysUntil ?? Infinity);
  if (byDays !== 0 && !Number.isNaN(byDays)) return byDays;
  return (a.eventDate?.getTime() ?? 0) - (b.eventDate?.getTime() ?? 0);
}

/**
 * Daily 10:00 IST job: notify for New / In Talks enquiries that are due a
 * follow-up push, plus Approved pre-event confirm (today+2). Excludes
 * past-event rows. Idempotent via fu_* / pec_* notification ids.
 */
export async function runFollowUpReminders(
  db: FirebaseFirestore.Firestore,
  now: Date = new Date(),
  configOverride?: FollowUpConfig,
): Promise<ReminderRunStats> {
  const stats: ReminderRunStats = {
    candidates: 0,
    matched: 0,
    sent: 0,
    summarised: 0,
    skipped: 0,
    preEvent: 0,
  };
  const config = configOverride ?? (await loadFollowUpConfig(db));
  if (!config.dailyRemindersEnabled) return stats;

  const usersSnap = await db.collection("users").get();
  const activeIds = new Set(usersSnap.docs.filter((d) => isActiveUserData(d.data())).map((d) => d.id));
  const adminIds = usersSnap.docs
    .filter((d) => d.get("role") === "admin" && activeIds.has(d.id))
    .map((d) => d.id);

  const todayStart = istDayStart(now);
  const dayMs = 24 * 60 * 60 * 1000;
  const preEventDayStart = new Date(todayStart.getTime() + PRE_EVENT_CONFIRM_MIN_DAYS * dayMs);
  const preEventDayEnd = new Date(
    todayStart.getTime() + PRE_EVENT_CONFIRM_MAX_DAYS * dayMs + dayMs - 1,
  );
  const pipelineValues = [...rawStatusValuesFor("new"), ...rawStatusValuesFor("in_talks")];
  const approvedValues = rawStatusValuesFor("approved");

  const matches: ReminderMatch[] = [];

  const collectPipeline = async () => {
    let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    while (true) {
      let query = db
        .collection("enquiries")
        .where("statusValue", "in", pipelineValues)
        .where("eventDate", ">=", Timestamp.fromDate(todayStart))
        .orderBy("eventDate", "asc")
        .limit(QUERY_LIMIT);
      if (last) query = query.startAfter(last);
      const page = await query.get();
      stats.candidates += page.size;
      for (const doc of page.docs) {
        const data = doc.data() as Record<string, unknown>;
        if (isPreEventConfirmDue(data, now)) continue; // handled in approved pass
        if (!isFollowUpPushDue(data, now)) continue;
        const eventDate = earliestUpcomingFunctionDate(data, now);
        const daysUntil = daysUntilFollowUpEvent(data, now);
        if (!eventDate || daysUntil == null) continue;
        matches.push({ id: doc.id, data, eventDate, daysUntil, preEvent: false });
      }
      if (page.size < QUERY_LIMIT) break;
      last = page.docs[page.docs.length - 1];
    }
  };

  // "Date not decided yet": stored as eventDate null, which the range query above skips.
  const collectUndated = async () => {
    const snap = await db
      .collection("enquiries")
      .where("statusValue", "in", pipelineValues)
      .where("eventDate", "==", null)
      .limit(QUERY_LIMIT)
      .get();
    stats.candidates += snap.size;
    for (const doc of snap.docs) {
      const data = doc.data() as Record<string, unknown>;
      if (!isFollowUpPushDue(data, now)) continue;
      matches.push({ id: doc.id, data, eventDate: null, daysUntil: null, preEvent: false });
    }
  };

  const collectPreEvent = async () => {
    // eventDate is last function; widen so multi-day bookings whose first
    // function is today+2 are still found, then filter in isPreEventConfirmDue.
    const queryEnd = new Date(preEventDayEnd.getTime() + 31 * dayMs);
    let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    while (true) {
      let query = db
        .collection("enquiries")
        .where("statusValue", "in", approvedValues)
        .where("eventDate", ">=", Timestamp.fromDate(preEventDayStart))
        .where("eventDate", "<=", Timestamp.fromDate(queryEnd))
        .orderBy("eventDate", "asc")
        .limit(QUERY_LIMIT);
      if (last) query = query.startAfter(last);
      const page = await query.get();
      stats.candidates += page.size;
      for (const doc of page.docs) {
        const data = doc.data() as Record<string, unknown>;
        if (!isPreEventConfirmDue(data, now)) continue;
        const eventDate = earliestUpcomingFunctionDate(data, now);
        if (!eventDate || isPreEventConfirmNotified(data, eventDate)) continue;
        const daysUntil = daysUntilFollowUpEvent(data, now) ?? PRE_EVENT_CONFIRM_MAX_DAYS;
        matches.push({
          id: doc.id,
          data,
          eventDate,
          daysUntil,
          preEvent: true,
        });
      }
      if (page.size < QUERY_LIMIT) break;
      last = page.docs[page.docs.length - 1];
    }
  };

  await collectPipeline();
  await collectUndated();
  await collectPreEvent();
  matches.sort((a, b) => compareReminderMatches(a, b, now));
  stats.matched = matches.length;

  const byRecipient = new Map<string, ReminderMatch[]>();
  for (const m of matches) {
    for (const uid of reminderRecipients(m.data, activeIds, adminIds)) {
      const list = byRecipient.get(uid) ?? [];
      list.push(m);
      byRecipient.set(uid, list);
    }
  }

  const stampedPreEvent = new Set<string>();
  for (const [uid, list] of byRecipient) {
    const individual = list.slice(0, MAX_INDIVIDUAL);
    const overflow = list.length - individual.length;
    for (const m of individual) {
      const confirmDate = m.preEvent ? m.eventDate : null;
      const id = confirmDate
        ? preEventConfirmNotificationId(m.id, confirmDate)
        : followUpNotificationId(m.id, now);
      const content = confirmDate
        ? preEventConfirmNotificationContent(m.id, m.data, confirmDate)
        : followUpNotificationContent(m.id, m.data, m.daysUntil, m.eventDate);
      try {
        await db.collection("users").doc(uid).collection("notifications").doc(id).create({
          title: content.title,
          body: content.body,
          type: content.type,
          data: content.data,
          enquiryId: m.id,
          read: false,
          createdBy: SYSTEM_FOLLOW_UPS,
          createdAt: FieldValue.serverTimestamp(),
          expireAt: notificationExpireAt(now),
        });
        stats.sent += 1;
        if (m.preEvent && !stampedPreEvent.has(m.id)) {
          stampedPreEvent.add(m.id);
          stats.preEvent += 1;
          try {
            await db.collection("enquiries").doc(m.id).update({
              preEventConfirmNotifiedAt: FieldValue.serverTimestamp(),
              updatedAt: FieldValue.serverTimestamp(),
            });
          } catch (error: any) {
            logger.warn("followUps: pre-event stamp failed", {
              enquiryId: m.id,
              error: error?.message,
            });
          }
        }
      } catch (error: any) {
        if (error?.code === 6) {
          stats.skipped += 1; // already exists
        } else {
          logger.warn("followUps: daily notify failed", { uid, enquiryId: m.id, error: error?.message });
          stats.skipped += 1;
        }
      }
    }
    if (overflow > 0) {
      const sumId = `fusum_${followUpNotificationId("x", now).slice(3)}_${uid.slice(0, 8)}`;
      try {
        await db.collection("users").doc(uid).collection("notifications").doc(sumId).create({
          title: `${overflow} more enquiries need a follow-up`,
          body: `${overflow} more enquiries need a follow-up`,
          type: "follow_up_due",
          data: { type: "follow_up_due", count: String(overflow) },
          read: false,
          createdBy: SYSTEM_FOLLOW_UPS,
          createdAt: FieldValue.serverTimestamp(),
          expireAt: notificationExpireAt(now),
        });
        stats.summarised += 1;
      } catch (error: any) {
        if (error?.code !== 6) {
          logger.warn("followUps: daily summary failed", { uid, error: error?.message });
        }
      }
    }
  }

  return stats;
}

/** Daily at 10:00 Asia/Kolkata. */
export const followUpReminders = onSchedule(
  { schedule: "0 10 * * *", timeZone: IST_TIME_ZONE, retryCount: 1, timeoutSeconds: 300 },
  async () => {
    const stats = await runFollowUpReminders(getFirestore());
    logger.info("Follow-up daily reminders run", stats);
  },
);
