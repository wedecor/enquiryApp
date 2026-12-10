import { logger } from "firebase-functions/v2";
import { HttpsError } from "firebase-functions/v2/https";
import { FieldValue } from "firebase-admin/firestore";
import { isActiveUserData } from "./auth";
import { movePendingRemindersAssignee } from "./skipReminders";
import { CanonicalStatus, rawStatusValuesFor } from "./statusVocabulary";

/**
 * Deactivating a user (adminUpdateUser with `reassignTo`) hands their open
 * enquiries (New / In Talks / Approved) to another active user, or leaves them
 * unassigned (`reassignTo: null`). One history entry per enquiry; pending
 * yearly reminders follow the new assignee (same as the reassign trigger).
 */

const OPEN_STATUSES: readonly CanonicalStatus[] = ["new", "in_talks", "approved"];
/** Two writes per enquiry (update + history) → 200 enquiries per batch. */
const ENQUIRIES_PER_BATCH = 200;
const MAX_HISTORY_STRING = 2000;

export type ReassignTarget = { uid: string; name: string } | null;

export type ReassignResult = { reassigned: number; remindersMoved: number };

type Caller = { uid: string; email?: string | null };

function str(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

/**
 * Validates the `reassignTo` input of adminUpdateUser. Returns undefined when no
 * reassignment was asked for, null for "leave unassigned", else the uid.
 */
export function parseReassignTo(
  raw: unknown,
  ctx: { uid: string; deactivating: boolean },
): string | null | undefined {
  if (raw === undefined) return undefined;
  if (!ctx.deactivating) {
    throw new HttpsError("invalid-argument", "reassignTo is only allowed when deactivating a user");
  }
  if (raw === null) return null;
  if (typeof raw !== "string" || !raw.trim() || raw.trim().length > 128) {
    throw new HttpsError("invalid-argument", "reassignTo must be a user id or null");
  }
  const target = raw.trim();
  if (target === ctx.uid) {
    throw new HttpsError("invalid-argument", "Cannot reassign enquiries to the user being deactivated");
  }
  return target;
}

/** Loads the reassignment target; it must exist and be active. */
export async function loadReassignTarget(
  db: FirebaseFirestore.Firestore,
  uid: string | null,
): Promise<ReassignTarget> {
  if (uid === null) return null;
  const snap = await db.collection("users").doc(uid).get();
  if (!snap.exists || !isActiveUserData(snap.data())) {
    throw new HttpsError("failed-precondition", "Pick an active user to take over the open enquiries");
  }
  return { uid, name: str(snap.get("name")) ?? str(snap.get("email")) ?? "User" };
}

/** Raw `statusValue`s counted as open (canonical + legacy aliases). */
export function openStatusRawValues(): string[] {
  return OPEN_STATUSES.flatMap(rawStatusValuesFor);
}

/** Moves every open enquiry of [fromUid] to [target] (null = unassigned). */
export async function reassignOpenEnquiries(
  db: FirebaseFirestore.Firestore,
  fromUid: string,
  target: ReassignTarget,
  caller: Caller,
): Promise<ReassignResult> {
  const snap = await db
    .collection("enquiries")
    .where("assignedTo", "==", fromUid)
    .where("statusValue", "in", openStatusRawValues())
    .get();
  const docs = snap.docs.filter((d) => !str(d.get("mergedInto")));
  const newAssignee = target?.uid ?? null;

  for (let i = 0; i < docs.length; i += ENQUIRIES_PER_BATCH) {
    const batch = db.batch();
    for (const doc of docs.slice(i, i + ENQUIRIES_PER_BATCH)) {
      batch.update(doc.ref, {
        assignedTo: newAssignee,
        assigneeName: target ? target.name : FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: caller.uid,
      });
      batch.set(doc.ref.collection("history").doc(), {
        field_changed: "assignedTo",
        old_value: fromUid,
        new_value: newAssignee,
        user_id: caller.uid,
        user_email: (caller.email ?? "unknown").slice(0, MAX_HISTORY_STRING),
        timestamp: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  let remindersMoved = 0;
  for (const doc of docs) {
    remindersMoved += await movePendingRemindersAssignee(db, doc.id, newAssignee);
  }

  logger.info("reassignOpenEnquiries", {
    fromUid,
    to: newAssignee,
    reassigned: docs.length,
    remindersMoved,
    by: caller.uid,
  });
  return { reassigned: docs.length, remindersMoved };
}
