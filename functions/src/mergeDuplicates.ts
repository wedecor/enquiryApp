import { logger } from "firebase-functions/v2";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
import { enforceRateLimit, RATE_LIMITS } from "./rateLimit";
import { requireActiveAdmin } from "./auth";
import { normalizePhone } from "./customers";
import { enquiryImagePath, enquiryImageSources, parseEnquiryImagePath } from "./enquiryImages";
import { eventFunctionsOf, functionLabel, istDayKey, mainFunctionOf, type EventFunction } from "./eventFunctions";
import { IST_OFFSET_MS } from "./istTime";
import { skipPendingReminders } from "./skipReminders";
import { canonicalStatus, statusLabel } from "./statusVocabulary";

/**
 * "Mark as duplicate": closes `sourceId` as a duplicate of `targetId` and moves
 * its notes, images, contacts, quotations, history, event functions and money
 * onto the target. Admin only, Admin SDK (the client can no longer run this in
 * a transaction: it cannot read/write everything involved safely).
 *
 * Mirrors EnquiryMergeService.mergeNote in
 * lib/features/enquiries/data/enquiry_merge_service.dart — keep the note format in sync.
 */

export const CONFIRMED_BOOKING_MESSAGE =
  "This is a confirmed booking. Merge the other enquiry into this one instead.";

type Doc = Record<string, unknown>;

/** Doc fields of `financial/summary` (see EnquiryFinancials.fields in Dart). */
export const MONEY_FIELDS = [
  "totalCost",
  "advancePaid",
  "paymentStatus",
  "paymentStatusValue",
  "paymentStatusLabel",
  "quotedAmount",
  "quotedAt",
] as const;

/** Money amounts that decide whether a booking "has money". */
const AMOUNT_FIELDS = ["totalCost", "advancePaid", "quotedAmount"] as const;

/** Subcollections copied onto the target (copy, not move: the source keeps its own for recovery). */
const COPIED_SUBCOLLECTIONS = ["contacts", "quotations", "history"] as const;

const BATCH_LIMIT = 400;
const MAX_HISTORY_STRING = 2000;

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// ---------------------------------------------------------------------------
// Pure helpers (exported for tests)
// ---------------------------------------------------------------------------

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

/** Notes text — prefers `notes`, falls back to legacy `description` (enquiry_fields.dart). */
export function enquiryNotesOf(data: Doc): string | null {
  return str(data.notes) ?? str(data.description);
}

/** "4 Nov 2026" (IST calendar day, like the Dart `d MMM yyyy`). */
export function formatMergeDate(date: Date): string {
  const ist = new Date(date.getTime() + IST_OFFSET_MS);
  return `${ist.getUTCDate()} ${MONTHS[ist.getUTCMonth()]} ${ist.getUTCFullYear()}`;
}

/** Same format as Dart `EnquiryMergeService.mergeNote`. */
export function mergeNote(input: {
  customerName: string;
  sourceCreatedAt: Date | null;
  notes: string;
}): string {
  const date = input.sourceCreatedAt ? ` ${formatMergeDate(input.sourceCreatedAt)}` : "";
  return `Merged from duplicate enquiry ${input.customerName}${date}: ${input.notes}`;
}

/** Canonical status of an enquiry doc (`statusValue`, with legacy fallbacks). */
export function enquiryStatusOf(data: Doc) {
  return canonicalStatus(data.statusValue) ?? canonicalStatus(data.status) ?? canonicalStatus(data.status_slug);
}

function isConfirmedStatus(data: Doc): boolean {
  const status = enquiryStatusOf(data);
  return status === "approved" || status === "completed";
}

/** invalid-argument for missing ids or source == target. */
export function validateMergeIds(sourceId: string, targetId: string): void {
  if (!sourceId || !targetId) {
    throw new HttpsError("invalid-argument", "sourceId and targetId are required");
  }
  if (sourceId === targetId) {
    throw new HttpsError("invalid-argument", "An enquiry cannot be a duplicate of itself");
  }
}

export type MergeGuardInput = {
  sourceId: string;
  targetId: string;
  source: Doc | undefined;
  target: Doc | undefined;
  /** `enquiries_trash/{id}` exists for the (missing) enquiry. */
  sourceTrashed?: boolean;
  targetTrashed?: boolean;
};

