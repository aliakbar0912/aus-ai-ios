# MAUS AI — Client/Server API Contract (v1)

Single source of truth for the MAUS AI backend, the iOS app, and the admin dashboard.
All endpoints are implemented by `apps/server` (Fastify, TypeScript). Auth unless stated:
`Authorization: Bearer <accessToken>` (JWT, 15 min). Errors: `{ "error": { "code", "message" } }`.

## Transport

- REST base path: `/api` (same origin behind Caddy in production; in the sandbox preview, use relative `/api/...` with `?XTransformPort=` as configured by `NEXT_PUBLIC_API_PORT`).
- Realtime: WebSocket at `PATH_WS` (default `/ws`). Client sends `{ type: "hello", token, lastSeq? }`; server replies `{ type: "hello", seq, online: {...} }` then pushes frames. Client → server: `{ type: "ping" }`, `{ type: "call.audio", callId, audio: base64 PCM16 16kHz mono }`, `{ type: "call.control", callId, event: "mute"|"unmute"|"barge_in"|"end" }`. Server → client frames (all carry `seq`):
  - `{ seq, type: "omb", frame: <OpenMausBot ServerFrame as-is> }` — bot, message, message.patch, notify, live.call, config, routine, etc. (see docs/OPENMAUSBOT-INTEGRATION.md)
  - `{ seq, type: "call", call: Call }` — call created/updated (ringing, active, ended)
  - `{ seq, type: "call.transcript", callId, role: "user"|"agent", text }`
  - `{ seq, type: "call.audio", callId, audio: base64 PCM16 16kHz mono }` (bridge mode TTS output)
  - `{ seq, type: "presence", server: ServerStatus }` — pushed every 15s and on change
  - `{ seq, type: "pong" }`
- Missed frames: client reconnects with `lastSeq`; server replays from an in-memory ring buffer (1024).

## Auth & devices

- `POST /api/auth/bootstrap` `{ "serverName"?, "password" }` → creates the owner account on first run only. Returns token pair. Server responds `409 owner_exists` afterwards.
- `POST /api/auth/login` `{ "password", "deviceName", "platform": "ios"|"web" }` → `{ accessToken, refreshToken, device: { id, pairingTag } }`. Password is the owner password (argon2id stored).
- `POST /api/auth/refresh` `{ refreshToken }` → new pair; refresh tokens rotate; reuse of a rotated token revokes the whole family (`401 refresh_reuse`).
- `POST /api/auth/logout` `{ refreshToken }` → 204.
- `GET /api/auth/session` → `{ user, device, server: { name, version, omb: { connected, url, version? } } }`.
- `POST /api/devices/pair/start` (owner web session) → `{ code (6 digits), expiresAt }`; printed to server log too.
- `POST /api/devices/pair/claim` (no auth) `{ code, deviceName, platform }` → token pair; rate-limited (5 attempts/hour/code).
- `GET /api/devices` → `Device[] { id, name, platform, pairingTag, lastSeenAt, createdAt, push: { registered, kinds } }`
- `DELETE /api/devices/:id` → revokes sessions + push registration (204).
- `POST /api/devices/me/push` `{ token, platform: "ios", environment: "sandbox"|"production", voipToken?, kinds: ["approval","question","done","call"] }` → 204. (`token` = APNs alert token; `voipToken` = PushKit token.)

## Overview (Home tab / dashboard)

- `GET /api/overview` →
  `{ server: ServerStatus, agents: { total, online }, tasks: { active }, recentConversations: ConversationSummary[](≤5), recentCalls: Call[](≤5), notifications: Notification[](≤20, unread first) }`
- `ServerStatus = { backend: { version, uptimeSec }, omb: { connected, url, lastEventAt?, latencyMs?, error? }, livekit?: { configured }, db: { ok, latencyMs }, cpu: { percent, cores }, memory: { usedMb, totalMb, percent }, disk: { usedGb, totalGb, percent } }`

## Agents

- `GET /api/agents?includeTasks=1` → `Agent[]` (mirrored from OpenMausBot `WireBot`; sync ≥ every 30s and on SSE `bot` frames).
  `Agent = { id, name, title, description, avatarUrl, color, activity: "working"|"waiting-on-you"|"idle"|"no-signal"|"dead"|"parked.computer", busy, unread, model: { instanceId, model, effort? }, threadId, voice?, liveVoice?, approvalMode?, notifications, lastInteractionAt, tasks?: Task[] }`
