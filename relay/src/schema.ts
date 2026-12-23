// Strict report schema. Everything here is an enum, a number, or a string that must match a
// tight pattern. There is NO free-text field: nothing a user (or an attacker) types can reach
// the GitHub issue, because the issue text is built from these validated fields only.

export const KINDS = ["crash", "hang", "sensorFailure", "watchdog", "helperDown"] as const;
export const CHIPS = ["m1", "m2", "m3", "m4", "m5", "other"] as const;
export const SENSORS = [
  "cpuTemp", "gpuTemp", "ssdTemp", "batteryTemp", "fans", "power", "cpuFrequency", "gpuUtilization", "battery",
] as const;

export type Kind = (typeof KINDS)[number];
export type Chip = (typeof CHIPS)[number];
export type Sensor = (typeof SENSORS)[number];

export interface Report {
  appVersion: string;
  build: number;
  macOS: string;
  model: string;
  chip: Chip;
  cpuP: number;
  cpuE: number;
  gpuCores: number;
  hasBattery: boolean;
  fanCount: number;
  missingSensors: Sensor[];
  kind: Kind;
  signature: string;
  frames: [string, number][];
  installId: string;
  timestamp: number;
}

export const MAX_BODY_BYTES = 8 * 1024;
const MAX_FRAMES = 32;

const KEYS = [
  "appVersion", "build", "macOS", "model", "chip", "cpuP", "cpuE", "gpuCores", "hasBattery",
  "fanCount", "missingSensors", "kind", "signature", "frames", "installId", "timestamp",
] as const;

const RE_VERSION = /^\d{1,3}\.\d{1,3}\.\d{1,3}(-(alpha|beta|rc)\.\d{1,3})?$/;
const RE_MACOS = /^\d{1,2}\.\d{1,2}(\.\d{1,2})?$/;
// Hardware model identifiers: an allow-list of Apple's families, so no arbitrary word can reach a public issue.
const RE_MODEL = /^(Mac|MacBookPro|MacBookAir|MacBook|Macmini|iMac|iMacPro|MacPro|VirtualMac)\d{1,2},\d{1,2}$/;
const RE_SIGNATURE = /^[0-9a-f]{16,64}$/;
const RE_UUID = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;

const isInt = (v: unknown, min: number, max: number): v is number =>
  typeof v === "number" && Number.isInteger(v) && v >= min && v <= max;
const isStr = (v: unknown, re: RegExp): v is string => typeof v === "string" && v.length <= 64 && re.test(v);

/** Returns the validated report, or a short reason string (never echoed back to GitHub). */
export function validateReport(input: unknown, nowSeconds: number): Report | string {
  if (typeof input !== "object" || input === null || Array.isArray(input)) return "not an object";
  const o = input as Record<string, unknown>;
  for (const k of Object.keys(o)) if (!(KEYS as readonly string[]).includes(k)) return `unknown field ${k.slice(0, 20)}`;
  for (const k of KEYS) if (!(k in o)) return `missing field ${k}`;

  if (!isStr(o.appVersion, RE_VERSION)) return "appVersion";
  if (!isInt(o.build, 0, 1_000_000)) return "build";
  if (!isStr(o.macOS, RE_MACOS)) return "macOS";
  if (!isStr(o.model, RE_MODEL)) return "model";
  if (typeof o.chip !== "string" || !(CHIPS as readonly string[]).includes(o.chip)) return "chip";
  if (!isInt(o.cpuP, 0, 64)) return "cpuP";
  if (!isInt(o.cpuE, 0, 64)) return "cpuE";
  if (!isInt(o.gpuCores, 0, 256)) return "gpuCores";
  if (typeof o.hasBattery !== "boolean") return "hasBattery";
  if (!isInt(o.fanCount, 0, 16)) return "fanCount";
  if (!Array.isArray(o.missingSensors) || o.missingSensors.length > SENSORS.length) return "missingSensors";
  for (const s of o.missingSensors) if (typeof s !== "string" || !(SENSORS as readonly string[]).includes(s)) return "missingSensors";
  if (new Set(o.missingSensors).size !== o.missingSensors.length) return "missingSensors";
  if (typeof o.kind !== "string" || !(KINDS as readonly string[]).includes(o.kind)) return "kind";
  if (!isStr(o.signature, RE_SIGNATURE)) return "signature";
  if (!Array.isArray(o.frames) || o.frames.length > MAX_FRAMES) return "frames";
  for (const f of o.frames) {
    if (!Array.isArray(f) || f.length !== 2 || !isStr(f[0], RE_UUID) || !isInt(f[1], 0, 2 ** 40)) return "frames";
  }
  if (o.frames.length > 0 && o.kind !== "crash" && o.kind !== "hang") return "frames only for crash/hang";
  if (!isStr(o.installId, RE_UUID)) return "installId";
  if (!isInt(o.timestamp, 0, 4_000_000_000)) return "timestamp";
  if (Math.abs(o.timestamp - nowSeconds) > 2 * 86400) return "timestamp out of range";

  return {
    appVersion: o.appVersion, build: o.build, macOS: o.macOS, model: o.model, chip: o.chip as Chip,
    cpuP: o.cpuP, cpuE: o.cpuE, gpuCores: o.gpuCores, hasBattery: o.hasBattery, fanCount: o.fanCount,
    missingSensors: [...(o.missingSensors as Sensor[])].sort(), kind: o.kind as Kind,
    signature: o.signature, frames: (o.frames as [string, number][]).map(([u, n]) => [u.toUpperCase(), n]),
    installId: o.installId.toLowerCase(), timestamp: o.timestamp,
  };
}