/**
 * Throws the right HttpsError when the merge is not allowed. Returns
 * `{ alreadyMerged: true }` when the source was already merged into this very
 * target (a retry after a partial failure) — callers then only finish cleanup.
 */
export function checkMergeGuards(input: MergeGuardInput): { alreadyMerged: boolean } {
  const { sourceId, targetId, source, target } = input;
  validateMergeIds(sourceId, targetId);
  if (!source) {
    throw input.sourceTrashed
      ? new HttpsError("failed-precondition", "This enquiry was deleted")
      : new HttpsError("not-found", "This enquiry no longer exists");
  }
  if (!target) {
    throw input.targetTrashed
      ? new HttpsError("failed-precondition", "The selected enquiry was deleted")
      : new HttpsError("not-found", "The selected enquiry no longer exists");
  }
  if (source.deletedAt != null) {
    throw new HttpsError("failed-precondition", "This enquiry was deleted");
  }
  if (target.deletedAt != null) {
    throw new HttpsError("failed-precondition", "The selected enquiry was deleted");
  }

  const sourceMergedInto = str(source.mergedInto);
  if (sourceMergedInto === targetId) return { alreadyMerged: true };
  if (sourceMergedInto) {
    throw new HttpsError("failed-precondition", "This enquiry was already merged into another one");
  }
  if (str(target.mergedInto)) {
    throw new HttpsError("failed-precondition", "The selected enquiry was itself merged into another one");
  }
  if (isConfirmedStatus(source) && !isConfirmedStatus(target)) {
    throw new HttpsError("failed-precondition", CONFIRMED_BOOKING_MESSAGE);
  }
  return { alreadyMerged: false };
}

export type MoneyFields = Partial<Record<(typeof MONEY_FIELDS)[number], unknown>>;

/**
 * Money of an enquiry: `financial/summary` when it exists, else the legacy
 * fields still sitting on the parent (admin reads fall back the same way).
 */
export function moneyOf(parent: Doc, summary: Doc | undefined): MoneyFields {
  const from = summary ?? parent;
  const money: MoneyFields = {};
  for (const key of MONEY_FIELDS) {
    const value = from[key];
    if (value !== undefined && value !== null) money[key] = value;
  }
  return money;
}

/** True when any amount (total / advance / quoted) is a non-zero number. */
export function hasMoney(money: MoneyFields): boolean {
  return AMOUNT_FIELDS.some((key) => {
    const v = money[key];
    return typeof v === "number" && v !== 0;
  });
}

function amountText(value: unknown): string {
  return String(value);
}

export type MoneyPlan =
  | { action: "none" }
  /** Target has no money: copy the source's fields into target `financial/summary`. */
  | { action: "copy"; fields: MoneyFields }
  /** Both have money: keep the target's, mention the source's amounts in the notes. */
  | { action: "note"; text: string };

/** Never sums silently: copy when the target has none, otherwise note the source amounts. */
export function planMoneyMerge(sourceMoney: MoneyFields, targetMoney: MoneyFields): MoneyPlan {
  if (!hasMoney(sourceMoney)) return { action: "none" };
  if (!hasMoney(targetMoney)) return { action: "copy", fields: sourceMoney };
  const parts: string[] = [];
  if (sourceMoney.totalCost != null) parts.push(`total ${amountText(sourceMoney.totalCost)}`);
  if (sourceMoney.advancePaid != null) parts.push(`advance ${amountText(sourceMoney.advancePaid)}`);
  if (sourceMoney.quotedAmount != null) parts.push(`quoted ${amountText(sourceMoney.quotedAmount)}`);
  const payment = str(sourceMoney.paymentStatusLabel) ?? str(sourceMoney.paymentStatusValue) ?? str(sourceMoney.paymentStatus);
  if (payment) parts.push(`payment ${payment}`);
  return { action: "note", text: `amounts on that enquiry (not added to this booking): ${parts.join(", ")}` };
}

/** Event type + IST day: two functions with the same key are "already on the target". */
export function functionKey(f: EventFunction): string {
  return `${f.eventType.trim().toLowerCase()}|${istDayKey(f.date)}`;
}

/** Placeholder `eventDate`s (1970) on legacy docs are not real functions. */
function realFunctionsOf(data: Doc): EventFunction[] {
  return eventFunctionsOf(data).filter((f) => f.date.getUTCFullYear() > 1971);
}

