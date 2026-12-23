import { SELF, env, runInDurableObject } from "cloudflare:test";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import worker from "../src/index";
import { pemToPkcs8 } from "../src/github";
import { LIMITS, networkPrefix } from "../src/store";

const DAY = 86_400_000;
const T0 = Date.UTC(2026, 11, 1, 12, 0, 0);

const uuid = (n: number) => `00000000-0000-4000-8000-${n.toString(16).padStart(12, "0")}`;
function report(over: Record<string, unknown> = {}) {
  return {
    appVersion: "0.9.0", build: 12, macOS: "26.1", model: "Mac15,6", chip: "m3", cpuP: 8, cpuE: 4, gpuCores: 10,
    hasBattery: true, fanCount: 0, missingSensors: ["fans"], kind: "crash", signature: "a".repeat(32),
    frames: [[uuid(99), 4096]], installId: uuid(1), timestamp: Math.floor(Date.now() / 1000), ...over,
  };
}
const post = (body: unknown, headers: Record<string, string> = {}) =>
  SELF.fetch("https://relay.test/v1/report", {
    method: "POST", headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

// ---- GitHub mock: counts calls, never touches the network.
let calls: { method: string; url: string; body?: any }[] = [];
let nextIssue = 100;
let realFetch: typeof fetch;
beforeEach(() => {
  calls = []; nextIssue = 100; realFetch = globalThis.fetch;
  globalThis.fetch = (async (input: any, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input.url;
    if (!url.startsWith("https://api.github.com")) return realFetch(input, init);
    const method = init?.method ?? "GET";
    calls.push({ method, url, body: init?.body ? JSON.parse(String(init.body)) : undefined });
    const j = (o: object, s = 200) => new Response(JSON.stringify(o), { status: s });
    if (url.endsWith("/installation")) return j({ id: 7 });
    if (url.endsWith("/access_tokens")) return j({ token: "tok", expires_at: new Date(Date.now() + 3600_000).toISOString() }, 201);
    if (method === "POST" && url.endsWith("/issues")) return j({ number: nextIssue++ }, 201);
    if (method === "PATCH") return j({});
    return j({}, 404);
  }) as typeof fetch;
});
afterEach(() => { globalThis.fetch = realFetch; });
const creates = () => calls.filter((c) => c.method === "POST" && c.url.endsWith("/issues"));
const updates = () => calls.filter((c) => c.method === "PATCH");

// Fresh store per test: each test uses its own object name by calling the DO through a unique id.
async function store() {
  const id = env.REPORT_STORE.newUniqueId();
  return env.REPORT_STORE.get(id);
}
const parse = async (r: Record<string, unknown>) => (await import("../src/schema")).validateReport(r, Math.floor(Date.now() / 1000)) as any;

describe("schema", () => {
  it("accepts a valid report", async () => expect((await post(report())).status).toBe(202));

  const bad: [string, Record<string, unknown>][] = [
    ["unknown field (free text)", { note: "my name is Bob" }],
    ["bad kind", { kind: "explosion" }],
    ["bad chip", { chip: "intel" }],
    ["bad sensor", { missingSensors: ["../../etc/passwd"] }],
    ["version with text", { appVersion: "1.0.0 <script>" }],
    ["model with text", { model: "Bob's MacBook" }],
    ["model with an arbitrary word", { model: "Slurword12,1" }],
    ["signature not hex", { signature: "zz".repeat(16) }],
    ["installId not uuid", { installId: "bob" }],
    ["frame path instead of uuid", { frames: [["/Volumes/bob/app", 1]] }],
    ["frames on a sensor report", { kind: "sensorFailure" }],
    ["too many frames", { frames: Array.from({ length: 33 }, () => [uuid(2), 1]) }],
    ["negative number", { cpuP: -1 }],
    ["float", { fanCount: 1.5 }],
    ["string for number", { build: "12" }],
    ["timestamp far in the past", { timestamp: 1000 }],
  ];
  for (const [name, over] of bad)
    it(`rejects: ${name}`, async () => expect((await post(report(over))).status).toBe(400));

  it("rejects a missing field", async () => {
    const r: any = report(); delete r.model;
    expect((await post(r)).status).toBe(400);
  });
  it("rejects arrays, non-JSON and bad UTF-8", async () => {
    expect((await post([report()])).status).toBe(400);
    expect((await post("not json")).status).toBe(400);
    expect((await SELF.fetch("https://relay.test/v1/report", { method: "POST", body: new Uint8Array([0x7b, 0xff, 0x7d]) })).status).toBe(400);
  });
  it("only POST /v1/report exists", async () => {
    expect((await SELF.fetch("https://relay.test/v1/report")).status).toBe(405);
    expect((await SELF.fetch("https://relay.test/other", { method: "POST", body: "{}" })).status).toBe(404);
  });
});

describe("size cap", () => {
  it("rejects bodies over 8 KB (declared length)", async () => {
    const r = await post(JSON.stringify(report()) + " ".repeat(9000));
    expect(r.status).toBe(413);
  });
  it("rejects over 8 KB even without content-length (streamed)", async () => {
    const big = new TextEncoder().encode(" ".repeat(9000));
    const stream = new ReadableStream({ start(c) { c.enqueue(big); c.close(); } });
    const r = await worker.fetch(
      new Request("https://relay.test/v1/report", { method: "POST", body: stream, duplex: "half" } as any),
      env as any,
    );
    expect(r.status).toBe(413);
  });
});

describe("kill switch", () => {
  it("DISABLED=1 answers 410 to everything", async () => {
    const e = { ...env, DISABLED: "1" } as any;
    for (const [url, init] of [["/v1/report", { method: "POST", body: JSON.stringify(report()) }], ["/", {}], ["/v1/report", {}]] as const) {
      const r = await worker.fetch(new Request("https://relay.test" + url, init as any), e);
      expect(r.status).toBe(410);
    }
    expect(calls.length).toBe(0);
  });
});

// A distinct /24 per n.
const net = (n: number, host = 1) => `10.${n >> 8}.${n & 255}.${host}`;

describe("dedupe threshold and issue content", () => {
  it("opens an issue only at >=3 distinct networks spanning >=24 h", async () => {
    const s = await store();
    const sig = "b".repeat(32);
    const r = async (n: number, day: number) => s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), T0 + day * DAY);
    await r(1, 0); await r(2, 0); await r(3, 0);          // 3 networks, same instant
    expect(creates().length).toBe(0);
    await r(1, 1);                                          // 24 h later -> opens
    expect(creates().length).toBe(1);
    const c = creates()[0];
    expect(c.body.labels).toEqual(["auto-report"]);
    expect(c.body.title).toMatch(/^\[auto-report\] crash [0-9a-f]{12}$/);
    expect(c.body.body).toContain("Mac15,6");
    expect(c.body.body).toContain("| `26.1` | 3 |");
  });

  it("a burst around UTC midnight does not satisfy the 2-day rule", async () => {
    const s = await store();
    const sig = "1a".repeat(16);
    const before = Date.UTC(2026, 11, 1, 23, 59, 0), after = Date.UTC(2026, 11, 2, 0, 1, 0);
    for (let n = 1; n <= 3; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), before);
    for (let n = 1; n <= 3; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), after);
    expect(creates().length).toBe(0);
  });

  it("many invented install IDs from one network never open an issue", async () => {
    const s = await store();
    const sig = "2b".repeat(16);
    for (let d = 0; d < 3; d++) for (let n = 1; n <= 8; n++)
      await s.ingest(await parse(report({ signature: sig, installId: uuid(d * 10 + n) })), net(7, n), T0 + d * DAY + n * 1000);
    expect(creates().length).toBe(0);
  });

  it("2 networks on many days never open an issue", async () => {
    const s = await store();
    for (let d = 0; d < 5; d++) for (const n of [1, 2]) await s.ingest(await parse(report({ signature: "c".repeat(32), installId: uuid(n) })), net(n), T0 + d * DAY);
    expect(creates().length).toBe(0);
  });

  it("duplicates from one network on one day are ignored", async () => {
    const s = await store();
    const rep = await parse(report({ signature: "d".repeat(32) }));
    expect(await s.ingest(rep, "7.7.7.1", T0)).toBe("stored");
    expect(await s.ingest(rep, "7.7.7.2", T0 + 1000)).toBe("duplicate");
  });

  it("updates ONE issue body with counts, no comments, and only when it changed", async () => {
    const s = await store();
    const sig = "e".repeat(32);
    const r = async (n: number, day: number, over = {}) => s.ingest(await parse(report({ signature: sig, installId: uuid(n), ...over })), net(n), T0 + day * DAY);
    await r(1, 0); await r(2, 0); await r(3, 1);
    expect(creates().length).toBe(1);
    await r(4, 1, { model: "Mac16,1" });
    expect(updates().length).toBe(1);
    expect(updates()[0].body.body).toContain("Mac16,1");
    expect(updates()[0].body.state).toBeUndefined();
    expect(calls.some((c) => c.url.includes("/comments"))).toBe(false);
    expect(creates().length).toBe(1);
  });

  it("reopens the issue when a newer build reports it again", async () => {
    const s = await store();
    const sig = "3c".repeat(16);
    const r = async (n: number, day: number, over = {}) => s.ingest(await parse(report({ signature: sig, installId: uuid(n), ...over })), net(n), T0 + day * DAY);
    await r(1, 0); await r(2, 0); await r(3, 1);
    await r(4, 1, { build: 99 });
    expect(updates()[0].body.state).toBe("open");
  });

  it("issue text contains no characters from outside validated fields", async () => {
    const s = await store();
    const sig = "f".repeat(32);
    for (let n = 1; n <= 3; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), T0 + (n === 3 ? DAY : 0));
    const body: string = creates()[0].body.body;
    expect(body).not.toMatch(/<script|\/Volumes\//);
    expect(body).toContain(`${uuid(99).toUpperCase()} +0x1000`);
  });
});

