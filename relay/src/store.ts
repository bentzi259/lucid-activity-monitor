import { DurableObject } from "cloudflare:workers";
import { GithubClient, type GithubEnv } from "./github";
import { issueBody, issueTitle, type Row } from "./issue";
import type { Report } from "./schema";

export interface StoreEnv extends GithubEnv {
  /** Worker secret used to key the network-prefix hash. If absent, a random salt is generated and kept in the store. */
  IP_SALT?: string;
}

export const LIMITS = {
  /** Distinct network prefixes (IPv4 /24, IPv6 /48) that must have reported a signature. */
  minPrefixes: 3,
  /** The first and last sighting must be at least this far apart (not "two UTC dates"). */
  minSpanSeconds: 86_400,
  newIssuesPerDay: 5,
  /** Of the daily issues, this many are kept for signatures seen from many prefixes, so spam cannot starve real crashes. */
  reservedSlots: 2,
  reservedMinPrefixes: 10,
  updatesPerDay: 50,
  prefixPerHour: 10,
  prefixPerDay: 30,
  retentionDays: 30,
  /** Usage statistics (/v1/events): same per-prefix idea, own counters. A client sends ~2 requests per hour at most; many Macs may share one network. */
  eventRequestsPerHour: 40,
  eventRequestsPerDay: 300,
  /** D1 free plan: 100,000 rows written a day, and every event costs 3 (the row and 2 indexes). Past this budget the Worker answers 429 instead of failing. */
  eventPointsPerDay: 25_000,
  statsRequestsPerHour: 120,
};

export type IngestResult = "stored" | "duplicate" | "rate_limited";

const DAY = 86_400_000;
/** Network prefix used for limits and for counting reporters: IPv4 /24, IPv6 /48. */
export function networkPrefix(ip: string): string {
  const v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}$/.exec(ip);
  if (v4) return `${v4[1]}.${v4[2]}.${v4[3]}.0/24`;
  if (ip.includes(":")) {
    const mapped = /^::ffff:(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$/i.exec(ip);
    if (mapped) return networkPrefix(mapped[1]);
    const [head, tail = ""] = ip.toLowerCase().split("::");
    const h = head ? head.split(":") : [];
    const t = tail ? tail.split(":") : [];
    const groups = ip.includes("::") ? [...h, ...Array(Math.max(0, 8 - h.length - t.length)).fill("0"), ...t] : h;
    return groups.slice(0, 3).map((g) => (g || "0").replace(/^0+(?=.)/, "")).join(":") + "::/48";
  }
  return "unknown";
}

async function hmacHex(secret: string, msg: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const d = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(msg));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

const dayOf = (ms: number) => new Date(ms).toISOString().slice(0, 10);

async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** One global Durable Object holds all state (SQLite-backed, free plan). Single-threaded by design. */
export class ReportStore extends DurableObject<StoreEnv> {
  private sql: SqlStorage;
  private gh: GithubClient;
  private chain: Promise<unknown> = Promise.resolve();