const ID_ALPHABET = "abcdefghijklmnopqrstuvwxyz0123456789";

export function newFunctionId(random: () => number = Math.random): string {
  let id = "";
  for (let i = 0; i < 8; i++) id += ID_ALPHABET[Math.floor(random() * ID_ALPHABET.length)];
  return id;
}

function compareFunctions(a: EventFunction, b: EventFunction): number {
  const byDay = istDayKey(a.date).localeCompare(istDayKey(b.date));
  if (byDay !== 0) return byDay;
  return (a.time ?? "").localeCompare(b.time ?? "");
}

/** Source functions the target does not have yet (same type on the same IST day). */
export function functionsToAdd(source: Doc, target: Doc): EventFunction[] {
  const seen = new Set(realFunctionsOf(target).map(functionKey));
  const added: EventFunction[] = [];
  for (const f of realFunctionsOf(source)) {
    const key = functionKey(f);
    if (seen.has(key)) continue;
    seen.add(key);
    added.push(f);
  }
  return added;
}

function functionToMap(f: EventFunction): Doc {
  return {
    id: f.id,
    eventType: f.eventType,
    eventTypeLabel: functionLabel(f),
    date: f.date,
    ...(f.time ? { time: f.time } : {}),
    ...(f.location ? { location: f.location } : {}),
    ...(f.locationArea ? { locationArea: f.locationArea } : {}),
    ...(f.locationPlaceId ? { locationPlaceId: f.locationPlaceId } : {}),
    ...(f.locationAddress ? { locationAddress: f.locationAddress } : {}),
    ...(f.notes ? { notes: f.notes } : {}),
  };
}

/**
 * Fields to write when the target gets [added] functions. Mirrors Dart
 * `functionSyncFields`: sorted `functions` array, `functionCount`, `eventStartDate`
 * (first day), `eventDate` (LAST day), main function's type, and its location.
 * Returns null when nothing is added. The target's synthesized legacy function gets
 * a real id once stored in the array; added ids that collide are regenerated.
 */
export function mergedFunctionFields(
  target: Doc,
  added: readonly EventFunction[],
  random: () => number = Math.random,
): { fields: Doc; functions: EventFunction[] } | null {
  if (added.length === 0) return null;
  const existing = realFunctionsOf(target).map((f) => (f.id === "main" ? { ...f, id: newFunctionId(random) } : f));
  const used = new Set(existing.map((f) => f.id));
  const incoming = added.map((f) => {
    let id = f.id;
    while (id === "main" || used.has(id)) id = newFunctionId(random);
    used.add(id);
    return { ...f, id };
  });
  const sorted = [...existing, ...incoming].sort(compareFunctions);
  const main = mainFunctionOf(sorted)!;
  const fields: Doc = {
    functions: sorted.map(functionToMap),
    functionCount: sorted.length,
    eventStartDate: sorted[0].date,
    eventDate: sorted[sorted.length - 1].date,
    eventType: main.eventType,
    eventTypeValue: main.eventType,
    eventTypeLabel: functionLabel(main),
  };
  const located = main.location ? main : sorted.find((f) => f.location);
  if (located) {
    const placeId = located.locationPlaceId;
    const samePlace = placeId != null && placeId === str(target.locationPlaceId);
    fields.eventLocation = located.location;
    fields.locationArea = located.locationArea;
    fields.locationPlaceId = placeId;
    fields.locationAddress = located.locationAddress;
    if (!samePlace) {
      fields.locationLat = null;
      fields.locationLng = null;
      fields.locationCity = null;
    }
  }
  return { fields, functions: sorted };
}

/** Search fields for the target (same shape as FirestoreService.searchIndexFieldsFor). */
export function searchIndexFields(input: {
  customerName: string;
  customerPhone: string | null;
  customerEmail: string | null;
  notes: string | null;
  functions: readonly EventFunction[];
}): Doc {
  const email = input.customerEmail?.toLowerCase() ?? null;
  return {
    customerNameLower: input.customerName.toLowerCase(),
    phoneNormalized: normalizePhone(input.customerPhone),
    ...(email ? { customerEmail: email } : {}),
    textIndex: [
      input.customerName,
      input.customerPhone ?? "",
      email ?? "",
      input.notes ?? "",
      ...input.functions.map((f) => functionLabel(f).trim()).filter(Boolean),
    ]
      .join(" ")
      .toLowerCase(),
  };
}

