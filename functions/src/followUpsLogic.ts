/**
 * Automatic follow-ups — pure logic (no Firebase I/O), shared by the enquiry
 * trigger, the reminder scheduler and auto-expire. Design and trade-offs:
 * docs/IMPLEMENTATION_PLAN_2026-11.md §3–4.
 *
 * State lives on the enquiry document:
 *   followUpDueAt          Timestamp | null   open follow-up due time (null = none open)
 *   followUpSeq            int                bumped on every schedule / reschedule / complete / cancel
 *   followUpReason         auto | callback | manual  (legacy: past_event — ignored; auto-closed)
 *   followUpNotifiedStage  null | due | overdue   reminder already sent for this seq
 *   followUpScheduledBy    uid | system:followups
 *   followUpNote           callback note (client)
 *   followUpLastCompletedAt / followUpLastCompletedBy
 * Undecided past-event enquiries are auto-closed (`date_passed`) by autoExpireEnquiries.
 * Mirrors lib/features/enquiries/domain/follow_up.dart for the client view.
 */

import { eventFunctionsOf, istDayKey } from "./eventFunctions";
import { IST_OFFSET_MS, istDayStart } from "./istTime";
import { CanonicalStatus, canonicalStatus } from "./statusVocabulary";

export const SYSTEM_FOLLOW_UPS = "system:followups";
const DAY_MS = 24 * 60 * 60 * 1000;

/**
 * Inclusive IST calendar-day window for auto follow-up (today .. today+N).
 * Must match `kFollowUpWindowDays` in Dart (`dashboard_enquiry_utils.dart`).
 */
export const FOLLOW_UP_WINDOW_DAYS = 10;

/**
 * Hours after last contact / follow-up WhatsApp before the enquiry is due again.
 * Must match `kFollowUpQuietHours` in Dart.
 */
export const FOLLOW_UP_QUIET_HOURS = 48;

/** @deprecated Use FOLLOW_UP_WINDOW_DAYS. Kept for older call sites / docs. */
export const FOLLOW_UP_LEAD_DAYS = FOLLOW_UP_WINDOW_DAYS;

/**
 * Weekly cadence for New / In Talks events more than FOLLOW_UP_WINDOW_DAYS away.
 * Must match `kFollowUpFarCadenceDays` in Dart.
 */
export const FOLLOW_UP_FAR_CADENCE_DAYS = 7;

/**
 * Former upper bound on top-level `eventDate` for the daily job query.
 * The job no longer caps New / In Talks; kept for older call sites.
 */
export const FOLLOW_UP_EVENT_QUERY_DAYS = 41;

export type FollowUpReason = "auto" | "callback" | "manual" | "past_event" | "pre_event_confirm";

/** Inclusive IST day window before first function for pre-event confirm (1..2). */
export const PRE_EVENT_CONFIRM_MIN_DAYS = 1;
export const PRE_EVENT_CONFIRM_MAX_DAYS = 2;
/** @deprecated Use PRE_EVENT_CONFIRM_MAX_DAYS. */
export const PRE_EVENT_CONFIRM_DAYS = PRE_EVENT_CONFIRM_MAX_DAYS;
export type ReminderStage = "due" | "overdue";

export type FollowUpConfig = {
  /**
   * Old scheduled due/overdue pipeline (`planFollowUpOnWrite`, backfill, 3-day
   * cadence). Server-only `scheduledFollowUpsEnabled === true` (absent = off).
   */
  enabled: boolean;
  /**
   * Daily 10:00 IST job (`runFollowUpReminders`) + pre-event push.
   * Settings toggle `followUpsEnabled` (absent = on).
   */
  dailyRemindersEnabled: boolean;
  /**
   * Days from a completed follow-up to the next one
   * (app_config/notifications.reminderDaysDefault). Not used for the first chase,
   * which is always the next morning after the enquiry is created.
   */
  cadenceDays: number;
  /** IST hour (0–23) at which automatic follow-ups fall due. */
  dueHourIst: number;
  /** Hours after the due time before the single overdue reminder. */
  overdueHours: number;
  eligibleStatuses: CanonicalStatus[];
  /** Individual pushes per recipient per run; the rest are summarised. */
  maxPushesPerRecipient: number;
};

/**
 * Approved defaults: old cadence pipeline off; daily 10 AM reminders on;
 * first scheduled chase next morning 10:00 IST when the old pipeline is enabled.
 */
