# MAUS AI — iOS client

SwiftUI client for a self-hosted **MAUS / OpenMausBot** server: agents,
streaming chat, voice calls (CallKit), live activity timeline and push
notifications.

- **Language / UI:** Swift 5.9, SwiftUI, async/await, `@MainActor` view models
- **Minimum deployment:** iOS 17.0 (iPhone-only, portrait)
- **Dependency:** [MarkdownUI 2.1.0](https://github.com/gonzalezreal/swift-markdown-ui) via SPM (declared in `project.yml`)

---

## 1. Building the project

**Fastest path — one command** (macOS with Xcode 15+):

```bash
./build.sh run              # build + install + launch on the Simulator
./build.sh device           # install on a USB-connected iPhone (paid team)
./build.sh device --free    # install on your iPhone with a FREE Apple ID
                            # (no push entitlements — project-freesign.yml;
                            # 7-day re-sign; calls/chat work over WebSocket)
./build.sh ipa --free       # MausAI-freesign-unsigned.ipa → Sideloadly/AltStore
./build.sh ipa              # build/MausAI-unsigned.ipa (sign for TestFlight/device)
```

**No Mac at all?** Push this repo to GitHub — the included
`.github/workflows/ios-build.yml` compiles the app on GitHub's macOS runner
(Actions tab → *iOS build*) and uploads three artifacts: simulator app,
paid-sign `.ipa`, and **`maus-ios-freesign-unsigned-ipa`** — the last one
signs with your **free Apple ID** via Sideloadly (Windows/Mac) or AltStore
and installs on your own iPhone. No App Store, no paid account.

The Xcode project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen) —
`MausAI.xcodeproj` is **not** committed; everything is derived from `project.yml`.

```bash
# 1. Install XcodeGen (once)
brew install xcodegen

# 2. Generate the Xcode project from project.yml
cd apps/ios
xcodegen generate

# 3. Open and run
open MausAI.xcodeproj
```

Then in Xcode:

1. **Signing & Capabilities** → set your Apple Developer **Team** on the
   `MausAI` target (or hard-code `DEVELOPMENT_TEAM` in `project.yml` and
   regenerate). Automatic signing is enabled.
2. Pick a device or simulator and **Run** (⌘R). On the first build Xcode
   resolves the SPM dependency (MarkdownUI 2.1.0) automatically.
3. `aps-environment` is set to **`development`** in the generated entitlements
   for local debugging. Switch it to **`production`** (edit `project.yml`,
   regenerate) for App Store / TestFlight builds.

Command-line build:

```bash
xcodegen generate
xcodebuild -project MausAI.xcodeproj -scheme MausAI \
  -destination 'generic/platform=iOS Simulator' build
```

---

## 2. Connecting to a MAUS backend

On first launch the Welcome flow asks for the **server URL** and then one of:

- a **6-digit pairing code** (`POST /api/devices/pair/claim`, started from the
  admin dashboard or the server log),
- the **owner password** (`POST /api/auth/login`),
- **first-run bootstrap** (`POST /api/auth/bootstrap`) when the server has no
  owner yet.

Tokens (access + refresh pair) are stored in the iOS **Keychain** only; the
`APIClient` actor refreshes transparently on 401s. The WebSocket (`/ws`)
 authenticates with the token and resumes from the last seen `seq`.

Local development notes:

- `https://` is enforced by default. Enable **Allow plain HTTP** on the Welcome
  screen for local debugging; `Info.plist` already sets
  `NSAppTransportSecurity → NSAllowsLocalNetworking` so LAN hosts work without
  disabling ATS globally.
- The simulator can reach your Mac via `http://localhost:PORT`; real devices on
  the same Wi-Fi should use the Mac's LAN address.

---

## 3. Push notifications, PushKit & CallKit

The app registers for both **APNs alert pushes** and **PushKit VoIP pushes**:

- `UIBackgroundModes`: `voip`, `remote-notification`, `audio`
- Entitlements: `aps-environment: development` (flip to `production` for release)
- Tokens are synced to the backend with `POST /api/devices/me/push`
  (alert token + VoIP token + preferred kinds).

**VoIP push requirements (device only):**

- Incoming calls arrive over PushKit; the app **must** report each VoIP push to
  CallKit synchronously via `CXProvider.reportNewIncomingCall(...)`. Failing to
  do so causes iOS to terminate/penalize the app after repeated misses — the
  report happens in the PushKit delegate callback **before** any async work.