describe("network prefix", () => {
  it("IPv4 /24 and IPv6 /48", () => {
    expect(networkPrefix("1.2.3.4")).toBe(networkPrefix("1.2.3.200"));
    expect(networkPrefix("1.2.3.4")).not.toBe(networkPrefix("1.2.4.4"));
    expect(networkPrefix("2001:db8:aaaa:1::1")).toBe(networkPrefix("2001:db8:aaaa:ffff:1:2:3:4"));
    expect(networkPrefix("2001:db8:aaab::1")).not.toBe(networkPrefix("2001:db8:aaaa::1"));
    expect(networkPrefix("::ffff:1.2.3.9")).toBe(networkPrefix("1.2.3.4"));
    expect(networkPrefix("2001:db8::1")).toBe("2001:db8:0::/48");
  });
  it("the stored hash is keyed: it differs per salt and holds no raw address", async () => {
    const s = await store();
    await s.ingest(await parse(report({ signature: "4d".repeat(16) })), "203.0.113.9", T0);
    const dump = await runInDurableObject(s, (_i, st) => JSON.stringify(st.storage.sql.exec(`SELECT * FROM reports`).toArray()));
    expect(dump).not.toContain("203.0.113");
    const p = await runInDurableObject(s, (_i, st) => st.storage.sql.exec(`SELECT prefix FROM reports`).one().prefix as string);
    expect(p).toMatch(/^[0-9a-f]{24}$/);
    expect(p).not.toBe((await sha(`203.0.113.0/24`)).slice(0, 24));
  });
});
const sha = async (t: string) =>
  [...new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(t)))].map((b) => b.toString(16).padStart(2, "0")).join("");