export const DEFAULT_FOLLOW_UP_CONFIG: FollowUpConfig = {
  enabled: false,
  dailyRemindersEnabled: true,
  cadenceDays: 3,
  dueHourIst: 10,
  overdueHours: 24,
  eligibleStatuses: ["new", "in_talks"],
  maxPushesPerRecipient: 5,
};

function intIn(raw: unknown, min: number, max: number, fallback: number): number {
  return typeof raw === "number" && Number.isInteger(raw) && raw >= min && raw <= max ? raw : fallback;
}

/** Reads app_config/notifications; out-of-range values fall back to the defaults. */
export function parseFollowUpConfig(data: Record<string, unknown> | undefined): FollowUpConfig {
  const d = data ?? {};
  const statuses = Array.isArray(d.followUpEligibleStatuses)
    ? d.followUpEligibleStatuses
        .map((s) => canonicalStatus(s))
        // Terminal statuses never get follow-ups, whatever the config says.
        .filter((s): s is CanonicalStatus => s === "new" || s === "in_talks" || s === "approved")
    : [];
  return {
    // Old cadence pipeline: opt-in only via server-only scheduledFollowUpsEnabled.
    enabled: d.scheduledFollowUpsEnabled === true,
    // Settings toggle followUpsEnabled: absent = on (daily 10 AM job).
    dailyRemindersEnabled: d.followUpsEnabled !== false,
    cadenceDays: intIn(d.reminderDaysDefault, 1, 30, DEFAULT_FOLLOW_UP_CONFIG.cadenceDays),
    dueHourIst: intIn(d.followUpDueHourIst, 0, 23, DEFAULT_FOLLOW_UP_CONFIG.dueHourIst),
    overdueHours: intIn(d.followUpOverdueHours, 1, 24 * 14, DEFAULT_FOLLOW_UP_CONFIG.overdueHours),
    eligibleStatuses: statuses.length > 0 ? Array.from(new Set(statuses)) : DEFAULT_FOLLOW_UP_CONFIG.eligibleStatuses,
    maxPushesPerRecipient: intIn(d.followUpMaxPushesPerRun, 1, 50, DEFAULT_FOLLOW_UP_CONFIG.maxPushesPerRecipient),
  };
}

export function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return Number.isNaN(raw.getTime()) ? null : raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