  constructor(ctx: DurableObjectState, env: StoreEnv) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.gh = new GithubClient(env);
    this.sql.exec(`CREATE TABLE IF NOT EXISTS reports (
      signature TEXT NOT NULL, install_id TEXT NOT NULL, prefix TEXT NOT NULL, day TEXT NOT NULL, ts INTEGER NOT NULL,
      kind TEXT, app_version TEXT, build INTEGER, macos TEXT, model TEXT, chip TEXT,
      cpu_p INTEGER, cpu_e INTEGER, gpu_cores INTEGER, has_battery INTEGER, fan_count INTEGER,
      missing TEXT, frames TEXT,
      PRIMARY KEY (signature, prefix, day))`);
    this.sql.exec(`CREATE TABLE IF NOT EXISTS issues (
      signature TEXT PRIMARY KEY, number INTEGER, body_hash TEXT, last_build INTEGER)`);
    this.sql.exec(`CREATE TABLE IF NOT EXISTS secrets (k TEXT PRIMARY KEY, v TEXT NOT NULL)`);
    // counters: ip hashes per hour/day and the global daily caps. Purged after 2 days.
    this.sql.exec(`CREATE TABLE IF NOT EXISTS counters (k TEXT PRIMARY KEY, day TEXT NOT NULL, n INTEGER NOT NULL)`);
  }

  /** Serialise ingests: GitHub calls await, and we must not open two issues for one signature. */
  ingest(report: Report, ip: string, nowMs: number): Promise<IngestResult> {
    const run = this.chain.then(() => this.doIngest(report, ip, nowMs));
    this.chain = run.catch(() => undefined);
    return run;
  }

  /** Rate limits for a statistics request of `points` events: per network prefix (hashed, never the raw IP) and one global daily budget. */
  async admitEvents(ip: string, points: number, nowMs: number): Promise<"ok" | "rate_limited"> {
    const day = dayOf(nowMs);
    await this.housekeeping(nowMs, day);
    const salt = this.salt();
    const dayHash = (await hmacHex(salt, `${day}|${networkPrefix(ip)}`)).slice(0, 24);
    const hour = new Date(nowMs).toISOString().slice(0, 13);
    if (this.bump(`evip:${dayHash}:${hour}`, day) > LIMITS.eventRequestsPerHour || this.bump(`evipd:${dayHash}`, day) > LIMITS.eventRequestsPerDay) return "rate_limited";
    if (this.bump(`evpts:${day}`, day, points) > LIMITS.eventPointsPerDay) return "rate_limited";
    return "ok";
  }

  async admitStats(ip: string, nowMs: number): Promise<"ok" | "rate_limited"> {
    const day = dayOf(nowMs);
    await this.housekeeping(nowMs, day);
    const h = (await hmacHex(this.salt(), `${day}|${networkPrefix(ip)}`)).slice(0, 24);
    return this.bump(`stip:${h}:${new Date(nowMs).toISOString().slice(0, 13)}`, day) > LIMITS.statsRequestsPerHour ? "rate_limited" : "ok";
  }

  private bump(key: string, day: string, by = 1): number {
    this.sql.exec(`INSERT INTO counters (k, day, n) VALUES (?, ?, ?) ON CONFLICT(k) DO UPDATE SET n = n + ?`, key, day, by, by);
    return this.sql.exec<{ n: number }>(`SELECT n FROM counters WHERE k = ?`, key).one().n;
  }
  private get(key: string): number {
    const r = this.sql.exec<{ n: number }>(`SELECT n FROM counters WHERE k = ?`, key).toArray();
    return r.length ? r[0].n : 0;
  }

  /** The Worker secret if set, else a random salt generated once and kept in this store. */
  private salt(): string {
    if (this.env.IP_SALT) return this.env.IP_SALT;
    const r = this.sql.exec<{ v: string }>(`SELECT v FROM secrets WHERE k = 'salt'`).toArray();
    if (r.length) return r[0].v;
    const v = [...crypto.getRandomValues(new Uint8Array(32))].map((b) => b.toString(16).padStart(2, "0")).join("");
    this.sql.exec(`INSERT INTO secrets VALUES ('salt', ?)`, v);
    return v;
  }

  private async doIngest(r: Report, ip: string, nowMs: number): Promise<IngestResult> {
    const day = dayOf(nowMs);
    await this.housekeeping(nowMs, day);

    // Limits are per network prefix, so one host rotating addresses inside its /48 (IPv6) or /24 (IPv4) gets no
    // extra budget. Only a keyed hash (HMAC with a secret) of the prefix is stored; the raw IP never is.
    const salt = this.salt();
    const prefix = (await hmacHex(salt, networkPrefix(ip))).slice(0, 24);
    const dayHash = (await hmacHex(salt, `${day}|${networkPrefix(ip)}`)).slice(0, 24);
    const hour = new Date(nowMs).toISOString().slice(0, 13);
    if (this.bump(`ip:${dayHash}:${hour}`, day) > LIMITS.prefixPerHour || this.bump(`ipd:${dayHash}`, day) > LIMITS.prefixPerDay) {
      return "rate_limited";
    }

    // The server's clock decides the day, never the client timestamp.
    const ins = this.sql.exec(
      `INSERT OR IGNORE INTO reports VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`,
      r.signature, r.installId, prefix, day, Math.floor(nowMs / 1000), r.kind, r.appVersion, r.build, r.macOS, r.model,
      r.chip, r.cpuP, r.cpuE, r.gpuCores, r.hasBattery ? 1 : 0, r.fanCount, JSON.stringify(r.missingSensors),
      JSON.stringify(r.frames),
    );
    if (ins.rowsWritten === 0) return "duplicate";

    await this.maybeSyncIssue(r.signature, r.kind, nowMs, day);
    return "stored";
  }

  private rows(signature: string): Row[] {
    return this.sql
      .exec<Record<string, any>>(`SELECT * FROM reports WHERE signature = ? ORDER BY ts`, signature)
      .toArray()
      .map((x) => ({
        signature: x.signature, installId: x.install_id, prefix: x.prefix, day: x.day, timestamp: x.ts, kind: x.kind,
        appVersion: x.app_version, build: x.build, macOS: x.macos, model: x.model, chip: x.chip,
        cpuP: x.cpu_p, cpuE: x.cpu_e, gpuCores: x.gpu_cores, hasBattery: !!x.has_battery, fanCount: x.fan_count,
        missingSensors: JSON.parse(x.missing), frames: JSON.parse(x.frames),
      }));
  }

  private async maybeSyncIssue(signature: string, kind: string, nowMs: number, day: string): Promise<void> {
    const rows = this.rows(signature);
    // Evidence a script cannot cheaply fake: distinct networks (not client-chosen install IDs), seen over >= 24 h.
    const prefixes = new Set(rows.map((r) => r.prefix)).size;
    const span = rows[rows.length - 1].timestamp - rows[0].timestamp;
    if (prefixes < LIMITS.minPrefixes || span < LIMITS.minSpanSeconds) return;

    const existing = this.sql
      .exec<{ number: number | null; body_hash: string | null; last_build: number | null }>(`SELECT number, body_hash, last_build FROM issues WHERE signature = ?`, signature)
      .toArray()[0];
    const newest = Math.max(...rows.map((r) => r.build));
    const body = issueBody(this.env.GITHUB_REPO, signature, rows, LIMITS.retentionDays);
    const hash = await sha256Hex(body);

    try {
      if (!existing || existing.number === null) {
        // The last slots are only for signatures reported from many networks.
        const cap = prefixes >= LIMITS.reservedMinPrefixes ? LIMITS.newIssuesPerDay : LIMITS.newIssuesPerDay - LIMITS.reservedSlots;
        if (this.get(`new:${day}`) >= cap) return;
        this.bump(`new:${day}`, day); // count the attempt, even if GitHub fails
        const number = await this.gh.createIssue(issueTitle(kind, signature), body, nowMs);
        this.sql.exec(`INSERT OR REPLACE INTO issues VALUES (?,?,?,?)`, signature, number, hash, newest);
      } else if (existing.body_hash !== hash) {
        if (this.get(`upd:${day}`) >= LIMITS.updatesPerDay) return;
        this.bump(`upd:${day}`, day);
        // A newer build than the one last synced means a closed issue has come back: reopen it.
        await this.gh.updateIssue(existing.number, body, nowMs, newest > (existing.last_build ?? 0));
        this.sql.exec(`UPDATE issues SET body_hash = ?, last_build = ? WHERE signature = ?`, hash, newest, signature);
      }
    } catch (e) {
      console.warn("github sync failed", String(e).slice(0, 80)); // will retry on the next report
    }
  }

  /** Deletes raw reports after 30 days and stale counters. Cheap, runs at most once per day. */
  private async housekeeping(nowMs: number, day: string): Promise<void> {
    if (this.get("hk") > 0 && this.sql.exec<{ day: string }>(`SELECT day FROM counters WHERE k = 'hk'`).one().day === day) return;
    const cutoff = Math.floor((nowMs - LIMITS.retentionDays * DAY) / 1000);
    this.sql.exec(`DELETE FROM reports WHERE ts < ?`, cutoff);
    const keepFrom = dayOf(nowMs - 2 * DAY);
    this.sql.exec(`DELETE FROM counters WHERE day < ? AND k != 'hk'`, keepFrom);
    this.sql.exec(`DELETE FROM issues WHERE signature NOT IN (SELECT DISTINCT signature FROM reports)`);
    this.sql.exec(`INSERT INTO counters (k, day, n) VALUES ('hk', ?, 1) ON CONFLICT(k) DO UPDATE SET day = excluded.day`, day);
  }
}
