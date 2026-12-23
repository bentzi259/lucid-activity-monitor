# Lucid relay

A tiny [Cloudflare Worker](https://developers.cloudflare.com/workers/) that receives Lucid's automatic
problem reports and turns them into GitHub issues. It runs on the **free** Cloudflare plan and needs no
server of your own. Until it is deployed, Lucid keeps reports on the Mac and sends nothing.

```
Lucid app ──POST /v1/report──▶ Worker ──▶ Durable Object (SQLite) ──▶ GitHub App ──▶ one issue per problem
            (fixed JSON)       validates   stores, counts, dedupes     (Issues only,
                               ≤ 8 KB      rate-limits                 one repo)
```

## What it does

- Accepts only `POST /v1/report` with a **strict JSON schema** (`src/schema.ts`): enums, numbers, a hex
  signature, a random install UUID and, for crashes, `[imageUUID, offset]` pairs for Lucid's own binary.
  Unknown fields, free text, wrong types and bodies over **8 KB** are rejected.
- Stores each report in one SQLite-backed Durable Object. The **server's** clock decides the day, never the app's.
- Opens a GitHub issue only when the same signature came from **at least 3 different network prefixes (IPv4 /24, IPv6 /48), with the first and last sighting at least 24 hours apart**. The install UUID is chosen by the app and is never trusted for this count, and a burst around UTC midnight does not count as two days.
- Hard caps per UTC day: **5 new issues** and **50 issue updates**. A per-prefix limit (10 an hour, 30 a day, so rotating IPv6 addresses gains nothing) runs inside the Durable Object. Two of the five daily issue slots are reserved for signatures reported from 10 or more prefixes, so spam cannot starve a real crash.
- Instead of "+1" comments it keeps **one count table in the issue body** (versions, macOS, models, chips, missing sensors).
- Writes the issue text itself from the validated fields. No user-supplied free text ever reaches GitHub. Hardware models must match an allow-list of Apple families. When a newer build reports a signature again, the issue is reopened. Label: `auto-report`.
- Talks to GitHub as a **GitHub App installation** (App ID + private key as Worker secrets, JWT, short-lived installation token). No personal token.
- **Kill switch:** `DISABLED=1` makes every request answer `410 Gone`. The app stops sending when it sees 410.

## What is stored, and for how long

| Data | Where | Kept |
|---|---|---|
| The validated report fields (see [`docs/PRIVACY.md`](../docs/PRIVACY.md)) and the random install UUID | Durable Object (SQLite) | **30 days**, then deleted (checked once a day, on the next report) |
| An HMAC-SHA256 of the sender's network prefix (IPv4 /24, IPv6 /48), keyed with a Worker secret, stored with each report; per-day request counters | Durable Object | The prefix hash lives with the report (**30 days**); counters **2 days**. The raw IP is never written. It is pseudonymous data, not anonymous: whoever holds the secret could test a guessed prefix |
| Issue number and a hash of the last issue body for each signature | Durable Object | While the signature has reports; removed with the last report (the public issue stays on GitHub) |
| The public issue text | GitHub | Until the maintainer closes or deletes it |

Cloudflare and GitHub see the sender's IP address in transit like any web service; the relay does not store it.

## What the owner has to do (one time, about 15 minutes)

Nothing here is done yet. Everything is free.

1. **Cloudflare account.** Sign up at <https://dash.cloudflare.com/sign-up>. No card is needed for Workers Free.
2. **GitHub App.** GitHub › Settings › Developer settings › GitHub Apps › *New GitHub App*.
   - Name: `Lucid Reports` (any free name). Homepage: the repository URL. Untick **Webhook › Active**.
   - Repository permissions: **Issues: Read and write**. Nothing else (Metadata read-only is added automatically).
   - Where can it be installed: *Only on this account*.
   - Create it, note the **App ID**, then *Generate a private key* (downloads a `.pem`).
3. **Install the App** on the one repository `bentzi259/lucid-activity-monitor` only (App page › Install App › *Only select repositories*).
4. **Create the `auto-report` label** in the repository (Issues › Labels). Optional but tidy.
5. **Deploy.** From this folder:
   ```sh
   npm install
   npx wrangler login
   npx wrangler secret put GITHUB_APP_ID           # paste the App ID
   npx wrangler secret put GITHUB_APP_PRIVATE_KEY  # paste the whole .pem (PKCS#1 or PKCS#8 both work)
   npx wrangler secret put IP_SALT                 # any long random string, e.g. `openssl rand -hex 32` (without it a random salt is kept in the store)
   npx wrangler deploy
   ```
   The last command prints the Worker URL, `https://lucid-relay.<your-subdomain>.workers.dev`.
6. **Give that URL to the app** (the relay URL setting in the app source)  and ship a release.
7. **Check it:** `curl -i -X POST https://<worker-url>/v1/report -d '{}'` should answer `400`.
8. **Delete the downloaded `.pem`** from your Mac once the secret is stored.

### Turning it off

Cloudflare dashboard › Workers › `lucid-relay` › Settings › Variables › set `DISABLED` to `1`
(or `npx wrangler deploy --var DISABLED:1`). Every request then gets `410` and Lucid stops sending.
To remove everything, delete the Worker and uninstall the GitHub App.

## Develop and test

```sh
npm install
npm test          # vitest inside the real Workers runtime; GitHub is mocked, nothing leaves your machine
npm run typecheck
npx wrangler dev  # local server on :8787 (needs a .dev.vars file with fake secrets)
```

The tests cover schema rejection, the 8 KB cap, the 3-networks / 24-hour threshold, the midnight burst, IPv4/IPv6 prefixes, both daily caps,
1,000 forged reports (one prefix, rotating IPv6, many networks), the reserved slots, the per-prefix limit, the reopen rule, 30-day deletion, the 410 kill switch and the GitHub App auth flow.
Requires Node 20 or newer.
