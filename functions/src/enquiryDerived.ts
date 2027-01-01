/**
 * Fields of an enquiry the server keeps in step with the rest of the document:
 *
 * - `nameSearch`: lowercase prefixes of every word of the customer name after the
 *   first, so searching "sharma" finds "Priya Sharma" (the first word and the full
 *   name are already covered by the prefix query on `customerNameLower`);
 * - `assigneeName`: name of the current assignee, shown on search rows.
 *
 * Written by the enquiry trigger and a one-time backfill. `updatedAt` is left alone:
 * nothing the user would call an edit has happened. Loop-safe: a write is only
 * planned when a value differs.
 */

import { logger } from "firebase-functions/v2";
import { FieldValue } from "firebase-admin/firestore";

export const NAME_SEARCH_MIN_CHARS = 2;
export const NAME_SEARCH_MAX_CHARS = 15;
const MAX_WORDS = 6;
const BACKFILL_PAGE = 300;
const STATE_DOC = "derived_state";

function str(raw: unknown): string | null {
  return typeof raw === "string" && raw.trim() ? raw.trim() : null;
}

/** Lowercase words of a name; punctuation such as "(Blr)" or "K." is dropped. */
export function nameWords(name: unknown): string[] {
  return (str(name) ?? "")
    .toLowerCase()
    .split(/[^\p{L}\p{M}\p{N}]+/u)
    .filter(Boolean);
}

/** Prefixes (2–15 letters) of every word but the first, without repeats. */
export function nameSearchPrefixes(name: unknown): string[] {
  const out = new Set<string>();
  for (const word of nameWords(name).slice(1, MAX_WORDS + 1)) {
    const chars = Array.from(word);
    const max = Math.min(chars.length, NAME_SEARCH_MAX_CHARS);
    for (let n = NAME_SEARCH_MIN_CHARS; n <= max; n++) out.add(chars.slice(0, n).join(""));
  }
  return [...out];
}

function sameList(raw: unknown, expected: readonly string[]): boolean {
  const current = Array.isArray(raw) ? raw : [];
  return current.length === expected.length && expected.every((v, i) => current[i] === v);
}

export type DerivedPlan = {
  nameSearch: string[] | null;
  /** uid whose name must be looked up, "clear" = remove the name, null = nothing to do. */
  assignee: { uid: string } | "clear" | null;
};

/** What is out of step after a write. Pure. */
export function planDerivedFields(
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData,
): DerivedPlan {
  const prefixes = nameSearchPrefixes(after.customerName);
  const uid = str(after.assignedTo);
  const storedName = str(after.assigneeName);
  const assigneeChanged = before !== undefined && str(before.assignedTo) !== uid;
  let assignee: DerivedPlan["assignee"] = null;
  if (uid && (assigneeChanged || !storedName)) assignee = { uid };
  else if (!uid && storedName) assignee = "clear";
  return {
    nameSearch: sameList(after.nameSearch, prefixes) ? null : prefixes,
    assignee,
  };
}

async function derivedUpdates(
  db: FirebaseFirestore.Firestore,
  plan: DerivedPlan,
  after: FirebaseFirestore.DocumentData,
): Promise<Record<string, unknown>> {
  const fields: Record<string, unknown> = {};
  if (plan.nameSearch) fields.nameSearch = plan.nameSearch;
  if (plan.assignee === "clear") {
    fields.assigneeName = FieldValue.delete();
  } else if (plan.assignee) {
    const name = str((await db.collection("users").doc(plan.assignee.uid).get()).get("name"));
    if (name && name !== str(after.assigneeName)) fields.assigneeName = name;
  }
  return fields;
}

/** Trigger core. Returns the names of the fields written. */
export async function syncDerivedFields(
  db: FirebaseFirestore.Firestore,
  enquiryId: string,
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined,
): Promise<string[]> {
  if (!after) return [];
  const fields = await derivedUpdates(db, planDerivedFields(before, after), after);
  const names = Object.keys(fields);
  if (names.length > 0) await db.collection("enquiries").doc(enquiryId).update(fields);
  return names;
}

/**
 * One-time fill of `nameSearch` for enquiries saved before it existed, run from the
 * scheduled auto-close job so no manual migration is needed. `assigneeName` is fixed by
 * the trigger these writes fire.
 */
export async function backfillNameSearch(db: FirebaseFirestore.Firestore): Promise<number> {
  const stateRef = db.collection("app_config").doc(STATE_DOC);
  if ((await stateRef.get()).get("nameSearchBackfilledAt")) return 0;
  let written = 0;
  let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
  while (true) {
    let query = db.collection("enquiries").orderBy("__name__").limit(BACKFILL_PAGE);
    if (last) query = query.startAfter(last);
    const page = await query.get();
    const batch = db.batch();
    let pending = 0;
    for (const doc of page.docs) {
      const prefixes = nameSearchPrefixes(doc.get("customerName"));
      if (sameList(doc.get("nameSearch"), prefixes)) continue;
      batch.update(doc.ref, { nameSearch: prefixes });
      pending += 1;
    }
    if (pending > 0) await batch.commit();
    written += pending;
    if (page.size < BACKFILL_PAGE) break;
    last = page.docs[page.docs.length - 1];
  }
  await stateRef.set(
    { nameSearchBackfilledAt: FieldValue.serverTimestamp(), nameSearchBackfilled: written },
    { merge: true },
  );
  logger.info("enquiryDerived: nameSearch backfilled", { written });
  return written;
}