function truncate(value: unknown): unknown {
  return typeof value === "string" && value.length > MAX_HISTORY_STRING ? value.slice(0, MAX_HISTORY_STRING) : value;
}

// ---------------------------------------------------------------------------
// Merge
// ---------------------------------------------------------------------------

export type MergeResult = {
  sourceId: string;
  targetId: string;
  alreadyMerged: boolean;
  notesMerged: boolean;
  imagesAdded: number;
  functionsAdded: number;
  money: MoneyPlan["action"];
  repointed: number;
  remindersSkipped: number;
};

type Caller = { uid: string; email?: string | null };

/** Copies one Storage object (default bucket). Injected in tests. */
export type CopyImage = (fromPath: string, toPath: string) => Promise<void>;

const copyInDefaultBucket: CopyImage = async (fromPath, toPath) => {
  const bucket = getStorage().bucket();
  await bucket.file(fromPath).copy(bucket.file(toPath));
};

/**
 * Copies the source's Storage images into `enquiries/{targetId}/images/` (Storage
 * rules only let the target's assignee read files under the target's folder) and
 * returns the target paths. Idempotent: files already listed on the target are skipped.
 */
async function copySourceImages(
  source: Doc | undefined,
  target: Doc | undefined,
  targetId: string,
  copyImage: CopyImage,
): Promise<string[]> {
  const targetPaths = enquiryImageSources(target).paths;
  const copied: string[] = [];
  for (const path of enquiryImageSources(source).paths) {
    const parsed = parseEnquiryImagePath(path);
    if (!parsed) {
      logger.warn("mergeDuplicateEnquiry: skipped image outside enquiries/*/images", { path });
      continue;
    }
    const dest = parsed.enquiryId === targetId ? path : enquiryImagePath(targetId, parsed.fileName);
    if (!targetPaths.includes(dest) && dest !== path) {
      try {
        await copyImage(path, dest);
      } catch (error) {
        logger.warn("mergeDuplicateEnquiry: could not copy image", { path, dest, error: String(error) });
        continue;
      }
    }
    if (!copied.includes(dest)) copied.push(dest);
  }
  return copied;
}

async function readEnquiry(
  db: FirebaseFirestore.Firestore,
  id: string,
): Promise<{ data: Doc | undefined; trashed: boolean }> {
  const snap = await db.collection("enquiries").doc(id).get();
  if (snap.exists) return { data: snap.data() as Doc, trashed: false };
  const trash = await db.collection("enquiries_trash").doc(id).get();
  return { data: undefined, trashed: trash.exists };
}

async function copySubcollections(
  db: FirebaseFirestore.Firestore,
  sourceId: string,
  targetId: string,
): Promise<void> {
  const sourceRef = db.collection("enquiries").doc(sourceId);
  const targetRef = db.collection("enquiries").doc(targetId);
  for (const name of COPIED_SUBCOLLECTIONS) {
    const snap = await sourceRef.collection(name).get();
    // Deterministic ids: a retry overwrites instead of duplicating.
    for (let i = 0; i < snap.docs.length; i += BATCH_LIMIT) {
      const batch = db.batch();
      for (const doc of snap.docs.slice(i, i + BATCH_LIMIT)) {
        batch.set(targetRef.collection(name).doc(`merged_${sourceId}_${doc.id}`), {
          ...doc.data(),
          mergedFrom: sourceId,
        });
      }
      await batch.commit();
    }
  }
}

async function repointMergedChildren(
  db: FirebaseFirestore.Firestore,
  sourceId: string,
  targetId: string,
  caller: Caller,
): Promise<number> {
  const snap = await db.collection("enquiries").where("mergedInto", "==", sourceId).get();
  let repointed = 0;
  for (let i = 0; i < snap.docs.length; i += BATCH_LIMIT) {
    const batch = db.batch();
    for (const doc of snap.docs.slice(i, i + BATCH_LIMIT)) {
      if (doc.id === targetId) continue;
      batch.update(doc.ref, {
        mergedInto: targetId,
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: caller.uid,
      });
      repointed++;
    }
    await batch.commit();
  }
  return repointed;
}

