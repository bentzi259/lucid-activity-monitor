// Builds the issue title and body from validated fields only. No user-supplied free text exists.
import type { Report } from "./schema";

export interface Row extends Omit<Report, "missingSensors" | "frames"> {
  /** Keyed hash of the sender's network prefix (not the raw address). */
  prefix: string;
  missingSensors: string[];
  frames: [string, number][];
  day: string;
}

const count = (rows: Row[], key: (r: Row) => string): [string, number][] => {
  const m = new Map<string, Set<string>>();
  for (const r of rows) {
    const k = key(r);
    if (!m.has(k)) m.set(k, new Set());
    m.get(k)!.add(r.prefix);
  }
  return [...m.entries()].map(([k, s]) => [k, s.size] as [string, number]).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
};

const table = (title: string, rows: [string, number][]): string =>
  `| ${title} | Networks |\n|---|---|\n` + rows.map(([k, n]) => `| \`${k}\` | ${n} |`).join("\n") + "\n";

export const issueTitle = (kind: string, signature: string): string => `[auto-report] ${kind} ${signature.slice(0, 12)}`;

export function issueBody(repo: string, signature: string, rows: Row[], retentionDays: number): string {
  const first = rows[0];
  const networks = new Set(rows.map((r) => r.prefix)).size;
  const days = [...new Set(rows.map((r) => r.day))].sort();
  const missing = new Map<string, number>();
  for (const r of rows) for (const s of r.missingSensors) missing.set(s, (missing.get(s) ?? 0) + 1);
  const frames = rows.find((r) => r.frames.length > 0)?.frames ?? [];
  const parts = [
    `<!-- lucid-signature: ${signature} -->`,
    `Automatic problem report, written by the Lucid relay from fixed fields. No free text from users is included. ` +
      `See [PRIVACY.md](https://github.com/${repo}/blob/main/docs/PRIVACY.md).`,
    ``,
    `**Kind:** \`${first.kind}\`  \n**Signature:** \`${signature}\`  \n` +
      `**Distinct networks:** ${networks}  \n**Reports:** ${rows.length}  \n` +
      `**Days seen:** ${days.length} (${days[0]} to ${days[days.length - 1]})  \n` +
      `_Counts cover the last ${retentionDays} days and are updated in place, not by comments._`,
    ``,
    table("Lucid version", count(rows, (r) => `${r.appVersion} (${r.build})`)),
    table("macOS", count(rows, (r) => r.macOS)),
    table("Model", count(rows, (r) => r.model)),
    table("Chip", count(rows, (r) => `${r.chip} (${r.cpuP}P+${r.cpuE}E, ${r.gpuCores} GPU)`)),
  ];
  if (missing.size)
    parts.push(table("Missing sensor", [...missing.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))));
  if (frames.length)
    parts.push("**Crash frames** (image UUID, offset; Lucid's own binary only):\n\n```\n" +
      frames.map(([u, o]) => `${u} +0x${o.toString(16)}`).join("\n") + "\n```\n");
  return parts.join("\n");
}
