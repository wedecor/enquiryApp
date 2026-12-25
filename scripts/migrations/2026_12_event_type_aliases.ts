#!/usr/bin/env tsx
/**
 * Merge regional / transliteration aliases onto dropdowns/event_types/items.
 * Does not change label, value, active, or order. Re-runnable.
 *
 * DEFAULT IS DRY-RUN. Prints every planned change; writes nothing unless `--apply`.
 *
 * Usage:
 *   npx tsx scripts/migrations/2026_12_event_type_aliases.ts
 *   npx tsx scripts/migrations/2026_12_event_type_aliases.ts --apply
 */

import "dotenv/config";
import { pathToFileURL } from "node:url";
import { adminDb } from "../lib/adminApp.js";

const apply = process.argv.includes("--apply");

/** Canonical stored value → aliases. `housewarming` permanently covers the old website fallback. */
export const EVENT_TYPE_ALIASES: Record<string, readonly string[]> = {
  valima: ["walima", "waleema", "valimah"],
  mehendi: ["mehndi", "mehandi", "henna"],
  nikah: ["nikaah", "nikkah"],
  aqiqah: ["akika", "aqeeqa", "aqeeqah"],
  haldi: ["halad", "pithi", "turmeric"],
  baby_shower: ["seemantham", "godh bharai", "godbharai", "valaikappu", "shrimantham"],
  naming_ceremony: ["namakaran", "cradle ceremony", "barsa"],
  annaprashan: ["annaprasana", "rice ceremony"],
  half_saree: ["langa voni", "ritu kala samskara", "pattu langa"],
  house_warming: ["griha pravesh", "grihapravesham", "housewarming"],
  thread_ceremony: ["upanayanam", "janeu", "munji"],
  mundan_ceremony: ["mundan", "chudakarana"],
  baat_pakki: ["baat pakki", "batpakki"],
  roka: ["rokha", "roka ceremony"],
};

export function normalizeAlias(raw: string): string {
  return raw.trim().toLowerCase();
}

export function mergeAliases(existing: unknown, incoming: readonly string[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  const push = (raw: unknown) => {
    if (typeof raw !== "string") return;
    const alias = normalizeAlias(raw);
    if (!alias || seen.has(alias)) return;
    seen.add(alias);
    out.push(alias);
  };
  if (Array.isArray(existing)) {
    for (const item of existing) push(item);
  }
  for (const item of incoming) push(item);
  return out;
}

export function aliasesEqual(a: readonly string[], b: readonly string[]): boolean {
  return a.length === b.length && a.every((value, i) => value === b[i]);
}

type Item = {
  id: string;
  value: string;
  aliases: string[];
};

function itemValue(id: string, data: Record<string, unknown>): string {
  return typeof data.value === "string" && data.value.trim() ? data.value.trim() : id;
}

function findItem(items: Item[], canonical: string): Item | undefined {
  const key = canonical.toLowerCase();
  return items.find((item) => item.value.toLowerCase() === key || item.id.toLowerCase() === key);
}

export function aliasCollisions(
  items: readonly { value: string; aliases: readonly string[] }[],
): string[] {
  const hits: string[] = [];
  const valueOwner = new Map<string, string>();
  for (const item of items) {
    valueOwner.set(item.value.trim().toLowerCase(), item.value);
  }
  const aliasOwner = new Map<string, string>();
  for (const item of items) {
    for (const alias of item.aliases) {
      const key = normalizeAlias(alias);
      if (!key) continue;
      const valueHit = valueOwner.get(key);
      if (valueHit && valueHit.toLowerCase() !== item.value.toLowerCase()) {
        hits.push(`alias "${alias}" on ${item.value} collides with value ${valueHit}`);
      }
      const previous = aliasOwner.get(key);
      if (previous && previous.toLowerCase() !== item.value.toLowerCase()) {
        hits.push(`alias "${alias}" is on both ${previous} and ${item.value}`);
      } else {
        aliasOwner.set(key, item.value);
      }
    }
  }
  return hits;
}

async function main() {
  const db = adminDb();
  console.log(apply ? "=== APPLY MODE ===" : "=== DRY RUN (pass --apply to write) ===");

  const snap = await db.collection("dropdowns").doc("event_types").collection("items").get();
  const items: Item[] = snap.docs.map((doc) => {
    const data = doc.data();
    return {
      id: doc.id,
      value: itemValue(doc.id, data),
      aliases: mergeAliases(data.aliases, []),
    };
  });

  const planned: { id: string; value: string; from: string[]; to: string[] }[] = [];
  const missing: string[] = [];

  for (const [canonical, aliases] of Object.entries(EVENT_TYPE_ALIASES)) {
    const item = findItem(items, canonical);
    if (!item) {
      missing.push(canonical);
      console.log(`MISSING  ${canonical}  (no matching item; skipped)`);
      continue;
    }
    const next = mergeAliases(item.aliases, aliases);
    if (aliasesEqual(item.aliases, next)) {
      console.log(`UNCHANGED  ${item.value}  aliases=${JSON.stringify(next)}`);
      continue;
    }
    planned.push({ id: item.id, value: item.value, from: item.aliases, to: next });
    console.log(
      `CHANGE  ${item.value}  ${JSON.stringify(item.aliases)} → ${JSON.stringify(next)}`,
    );
  }

  const after = items.map((item) => {
    const change = planned.find((p) => p.id === item.id);
    return { value: item.value, aliases: change ? change.to : item.aliases };
  });
  const collisions = aliasCollisions(after);
  if (collisions.length === 0) {
    console.log("collisions: none");
  } else {
    console.log(`collisions: ${collisions.length}`);
    for (const hit of collisions) console.log(`  ${hit}`);
  }

  console.log(`planned changes: ${planned.length}; missing items: ${missing.length}`);

  if (!apply) return;
  if (planned.length === 0) {
    console.log("Nothing to write.");
    return;
  }

  const batch = db.batch();
  const col = db.collection("dropdowns").doc("event_types").collection("items");
  for (const change of planned) {
    batch.update(col.doc(change.id), { aliases: change.to });
  }
  await batch.commit();
  console.log(`Applied. updated=${planned.length}`);
}

const isDirectRun = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isDirectRun) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