describe("caps and abuse", () => {
  it("per-network rate limit", async () => {
    const s = await store();
    const results: string[] = [];
    for (let n = 0; n < LIMITS.prefixPerHour + 3; n++) results.push(await s.ingest(await parse(report({ signature: "1".repeat(32), installId: uuid(n + 1) })), "4.4.4.4", T0 + n));
    expect(results.filter((x) => x === "rate_limited").length).toBeGreaterThanOrEqual(3);
  });

  it("rotating addresses inside one IPv6 /48 does not escape the limit", async () => {
    const s = await store();
    let stored = 0;
    for (let n = 0; n < 200; n++) {
      const rep = await parse(report({ signature: n.toString(16).padStart(32, "0"), installId: uuid(n + 1) }));
      if ((await s.ingest(rep, `2001:db8:abcd:${n.toString(16)}::${n}`, T0 + n)) !== "rate_limited") stored++;
    }
    expect(stored).toBeLessThanOrEqual(LIMITS.prefixPerHour);
  });

  it("daily cap: at most 5 new issues per day", async () => {
    const s = await store();
    // Signatures seen from many networks, so the reserved slots are usable too.
    for (let k = 0; k < 8; k++) {
      const sig = k.toString(16).padStart(32, "a");
      for (let n = 1; n <= LIMITS.reservedMinPrefixes; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(100 * k + n), T0 + n);
      await s.ingest(await parse(report({ signature: sig, installId: uuid(99) })), net(100 * k + 99), T0 + DAY);
    }
    expect(creates().length).toBe(LIMITS.newIssuesPerDay);
  });

  it("reserved slots: weakly-supported signatures cannot use the last slots", async () => {
    const s = await store();
    const weak = LIMITS.newIssuesPerDay - LIMITS.reservedSlots;
    for (let k = 0; k < weak + 3; k++) {
      const sig = k.toString(16).padStart(32, "b");
      for (let n = 1; n <= 3; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(100 * k + n), T0 + n);
      await s.ingest(await parse(report({ signature: sig, installId: uuid(9) })), net(100 * k + 9), T0 + DAY);
    }
    expect(creates().length).toBe(weak);
    // A real, widespread crash still gets its issue.
    const sig = "c".repeat(32);
    for (let n = 1; n <= LIMITS.reservedMinPrefixes; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(5000 + n), T0 + n);
    await s.ingest(await parse(report({ signature: sig, installId: uuid(77) })), net(5077), T0 + DAY);
    expect(creates().length).toBe(weak + 1);
  });

  it("daily cap: at most 50 updates per day", async () => {
    const s = await store();
    const sig = "9".repeat(32);
    for (let n = 1; n <= 2; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), T0);
    await s.ingest(await parse(report({ signature: sig, installId: uuid(3) })), net(3), T0 + DAY);
    const day2 = T0 + 2 * DAY;
    for (let n = 4; n < 4 + 80; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), day2);
    expect(creates().length).toBe(1);
    expect(updates().length).toBe(LIMITS.updatesPerDay);
  });

  it("1,000 forged reports from ONE prefix open no issue", async () => {
    const s = await store();
    let seed = 99;
    const rnd = (n: number) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
    for (let i = 0; i < 1000; i++) {
      const rep = await parse(report({ signature: rnd(5).toString(16).padStart(32, "0"), installId: uuid(1 + rnd(1_000_000)) }));
      await s.ingest(rep, `10.0.0.${rnd(250)}`, T0 + (i % 3) * DAY + i);
    }
    expect(creates().length).toBe(0);
    expect(updates().length).toBe(0);
  });

  it("1,000 forged reports rotating addresses inside one IPv6 /48 open no issue", async () => {
    const s = await store();
    let seed = 7;
    const rnd = (n: number) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
    for (let i = 0; i < 1000; i++) {
      const rep = await parse(report({ signature: rnd(5).toString(16).padStart(32, "0"), installId: uuid(1 + rnd(1_000_000)) }));
      await s.ingest(rep, `2001:db8:1234:${rnd(65536).toString(16)}::${rnd(65536).toString(16)}`, T0 + (i % 3) * DAY + i);
    }
    expect(creates().length).toBe(0);
    expect(updates().length).toBe(0);
  });

  it("1,000 forged reports from many networks open at most 5 issues and make at most 50 updates per day", async () => {
    const s = await store();
    let seed = 12345;
    const rnd = (n: number) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
    const perDay: { creates: number; updates: number }[] = [];
    let sent = 0;
    for (let day = 0; day < 3; day++) {
      const c0 = creates().length, u0 = updates().length;
      for (let i = 0; i < (day === 2 ? 334 : 333); i++, sent++) {
        const sig = rnd(40).toString(16).padStart(32, "0");
        const rep = await parse(report({ signature: sig, installId: uuid(1 + rnd(300)), model: `Mac${14 + rnd(3)},${1 + rnd(9)}` }));
        await s.ingest(rep, `10.${rnd(250)}.${rnd(250)}.${rnd(250)}`, T0 + day * DAY + i);
      }
      perDay.push({ creates: creates().length - c0, updates: updates().length - u0 });
    }
    expect(sent).toBe(1000);
    for (const d of perDay) {
      expect(d.creates).toBeLessThanOrEqual(LIMITS.newIssuesPerDay);
      expect(d.updates).toBeLessThanOrEqual(LIMITS.updatesPerDay);
    }
    expect(creates().length).toBeGreaterThan(0); // the cap is what stops it, not a broken pipeline
  });

  it("raw reports are deleted after 30 days", async () => {
    const s = await store();
    const sig = "7".repeat(32);
    await s.ingest(await parse(report({ signature: sig, installId: uuid(1) })), "1.2.3.4", T0);
    const n = (day: string) => runInDurableObject(s, (_i, st) => st.storage.sql.exec(`SELECT count(*) c FROM reports WHERE day = ?`, day).one().c as number);
    expect(await n("2026-12-01")).toBe(1);
    await s.ingest(await parse(report({ signature: sig, installId: uuid(2) })), "1.2.4.5", T0 + 31 * DAY);
    expect(await n("2026-12-01")).toBe(0);
    expect(await n("2027-01-01")).toBe(1);
  });
});

