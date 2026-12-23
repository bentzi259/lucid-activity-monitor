import { MAX_BODY_BYTES, validateReport } from "./schema";
import type { ReportStore, StoreEnv } from "./store";

export { ReportStore } from "./store";

export interface Env extends StoreEnv {
  REPORT_STORE: DurableObjectNamespace<ReportStore>;
  /** "1" = kill switch: every request gets 410 and the app stops sending. */
  DISABLED?: string;
}

const json = (status: number, body: object) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (env.DISABLED === "1") return json(410, { error: "disabled" });

    const url = new URL(request.url);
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
    const stub = env.REPORT_STORE.get(env.REPORT_STORE.idFromName("global"));
    const result = await stub.ingest(report, ip, Date.now());
    if (result === "rate_limited") return json(429, { error: "rate limited" });
    return json(202, { ok: true });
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
