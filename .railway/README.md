# Railway PR previews

Each PR gets an isolated development copy of HCB, seeded Postgres, Redis and a GitHub sign-in gate.
New previews inherit settings from `preview-base`. Keep all services in California (`us-west2`) with
Railway sleep enabled. The workspace default may place new services in a different region.

## Request path

```text
Browser ── HTTPS ──> gate (Caddy) ── authorized request ──> app (Puma / Rails)
                         │                                     ├─ Postgres
                         └─ session check ──> oauth             └─ Redis

GitHub ──> shared callback relay (auth) ──> this preview's gate ──> oauth
```

| Service | Image or source | Public address | Role |
| --- | --- | --- | --- |
| `gate` | `caddy:2.11.9-alpine` | `gate-<env>.up.railway.app` (base `hcb-preview-main.up.railway.app`) | Enforces sign-in, shows the wake page and forwards requests to Puma |
| `oauth` | `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6` | Private | Verifies GitHub identities and the preview's access list |
| `auth` | `caddy:2.11.9-alpine` | `hcb-preview-base.up.railway.app` | Routes GitHub callbacks to the right preview. Only deployed on the base |
| `app` | This repo's `.railway/Dockerfile` | Private | Runs HCB and, on the base only, the preview dashboard |
| `Postgres`, `Redis` | Railway databases | Private | Store each preview's data on its own volumes |

## The gate and GitHub sign-in

The gate runs the stock Caddy image. Its Railway `CADDYFILE` variable holds a reviewed copy of
[`Caddyfile`](Caddyfile). Apply gate changes explicitly on `preview-base` after review and testing.
Keep this configuration independent of PR builds. A PR can change its own app code, but must never
control the gate, OAuth credentials or callback relay. Existing PRs keep their own settings.

The gate listens on `PORT=4180` and uses `OAUTH_UPSTREAM=oauth.railway.internal:4180` and
`APP_UPSTREAM=app.railway.internal:8080`. The app listens on `PORT=8080`. Set
`PREVIEW_GATE_HOST=${{gate.RAILWAY_PUBLIC_DOMAIN}}` and `PREVIEW_OAUTH_HOST=${{oauth.RAILWAY_PRIVATE_DOMAIN}}`
on the app so Railway's focused PR environments include both sign-in services.

Caddy routes `/oauth2/*` to OAuth2 Proxy. For other paths it checks `/oauth2/auth`. Signed-out visitors
go to `/oauth2/start` with the original destination. For authorized requests Caddy strips the gate
cookies and client-supplied identity headers. It passes the verified username only to the base
dashboard. HCB uses its own login and session. Rails accepts the gate host and uses HTTPS for links,
secure cookies, origin checks and WebAuthn. Both the gate and preview app disable web console access.

Configure `oauth` with the following Railway variables.

- `OAUTH2_PROXY_PROVIDER=github`, `OAUTH2_PROXY_EMAIL_DOMAINS=*`. GitHub asks for email and read-only org access.
- `OAUTH2_PROXY_GITHUB_USERS` lists allowed GitHub usernames in exact case. Leave org and team rules unset.
- `OAUTH2_PROXY_COOKIE_SECRET=${{ secret(32) }}` gives each preview a different secret.
  Set `OAUTH2_PROXY_COOKIE_EXPIRE=24h` and `OAUTH2_PROXY_COOKIE_SAMESITE=lax`.
- `OAUTH2_PROXY_UPSTREAMS=static://202`, `OAUTH2_PROXY_SET_XAUTHREQUEST=true`, `OAUTH2_PROXY_REVERSE_PROXY=true`,
  `OAUTH2_PROXY_HTTP_ADDRESS=[::]:4180`
- `OAUTH2_PROXY_REDIRECT_URL=https://hcb-preview-base.up.railway.app/__auth/callback/${{RAILWAY_ENVIRONMENT_NAME}}`

GitHub accepts one callback host. The shared relay accepts only `preview-base` and `hcb-pr-<number>`
and redirects the browser to that gate's `/oauth2/callback` with the query intact. Its OAuth2 Proxy
checks state and the CSRF cookie, exchanges the code with GitHub and verifies the username.

## Dashboard

On `preview-base`, Puma serves [`/__dashboard`](https://hcb-preview-main.up.railway.app/__dashboard)
through [Rack middleware](dashboard.rb). The dashboard uses the base app's **sealed** `RAILWAY_API_TOKEN`.
Keep that token off all PRs. The startup script removes it from the process environment before
starting helpers. The dashboard caches its table for 15 seconds. Sleep requests require the gate
identity and a same-origin form. They resolve deployment IDs from the current project.

## Cold starts and idle sleep

Railway's Serverless sleep timeout is fixed at ~5–10 minutes of no outbound traffic. To keep active
previews warm for about an hour instead, [`keepalive.rb`](keepalive.rb) runs a background thread
inside Puma that pings Postgres, Redis and the private gate/OAuth path every 4 minutes for
`PREVIEW_KEEPALIVE_MINUTES` (default `50`) after the last real request, then goes silent so Railway
puts all services to sleep ~10 minutes later. Set `PREVIEW_KEEPALIVE_MINUTES=0` to disable it.

On a sleeping preview, allow roughly 30 seconds plus GitHub sign-in. Some wakes take longer.
If OAuth or Puma is unreachable, Caddy briefly retries and serves a temporary loading page for GETs.
The browser retries the original URL every two seconds. Actual application responses pass through.
There is no separate readiness endpoint, background login or second HTTP server.

The image builds JS, CSS, the Sprockets manifest and Bootsnap caches. It records files read at startup
and paths Bootsnap only checks for freshness. On wake, `run.sh` starts Puma. [`server.rb`](server.rb)
starts short-lived file prefetch and [database setup](prepare-db.sh) while Ruby loads gems. Rails
waits for database setup before running initializers. A failed database job stops startup.

A new PR also needs the image build and database seeds. The script runs `db:prepare` for an empty
database and `db:migrate` for pending migrations. Only the initial schema import uses the transaction
in [`schema.rb`](schema.rb). Migrations and seeds keep their usual transaction boundaries.

Previews use development settings with reloading disabled, local storage and eager Poppler loading.
HCB currently excludes all Ahoy visits. Previews use the known-bot check to avoid compiling device and
OS patterns on the first request. Revisit that setting if HCB starts recording visits.

## Verification

- Run `bash .railway/test_prepare_db.sh` for database startup decisions.
- Run `bundle exec ruby .railway/test_preview.rb` with Caddy 2.11.9 on the path or set `CADDY` to
  its executable. The test uses ports 4001, 4005 and 4006. Use an isolated container for these test servers.
- For cold timings, verify that all services are asleep. Measure the public redirect separately from
  the first private request from the gate to Puma. Send the public Host and `X-Forwarded-Proto: https`
  to the private app. Time the successful `/users/auth` response and its fingerprinted JS download.
  Filter app logs for `[railway]` and Puma's listening message. Ruby, gem and Rails timings start at
  the entry script, after the VM starts. Schema wait counts only time remaining after gem loading.
