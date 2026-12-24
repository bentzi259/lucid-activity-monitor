// The private read side for the dashboard: a fixed set of NAMED, parameterised queries. No SQL ever comes from the request.
export const RETENTION_DAYS = 90;
const RE_DAY = /^\d{4}-\d{2}-\d{2}$/;

const distinctBy = (col: string) =>
  `SELECT ${col} AS k, COUNT(DISTINCT install_id) AS n FROM events WHERE kind = 'daily' AND day BETWEEN ?1 AND ?2 GROUP BY ${col} ORDER BY n DESC`;
const countBy = (kind: string, col: string) =>
  `SELECT ${col} AS k, COUNT(*) AS n FROM events WHERE kind = '${kind}' AND day BETWEEN ?1 AND ?2 GROUP BY ${col} ORDER BY n DESC`;

export const QUERIES: Record<string, string> = {
  daily_active: `SELECT day, COUNT(DISTINCT install_id) AS n FROM events WHERE kind = 'daily' AND day BETWEEN ?1 AND ?2 GROUP BY day ORDER BY day`,
  active_installs: `SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE kind = 'daily' AND day BETWEEN ?1 AND ?2`,
  versions: distinctBy("app_version"),
  macos: distinctBy("macos"),
  families: distinctBy("family"),
  chips: distinctBy("chip"),
  helper: distinctBy("helper"),
  pictures: distinctBy("picture"),
  motion: distinctBy("motion"),
  appearance: distinctBy("appearance"),
  features: countBy("feature", "feature"),
  pages: countBy("page", "page"),
  page_views_daily: `SELECT day, page AS k, COUNT(*) AS n FROM events WHERE kind = 'page' AND day BETWEEN ?1 AND ?2 GROUP BY day, page ORDER BY day`,
  perf: `SELECT metric AS k, bucket, COUNT(*) AS n FROM events WHERE kind = 'perf' AND day BETWEEN ?1 AND ?2 GROUP BY metric, bucket ORDER BY metric, bucket`,
  logs_daily: `SELECT day, code AS k, level, SUM(n) AS n FROM events WHERE kind = 'log' AND day BETWEEN ?1 AND ?2 GROUP BY day, code, level ORDER BY day`,
  logs_top: `SELECT code AS k, level, SUM(n) AS n FROM events WHERE kind = 'log' AND day BETWEEN ?1 AND ?2 GROUP BY code, level ORDER BY n DESC`,
};

/** from/to default to the last 30 days; both must be yyyy-MM-dd and at most RETENTION_DAYS apart. Returns [from, to] or an error string. */
export function range(url: URL, nowMs: number): [string, string] | string {
  const day = (ms: number) => new Date(ms).toISOString().slice(0, 10);
  const to = url.searchParams.get("to") ?? day(nowMs);
  const from = url.searchParams.get("from") ?? day(nowMs - 30 * 86_400_000);
  if (!RE_DAY.test(from) || !RE_DAY.test(to) || Number.isNaN(Date.parse(from)) || Number.isNaN(Date.parse(to))) return "bad date";
  if (from > to || Date.parse(to) - Date.parse(from) > RETENTION_DAYS * 86_400_000) return "bad range";
  return [from, to];
}

/** Constant-time string comparison: both sides are hashed to the same length, then compared without early exit. */
export async function tokenOk(given: string, expected: string): Promise<boolean> {
  const h = async (s: string) => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  const [a, b] = await Promise.all([h(given), h(expected)]);
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a[i] ^ b[i];
  return d === 0 && expected.length > 0;
}