- The `voip` entitlement + PushKit registration are required; VoIP pushes are
  not delivered when the app was launched by tapping an alert notification.
- A real provisioning profile with the Push Notifications capability is
  required (simulator builds cannot receive APNs/VoIP pushes).

---

## 4. What cannot be tested in the Simulator

| Feature | Why |
| --- | --- |
| VoIP push delivery | PushKit/APNs require a real device + provisioning profile |
| CallKit system UI (incoming call banner, ringtone, handset UI) | CallKit reports are ignored in the Simulator |
| Real APNs tokens | `didRegisterForRemoteNotifications` yields no token on the Simulator |
| Microphone/audio pipeline | Works on the Simulator, but acoustic echo/quality only behaves on device |

Everything else (REST, WebSocket streaming, chat history/attachments, activity
timeline, settings, pairing flow) is testable against a local server.

---

## 5. Architecture

```
MausAI/
├── App/
│   ├── MausAIApp.swift     # @main, AppDelegate (push registration hooks)
│   ├── AppStateStore       # root store: phase, caches, WS frame routing
│   ├── RootView.swift      # Welcome ↔ tab shell + banners/covers
│   └── Theme.swift         # design system (colors, fonts, card style)
├── Core/
│   ├── Network/
│   │   ├── APIClient.swift     # actor; bearer auth + single-flight refresh
│   │   ├── DTOs.swift          # contract DTOs + lenient JSONValue passthrough
│   │   └── WebSocketClient.swift # hello/ping, seq resume, backoff reconnect
│   ├── Call/                   # CallCenter, CallKitManager, CallSession, AudioEngine
│   ├── Push/                   # PushManager (APNs) + VoIPManager (PushKit)
│   └── Storage/                # KeychainStore (tokens), AppSettings (UserDefaults)
├── Features/
│   ├── Welcome/                # pairing / login / bootstrap flow
│   ├── Home/                   # dashboard, notification sheet, quick actions
│   ├── Agents/                 # directory + AgentDetailView (+ model picker)
│   ├── Chat/                   # ConversationsListView + ConversationView (streaming)
│   ├── Calls/                  # history, transcript detail, per-agent call settings
│   ├── Activity/               # live timeline with inline approvals
│   └── Settings/               # server/devices/notifications/security/about
└── Shared/                     # Theme components, auth image pipeline, haptics, formatters
```

Key flows:

- **Frame routing:** every WS frame lands in `AppStateStore.handleFrame`, which
  fans out to CallCenter (calls), the chat event bus (`chatEvents`:
  `message.patch` / settled `message`), the activity feed and the caches.
- **Streaming chat:** send inserts an optimistic user bubble + placeholder;
  `omb message.patch` chunks accumulate into the streaming bubble; the settled
  `message` frame replaces it (deduplicated by message id).
- **Images:** attachments and markdown images load through
  `AuthImagePipeline` (`NSCache` + bearer `Authorization` header for
  same-origin URLs); see `Shared/RemoteImage.swift` and
  `Shared/AuthenticatedImage.swift`.
- **Markdown:** bot bubbles render with MarkdownUI; server-relative image URLs
  are resolved via the Markdown `baseURL` and fetched with bearer auth through
  a custom `ImageProvider`.

---

## 6. Contract notes / known gaps

- `POST /api/conversations/:threadId/messages` carries only `{ text, sendId }`.
  Photo attachments are therefore uploaded to `POST /api/attachments` first and
  sent as a **markdown image link** appended to the text; the optimistic
  bubble renders the attachment natively.
- Message pagination uses `GET .../messages?before=<oldest message id>&limit=50`.
  If your server expects a timestamp cursor instead of an id, adjust
  `ConversationViewModel.loadOlder`.
- `GET /api/security/overview` is decoded leniently (`SecurityOverview`);
  unknown shapes degrade to "—" in Settings.
- Agent `PATCH` bodies (`{ model }`, `{ voice }`, `{ notifications }`) and
  `DELETE /api/agents/:id` are OMB passthrough; servers that do not implement
  them return errors that surface as banners. Deletion capability is honored
  from `overview.canDelete` / `overview.deletable` when present.
- `IncomingCallView` and `CallScreen` (live call UI) are part of the call
  feature work and are referenced by `RootView`; they are implemented in the
  call-UI task, not in this feature set.
