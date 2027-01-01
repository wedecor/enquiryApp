import { logger } from "firebase-functions/v2";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import {
  CanonicalStatus,
  canonicalStatus,
  rawStatusValuesFor,
  statusLabel,
} from "./statusVocabulary";
import { allEventDaysPassed } from "./followUpsLogic";
import { IST_TIME_ZONE, istDayStart } from "./istTime";
import { planOccasionStamps, stampFields } from "./occasionStamping";
import { notificationExpireAt } from "./notificationTtl";
import { isActiveUserData } from "./auth";
import { backfillNameSearch } from "./enquiryDerived";
import { OccasionStamp } from "./reengagementLogic";
import { LOST_REASON_DATE_PASSED } from "./lostReasonVocabulary";

const PAGE_SIZE = 300;
/**
 * Firestore allows 500 writes per batch. Each auto-change is 2 writes (enquiry + history)
 * plus optional occasion sibling stamps; a batch is committed before it would overflow.
 * Undecided closes do not write per-enquiry notifications (one summary push per run).
 */
const MAX_BATCH_WRITES = 450;
const SYSTEM_USER = "system";

type Recipient = { uid: string };

/** Push for a booking that completed by itself: says what to do next. */
export function eventDoneContent(
  customerName: string,
  eventTypeLabel: string | null,
): { title: string; body: string } {
  const label = eventTypeLabel?.trim() || "event";
  return {
    title: `${customerName}'s ${label} is done`,
    body: "Send a thank-you and ask for a Google review",
  };
}

function truncate(value: string, max: number): string {
  return value.length <= max ? value : `${value.slice(0, max - 1)}…`;
}

async function loadActiveAdminIds(db: FirebaseFirestore.Firestore): Promise<string[]> {
  const snap = await db.collection("users").where("role", "==", "admin").get();
  return snap.docs.filter((d) => isActiveUserData(d.data())).map((d) => d.id);
}

type AutoCloseRule = {
  from: CanonicalStatus[];
  to: CanonicalStatus;
  updatedBy: string;
  /** When set, write lostReason / clear lostReasonNote on close. */
  lostReason?: string;
  /** Skip per-enquiry pushes; counted for the admin summary notification. */
  summaryOnly?: boolean;
};

/**
 * Event day (IST) fully passed:
 * - approved bookings → completed
 * - undecided pipeline (new / in talks) → closed_lost with lostReason date_passed
 */
const AUTO_CLOSE_RULES: AutoCloseRule[] = [
  { from: ["approved"], to: "completed", updatedBy: "system:auto-complete" },
  {
    from: ["new", "in_talks"],
    to: "closed_lost",
    updatedBy: "system:auto-close",
    lostReason: LOST_REASON_DATE_PASSED,
    summaryOnly: true,
  },
];

function toDate(raw: unknown): Date | null {
  if (raw instanceof Date) return raw;
  if (raw && typeof (raw as { toDate?: unknown }).toDate === "function") {
    return (raw as { toDate: () => Date }).toDate();
  }
  return null;
}

/** One summary push to each active admin after undecided auto-closes. */
async function notifyAdminsUndecidedSummary(
  db: FirebaseFirestore.Firestore,
  adminIds: readonly string[],
  count: number,
  now: Date,
): Promise<number> {
  if (count <= 0 || adminIds.length === 0) return 0;
  const title = "Undecided enquiries auto-closed";
  const body = truncate(
    `${count} undecided enquir${count === 1 ? "y" : "ies"} auto-closed — event date passed`,
    500,
  );
  let batch = db.batch();
  let pending = 0;
  let queued = 0;
  for (const uid of adminIds) {
    const ref = db.collection("users").doc(uid).collection("notifications").doc();
    batch.set(ref, {
      title: truncate(title, 120),
      body,
      type: "status_update",
      data: {
        type: "status_update",
        reason: "date_passed_summary",
        count: String(count),
        updatedBy: "system:auto-close",
      },
      read: false,
      createdBy: "system:auto-close",
      createdAt: FieldValue.serverTimestamp(),
      expireAt: notificationExpireAt(now),
    });
    pending += 1;
    queued += 1;
    if (pending >= MAX_BATCH_WRITES) {
      await batch.commit();
      batch = db.batch();
      pending = 0;
    }
  }
  if (pending > 0) await batch.commit();
  return queued;
}