describe("github app auth", () => {
  it("uses a JWT, then an installation token, never a personal token", async () => {
    const s = await store();
    const sig = "8".repeat(32);
    for (let n = 1; n <= 3; n++) await s.ingest(await parse(report({ signature: sig, installId: uuid(n) })), net(n), T0 + (n === 3 ? DAY : 0));
    const urls = calls.map((c) => `${c.method} ${c.url}`);
    expect(urls[0]).toContain("/repos/bentzi259/lucid-activity-monitor/installation");
    expect(urls[1]).toContain("POST https://api.github.com/app/installations/7/access_tokens");
    expect(urls[2]).toContain("POST https://api.github.com/repos/bentzi259/lucid-activity-monitor/issues");
  });
  it("wraps a PKCS#1 key into PKCS#8", async () => {
    const pk = await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign"]);
    const p8 = new Uint8Array((await crypto.subtle.exportKey("pkcs8", (pk as CryptoKeyPair).privateKey)) as ArrayBuffer);
    const p1 = p8.slice(26); // fixed 26-byte PKCS#8 header for RSA-2048
    const pem = `-----BEGIN RSA ${"PRIVATE"} KEY-----\n${btoa(String.fromCharCode(...p1))}\n-----END RSA ${"PRIVATE"} KEY-----`;
    expect([...pemToPkcs8(pem)]).toEqual([...p8]);
  });
});

// The app's report model is tested against this same file (Tests/LucidReportsTests/ReportSchemaTests.swift).
import sharedFixture from "./fixtures/report.valid.json";
import { validateReport } from "../src/schema";
describe("shared fixture with the app", () => {
  it("the file the app tests against is valid for the relay", () => {
    const r = validateReport(sharedFixture, sharedFixture.timestamp);
    expect(typeof r).toBe("object");
  });
});
