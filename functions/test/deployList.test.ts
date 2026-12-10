import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync } from "node:fs";
import { join } from "node:path";

const ROOT = process.cwd();
const SRC = join(ROOT, "src");
const CF_FACTORY = /^(onCall|onRequest|onSchedule|onDocument\w*|onTaskDispatched|onMessagePublished|onObject\w*)$/;

/** Name of the firebase-functions factory a `export const NAME = factory(...)` uses, if any. */
function factoryOf(source: string, name: string): string | undefined {
  const re = new RegExp(`^export const ${name}\\s*(?::[^=]+)?=\\s*([A-Za-z_]\\w*)`, "m");
  return re.exec(source)?.[1];
}

/** Cloud Function names exported by src/index.ts (direct definitions and re-exports). */
function exportedCloudFunctions(): string[] {
  const index = readFileSync(join(SRC, "index.ts"), "utf8");
  const names = new Set<string>();

  for (const m of index.matchAll(/^export const (\w+)/gm)) {
    const factory = factoryOf(index, m[1]);
    if (factory && CF_FACTORY.test(factory)) names.add(m[1]);
  }

  for (const m of index.matchAll(/^export\s*\{([^}]*)\}\s*from\s*["']\.\/([\w/]+)["']/gm)) {
    const modulePath = join(SRC, `${m[2]}.ts`);
    assert.ok(existsSync(modulePath), `re-export source missing: ${modulePath}`);
    const moduleSource = readFileSync(modulePath, "utf8");
    for (const raw of m[1].split(",")) {
      const spec = raw.trim();
      if (!spec) continue;
      const [local, alias] = spec.split(/\s+as\s+/);
      const factory = factoryOf(moduleSource, local.trim());
      if (factory && CF_FACTORY.test(factory)) names.add((alias ?? local).trim());
    }
  }
  return [...names].sort();
}

/** Function names in `scripts.deploy` (`firebase deploy --only functions:a,functions:b`). */
function deployListFunctions(): string[] {
  const pkg = JSON.parse(readFileSync(join(ROOT, "package.json"), "utf8"));
  const deploy: string = pkg.scripts?.deploy ?? "";
  const only = /--only\s+(\S+)/.exec(deploy)?.[1] ?? "";
  return only
    .split(",")
    .map((t) => t.trim())
    .filter((t) => t.startsWith("functions:"))
    .map((t) => t.slice("functions:".length))
    .sort();
}

describe("deploy list", () => {
  const exported = exportedCloudFunctions();
  const deployed = deployListFunctions();

  it("finds Cloud Functions in index.ts and ignores helper exports", () => {
    assert.ok(exported.length > 10, `only found ${exported.length} exports`);
    assert.ok(exported.includes("inviteUser"));
    assert.ok(exported.includes("onEnquiryWrittenNotify"));
    assert.ok(!exported.includes("privateProfileRef"));
  });

  it("every exported Cloud Function is in scripts.deploy", () => {
    const missing = exported.filter((n) => !deployed.includes(n));
    assert.deepEqual(missing, [], `add to functions/package.json scripts.deploy: ${missing.join(", ")}`);
  });

  it("scripts.deploy lists only exported Cloud Functions", () => {
    const extra = deployed.filter((n) => !exported.includes(n));
    assert.deepEqual(extra, [], `not exported from src/index.ts: ${extra.join(", ")}`);
  });

  it("scripts.deploy has no duplicates", () => {
    assert.equal(new Set(deployed).size, deployed.length);
  });
});