/** Scheduler core, exported for tests. Idempotent: safe to re-run at any time. */
export async function runAutoExpire(
  db: FirebaseFirestore.Firestore,
  now: Date = new Date(),
): Promise<{ changed: number; closedUndecided: number }> {
  const todayStart = istDayStart(now);
  const counts: Record<string, number> = {};
  let scanned = 0;
  let changed = 0;
  let closedUndecided = 0;
  let notificationsQueued = 0;

  let activeAdminIds: string[] = [];
  try {
    activeAdminIds = await loadActiveAdminIds(db);
  } catch (error: any) {
    logger.error("Auto-expire: failed to load admins for notifications", { error: error?.message });
  }

  for (const rule of AUTO_CLOSE_RULES) {
    const rawValues = rule.from.flatMap(rawStatusValuesFor);
    let lastDoc: FirebaseFirestore.QueryDocumentSnapshot | undefined;

    while (true) {
      let query = db
        .collection("enquiries")
        .where("statusValue", "in", rawValues)
        .where("eventDate", "<", todayStart)
        .orderBy("eventDate", "asc")
        .limit(PAGE_SIZE);

      if (lastDoc) {
        query = query.startAfter(lastDoc);
      }

      const snapshot = await query.get();
      if (snapshot.empty) {
        break;
      }

      let batch = db.batch();
      let pendingWrites = 0;

      for (const doc of snapshot.docs) {
        scanned += 1;
        if (doc.get("mergedInto")) continue;
        const oldRaw = doc.get("statusValue") as string | undefined;
        const oldStatus = canonicalStatus(oldRaw);
        if (!oldStatus || !rule.from.includes(oldStatus)) continue;

        const data = doc.data();
        // Multi-function: only close after the LAST function day (IST).
        if (!allEventDaysPassed(data, now)) continue;

        const eventDate = toDate(doc.get("eventDate"));
        if (!eventDate) continue;
        if (istDayStart(eventDate).getTime() >= todayStart.getTime() && !data.functions) continue;

        const stageField = rule.to === "completed" ? "completedAt" : "lostAt";
        const stageFields: Record<string, unknown> = doc.get(stageField)
          ? {}
          : { [stageField]: FieldValue.serverTimestamp() };

        const lostFields: Record<string, unknown> = rule.lostReason
          ? {
              lostReason: rule.lostReason,
              lostReasonNote: null,
              pastEventReviewAt: FieldValue.delete(),
            }
          : {};

        const recipients: Recipient[] = [];
        if (!rule.summaryOnly) {
          const assignedTo = doc.get("assignedTo");
          const recipientIds = new Set<string>(activeAdminIds);
          if (typeof assignedTo === "string" && assignedTo) recipientIds.add(assignedTo);
          for (const uid of recipientIds) recipients.push({ uid });
        }

        let occasionStamps = new Map<string, OccasionStamp>();
        if (rule.to === "completed" && !doc.get("occasionManual")) {
          try {
            occasionStamps = await planOccasionStamps(db, doc.id, data, "completed");
          } catch (error: any) {
            logger.warn("Auto-complete: occasion stamping failed", {
              enquiryId: doc.id,
              error: error?.message,
            });
          }
        }
        const ownStamp = occasionStamps.get(doc.id);
        const occasionFields: Record<string, unknown> = ownStamp ? stampFields(ownStamp) : {};
        const siblingStamps = Array.from(occasionStamps.entries()).filter(([id]) => id !== doc.id);

        const opsForDoc = 2 + recipients.length + siblingStamps.length;
        if (pendingWrites > 0 && pendingWrites + opsForDoc > MAX_BATCH_WRITES) {
          await batch.commit();
          batch = db.batch();
          pendingWrites = 0;
        }

        batch.update(doc.ref, {
          ...stageFields,
          ...occasionFields,
          ...lostFields,
          statusValue: rule.to,
          statusLabel: statusLabel(rule.to),
          statusUpdatedAt: FieldValue.serverTimestamp(),
          statusUpdatedBy: rule.updatedBy,
          updatedAt: FieldValue.serverTimestamp(),
          status: FieldValue.delete(),
          eventStatus: FieldValue.delete(),
          status_slug: FieldValue.delete(),
        });

        for (const [siblingId, stamp] of siblingStamps) {
          batch.update(db.collection("enquiries").doc(siblingId), stampFields(stamp));
        }

        batch.set(doc.ref.collection("history").doc(), {
          field_changed: "statusValue",
          old_value: oldStatus,
          new_value: rule.to,
          user_id: SYSTEM_USER,
          timestamp: FieldValue.serverTimestamp(),
          user_email: SYSTEM_USER,
        });

        if (!rule.summaryOnly) {
          const customerName = (doc.get("customerName") as string | undefined) || "Unknown Customer";
          const oldLabel = statusLabel(oldStatus);
          const newLabel = statusLabel(rule.to);
          const { title, body } = eventDoneContent(
            customerName,
            (doc.get("eventTypeLabel") as string | undefined) ?? null,
          );
          for (const recipient of recipients) {
            batch.set(db.collection("users").doc(recipient.uid).collection("notifications").doc(), {
              title: truncate(title, 120),
              body: truncate(body, 500),
              type: "status_update",
              enquiryId: doc.id,
              data: {
                type: "status_update",
                enquiryId: doc.id,
                customerName,
                oldStatus: oldLabel,
                newStatus: newLabel,
                updatedBy: rule.updatedBy,
              },
              read: false,
              createdAt: FieldValue.serverTimestamp(),
              expireAt: notificationExpireAt(now),
            });
          }
          notificationsQueued += recipients.length;
        }

        pendingWrites += opsForDoc;
        changed += 1;
        if (rule.summaryOnly) closedUndecided += 1;
        const key = `${oldRaw}->${rule.to}`;
        counts[key] = (counts[key] ?? 0) + 1;

        if (pendingWrites >= MAX_BATCH_WRITES) {
          await batch.commit();
          batch = db.batch();
          pendingWrites = 0;
        }
      }

      if (pendingWrites > 0) {
        await batch.commit();
      }

      if (snapshot.size < PAGE_SIZE) {
        break;
      }
      lastDoc = snapshot.docs[snapshot.docs.length - 1];
    }
  }

  try {
    notificationsQueued += await notifyAdminsUndecidedSummary(
      db,
      activeAdminIds,
      closedUndecided,
      now,
    );
  } catch (error: any) {
    logger.error("Auto-expire: undecided summary notify failed", { error: error?.message });
  }

  logger.info("Auto-expire enquiries completed", {
    scanned,
    changed,
    closedUndecided,
    notificationsQueued,
    counts,
    todayStartIst: todayStart.toISOString(),
    asOf: now.toISOString(),
  });
  return { changed, closedUndecided };
}

export const autoExpireEnquiries = onSchedule(
  {
    // Morning, midday and evening only: bookings that ended yesterday complete at 08:00,
    // and nobody is woken by a push at midnight or 4 AM.
    schedule: "0 8,12,20 * * *",
    timeZone: IST_TIME_ZONE,
    retryCount: 0,
  },
  async () => {
    await runAutoExpire(getFirestore());
    try {
      await backfillNameSearch(getFirestore());
    } catch (error: any) {
      logger.error("Name search backfill failed", { error: error?.message });
    }
  },
);
