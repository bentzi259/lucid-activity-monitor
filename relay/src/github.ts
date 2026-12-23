// GitHub App authentication: App ID + private key (Worker secrets) -> short-lived JWT ->
// installation access token. No personal access token is ever used.

const b64url = (buf: ArrayBuffer | Uint8Array): string => {
  const bytes = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

function derLength(n: number): number[] {
  if (n < 0x80) return [n];
  if (n < 0x100) return [0x81, n];
  return [0x82, n >> 8, n & 0xff];
}

/** GitHub gives PKCS#1 ("BEGIN RSA PRIVATE KEY"); WebCrypto needs PKCS#8. Wrap if needed. */
export function pemToPkcs8(pem: string): Uint8Array {
  const isPkcs1 = pem.includes("BEGIN RSA PRIVATE KEY");
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  if (!isPkcs1) return der;
  const algo = [0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00];
  const octet = [0x04, ...derLength(der.length)];
  const inner = [0x02, 0x01, 0x00, ...algo, ...octet];
  const total = inner.length + der.length;
  return Uint8Array.from([0x30, ...derLength(total), ...inner, ...der]);
}

export async function makeJwt(appId: string, pem: string, nowSeconds: number): Promise<string> {
  const key = await crypto.subtle.importKey(
    "pkcs8", pemToPkcs8(pem), { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"],
  );
  const enc = new TextEncoder();
  const head = b64url(enc.encode(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const claims = b64url(enc.encode(JSON.stringify({ iat: nowSeconds - 60, exp: nowSeconds + 9 * 60, iss: appId })));
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, enc.encode(`${head}.${claims}`));
  return `${head}.${claims}.${b64url(sig)}`;
}

export interface GithubEnv {
  GITHUB_APP_ID: string;
  GITHUB_APP_PRIVATE_KEY: string;
  GITHUB_REPO: string;
}

const API = "https://api.github.com";
const HEADERS = {
  accept: "application/vnd.github+json",
  "x-github-api-version": "2022-11-28",
  "user-agent": "lucid-relay",
};

export class GithubClient {
  private token: { value: string; expires: number } | null = null;
  constructor(private env: GithubEnv) {}

  private async installationToken(now: number): Promise<string> {
    if (this.token && this.token.expires - 120_000 > now) return this.token.value;
    const jwt = await makeJwt(this.env.GITHUB_APP_ID, this.env.GITHUB_APP_PRIVATE_KEY, Math.floor(now / 1000));
    const auth = { ...HEADERS, authorization: `Bearer ${jwt}` };
    const inst = await fetch(`${API}/repos/${this.env.GITHUB_REPO}/installation`, { headers: auth });
    if (!inst.ok) throw new Error(`installation lookup ${inst.status}`);
    const { id } = (await inst.json()) as { id: number };
    const tok = await fetch(`${API}/app/installations/${id}/access_tokens`, { method: "POST", headers: auth });
    if (!tok.ok) throw new Error(`token ${tok.status}`);
    const { token, expires_at } = (await tok.json()) as { token: string; expires_at: string };
    this.token = { value: token, expires: Date.parse(expires_at) };
    return token;
  }

  async createIssue(title: string, body: string, now: number): Promise<number> {
    const token = await this.installationToken(now);
    const r = await fetch(`${API}/repos/${this.env.GITHUB_REPO}/issues`, {
      method: "POST",
      headers: { ...HEADERS, authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ title, body, labels: ["auto-report"] }),
    });
    if (!r.ok) throw new Error(`create issue ${r.status}`);
    return ((await r.json()) as { number: number }).number;
  }

  async updateIssue(number: number, body: string, now: number, reopen = false): Promise<void> {
    const token = await this.installationToken(now);
    const r = await fetch(`${API}/repos/${this.env.GITHUB_REPO}/issues/${number}`, {
      method: "PATCH",
      headers: { ...HEADERS, authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify(reopen ? { body, state: "open" } : { body }),
    });
    if (!r.ok) throw new Error(`update issue ${r.status}`);
  }
}
