# Lucid usage dashboard (private, Grafana Cloud free)

The numbers live in D1 (EU jurisdiction) behind the relay. Grafana Cloud reads them through the relay's **private** endpoint
`GET /v1/stats/<name>` with a bearer token. There is no public statistics page, and no SQL can be sent: the Worker runs only the named queries in `src/stats.ts`.

> Status: written and unit-tested on the relay side (auth, ranges, every query runs). The Grafana JSON below was generated from the same query names but has **not been imported into a live Grafana yet**; expect to nudge a panel or two on first import.

## 1. Deploy the relay with statistics

See `README.md` (EU jurisdiction section): create the D1 database with `--jurisdiction eu`, apply the migration, set the secrets, `npx wrangler deploy`. Then:

```sh
openssl rand -hex 32 | tee /dev/stderr | npx wrangler secret put STATS_TOKEN   # note the token once; Wrangler cannot show it again
curl -s -H "Authorization: Bearer <token>" "https://<worker-url>/v1/stats/daily_active"      # [] until the first statistics arrive
curl -s -o /dev/null -w "%{http_code}\n" "https://<worker-url>/v1/stats/daily_active"        # 401 without the token
```

## 2. Grafana Cloud (free)

1. Sign up at <https://grafana.com/auth/sign-up/create-user> (free forever tier, no card). Pick the **EU** region for the stack if you want the dashboard host in the EU too.
2. *Connections › Add new connection › Infinity* (plugin `yesoreyeram-infinity-datasource`) › *Add new data source*.
3. In the data source:
   - **Authentication**: *Bearer Token*, paste the `STATS_TOKEN`.
   - **Allowed hosts**: `https://<worker-url>` (required by Infinity, otherwise requests are blocked).
   - **URL / Base URL**: `https://<worker-url>`.
   - *Save & test* (a `404` or empty list on the health check is fine: the relay has no root page).
4. *Dashboards › New › Import* › upload `grafana-dashboard.json` and choose the Infinity data source for `DS_INFINITY`.
5. The time picker sets `from` / `to` (UTC days, at most 90 days: older rows are deleted).

## Panels and the named queries behind them

| Panel | Query name | Counts |
|---|---|---|
| Active installs, daily active installs | `active_installs`, `daily_active` | distinct install ids with a `daily` ping |
| Lucid versions, macOS versions, Mac families, chips, helper, Overview picture, Motion, appearance | `versions`, `macos`, `families`, `chips`, `helper`, `pictures`, `motion`, `appearance` | distinct installs per value, from the `daily` pings in the range |
| Feature use, page views, page views per day | `features`, `pages`, `page_views_daily` | events (one per feature/page per install per day) |
| Performance buckets | `perf` | rows per metric and bucket (0 best, 9 worst) |
| Error / warning codes over time, top codes | `logs_daily`, `logs_top` | sum of counts per code and level |

Each query takes `?from=YYYY-MM-DD&to=YYYY-MM-DD` (defaults to the last 30 days) and answers a JSON array. Add a query: edit `QUERIES` in `src/stats.ts` and add a test; never accept SQL from the request.

## Free-plan limits (check the pages, they change)

- Cloudflare D1 free: 5 million rows read a day, 100,000 rows written a day, 5 GB storage. Each event is one row plus two index entries, so the relay's budget is 25,000 events a day (about 250 active installs at the 100-event cap, far more in practice). Source: <https://developers.cloudflare.com/d1/platform/pricing/>. (Figures as I know them; not re-checked against the page from here.)
- Workers Free: 100,000 requests a day. Source: <https://developers.cloudflare.com/workers/platform/limits/>.
- Cron triggers are available on the free plan (this one runs once a day).
- Grafana Cloud free: 3 users, 14-day metrics retention (not used here: Infinity queries the relay live), 10k metrics series. Source: <https://grafana.com/pricing/>.

## Privacy of the dashboard

The token reads aggregate counts only (distinct install ids are counted inside the query and never returned). Rotate it with `wrangler secret put STATS_TOKEN` and update the Grafana data source. Anyone with the token can read the aggregates, so keep the Grafana stack private.
