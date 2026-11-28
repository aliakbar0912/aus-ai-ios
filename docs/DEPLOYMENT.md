# MAUS AI — deployment on your VPS

Prerequisites: Ubuntu 22.04/24.04 VPS, Docker + Docker Compose plugin, a DNS
A/AAAA record for your domain, and your existing self-hosted OpenMausBot.

## 1. Put the code on the server

```sh
# from your machine
rsync -a --exclude node_modules --exclude .next --exclude .preview \
      maus-ai/ root@YOUR_VPS:/opt/maus-ai/
```

## 2. Configure

```sh
cd /opt/maus-ai/deploy
cp env.example .env
nano .env     # set DOMAIN, passwords/secrets, OPENMAUSBOT_BASE_URL, voice keys
```

Generate the secrets:

```sh
openssl rand -hex 24   # POSTGRES_PASSWORD / JWT_SECRET / ENCRYPTION_KEY (one each)
openssl rand -hex 24   # OPENMAUSBOT_WEBHOOK_SECRET
```

**OpenMausBot connection.** If the harness runs on the same VPS
(`openmausbot serve`, bound to `127.0.0.1:8799`), keep
`OPENMAUSBOT_BASE_URL=http://host.docker.internal:8799` — the compose file
maps `host-gateway` for you. Never publish port 8799.

## 3. Start

```sh
./update.sh          # builds images, starts the stack, waits for health
```

The stack: `db` (Postgres 17), `redis`, `server` (MAUS backend :4000, runs
migrations at boot), `admin` (Next.js dashboard :3000), `caddy` (automatic
HTTPS for `$DOMAIN`, routing `/api` + `/ws` → backend, everything else →
dashboard).

## 4. Create the owner account

Open `https://$DOMAIN` → "Create owner password" (shown on first run) — or:

```sh
curl -s https://$DOMAIN/api/auth/bootstrap -H 'content-type: application/json' \
  -d '{"password":"YOUR-OWNER-PASSWORD","serverName":"MAUS HQ"}'
```

## 5. Pair the iPhone

1. iOS app → enter `https://$DOMAIN`
2. Dashboard → Settings → **Pairing** → "Start pairing" (a 6-digit code, valid
   10 minutes, also printed in the server log) → type it in the app. The app
   stores its credential in the Keychain and registers APNs + PushKit tokens.

## 6. Enable incoming calls (agent-initiated)

In OpenMausBot, ask a bot to create a webhook trigger that POSTs to:

```
https://$DOMAIN/internal/agent-call-request
```

with header `x-maus-internal: <OPENMAUSBOT_WEBHOOK_SECRET>` and body
`{"agentId":"<bot id>","reason":"..."}`. Per-agent call policy (allowed,
quiet hours, max duration, modes) is set in the dashboard → Agents → agent →
Call settings; the backend enforces it before any VoIP push goes out.

> On the same host, you may prefer to let the harness call
> `http://127.0.0.1:4000/internal/agent-call-request` directly and remove the
> `/internal/*` block from the Caddyfile so the route isn't public at all.

## 7. Apple Push (closed-app alerts + VoIP ringing)

Requires an Apple Developer account:

1. Create an **APNs Auth Key (.p8)**; note the Key ID and Team ID.
2. Enable Push Notifications on your app id; set the `aps-environment`
   entitlement (the iOS project ships it).
3. Put the key contents into `.env` (`APNS_PRIVATE_KEY` as the PEM with
   literal `\n` escapes), plus `APNS_KEY_ID`, `APNS_TEAM_ID`,
   `APNS_BUNDLE_ID`, `APNS_ENVIRONMENT`.
4. `./update.sh`

Until configured, the system is honest about it: device registrations are
stored, `GET /api/push/status` reports `apns.configured=false`, and the
dashboard shows "no APNs key configured".

## 8. Voice keys (bridge mode)

Set `DEEPGRAM_API_KEY` and one of `ELEVENLABS_API_KEY` / `FISH_API_KEY` /
`CARTESIA_API_KEY`, then `./update.sh`. Choose the active mode + TTS provider
in Dashboard → Voice. Keys never leave the server.

## 9. Operations

| Task | How |
|---|---|
| Daily backup | cron: `30 3 * * * /opt/maus-ai/deploy/backup.sh` (14-day retention) |
| Restore | `deploy/restore.sh backups/maus-…sql.gz` (host-side, typed confirmation) |
| Update MAUS | `deploy/update.sh` |
| Logs | dashboard → Logs, or `docker compose logs -f server` |
| Health | dashboard → Server → Run health check |
| LiveKit mode | uncomment the `livekit` service in docker-compose.yml, open UDP 7880 + 50000-50100, set the LIVEKIT_* keys |

## 10. First boot checklist

- [ ] `https://$DOMAIN/api/health` returns `{"ok":true}`
- [ ] Dashboard → Overview shows **OpenMausBot connected** and your agents
- [ ] Send a chat message from the dashboard; the reply streams in
- [ ] iPhone: pairing + registration → Calls tab shows the device
- [ ] Start a native call from the iPhone and hear the agent
- [ ] `deploy/backup.sh` produces a `.sql.gz`