- `GET /api/agents/:id` → `{ agent, activity: ActivityEntry[] (from /api/bots/:id/activity), overview? }`
- `PATCH /api/agents/:id` body passthrough (verified fields only): `{ name?, title?, description?, soul?, notifications?, voice?, liveVoice?, color?, model?: { instanceId, model, effort? } }` → proxied to OMB `PATCH /api/bots/:id/profile` / `PATCH /api/bots/:id/model`. Returns updated `Agent`.
- `POST /api/agents/:id/interrupt` → 204 (OMB `POST /api/bots/:id/interrupt`).
- `POST /api/agents/:id/read` → 204.
- `GET /api/agents/:id/skills` / `/mcp-servers` → passthrough (read-only, verified routes).
- `GET /api/models` → passthrough of `GET /api/instances` (model catalog for pickers).
- Deletion/archival only offered if OMB supports it: `DELETE /api/agents/:id` → passthrough with confirm flag `{ confirm: true }`; 400 otherwise.

## Conversations & messages

- `GET /api/conversations` → `ConversationSummary[] { threadId, agentId, agentName, agentAvatarUrl, title, updatedAt, unread, lastMessagePreview }` (from agent tasks + group tasks).
- `GET /api/conversations/:threadId/messages?before=<messageId>&limit=50` → `{ messages: Message[], hasMore }` (OMB transcript pages, mapped).
  `Message = { id, threadId, role: "user"|"bot", kind, text?, attachments?: [{kind, url, mime, name?}], card?: OptionCard, activity?: { tool, state, spoken? }, at, streaming?: boolean }`
  `OptionCard = { title, subtitle, options: string[], requestId?, requestType?: "permission"|"question", answered?, tool?, allowKey? }`
- `POST /api/conversations/:threadId/messages` `{ text, sendId? }` → `{ ok, threadId }`; reply streams via WS `omb` `message`/`message.patch` frames (duplicate `sendId` is deduped, 409 `duplicate`).
- `POST /api/conversations/:threadId/cards/:messageId` `{ option }` → answers approval/question card (OMB `PATCH /api/bots/:botId/cards/:messageId`), 204.
- `POST /api/conversations/:threadId/respond` `{ messageId?, text }` → OMB respond (204).
- `GET /api/search?q=` → `{ hits: SearchHit[] }` (OMB search passthrough).
- `POST /api/attachments` multipart → `{ id, url }` (OMB upload proxy, images capped by OMB).
- `GET /api/attachments/:file` → proxied bytes (auth-scoped).

## Calls

- `Call = { id, agentId, agentName, agentAvatarUrl, direction: "outgoing"|"incoming", mode: "native"|"bridge"|"livekit", status: "ringing"|"active"|"ended"|"missed"|"declined"|"failed", startedAt, answeredAt?, endedAt?, durationSec?, endReason?, transcript?: TranscriptLine[] }`
- `POST /api/calls` `{ agentId, mode?: "native"|"bridge"|"livekit" }` → `Call` (status `ringing`).
  - native: server immediately creates OMB live session (`POST /api/live/session` proxy) and returns `session: <OMB session payload>` in `{ call, session }`. Client connects per OMB live-call protocol.
  - bridge: client opens WS `call.audio` streaming; server runs Deepgram→OMB→TTS.
  - livekit: `{ call, room: { name, token } }` (server-issued LiveKit JWT; requires LiveKit config).
- `POST /api/calls/:id/answer` → `Call` (+ native `session` when mode=native).
- `POST /api/calls/:id/decline` | `POST /api/calls/:id/end` `{ reason? }` → `Call`.
- `GET /api/calls?limit=50&agentId=` → `Call[]`; missed computed on read (`ringing` past 45s → `missed`).
- `GET /api/calls/:id` → `Call` with full transcript.
- `PATCH /api/agents/:id/call-settings` `{ allowed?: boolean, quietHours?: { start: "HH:MM", end: "HH:MM" }|null, maxDurationSec?: number, modes?: string[], retry?: { maxAttempts, backoffMin } }` → stored per agent; enforced for agent-initiated calls.
- Agent-initiated calls: OMB bots create webhook triggers that POST to `POST /internal/agent-call-request` (shared-secret header `x-maus-internal`), body `{ agentId?, botId, reason?, urgency? }`. Server resolves agent, checks call settings + DND + quiet hours + max concurrent, creates `incoming` call, sends VoIP push (`call` kind), and emits WS `call` frame. Denied requests are logged (audit) with reason.

