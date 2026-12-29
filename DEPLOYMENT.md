# Gainium Self-Hosted — Deployment Guide

This guide covers two paths to run the full Gainium self-hosted stack on your
own infrastructure:

- **[Part 1 — Quick Docker Deployment](#part-1--quick-docker-deployment)**
  — pull pre-built images, point them at your own domain, done. This is
  the supported production path for most users.

- **[Part 2 — Full Local Deployment From Source](#part-2--full-local-deployment-from-source)**
  — clone every service repo, install Node deps, run each process
  manually. The contributor / developer path.

If you just want to run Gainium for yourself: stop at the end of Part 1.

---

## Architecture overview

A Gainium SH install runs the following services:

| Service | Repo | Role | Default port |
|---|---|---|---|
| **Frontend** | [`main-dash-sh`](https://github.com/Gainium/main-dash-sh) | React/Vite dashboard, served as static files by nginx (in docker) or `vite dev` (local) | `7500` |
| **Main API** (`api`) | [`app-sh`](https://github.com/Gainium/main-app-sh) | GraphQL endpoint, auth, exchange & user CRUD | `7503` |
| **Stream** | `app-sh` (`npm run stream`) | WebSocket push to the dashboard | `7502` |
| **Bot workers** | `app-sh` (`bots:dca`, `bots:grid`, `bots:combo`, `bots:hedge:dca`, `bots:hedge:combo`) | One process per bot type | internal |
| **Indicators** | `app-sh` (`indicators`) | Streams TA indicators to bots / dashboard | internal |
| **Backtest** | `app-sh` (`backtest`) | Server-side strategy backtests | `7515` |
| **Cron** | `app-sh` (`cron`) | Scheduled snapshots / cleanup / fx rates | internal |
| **Fill failsafe** | `app-sh` (`failsafe`) | Catches limit-order fills the exchange stream missed; asks the bot to re-check | internal |
| **Exchange connector** | [`exchange-connector-sh`](https://github.com/Gainium/exchange-connector-sh) | REST adapter to every supported exchange | `7510` (host) / internal in docker |
| **Paper trading** | [`paper-trading-sh`](https://github.com/Gainium/paper-trading-sh) | Simulated exchange used by paper bots | `7506` (host) / internal in docker |
| **User WebSocket connector** | [`websocket-connector-sh`](https://github.com/Gainium/websocket-connector-sh) (`main`) | Exchange user-data WS → Redis/Rabbit fan-out | internal |
| **Price connector** | `websocket-connector-sh` (`price`) | Exchange market-data WS → Redis | internal |
| **Admin API** | [`admin-sh`](https://github.com/Gainium/admin-sh) | Container management + admin-config (versions, enabled exchanges) | `7507` |
| **MongoDB** | — | Primary store | `27017` |
| **Redis** | — | Caches, pub-sub, runtime state | `6379` |
| **RabbitMQ** | — | Inter-service message queue | `5672` |

All TypeScript services target **Node.js ≥ 18**.

---

# Part 1 — Quick Docker Deployment

This is the recommended path. You pull the pre-built images from
`docker.gainium.io`, wire them with `docker compose`, and have the whole
stack running in ~5 minutes.

## 1.1 Prerequisites

- **Docker 20.10+** and **Docker Compose v2** (`docker compose`, not the
  legacy `docker-compose`)
- **≥ 4 GB free RAM** allocated to Docker, **≥ 5 GB disk**
- A domain or reverse proxy is **optional** — the default config exposes
  everything on `localhost`

## 1.2 Clone + configure

```bash
git clone https://github.com/Gainium/docker-sh.git
cd docker-sh
cp .env.sample .env
./setupEncryptKey.sh   # generates this installation's ENCRYPT_KEY — see below
```

Edit `.env`. The defaults are sane for a single-host localhost install
— you only need to touch:

| Variable | What it is | When to change |
|---|---|---|
| `MONGO_DB_PASSWORD`, `REDIS_PASSWORD`, `RABBIT_PASSWORD`, `JWT_SECRET` | Service credentials | **Always rotate from the defaults** before exposing to anything but localhost. `JWT_SECRET` can stay empty on a new installation: it gets its own on first boot |
| `ENCRYPT_KEY` | Encrypts the exchange API credentials your users store | Generated on first boot of a new installation; `./setupEncryptKey.sh` copies it into `.env` (or sets one before the first boot). Back it up; it cannot be recovered. See [Encryption key](#encryption-key) |
| `COINBASEKEY`, `COINBASESECRET` | Coinbase Pro API creds | Only if you'll use Coinbase |
| `PRICE_CONNECTOR_EXCHANGES` | Initial enabled exchanges | Leave as default; manage from the dashboard's Admin tab after first boot |
| `PORT`, `GRAPH_QL_PORT`, `WS_PORT`, `BACKTEST_PORT`, `ADMIN_PORT` | Service host-side ports | Only if you've got something else on those ports |
| `NEXT_PUBLIC_SERVER`, `NEXT_PUBLIC_WS`, `VITE_ADMIN_API_URL` | URLs the browser uses to reach the API / WS / admin | **Must change when using a custom domain** — see §1.4 |

## 1.3 Boot

```bash
docker compose up -d
docker compose logs -f --tail=50 api frontend
```

Wait until `api` reports `Server ready on :7503` and `frontend` reports
nginx started. Then open **<http://localhost:7500>** in a browser. You
should land on the login screen.

### First-time user

The first account you register becomes the admin. There is no built-in
admin account; the first `register` graphql mutation seeds an empty user
list.

### If someone forgets their password

There is **no "forgot password" email link on self-hosted** — that flow belongs
to the hosted service, which has mail delivery configured. Recovery here is an
operator task:

```bash
./resetPassword.sh <email> <newPassword>
```

This also applies to a user who is *still signed in* but no longer knows their
password: since main-app `1.52.0` the in-app Change Password form requires the
current one. The command ends every session on the account and removes its API
keys, so it is also the right tool if you think an account has been compromised.
Webhook addresses keep working and have to be replaced by hand. Full notes in
[`README.md` → Password Reset](README.md#password-reset).

## Encryption key

The exchange API credentials your users add — key, secret, passphrase —
are stored encrypted, and `ENCRYPT_KEY` is what they are encrypted with.

**Set your own.** Without it the application falls back to a key that is
compiled into the image, and that key is the same in every installation
of Gainium self-hosted and is readable in the public source. Anyone who
obtains a copy of your database — a stolen backup, a misconfigured Mongo
port, a disk that leaves your control — can decrypt every stored
credential from it without ever touching your host. With your own key
set, the database on its own is not enough.

It is not a substitute for looking after the database, and it does not
protect a host someone already has access to: the running services need
the key, so it is in their environment. What it removes is the case where
a copy of the data is enough on its own.

```bash
./setupEncryptKey.sh
```

That generates 32 random bytes (equivalent to `openssl rand -hex 32`),
writes them into your `.env` as `ENCRYPT_KEY`, and tightens that file to
`0600`. It refuses to overwrite a key that is already there, so it is
safe to re-run. Compose passes the key to every service that reads or
writes credentials.

> ⚠️ **Back the key up, off this host, before you generate data under
> it.** Losing it means every stored exchange credential is permanently
> unreadable — by you, by us, by anyone. There is no recovery path and no
> copy held anywhere else. If that happens, the only way forward is for
> each user to delete their exchange connections and enter their keys
> again.
>
> Keep it out of git, and keep it with (not in) your database backups —
> a backup you cannot decrypt is not a backup. Treat rotating it as its
> own planned operation: run the backfill below immediately afterwards,
> or the values written under the previous key stop being readable.

### Migrating an installation that is already running

Nothing breaks if you have been running without a key. The application
reads values written under either key, so you can set yours now and
re-encrypt what is already stored afterwards, at your convenience.

There are two steps, and the second one is not yours:

```bash
# 1. Generate the key and restart so every service has it.
./setupEncryptKey.sh
docker compose up -d

# 2. There is no step 2. On its next start the api notices that values are
#    still under the old key and re-encrypts them itself.
```

Watch it happen, if you like:

```bash
docker compose logs -f api | grep encryptKeyBackfill
```

It runs in the background, so the api serves traffic throughout, and it
does nothing at all once there is nothing left to migrate — restarts
after that cost one query. Until it has finished, new and edited
credentials are written under your key and older ones are still read
under the old one; both work, so there is no window where anything is
unreadable.

To confirm afterwards — `underFallback` should be 0:

```bash
docker compose run --rm cli-runner npm run cli:rotate-encrypt-key -- --verify
```

**If you would rather do it yourself**, set
`ENCRYPT_KEY_AUTO_BACKFILL=false` in `.env` and run it when it suits you.
The same command takes `--dry-run` to report what it would change without
writing anything:

```bash
docker compose run --rm cli-runner npm run cli:rotate-encrypt-key -- --dry-run
docker compose run --rm cli-runner npm run cli:rotate-encrypt-key
```

Either way, the same code does the work:

- **It is safe to run with bots trading.** Each value is read and written
  individually, and a credential that a user changes while it runs is
  detected and left alone rather than overwritten (reported as `raced` —
  re-run to pick those up).
- **It resumes.** Values already re-encrypted are recognised and skipped,
  so an interrupted run can simply be repeated.
- **It never overwrites what it cannot read.** A value that decrypts
  under neither key is reported and left untouched.
- On a large installation it takes seconds to a couple of minutes.

If `--verify` still reports a non-zero `underFallback`, restart the api
(or re-run the command) — the usual cause is a credential edited mid-run.

Stored account passwords are a separate matter and are **not** part of
the default run: each account is upgraded to a modern password hash the
next time that user signs in, with no action from you. `--only=passwords`
does the whole set in one pass, but it is one-way — an installation
downgraded afterwards to an image that predates it would not be able to
log those accounts in.

## 1.4 Custom domain (reverse proxy)

If you're running the stack behind a domain like `gainium.mycompany.io`,
you typically expose three URLs through your reverse proxy (nginx,
Traefik, Caddy, Cloudflare Tunnel, …):

- `https://gainium.mycompany.io` → frontend (port `7500`)
- `https://api.gainium.mycompany.io` → main api (port `7503`)
- `https://ws.gainium.mycompany.io` → stream (port `7502`, WebSocket upgrade)
- `https://admin.gainium.mycompany.io` → admin (port `7507`)

The frontend image bakes runtime placeholders that get replaced by the
entrypoint from your env. **Set these three in `.env` before bringing
the frontend up**:

```bash
# In docker-sh/.env
NEXT_PUBLIC_SERVER=https://api.gainium.mycompany.io
NEXT_PUBLIC_WS=wss://ws.gainium.mycompany.io
VITE_ADMIN_API_URL=https://admin.gainium.mycompany.io

# Also bump CORS_ORIGIN so the API accepts requests from the dashboard:
CORS_ORIGIN=https://gainium.mycompany.io
```

`CORS_ORIGIN` is read by both the api and admin-sh. If you open the
dashboard from more than one address (for example the domain and a LAN IP),
list them all, separated by commas:

```bash
CORS_ORIGIN=https://gainium.mycompany.io,http://192.168.1.50:7500
```

Spaces between entries are also accepted; if you use them, quote the value.

Then restart the frontend so the entrypoint picks up the new values:

```bash
docker compose up -d --force-recreate frontend
```

### Minimal nginx snippet

```nginx
server {
    listen 443 ssl http2;
    server_name gainium.mycompany.io;
    location / {
        proxy_pass http://127.0.0.1:7500;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
    }
}
server {
    listen 443 ssl http2;
    server_name api.gainium.mycompany.io;
    location / {
        proxy_pass http://127.0.0.1:7503;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto https;
    }
}
server {
    listen 443 ssl http2;
    server_name ws.gainium.mycompany.io;
    location / {
        proxy_pass http://127.0.0.1:7502;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 86400s;
    }
}
server {
    listen 443 ssl http2;
    server_name admin.gainium.mycompany.io;
    location / {
        proxy_pass http://127.0.0.1:7507;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto https;
    }
}
```

(TLS termination, ACL, rate limiting are out of scope here — use your
existing patterns.)

## 1.5 Common operations

```bash
# Stop everything
docker compose down

# Reset (DESTROYS persistent volumes — DBs included)
docker compose down -v

# Tail logs from one service
docker compose logs -f api

# Restart one service after a config change
docker compose up -d --force-recreate api

# Upgrade to the latest published images (see Admin → Services in the
# dashboard for the UI version).
# `git pull` FIRST — without it the next two commands do nothing.
git pull && docker compose pull && docker compose up -d
```

Update the whole stack, not single services, so they all restart with the same
settings. You may have to sign in again afterwards.

**Why `git pull` is required.** The image tags are defaults baked into the
tracked `docker-compose.yml`
(`image: …/main-app:${MAIN_APP_VERSION:-1.40.5}`), and new releases land by
bumping those defaults in this repository. On a checkout you never pulled,
`docker compose pull` re-fetches the exact tags you already run — it exits
successfully, nothing changes, and you silently stay on the old build.
Compare `docker compose config --images` before and after a `git pull` to
see what you would actually get.

Per-service image versions can be pinned via env vars
(`MAIN_APP_VERSION`, `EXCHANGE_CONNECTOR_VERSION`, …) in `.env`; those
override the defaults, and you own them from then on. The dashboard's
**Admin → Services** tab needs no `git pull`: it resolves the newest tag
from the registry, recreates the container on it and records the tag in
`.versions.env`. Note that compose does **not** read `.versions.env` (it
auto-loads only `.env`), so the manual path above is driven by the tracked
defaults — i.e. by `git pull`.

### Upgrading `admin-sh` itself

`admin-sh` is the container that performs in-product upgrades, so it can't
recreate itself in-process — it hands off to a short-lived helper. This
works only when `COMPOSE_DIR_HOST_PATH` (above) points at this directory.
The dashboard waits for admin-sh to restart and reports the real outcome;
if the environment can't complete a self-upgrade it shows a clear error
rather than a false "success".

**`admin-sh` 1.4.6 and older cannot update itself with the button.** It
restarts on the version set in `docker-compose.yml` (or `.env`) instead of the
one you chose. Update it by hand once; from the next version on, the button
works. The manual path, which also works whenever the button fails:

```bash
git pull && docker compose pull && docker compose up -d
```

After updating `admin-sh` with the button, run `git pull` before your next
`docker compose up -d`. On an old checkout that command puts `admin-sh` back on
the version set there. If you set `ADMIN_SH_VERSION` in `.env`, that value is
used instead, also after a `git pull`: raise or remove it.

Run it for the whole stack, not for `admin-sh` alone: `admin-sh` and the api
have to load the same `JWT_SECRET`. You may have to sign in again afterwards.

## 1.6 Telegram and email alerts

Open **Settings → Notification Preferences**. Each person who signs in connects
their own channels. Nothing goes through Gainium's servers: your installation
talks to Telegram and to your mail server directly, so it needs outbound access
to `api.telegram.org` and to your SMTP server.

**Telegram**

1. In Telegram, open [@BotFather](https://t.me/BotFather), send `/newbot` and
   copy the token it gives you. Use a new bot, not one another program uses.
2. Select **Connect** next to Telegram and paste the token.
3. Select **Open @your_bot and press Start**, then press **Start** in Telegram.

**Email**

1. Select **Connect** next to Email.
2. Fill in your provider's SMTP server, encryption, port, username and
   password. Gmail, Outlook and others need an *app password* here, not your
   normal one.
3. Fill in the sender and the address to send to, then select **Save**.

Use **Send test** to check either one, then tick the events you want in the
table below: bot error, bot warning, deal started, deal closed, deal partially
closed, DCA order filled, max deals reached, grid take profit or stop loss, and
price out of range.

- Alerts are sent for live bots. Paper bots send none.
- Several alerts close together arrive as one message.
- The same error on the same bot is sent once every 10 minutes.
- If a message fails, the reason stays next to the channel until one gets
  through.
- The bot token and the mail password are stored encrypted with your
  `ENCRYPT_KEY`.
- Messages go one way: the bot does not answer commands.

---

# Part 2 — Full Local Deployment From Source

This path is for contributors who want to hack on a specific service.
Each backend repo is a TypeScript Node service; the frontend is a
Vite/React app. You'll clone every repo, install deps, and run each
process by hand.

## 2.1 Prerequisites

- **Node.js ≥ 18** (check `node --version`)
- **npm ≥ 9** (ships with Node 18+)
- **git**
- A way to run MongoDB / Redis / RabbitMQ locally — either:
  - **Docker Compose** (recommended) — only the infra services, see §2.3, **or**
  - Local installs of each (Homebrew on macOS, package manager on Linux)

## 2.2 Clone every repo

The Gainium SH stack is split across these repositories. Put them all
under one parent directory:

```bash
mkdir -p ~/gainium && cd ~/gainium

git clone https://github.com/Gainium/app-sh.git
git clone https://github.com/Gainium/exchange-connector-sh.git
git clone https://github.com/Gainium/paper-trading-sh.git
git clone https://github.com/Gainium/websocket-connector-sh.git
git clone https://github.com/Gainium/main-dash-sh.git
git clone https://github.com/Gainium/admin-sh.git
git clone https://github.com/Gainium/docker-sh.git
```

## 2.3 Boot the infra services (Mongo / Redis / RabbitMQ)

The simplest way to get the databases up is to reuse the docker-sh
compose file but only start the three infra services.

**Important**: the base `docker-compose.yml` does **not** publish
mongo / redis / rabbit ports to the host (production hardening — those
services are reachable only on the internal docker network). For local
dev that wires host-side processes to `localhost:27017` etc., you need
to add port mappings. The repo ships a small override file for exactly
this — apply it alongside the base compose:

```bash
cd ~/gainium/docker-sh
cp .env.sample .env   # if you haven't already

docker compose -f docker-compose.yml -f docker-compose.local.yml \
               up -d mongo redis rabbit
```

Verify:

```bash
docker compose -f docker-compose.yml -f docker-compose.local.yml \
               ps mongo redis rabbit
```

You should now be able to `mongosh --port 27017` / `redis-cli` /
`rabbitmqctl` from the host.

> Set `COMPOSE_FILE=docker-compose.yml:docker-compose.local.yml` in
> your shell once and you can drop the `-f` flags for the rest of the
> session.

Note the credentials that your `.env` exposes (`MONGO_DB_PASSWORD`,
`REDIS_PASSWORD`, `RABBIT_PASSWORD`, `JWT_SECRET`) — every service
repo's `.env` will reference these same values.

> **Alternative**: install Mongo / Redis / RabbitMQ natively via
> Homebrew / apt / package manager. The credentials and ports go in
> each service's `.env` the same way — and you don't need the
> `docker-compose.local.yml` override at all in that case.

## 2.4 Install + wire each service

Every repo follows the same shape:

1. `cp .env.sample .env` (or `.env.example` for `main-dash-sh` / `admin-sh`)
2. Fill in DB / Redis / Rabbit credentials matching `docker-sh/.env`
3. `npm install` then `npm run fullInit` (if present)
4. `npm run build`
5. Run the appropriate start script

`fullInit` is required for any repo that has it — it installs the
private `@gainium/*` git-hosted dependencies (`backtester`, `indicators`,
`kucoin-api`) that npm wouldn't pull automatically.

### 2.4.1 `exchange-connector-sh` (port 7510)

```bash
cd ~/gainium/exchange-connector-sh
cp .env.sample .env
# In .env: REDIS_HOST=localhost, REDIS_PORT=6379, REDIS_PASSWORD=<from docker-sh .env>
npm install
npm run fullInit
npm run build
npm run start:prod
```

### 2.4.2 `paper-trading-sh` (port 7506)

```bash
cd ~/gainium/paper-trading-sh
cp .env.sample .env
# In .env: MONGO_DB_* + REDIS_* matching docker-sh .env;
#         EXCHANGE_SERVICE_API_URL=http://localhost:7510
npm install
npm run build
npm run start:prod
```

### 2.4.3 `websocket-connector-sh` (two processes)

```bash
cd ~/gainium/websocket-connector-sh
cp .env.sample .env
# In .env: EXCHANGE_SERVICE_API_URL=http://localhost:7510,
#         PAPER_WS=http://localhost:7506,
#         REDIS_*, RABBIT_* matching docker-sh .env
npm install
npm run fullInit
npm run build
# Process 1 — user data WebSocket
npm run main
# In a second terminal, process 2 — market price WebSocket
PRICEROLE=candle npm run price
```

### 2.4.4 `app-sh` (the main backend — many processes)

```bash
cd ~/gainium/app-sh
cp .env.sample .env
```

Fill `.env` carefully:

```bash
WS_PORT=7502
GRAPH_QL_PORT=7503
BACKTEST_PORT=7515
EXCHANGE_SERVICE_API_URL=http://localhost:7510
PAPER_TRADING_API_URL=http://localhost:7506
SERVER_HOST=http://localhost:7503
MAIN_SERVICE_HOST=localhost
BACKTEST_SERVICE_HOST=localhost

# Match docker-sh/.env:
MONGO_DB_HOST=localhost
MONGO_DB_PORT=27017
MONGO_DB_USERNAME=user
MONGO_DB_PASSWORD=<your password>
MONGO_DB_NAME=gainium

REDIS_PORT=6379
REDIS_PASSWORD=<your password>

RABBIT_HOST=localhost
RABBIT_PORT=5672
RABBIT_USER=gainium
RABBIT_PASSWORD=<your password>

JWT_SECRET=<your secret — must match what the dashboard expects>
```

Then:

```bash
npm install
npm run fullInit       # installs @gainium/indicators + @gainium/backtester
npm run build
```

`app-sh` runs as **9 separate processes**. The repo gives you a
convenience script that boots most of them concurrently:

```bash
npm run all
```

That kicks off: `server`, `stream`, `bots:dca`, `bots:grid`,
`bots:combo`, `bots:hedge:dca`, `bots:hedge:combo`, `indicators`.

**Then start `cron` — it is required, not optional.** Cron populates
the MongoDB `pairs` collection by polling the exchange connector. Bots
read from `pairs` to know what to trade, so without cron running the
collection stays empty and **no bot will ever pick up a symbol**.

```bash
# In a separate terminal (must be AFTER exchange-connector-sh and
# paper-trading-sh are running and reachable):
npm run cron
```

Backtest is optional unless you want server-side strategy backtesting:

```bash
npm run backtest
```

**Boot order matters**: exchange-connector + paper-trading must be up
*before* `cron` starts, otherwise the first poll fails and you wait a
full cron tick for the next attempt. The recommended sequence:

1. Mongo / Redis / RabbitMQ (§ 2.3)
2. `exchange-connector-sh` (§ 2.4.1)
3. `paper-trading-sh` (§ 2.4.2)
4. `websocket-connector-sh` `main` + `price` (§ 2.4.3)
5. `app-sh` `npm run all`
6. `app-sh` `npm run cron`     ← required for pairs to populate
7. `app-sh` `npm run backtest` ← optional
8. `main-dash-sh` `npm run dev` (§ 2.4.5)

In production-scale deployments, each bot type runs as its own process
on its own host. For local dev, one machine is fine.

> **`admin-sh` is not part of the local-dev path.** It's a container-
> management API — its job is to drive `docker compose` operations
> (image upgrades, exchange config) on a docker-deployed stack. If
> you're running everything from source you have no docker stack for
> it to manage, so skip it. The dashboard's *Admin* tab will simply
> report the admin API as unreachable, which is fine — manage
> exchanges via the regular UI.

### 2.4.5 `main-dash-sh` (port 7500)

```bash
cd ~/gainium/main-dash-sh
cp .env.example .env.development
```

Edit `.env.development`:

```bash
VITE_API_ENDPOINT=http://localhost:7503
VITE_WS_URL=ws://localhost:7502
VITE_ADMIN_API_URL=http://localhost:7507
```

Then:

```bash
npm install
npm run fullInit
npm run dev
```

Open <http://localhost:7500> — Vite hot-reloads on save.

For a production-style local build:

```bash
npm run build
npm run preview   # serves the built dist/ on a static port
```

## 2.5 Quick sanity check

With everything up:

- `http://localhost:7500` → frontend login
- `http://localhost:7503/health` → `{ status: "ok" }` (api process)
- `ws://localhost:7502` → upgrades on WS connection from the dashboard
- MongoDB has a `gainium` database with collections created on first
  connect by the api
- The MongoDB `pairs` collection is non-empty after cron has run at
  least one tick (otherwise see § 2.4.4 — `cron` not running)

> Note: only the `api` process exposes `/health` on its public port.
> The other `app-sh` processes (`bots:*`, `stream`, `indicators`,
> `cron`, `backtest`) bind their health endpoint on an internal port
> (`3000`) — meaningful inside docker where compose uses it for
> healthchecks, but not exposed when running natively. Checking that
> `api`'s `/health` answers is sufficient sign that the build was
> wired correctly.

## 2.6 Verifying the wiring

Common signs that something's misconfigured:

| Symptom | Likely cause |
|---|---|
| Dashboard stuck on "Loading…" | `VITE_API_ENDPOINT` / `VITE_WS_URL` wrong; check browser devtools network tab |
| GraphQL 401 from dashboard | `JWT_SECRET` differs between `app-sh` and the dashboard's signed login token (regenerate by logging in fresh) |
| Admin Center says it can't reach the api to check your session (503) | The `api` container is stopped or still starting. Start it from the docker-sh directory: `docker compose start api`. If it is running, `GAINIUM_API_URL` on `admin-sh` points at the wrong address. |
| Exchange dropdown empty / "no pairs available" | `cron` is not running, so the MongoDB `pairs` collection is empty. Start `npm run cron` in `app-sh` (after exchange-connector is up). |
| Bots created but never trade | `EXCHANGE_SERVICE_API_URL` not reachable from `app-sh`; check the exchange-connector logs. If pairs are populated but bot still idle, check the bot worker log for the matching strategy (`bots:dca`, `bots:grid`, …) |
| Paper bots stuck `monitoring` | `PAPER_TRADING_API_URL` wrong; paper-trading service down |
| Real-time charts not updating | websocket-connector `main` or `price` process not running; check Redis/Rabbit connectivity |
| Admin tab reports admin API unreachable | Expected on local-source dev — `admin-sh` is docker-only. See note in § 2.4. |
| `admin-sh` upgrade fails or stays on the old version | `admin-sh` 1.4.6 and older cannot update itself with the button. On newer versions: `COMPOSE_DIR_HOST_PATH` unset/wrong, or the compose dir isn't bind-mounted into `admin-sh`. In both cases update by hand: `git pull && docker compose pull && docker compose up -d`. If it still stays on the old version, check `.env` for an `ADMIN_SH_VERSION`. See § 1.5. |
| `admin-sh` went back to an older version after `docker compose up -d` | The checkout is older than the version installed with the button. Run `git pull` first, then `docker compose pull && docker compose up -d`. See § 1.5. |
| `docker compose pull` reports everything up to date, but a fixed bug is still there | The checkout is stale. The tags are defaults in the tracked `docker-compose.yml`, so `pull` re-fetches what you already have. Run `git pull` first, then `docker compose pull && docker compose up -d`. See § 1.5. |
| Host process can't connect to Mongo / Redis / RabbitMQ | The infra ports aren't published. Use `-f docker-compose.local.yml` (see § 2.3). |

---

## Repos at a glance

```
Frontend  →  main-dash-sh       https://github.com/Gainium/main-dash-sh
              (Vite/React)

Backend   →  app-sh             https://github.com/Gainium/main-app-sh
              (Node + GraphQL + bot workers)

           ├─ exchange-connector-sh   https://github.com/Gainium/exchange-connector-sh
           │   (REST → exchange APIs)
           │
           ├─ paper-trading-sh        https://github.com/Gainium/paper-trading-sh
           │   (simulated exchange)
           │
           └─ websocket-connector-sh  https://github.com/Gainium/websocket-connector-sh
               (exchange WS streams)

Admin     →  admin-sh            https://github.com/Gainium/admin-sh
              (container ops + admin-config)

Compose   →  docker-sh           https://github.com/Gainium/docker-sh
              (this repo)
```

## Where to put bug reports / questions

- **Per-repo issues**: open at the matching `Gainium/<repo>-sh` GitHub
- **Security-sensitive**: email `security@gainium.io`, do NOT file a
  public issue