/** Core of the callable; exported for emulator tests. */
export async function mergeDuplicateEnquiries(
  db: FirebaseFirestore.Firestore,
  input: { sourceId: string; targetId: string },
  caller: Caller,
  deps: { copyImage?: CopyImage } = {},
): Promise<MergeResult> {
  const { sourceId, targetId } = input;
  validateMergeIds(sourceId, targetId);
  const enquiries = db.collection("enquiries");
  const sourceRef = enquiries.doc(sourceId);
  const targetRef = enquiries.doc(targetId);

  // Cheap pre-check, so a refused merge copies nothing.
  const [pre, preTarget] = await Promise.all([readEnquiry(db, sourceId), readEnquiry(db, targetId)]);
  const preGuard = checkMergeGuards({
    sourceId,
    targetId,
    source: pre.data,
    target: preTarget.data,
    sourceTrashed: pre.trashed,
    targetTrashed: preTarget.trashed,
  });

  // Idempotent copies first: if anything below fails the source is not yet closed, and a retry is safe.
  await copySubcollections(db, sourceId, targetId);
  const copiedImagePaths = preGuard.alreadyMerged
    ? []
    : await copySourceImages(pre.data, preTarget.data, targetId, deps.copyImage ?? copyInDefaultBucket);

  const summaryRef = (id: string) => enquiries.doc(id).collection("financial").doc("summary");
  const result: MergeResult = {
    sourceId,
    targetId,
    alreadyMerged: preGuard.alreadyMerged,
    notesMerged: false,
    imagesAdded: 0,
    functionsAdded: 0,
    money: "none",
    repointed: 0,
    remindersSkipped: 0,
  };

  if (!preGuard.alreadyMerged) {
    await db.runTransaction(async (tx) => {
      const [sourceSnap, targetSnap, sourceSummary, targetSummary] = await Promise.all([
        tx.get(sourceRef),
        tx.get(targetRef),
        tx.get(summaryRef(sourceId)),
        tx.get(summaryRef(targetId)),
      ]);
      const source = sourceSnap.exists ? (sourceSnap.data() as Doc) : undefined;
      const target = targetSnap.exists ? (targetSnap.data() as Doc) : undefined;
      // Re-checked inside the transaction (someone may have changed either doc meanwhile).
      const guard = checkMergeGuards({ sourceId, targetId, source, target });
      if (guard.alreadyMerged || !source || !target) {
        result.alreadyMerged = true;
        return;
      }

      const history = (enquiryId: string, field: string, oldValue: unknown, newValue: unknown, sub = "history") => {
        tx.set(enquiries.doc(enquiryId).collection(sub).doc(), {
          field_changed: field,
          old_value: truncate(oldValue ?? null),
          new_value: truncate(newValue ?? null),
          user_id: caller.uid,
          user_email: caller.email ?? "unknown",
          timestamp: FieldValue.serverTimestamp(),
        });
      };

      // ---- Money
      const plan = planMoneyMerge(
        moneyOf(source, sourceSummary.exists ? (sourceSummary.data() as Doc) : undefined),
        moneyOf(target, targetSummary.exists ? (targetSummary.data() as Doc) : undefined),
      );
      result.money = plan.action;

      // ---- Notes (source notes and, when both have money, the source amounts)
      const sourceNotes = enquiryNotesOf(source);
      const targetNotes = enquiryNotesOf(target);
      const createdAt = toDate(source.createdAt);
      const customerName = str(source.customerName) ?? "Customer";
      const noteParts: string[] = [];
      if (sourceNotes) noteParts.push(mergeNote({ customerName, sourceCreatedAt: createdAt, notes: sourceNotes }));
      if (plan.action === "note") {
        noteParts.push(mergeNote({ customerName, sourceCreatedAt: createdAt, notes: plan.text }));
      }
      const newTargetNotes =
        noteParts.length === 0 ? null : [...(targetNotes ? [targetNotes] : []), ...noteParts].join("\n\n");

      // ---- Functions
      const added = functionsToAdd(source, target);
      const mergedFunctions = mergedFunctionFields(target, added);

      // ---- Images: Storage files were copied into the target's folder (imagePaths);
      // legacy URLs that aren't Firebase Storage links are carried over as URLs.
      const targetSources = enquiryImageSources(target);
      const targetImageCount = targetSources.paths.length + targetSources.urlsWithoutPath.length;
      const newImagePaths = copiedImagePaths.filter((p) => !targetSources.paths.includes(p));
      const newImages = enquiryImageSources(source).urlsWithoutPath.filter(
        (url) => !targetSources.urlsWithoutPath.includes(url),
      );
      const imagesAdded = newImagePaths.length + newImages.length;

      // ---- Target
      const targetUpdate: Doc = {
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: caller.uid,
      };
      if (newTargetNotes) {
        targetUpdate.notes = newTargetNotes;
        targetUpdate.description = newTargetNotes;
      }
      if (mergedFunctions) Object.assign(targetUpdate, mergedFunctions.fields);
      if (newTargetNotes || mergedFunctions) {
        Object.assign(
          targetUpdate,
          searchIndexFields({
            customerName: str(target.customerName) ?? "",
            customerPhone: str(target.customerPhone),
            customerEmail: str(target.customerEmail),
            notes: newTargetNotes ?? targetNotes,
            functions: mergedFunctions?.functions ?? realFunctionsOf(target),
          }),
        );
      }
      if (newImagePaths.length > 0) targetUpdate.imagePaths = FieldValue.arrayUnion(...newImagePaths);
      if (newImages.length > 0) targetUpdate.images = FieldValue.arrayUnion(...newImages);
      tx.update(targetRef, targetUpdate);

      if (plan.action === "copy") {
        tx.set(
          summaryRef(targetId),
          { ...plan.fields, updatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
      }

      // ---- Source
      const closedLost = "closed_lost" as const;
      const oldStatus = enquiryStatusOf(source) ?? str(source.statusValue) ?? "new";
      tx.update(sourceRef, {
        statusValue: closedLost,
        statusLabel: statusLabel(closedLost),
        statusUpdatedAt: FieldValue.serverTimestamp(),
        statusUpdatedBy: caller.uid,
        eventStatus: FieldValue.delete(),
        status: FieldValue.delete(),
        status_slug: FieldValue.delete(),
        ...(source.lostAt == null ? { lostAt: FieldValue.serverTimestamp() } : {}),
        lostReason: "duplicate",
        lostReasonNote: null,
        mergedInto: targetId,
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: caller.uid,
      });

      // ---- History
      if (oldStatus !== closedLost) history(sourceId, "statusValue", oldStatus, closedLost);
      history(sourceId, "lostReason", source.lostReason ?? null, "duplicate");
      history(sourceId, "mergedInto", null, targetId);
      history(targetId, "mergedFrom", null, sourceId);
      if (newTargetNotes) history(targetId, "notes", targetNotes, newTargetNotes);
      if (imagesAdded > 0) history(targetId, "images", targetImageCount, targetImageCount + imagesAdded);
      if (added.length > 0) {
        history(
          targetId,
          "functions",
          realFunctionsOf(target).length,
          realFunctionsOf(target).length + added.length,
        );
      }
      if (plan.action === "copy") {
        for (const key of AMOUNT_FIELDS) {
          if (plan.fields[key] != null) history(targetId, key, null, plan.fields[key], "financial_history");
        }
      }

      result.notesMerged = newTargetNotes != null;
      result.imagesAdded = imagesAdded;
      result.functionsAdded = added.length;
    });
  }

  // Idempotent cleanup: a retry after a partial failure re-runs only these.
  result.repointed = await repointMergedChildren(db, sourceId, targetId, caller);
  result.remindersSkipped = await skipPendingReminders(db, { enquiryId: sourceId }, "merged", caller.uid);

  logger.info("mergeDuplicateEnquiry", { ...result, by: caller.uid });
  return result;
}

export const mergeDuplicateEnquiry = onCall<{ sourceId?: unknown; targetId?: unknown }, Promise<MergeResult>>(
  {
    cors: true,
    region: "asia-south1",
    enforceAppCheck: false,
    timeoutSeconds: 120,
  },
  async (request) => {
    const db = getFirestore();
    const caller = await requireActiveAdmin(db, request.auth?.uid);
    await enforceRateLimit(db, caller.uid, "mergeDuplicateEnquiry", RATE_LIMITS.mergeDuplicateEnquiry);
    const sourceId = typeof request.data?.sourceId === "string" ? request.data.sourceId.trim() : "";
    const targetId = typeof request.data?.targetId === "string" ? request.data.targetId.trim() : "";
    const token = request.auth?.token as { email?: string } | undefined;
    return mergeDuplicateEnquiries(db, { sourceId, targetId }, { uid: caller.uid, email: token?.email ?? null });
  },
);