## Voice configuration

- `GET /api/voice/config` → `{ mode: "native"|"bridge"|"livekit", stt: { provider: "deepgram"|"fish", configured }, tts: { provider: "elevenlabs"|"fish"|"cartesia", configured, voices?: [{id,name}] }, livekit?: { url, configured } }`
- `PUT /api/voice/config` `{ mode?, ttsProvider?, sttProvider?, language? }` → saved (server_settings).
- `POST /api/voice/tts/preview` `{ voiceId?, text }` → `{ audioUrl }` (bridge-mode preview via configured TTS provider).
- Voice provider API keys are NEVER returned by any endpoint; admin sets them server-side (env or encrypted settings).

## Notifications

- `GET /api/notifications?limit=50` → `Notification[] { id, kind, title, body?, threadId?, agentId?, read, createdAt }`
- `POST /api/notifications/read` `{ ids? }` → 204 (all if omitted).
- `GET /api/push/status` → `{ alert: { registered }, voip: { registered }, apns: { configured } }`

## Automations

- `Automation = { id, name, enabled, trigger: { type: "schedule"|"webhook"|"event", cron?, event?, agentId? }, action: { type: "agent_message"|"call_request", agentId, text? }, lastRunAt?, nextRunAt?, runCount }`
- `GET /api/automations` / `POST /api/automations` / `PATCH /api/automations/:id` / `DELETE /api/automations/:id` / `POST /api/automations/:id/run` → CRUD + manual run (`AutomationRun` rows: `GET /api/automations/:id/runs?limit=20`).
- Webhook trigger automations expose `POST /api/automations/:id/webhook` with secret query param `?secret=` (shown once).

## Server administration (owner only)

- `GET /api/server/status` → `ServerStatus` + `services: [{ name, status: "ok"|"degraded"|"down", detail? }]` (db, omb, livekit, apns, redis?).
- `GET /api/server/metrics?range=1h` → `{ cpu[], memory[], api: { p50Ms, p95Ms, rps }, errors: { count } }` (ring samples, 15s cadence).
- `GET /api/server/logs?lines=200&level=` → `{ lines: [{ ts, level, msg }] }` (ring buffer).
- `GET /api/server/env` → masked keys only (`SET`); `PUT /api/server/settings` `{ key, value }` allowlist (serverName, quietHours, dnd, callDefaults, logLevel). Unmasked secrets never cross the API.
- `POST /api/server/health-check` → per-service results with latency.
- `POST /api/server/restart/:service` — only `voice` (in-process pipeline restart) implemented; process restarts belong to Docker/systemd (`restart: unless-stopped` + healthchecks) and are documented, not faked.
- `POST /api/server/backup` → runs `pg_dump` (spawn, no shell string) → `{ file }`; `GET /api/server/backups` → `[{ file, sizeBytes, createdAt }]`; `POST /api/server/backup/restore` `{ file, confirm: true }` → restore via `pg_restore` (admin-gated, audited). `DELETE /api/server/backups/:file`.
- `GET /api/audit?limit=100&action=&actor=` → `AuditEntry[] { id, ts, actor, action, target?, detail? }`.

## Security dashboard data

- `GET /api/security/overview` → `{ devices: Device[], activeSessions, failedLogins24h, lastAudit: AuditEntry[], rateLimits: { key, windowSec, max }[] }`

## Conventions

- All timestamps epoch ms (`at`, `createdAt`, ...). IDs are opaque strings.
- Streaming agent replies are NEVER fetched by polling; clients render from WS `omb.message.patch` frames and replace the placeholder when the settled `message` frame arrives (`itemId` matching).
- No endpoint returns provider API keys, OMB credentials, or arbitrary command results.
- CORS: admin dashboard origin only; the iOS app uses native HTTP (no CORS needed).
