// Strict usage-statistics schema for POST /v1/events. Same rules as the problem-report schema: every value is a
// number in a fixed range or one of a fixed list of words. There is NO free-text field, so nothing a user (or an
// attacker) types can reach the data set. The Swift side (Sources/LucidReports/TelemetryEvent.swift) mirrors these
// lists exactly; a Swift test reads this file and fails if the two differ.

export const FAMILIES = ["macbookpro", "macbookair", "macmini", "macstudio", "imac", "macpro", "vm", "other"] as const;
export const CHIPS = ["m1", "m2", "m3", "m4", "m5", "other"] as const;
export const HELPER_STATES = ["running", "notRegistered", "needsApproval", "notAnswering", "unknown"] as const;
export const MOTIONS = ["full", "calm", "still"] as const;
export const PICTURES = ["neuralCosmos", "processCloud", "glassInstruments", "holographicVitals"] as const;
export const APPEARANCES = ["system", "dark", "light"] as const;
export const PAGES = [
  "overview", "apps", "processes", "cpu", "memory", "energy", "gpu", "disk", "network", "battery", "fans", "settings",
] as const;
export const FEATURES = [
  "speedTestRun", "speedTestAuto", "helperEnabled", "processQuit", "processForceQuit", "settingsOpened",
  "reportProblem", "copyDiagnostics", "diagnose",
] as const;
export const PERF_METRICS = ["launchTime", "frameDrop", "memoryPeak"] as const;
export const SUBSYSTEMS = ["app", "core", "helper", "cosmos", "instruments", "vitals", "reports", "telemetry"] as const;
export const CATEGORIES = ["render", "sensors", "helper", "network", "reports", "safety", "process", "telemetry"] as const;
export const CODES = [
  "shaderCompileFailed", "sensorReadFailed", "sensorMissing", "helperXPCError", "helperRegisterFailed", "helperNotAnswering",
  "watchdogRebuild", "speedTestFailed", "reportSendFailed", "telemetrySendFailed", "safeOutputRefused", "processActionFailed",
] as const;
export const LEVELS = ["warning", "error", "fault"] as const;

export const MAX_EVENT_BODY_BYTES = 12 * 1024;
export const MAX_EVENTS = 60;
export const MAX_PERF_BUCKET = 9;
export const MAX_LOG_COUNT = 1000;

export type EventT =
  | { t: "daily"; family: string; chip: string; cpuP: number; cpuE: number; gpuCores: number; battery: boolean; helper: string; motion: string; picture: string; appearance: string }
  | { t: "page"; page: string }
  | { t: "feature"; feature: string }
  | { t: "perf"; metric: string; bucket: number }
  | { t: "log"; subsystem: string; category: string; code: string; level: string; count: number };

export interface EventBatch {
  installId: string | null;
  appVersion: string;
  build: number;
  macOS: string;
  events: EventT[];
}

const RE_VERSION = /^\d{1,3}\.\d{1,3}\.\d{1,3}(-(alpha|beta|rc)\.\d{1,3})?$/;
const RE_MACOS = /^\d{1,2}\.\d{1,2}$/; // major.minor only
const RE_UUID = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;

const isInt = (v: unknown, min: number, max: number): v is number =>
  typeof v === "number" && Number.isInteger(v) && v >= min && v <= max;
const isEnum = (v: unknown, list: readonly string[]): v is string => typeof v === "string" && list.includes(v);

const TOP_KEYS = ["v", "installId", "appVersion", "build", "macOS", "events"];
const SHAPES: Record<string, Record<string, (v: unknown) => boolean>> = {
  daily: {
    family: (v) => isEnum(v, FAMILIES), chip: (v) => isEnum(v, CHIPS), cpuP: (v) => isInt(v, 0, 64), cpuE: (v) => isInt(v, 0, 64),
    gpuCores: (v) => isInt(v, 0, 256), battery: (v) => typeof v === "boolean", helper: (v) => isEnum(v, HELPER_STATES),
    motion: (v) => isEnum(v, MOTIONS), picture: (v) => isEnum(v, PICTURES), appearance: (v) => isEnum(v, APPEARANCES),
  },
  page: { page: (v) => isEnum(v, PAGES) },
  feature: { feature: (v) => isEnum(v, FEATURES) },
  perf: { metric: (v) => isEnum(v, PERF_METRICS), bucket: (v) => isInt(v, 0, MAX_PERF_BUCKET) },
  log: {
    subsystem: (v) => isEnum(v, SUBSYSTEMS), category: (v) => isEnum(v, CATEGORIES), code: (v) => isEnum(v, CODES),
    level: (v) => isEnum(v, LEVELS), count: (v) => isInt(v, 1, MAX_LOG_COUNT),
  },
};
/** Events that belong to a counted install (they carry the install id); the others are sent without any id. */
export const IDENTIFIED = ["daily", "page", "feature"] as const;

/** Returns the validated batch or a short reason (never echoed back with user data). */
export function validateEventBatch(input: unknown): EventBatch | string {
  if (typeof input !== "object" || input === null || Array.isArray(input)) return "not an object";
  const o = input as Record<string, unknown>;
  for (const k of Object.keys(o)) if (!TOP_KEYS.includes(k)) return `unknown field ${k.slice(0, 20)}`;
  if (o.v !== 1) return "v";
  if (typeof o.appVersion !== "string" || o.appVersion.length > 32 || !RE_VERSION.test(o.appVersion)) return "appVersion";
  if (!isInt(o.build, 0, 1_000_000)) return "build";
  if (typeof o.macOS !== "string" || !RE_MACOS.test(o.macOS)) return "macOS";
  if (!Array.isArray(o.events) || o.events.length < 1 || o.events.length > MAX_EVENTS) return "events";
  const events: EventT[] = [];
  let identified = 0;
  for (const e of o.events) {
    if (typeof e !== "object" || e === null || Array.isArray(e)) return "event";
    const r = e as Record<string, unknown>;
    const t = r.t;
    if (typeof t !== "string" || !Object.hasOwn(SHAPES, t)) return "event type";
    const shape = SHAPES[t];
    for (const k of Object.keys(r)) if (k !== "t" && !Object.hasOwn(shape, k)) return `unknown field ${t}.${k.slice(0, 20)}`;
    for (const [k, ok] of Object.entries(shape)) if (!ok(r[k])) return `${t}.${k}`;
    if ((IDENTIFIED as readonly string[]).includes(t)) identified++;
    events.push(r as unknown as EventT);
  }
  // A request is either all counted-install events (with the id) or all anonymous ones (without): the id never rides along with errors or timings.
  if (identified > 0 && identified !== events.length) return "mixed identified and anonymous events";
  let installId: string | null = null;
  if (identified > 0) {
    if (typeof o.installId !== "string" || o.installId.length > 40 || !RE_UUID.test(o.installId)) return "installId";
    installId = o.installId.toLowerCase();
  } else if (o.installId !== undefined && o.installId !== null) return "installId must be absent";
  return { installId, appVersion: o.appVersion, build: o.build, macOS: o.macOS, events };
}

/** The one seam for storage. Today: D1 in the "eu" jurisdiction (src/d1sink.ts). Anything else (another database, a queue) only has to implement `write`. */
export interface EventSink {
  write(batch: EventBatch, events: EventT[]): void | Promise<void>;
}
