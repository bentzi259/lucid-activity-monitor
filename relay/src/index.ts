import { d1Sink, purgeOlderThan } from "./d1sink";
import { MAX_EVENT_BODY_BYTES, validateEventBatch, type EventSink } from "./events";
import { QUERIES, RETENTION_DAYS, range, tokenOk } from "./stats";
import { MAX_BODY_BYTES, validateReport } from "./schema";
import type { ReportStore, StoreEnv } from "./store";

export { ReportStore } from "./store";

export interface Env extends StoreEnv {
  REPORT_STORE: DurableObjectNamespace<ReportStore>;
  /** "1" = kill switch: every request gets 410 and the app stops sending. */
  DISABLED?: string;
  /** D1 database (jurisdiction "eu") for usage statistics. */
  DB?: D1Database;
  /** Bearer token for GET /v1/stats/<name> (Worker secret). Unset = the stats endpoint does not exist. */
  STATS_TOKEN?: string;
  /** "eu" in production (wrangler.toml). Empty only in tests: workerd does not implement jurisdictions locally. */
  STORE_JURISDICTION?: string;
}

/** All state lives in the EU jurisdiction. The jurisdiction is part of the object id: it must be used from the first request on. */
function storeStub(env: Env) {
  const ns = env.STORE_JURISDICTION ? env.REPORT_STORE.jurisdiction(env.STORE_JURISDICTION as "eu") : env.REPORT_STORE;
  return ns.get(ns.idFromName("global"));
}

const json = (status: number, body: object) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

/** The storage backend for usage statistics (the one place to change). */
function sinkFor(env: Env): EventSink | null {
  return env.DB ? d1Sink(env.DB) : null;
}

async function handleStats(request: Request, env: Env, url: URL): Promise<Response> {
  if (!env.STATS_TOKEN || !env.DB) return json(404, { error: "not found" });
  if (request.method !== "GET") return json(405, { error: "method not allowed" });
  // Rate limit first (it also stops guessing the token): per network prefix, hashed.
  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";
  if ((await storeStub(env).admitStats(ip, Date.now())) !== "ok") return json(429, { error: "rate limited" });
  const m = /^Bearer (.{1,200})$/.exec(request.headers.get("authorization") ?? "");
  if (!m || !(await tokenOk(m[1], env.STATS_TOKEN))) return json(401, { error: "unauthorized" });
  const name = url.pathname.slice("/v1/stats/".length);
  if (!Object.hasOwn(QUERIES, name)) return json(404, { error: "unknown query" });
  const r = range(url, Date.now());
  if (typeof r === "string") return json(400, { error: r });
  const rows = await env.DB.prepare(QUERIES[name]).bind(r[0], r[1]).all();
  return json(200, rows.results);
}

async function handleEvents(request: Request, env: Env): Promise<Response> {
  if (request.method !== "POST") return json(405, { error: "method not allowed" });
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > MAX_EVENT_BODY_BYTES) return json(413, { error: "too large" });
  const buf = await readCapped(request, MAX_EVENT_BODY_BYTES);
  if (buf === null) return json(413, { error: "too large" });
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(buf));
  } catch {
    return json(400, { error: "invalid json" });
  }
  const batch = validateEventBatch(parsed);
  if (typeof batch === "string") return json(400, { error: "invalid events", field: batch.slice(0, 40) });
  const sink = sinkFor(env);
  if (!sink) return json(503, { error: "statistics store not configured" });

  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";
  const stub = storeStub(env);
  const admitted = await stub.admitEvents(ip, batch.events.length, Date.now());
  if (admitted !== "ok") return json(429, { error: "rate limited" });
  await sink.write(batch, batch.events);
  return json(202, { ok: true, accepted: batch.events.length });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (env.DISABLED === "1") return json(410, { error: "disabled" });

    const url = new URL(request.url);
    if (url.pathname === "/v1/events") return handleEvents(request, env);
    if (url.pathname.startsWith("/v1/stats/")) return handleStats(request, env, url);
    if (url.pathname !== "/v1/report") return json(404, { error: "not found" });
    if (request.method !== "POST") return json(405, { error: "method not allowed" });

    const declared = Number(request.headers.get("content-length") ?? "0");
    if (declared > MAX_BODY_BYTES) return json(413, { error: "too large" });
    // Read at most MAX_BODY_BYTES + 1 bytes so a lying or missing Content-Length cannot cost memory.
    const buf = await readCapped(request, MAX_BODY_BYTES);
    if (buf === null) return json(413, { error: "too large" });

    let parsed: unknown;
    try {
      parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(buf));
    } catch {
      return json(400, { error: "invalid json" });
    }
    const report = validateReport(parsed, Math.floor(Date.now() / 1000));
    if (typeof report === "string") return json(400, { error: "invalid report", field: report.slice(0, 40) });

    const ip = request.headers.get("cf-connecting-ip") ?? "unknown";
    const stub = storeStub(env);
    const result = await stub.ingest(report, ip, Date.now());
    if (result === "rate_limited") return json(429, { error: "rate limited" });
    return json(202, { ok: true });
  },
  /** Daily cron: statistics rows older than 90 days are deleted. */
  async scheduled(_event: ScheduledController, env: Env): Promise<void> {
    if (env.DB) await purgeOlderThan(env.DB, Date.now(), RETENTION_DAYS);
  },
} satisfies ExportedHandler<Env>;

async function readCapped(request: Request, max: number): Promise<Uint8Array | null> {
  if (!request.body) return new Uint8Array();
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let o = 0;
  for (const c of chunks) { out.set(c, o); o += c.length; }
  return out;
}
