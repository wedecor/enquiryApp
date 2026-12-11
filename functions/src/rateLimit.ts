import { HttpsError } from "firebase-functions/v2/https";
import { Timestamp } from "firebase-admin/firestore";

/**
 * Fixed-window request counters in `rate_limits/{key}_{bucket}` (server-only;
 * firestore.rules denies every client read/write). `expireAt` is for a Firestore
 * TTL policy on `rate_limits.expireAt`, so old windows clean themselves up.
 */

export const RATE_LIMITS_COLLECTION = "rate_limits";

export type RateLimitOptions = { max: number; windowSec: number };

/** Per-caller limits for the callables (bucket name → limit). */
export const RATE_LIMITS = {
  searchEnquiries: { max: 60, windowSec: 60 },
  lookupCustomer: { max: 60, windowSec: 60 },
  approvedOnDate: { max: 60, windowSec: 60 },
  placesAutocomplete: { max: 60, windowSec: 60 },
  placeDetails: { max: 60, windowSec: 60 },
  mergeDuplicateEnquiry: { max: 20, windowSec: 60 },
  setReengagementPref: { max: 30, windowSec: 60 },
  /** Shared by inviteUser and adminUpdateUser. */
  userAdmin: { max: 20, windowSec: 60 },
  /**
   * Website lead webhook (server-to-server): per lead phoneNormalized, or email
   * when there is no phone. IP is useless — the caller is always the website host.
   */
  websiteLead: { max: 5, windowSec: 600 },
  /** Global safety cap across all website leads (same 10-minute window). */
  websiteLeadGlobal: { max: 200, windowSec: 600 },
} as const satisfies Record<string, RateLimitOptions>;

export const RATE_LIMIT_MESSAGE = "Too many requests, try again in a minute";

/** Doc ids can't contain "/" and stay readable; anything unusual becomes "_". */
export function rateLimitDocId(key: string, bucket: string): string {
  const safe = (s: string) => s.replace(/[^A-Za-z0-9._:-]/g, "_").slice(0, 200);
  return `${safe(key)}_${safe(bucket)}`;
}

/**
 * Counts one request for `key` in `bucket`. Returns false (and counts nothing)
 * when the current window already holds `max` requests.
 */
export async function consumeRateLimit(
  db: FirebaseFirestore.Firestore,
  key: string,
  bucket: string,
  { max, windowSec }: RateLimitOptions,
  now: Date = new Date(),
): Promise<boolean> {
  const ref = db.collection(RATE_LIMITS_COLLECTION).doc(rateLimitDocId(key, bucket));
  const nowMs = now.getTime();
  const windowMs = windowSec * 1000;
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const data = snap.data();
    const windowStartMs = typeof data?.windowStartMs === "number" ? data.windowStartMs : null;
    const count = typeof data?.count === "number" ? data.count : 0;
    if (windowStartMs === null || nowMs >= windowStartMs + windowMs || nowMs < windowStartMs) {
      tx.set(ref, {
        key,
        bucket,
        count: 1,
        windowStartMs: nowMs,
        expireAt: Timestamp.fromMillis(nowMs + windowMs),
      });
      return true;
    }
    if (count >= max) return false;
    tx.update(ref, { count: count + 1 });
    return true;
  });
}

/** Throws `resource-exhausted` when `uid` is over the limit for `bucket`. */
export async function enforceRateLimit(
  db: FirebaseFirestore.Firestore,
  uid: string,
  bucket: string,
  options: RateLimitOptions,
  now: Date = new Date(),
): Promise<void> {
  if (!(await consumeRateLimit(db, uid, bucket, options, now))) {
    throw new HttpsError("resource-exhausted", RATE_LIMIT_MESSAGE);
  }
}

/**
 * Client IP for an HTTPS function request. Google's front end appends the
 * connecting address as the LAST `X-Forwarded-For` entry; earlier entries are
 * whatever the caller sent, so they are ignored.
 */
export function clientIp(forwardedFor: string | string[] | undefined, fallback?: string): string {
  const header = Array.isArray(forwardedFor) ? forwardedFor.join(",") : forwardedFor ?? "";
  const parts = header.split(",").map((p) => p.trim()).filter(Boolean);
  return parts[parts.length - 1] || fallback || "unknown";
}