function str(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

/** [hour]:00 IST on the IST calendar day containing [date]. */
export function istSlot(date: Date, hour: number): Date {
  return new Date(istDayStart(date).getTime() + hour * 60 * 60 * 1000);
}

/** The first [hour]:00 IST slot at or after [now]. */
export function nextIstSlot(now: Date, hour: number): Date {
  const today = istSlot(now, hour);
  return today.getTime() >= now.getTime() ? today : new Date(today.getTime() + DAY_MS);
}

export function isFollowUpEligible(data: Record<string, unknown>, config: FollowUpConfig): boolean {
  if (data.mergedInto) return false;
  const status = canonicalStatus(data.statusValue);
  return status !== null && config.eligibleStatuses.includes(status);
}

/**
 * Earliest function whose IST day is today or later. Multi-function bookings
 * (Haldi → Wedding → Reception) follow up before the FIRST upcoming function,
 * not the top-level eventDate (which is the last one).
 */
export function earliestUpcomingFunctionDate(data: Record<string, unknown>, now: Date): Date | null {
  const today = istDayStart(now).getTime();
  const upcoming = eventFunctionsOf(data)
    .map((f) => f.date)
    .filter((d) => istDayStart(d).getTime() >= today)
    .sort((a, b) => a.getTime() - b.getTime());
  return upcoming[0] ?? null;
}

/** True when the enquiry has dated functions and every one is on a past IST day. */
export function allEventDaysPassed(data: Record<string, unknown>, now: Date): boolean {
  const functions = eventFunctionsOf(data);
  return functions.length > 0 && earliestUpcomingFunctionDate(data, now) === null;
}

export type AutoSchedule = { dueAt: Date; reason: FollowUpReason };

/**
 * Next automatic due time, at the configured IST hour:
 * - no completed follow-up yet → the first chase is the NEXT IST calendar day after
 *   creation (created 08:00 or 15:00 today → due tomorrow 10:00), whatever the cadence;
 * - after a completion → [cadenceDays] after the completion.
 * No later than that hour on the day before the earliest upcoming function, and never
 * before [floor] (default now; the backfill passes the next due-hour slot).
 * Past-event open enquiries are auto-closed (`date_passed`); they are not scheduled here.
 */
export function nextAutoDueAt(
  data: Record<string, unknown>,
  config: FollowUpConfig,
  now: Date,
  floor: Date = now,
): AutoSchedule {
  const completedAt = toDate(data.followUpLastCompletedAt);
  // reminderDaysDefault (cadenceDays) is the interval after a completed follow-up only.
  let due = completedAt
    ? istSlot(new Date(completedAt.getTime() + config.cadenceDays * DAY_MS), config.dueHourIst)
    : istSlot(new Date(istDayStart(toDate(data.createdAt) ?? now).getTime() + DAY_MS), config.dueHourIst);
  const upcoming = earliestUpcomingFunctionDate(data, now);
  if (upcoming) {
    const dayBefore = istSlot(new Date(istDayStart(upcoming).getTime() - DAY_MS + 12 * 60 * 60 * 1000), config.dueHourIst);
    if (dayBefore.getTime() < due.getTime()) due = dayBefore;
  }
  if (due.getTime() < floor.getTime()) due = floor;
  return { dueAt: due, reason: "auto" };
}

export type HistoryEntry = { oldValue: string; newValue: string };

export type FollowUpUpdate = {
  /** Fields to merge into the enquiry (Date for timestamps, null clears). */
  fields: Record<string, unknown>;
  /** One enquiries/{id}/history entry (field_changed: followUp), if the change is auditable. */
  history: HistoryEntry | null;
};

function seqOf(data: Record<string, unknown>): number {
  return typeof data.followUpSeq === "number" && Number.isFinite(data.followUpSeq) ? data.followUpSeq : 0;
}

function describeDue(dueAt: Date | null, reason: string | null): string {
  if (!dueAt) return "none";
  const ist = new Date(dueAt.getTime() + IST_OFFSET_MS).toISOString().slice(0, 16).replace("T", " ");
  return `due ${ist} IST${reason ? ` (${reason})` : ""}`;
}

/** Fields + history for a system schedule (initial, next after completion, backfill). */
export function scheduleUpdate(
  data: Record<string, unknown>,
  schedule: AutoSchedule,
  action: "scheduled" | "rescheduled",
): FollowUpUpdate {
  const oldDue = toDate(data.followUpDueAt);
  return {
    fields: {
      followUpDueAt: schedule.dueAt,
      followUpSeq: seqOf(data) + 1,
      followUpReason: schedule.reason,
      followUpNotifiedStage: null,
      followUpScheduledBy: SYSTEM_FOLLOW_UPS,
      followUpNote: null,
    },
    history: {
      oldValue: describeDue(oldDue, str(data.followUpReason)),
      newValue: `${action}: ${describeDue(schedule.dueAt, schedule.reason)}`,
    },
  };
}

/**
 * What the enquiry trigger should change after a write, or null when the stored
 * follow-up state is already consistent (this is what stops the trigger looping
 * on its own writes).
 */
export function planFollowUpOnWrite(
  before: Record<string, unknown> | null,
  after: Record<string, unknown>,
  config: FollowUpConfig,
  now: Date,
): FollowUpUpdate | null {
  const dueAt = toDate(after.followUpDueAt);
  const fields: Record<string, unknown> = {};

  // Legacy cleanup: clear leftover pastEventReviewAt once the event is no longer all-past.
  if (after.pastEventReviewAt && !allEventDaysPassed(after, now)) {
    fields.pastEventReviewAt = null;
  }

  if (!isFollowUpEligible(after, config)) {
    if (dueAt) {
      const status = canonicalStatus(after.statusValue) ?? "unknown";
      return {
        fields: {
          ...fields,
          followUpDueAt: null,
          followUpSeq: seqOf(after) + 1,
          followUpNotifiedStage: null,
          followUpScheduledBy: SYSTEM_FOLLOW_UPS,
        },
        history: {
          oldValue: describeDue(dueAt, str(after.followUpReason)),
          newValue: after.mergedInto ? "cancelled: merged as duplicate" : `cancelled: status ${status}`,
        },
      };
    }
    return Object.keys(fields).length > 0 ? { fields, history: null } : null;
  }

  if (!config.enabled) {
    return Object.keys(fields).length > 0 ? { fields, history: null } : null;
  }

  if (!dueAt) {
    // New enquiry, a just-completed follow-up, or a legacy doc: schedule the next one.
    const update = scheduleUpdate(after, nextAutoDueAt(after, config, now), "scheduled");
    return { fields: { ...fields, ...update.fields }, history: update.history };
  }

  // Reassigned after the reminder went out: the new assignee should hear about it too.
  const assigneeChanged = before !== null && (str(before.assignedTo) ?? null) !== (str(after.assignedTo) ?? null);
  if (assigneeChanged && after.followUpNotifiedStage) {
    fields.followUpNotifiedStage = null;
  }

  // An automatic follow-up that has not fired yet moves earlier if the event moved earlier.
  if (after.followUpReason === "auto" && !after.followUpNotifiedStage) {
    const next = nextAutoDueAt(after, config, now);
    if (next.dueAt.getTime() < dueAt.getTime()) {
      const update = scheduleUpdate(after, next, "rescheduled");
      return { fields: { ...fields, ...update.fields }, history: update.history };
    }
  }

  return Object.keys(fields).length > 0 ? { fields, history: null } : null;
}

/** Which reminder (if any) is owed now for the stored follow-up. */
export function reminderStageDue(
  data: Record<string, unknown>,
  config: FollowUpConfig,
  now: Date,
): ReminderStage | null {
  if (!config.enabled || !isFollowUpEligible(data, config)) return null;
  const dueAt = toDate(data.followUpDueAt);
  if (!dueAt || now.getTime() < dueAt.getTime()) return null;
  const overdue = now.getTime() >= dueAt.getTime() + config.overdueHours * 60 * 60 * 1000;
  const sent = data.followUpNotifiedStage;
  if (sent === "overdue") return null;
  if (sent === "due") return overdue ? "overdue" : null;
  // Nothing sent yet. If it is already overdue (e.g. the job was down), send one
  // overdue reminder rather than a due and an overdue back to back.
  return overdue ? "overdue" : "due";
}

/** Assignee when active; otherwise (unassigned / inactive assignee) every active admin. */
export function reminderRecipients(
  data: Record<string, unknown>,
  activeUserIds: ReadonlySet<string>,
  activeAdminIds: readonly string[],
): string[] {
  const assignee = str(data.assignedTo);
  if (assignee && activeUserIds.has(assignee)) return [assignee];
  return [...activeAdminIds];
}

export function reminderNotificationId(enquiryId: string, data: Record<string, unknown>, stage: ReminderStage): string {
  return `fu_${enquiryId}_${seqOf(data)}_${stage}`;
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

export function reminderContent(
  enquiryId: string,
  data: Record<string, unknown>,
  stage: ReminderStage,
): { title: string; body: string; type: string; data: Record<string, string> } {
  const customer = str(data.customerName) ?? "Customer";
  const reason = str(data.followUpReason);
  const title =
    stage === "overdue" ? "Follow-up overdue" : reason === "callback" ? "Callback due" : "Follow-up due";
  const parts = [customer, eventTypeLabelOf(data)];
  const note = str(data.followUpNote);
  if (note) parts.push(note);
  const type = stage === "overdue" ? "follow_up_overdue" : "follow_up_due";
  return {
    title,
    body: truncate(parts.join(" · "), 500),
    type,
    data: { type, enquiryId, customerName: customer, stage },
  };
}

/** False when lastContactAt, lastReminderSentAt, or followUpLastCompletedAt is within FOLLOW_UP_QUIET_HOURS. */
export function isOutsideQuietWindow(data: Record<string, unknown>, now: Date): boolean {
  const cutoff = now.getTime() - FOLLOW_UP_QUIET_HOURS * 60 * 60 * 1000;
  for (const key of ["lastContactAt", "lastReminderSentAt", "followUpLastCompletedAt"] as const) {
    const at = toDate(data[key]);
    // "older than now − 48h" → equal to cutoff still counts as within the quiet window.
    if (at && at.getTime() >= cutoff) return false;
  }
  return true;
}

export type FollowUpDueOptions = {
  /** @deprecated Past-event open enquiries are never due (auto-closed). Kept for call-site compat. */
  includePastEvent?: boolean;
};

/**
 * Approved booking due for a "Confirm timing & venue" call when the first
 * function is 1 or 2 IST days away. Skipped when approved less than 2 days
 * before the event. One push per event date: see [isPreEventConfirmNotified].
 */
export function isPreEventConfirmDue(data: Record<string, unknown>, now: Date): boolean {
  if (data.mergedInto) return false;
  if (canonicalStatus(data.statusValue) !== "approved") return false;
  if (!isOutsideQuietWindow(data, now)) return false;
  const upcoming = earliestUpcomingFunctionDate(data, now);
  if (!upcoming) return false;
  const days = Math.round((istDayStart(upcoming).getTime() - istDayStart(now).getTime()) / DAY_MS);
  if (days < PRE_EVENT_CONFIRM_MIN_DAYS || days > PRE_EVENT_CONFIRM_MAX_DAYS) return false;
  const approvedAt = toDate(data.approvedAt);
  if (approvedAt) {
    const approvedDaysBefore = Math.round(
      (istDayStart(upcoming).getTime() - istDayStart(approvedAt).getTime()) / DAY_MS,
    );
    if (approvedDaysBefore < PRE_EVENT_CONFIRM_MAX_DAYS) return false;
  }
  return true;
}

/**
 * Shared due rule for the Follow Up tab and the daily 10:00 IST job.
 * Enquiries whose every function day is before today are never due (auto-closed).
 * Approved pre-event confirm (today+2) is always included when due.
 */
export function isFollowUpDue(
  data: Record<string, unknown>,
  now: Date,
  _opts: FollowUpDueOptions = {},
): boolean {
  if (data.mergedInto) return false;

  if (isPreEventConfirmDue(data, now)) return true;

  const status = canonicalStatus(data.statusValue);
  if (status !== "new" && status !== "in_talks") return false;

  // Every function day already passed → never due (incl. manual / callback).
  if (eventFunctionsOf(data).length > 0 && allEventDaysPassed(data, now)) return false;

  // Open callback / manual date is checked before the 48h quiet window, so
  // "call me tomorrow" set during a call is due the next morning.
  if (isCallbackOpen(data)) {
    const dueAt = toDate(data.followUpDueAt);
    return Boolean(dueAt && dueAt.getTime() <= now.getTime());
  }

  if (!isOutsideQuietWindow(data, now)) return false;

  const upcoming = earliestUpcomingFunctionDate(data, now);
  // No date decided yet (past dates returned above): the weekly cadence.
  if (!upcoming) return isFarOffFollowUpDue(data, now);
  const days = Math.round((istDayStart(upcoming).getTime() - istDayStart(now).getTime()) / DAY_MS);
  if (days >= 0 && days <= FOLLOW_UP_WINDOW_DAYS) return true;
  if (days > FOLLOW_UP_WINDOW_DAYS) return isFarOffFollowUpDue(data, now);
  return false;
}

/** Latest of lastContactAt, lastReminderSentAt, and followUpLastCompletedAt; otherwise createdAt. */
export function followUpLastTouchAt(data: Record<string, unknown>): Date | null {
  let latest: Date | null = null;
  for (const key of ["lastContactAt", "lastReminderSentAt", "followUpLastCompletedAt"] as const) {
    const at = toDate(data[key]);
    if (at && (!latest || at.getTime() > latest.getTime())) latest = at;
  }
  return latest ?? toDate(data.createdAt);
}

/** IST calendar days since the last touch, or null when no touch timestamp exists. */
export function daysSinceFollowUpTouch(data: Record<string, unknown>, now: Date): number | null {
  const touch = followUpLastTouchAt(data);
  if (!touch) return null;
  return Math.round((istDayStart(now).getTime() - istDayStart(touch).getTime()) / DAY_MS);
}

function isFarOffFollowUpDue(data: Record<string, unknown>, now: Date): boolean {
  const days = daysSinceFollowUpTouch(data, now);
  return days != null && days >= FOLLOW_UP_FAR_CADENCE_DAYS;
}

/** callback/manual date with no contact or reminder at or after that time. */
export function isCallbackOpen(data: Record<string, unknown>): boolean {
  const dueAt = toDate(data.followUpDueAt);
  const reason = str(data.followUpReason);
  if (!dueAt || (reason !== "callback" && reason !== "manual")) return false;
  for (const key of ["lastContactAt", "lastReminderSentAt"] as const) {
    const at = toDate(data[key]);
    if (at && at.getTime() >= dueAt.getTime()) return false;
  }
  return true;
}

export function isOpenCallbackReached(data: Record<string, unknown>, now: Date): boolean {
  const dueAt = toDate(data.followUpDueAt);
  return isCallbackOpen(data) && Boolean(dueAt && dueAt.getTime() <= now.getTime());
}

/**
 * Daily 10:00 IST push rule. Within 10 days this matches `isFollowUpDue`.
 * Far-off events stay on the Follow Up tab after day 7, but push only on
 * day 7, 14, 21… since last touch. Due callbacks still push every day.
 */
export function isFollowUpPushDue(data: Record<string, unknown>, now: Date): boolean {
  if (!isFollowUpDue(data, now, { includePastEvent: false })) return false;
  if (isPreEventConfirmDue(data, now)) return true;
  if (isOpenCallbackReached(data, now)) return true;
  const daysUntil = daysUntilFollowUpEvent(data, now);
  if (daysUntil != null && daysUntil <= FOLLOW_UP_WINDOW_DAYS) return true;
  const since = daysSinceFollowUpTouch(data, now);
  return since != null && since >= FOLLOW_UP_FAR_CADENCE_DAYS && since % FOLLOW_UP_FAR_CADENCE_DAYS === 0;
}

/**
 * The confirm push for THIS event date already went out. A stamp from before the event
 * moved to a later date doesn't count, so the new date gets its own reminder.
 */
export function isPreEventConfirmNotified(data: Record<string, unknown>, eventDate: Date): boolean {
  const notifiedAt = toDate(data.preEventConfirmNotifiedAt);
  if (!notifiedAt) return false;
  const daysBefore = Math.round((istDayStart(eventDate).getTime() - istDayStart(notifiedAt).getTime()) / DAY_MS);
  return daysBefore >= 0 && daysBefore <= PRE_EVENT_CONFIRM_MAX_DAYS;
}

/** `pec_{enquiryId}_{yyyy-mm-dd}` (IST event day) — one push per event date. */
export function preEventConfirmNotificationId(enquiryId: string, eventDate: Date): string {
  return `pec_${enquiryId}_${istDayKey(eventDate)}`;
}

/** Push copy for the pre-event confirm task. */
export function preEventConfirmNotificationContent(
  enquiryId: string,
  data: Record<string, unknown>,
  eventDate: Date,
): { title: string; body: string; type: string; data: Record<string, string> } {
  const customer = str(data.customerName) ?? "Customer";
  const dateLabel = new Intl.DateTimeFormat("en-IN", {
    timeZone: "Asia/Kolkata",
    day: "numeric",
    month: "short",
    year: "numeric",
  }).format(eventDate);
  return {
    title: `Confirm with ${customer}`,
    body: truncate(`Confirm timing & venue — event on ${dateLabel}`, 500),
    type: "follow_up_due",
    data: { type: "follow_up_due", enquiryId, reason: "pre_event_confirm" },
  };
}

/** IST calendar days from today to the earliest upcoming function (null if none). */
export function daysUntilFollowUpEvent(data: Record<string, unknown>, now: Date): number | null {
  const upcoming = earliestUpcomingFunctionDate(data, now);
  if (!upcoming) return null;
  return Math.round((istDayStart(upcoming).getTime() - istDayStart(now).getTime()) / DAY_MS);
}

/** `fu_{enquiryId}_{yyyy-mm-dd}` in IST — one push per enquiry per day. */
export function followUpNotificationId(enquiryId: string, now: Date): string {
  const ist = new Date(now.getTime() + IST_OFFSET_MS);
  const y = ist.getUTCFullYear();
  const m = String(ist.getUTCMonth() + 1).padStart(2, "0");
  const d = String(ist.getUTCDate()).padStart(2, "0");
  return `fu_${enquiryId}_${y}-${m}-${d}`;
}

export function followUpNotificationContent(
  enquiryId: string,
  data: Record<string, unknown>,
  /** Null = no event date decided yet. */
  daysUntil: number | null,
  eventDate?: Date | null,
): { title: string; body: string; type: string; data: Record<string, string> } {
  const customer = str(data.customerName) ?? "Customer";
  const typeLabel = eventTypeLabelOf(data);
  const dateLabel = eventDate
    ? new Intl.DateTimeFormat("en-IN", {
        timeZone: "Asia/Kolkata",
        day: "numeric",
        month: "short",
        year: "numeric",
      }).format(eventDate)
    : "";
  if (isCallbackOpen(data)) {
    const note = str(data.followUpNote);
    return {
      title: `Call back ${customer}`,
      body: truncate(note ?? [typeLabel, dateLabel].filter(Boolean).join(" · "), 500),
      type: "follow_up_due",
      data: { type: "follow_up_due", enquiryId, reason: "callback" },
    };
  }
  const title =
    daysUntil === null
      ? "Follow up: date not decided"
      : daysUntil === 0
      ? "Follow up: event today"
      : daysUntil === 1
        ? "Follow up: event tomorrow"
        : `Follow up: event in ${daysUntil} days`;
  const parts = [customer, typeLabel];
  if (dateLabel) parts.push(dateLabel);
  return {
    title,
    body: truncate(parts.join(" · "), 500),
    type: "follow_up_due",
    data: { type: "follow_up_due", enquiryId },
  };
}
