import { type EventBatch, type EventSink, type EventT } from "./events";

const COLS = [
  "day", "kind", "install_id", "app_version", "build", "macos", "family", "chip", "helper", "motion", "picture", "appearance",
  "battery", "cpu_p", "cpu_e", "gpu_cores", "page", "feature", "metric", "bucket", "subsystem", "category", "code", "level", "n",
] as const;
const INSERT = `INSERT INTO events (${COLS.join(",")}) VALUES (${COLS.map(() => "?").join(",")})`;

export const utcDay = (ms: number) => new Date(ms).toISOString().slice(0, 10);

/** The row for one validated event, in COLS order. The day is the server's, never the app's. */
export function toRow(b: EventBatch, e: EventT, nowMs: number): (string | number | null)[] {
  const r: Record<string, string | number | null> = {
    day: utcDay(nowMs), kind: e.t, install_id: b.installId, app_version: b.appVersion, build: b.build, macos: b.macOS,
  };
  switch (e.t) {
    case "daily": Object.assign(r, { family: e.family, chip: e.chip, helper: e.helper, motion: e.motion, picture: e.picture, appearance: e.appearance, battery: e.battery ? 1 : 0, cpu_p: e.cpuP, cpu_e: e.cpuE, gpu_cores: e.gpuCores }); break;
    case "page": r.page = e.page; break;
    case "feature": r.feature = e.feature; break;
    case "perf": r.metric = e.metric; r.bucket = e.bucket; break;
    case "log": Object.assign(r, { subsystem: e.subsystem, category: e.category, code: e.code, level: e.level, n: e.count }); break;
  }
  return COLS.map((c) => r[c] ?? null);
}

/** Usage statistics in D1 (jurisdiction "eu"). One D1 batch per request = one round trip, atomic. */
export function d1Sink(db: D1Database, now: () => number = Date.now): EventSink {
  return {
    async write(b, events) {
      const t = now();
      await db.batch(events.map((e) => db.prepare(INSERT).bind(...toRow(b, e, t))));
    },
  };
}

/** Deletes rows older than `days` days (called by the daily cron). Returns the number of rows deleted. */
export async function purgeOlderThan(db: D1Database, nowMs: number, days: number): Promise<number> {
  const cutoff = utcDay(nowMs - days * 86_400_000);
  const r = await db.prepare("DELETE FROM events WHERE day < ?").bind(cutoff).run();
  return r.meta.changes ?? 0;
}
