# MAUS AI — iPhone app: APNI iPhone par FREE install (no App Store, no paid account)

Aapko App Store ki zaroorat **nahi** hai. Apne iPhone par apna app chalane ke
2 free tareeqe hain — dono mein app 7 din baad re-sign karni hoti hai (Apple
free account ki limit), baaki sab kaam karta hai.

**Free account ke saath kya chalega:**
- ✅ Chat (streaming), agents, activity, settings — sab
- ✅ Outgoing voice calls
- ✅ **Incoming calls jab app khula/background mein hai** (CallKit sahi iPhone
  call UI ke saath — server ka WebSocket seedha CallKit ko report karta hai)
- ✅ Bridge-mode call audio background mein
- ❌ App poora band ho to push/incoming call nahi (yeh $99/saal wale developer
  account ki feature hai — chahiye ho to baad mein bina code change ke enable ho jata hai)

---

## Tareeqa A — Mac hai to (sabse seedha)

```bash
cd maus-ai-ios-app/apps/ios
./build.sh device --free
```

Pehli baar: Xcode kholo → Settings → Accounts → **apna normal Apple ID add
karo** (jo iPhone/iCloud wala hai, free hai) → MausAI target → Signing &
Capabilities → Team = apna (personal) team select karo. Phir script sab khud
karega — iPhone USB se juda ho.

Har 7 din baad: iPhone dobara USB se lagao aur `./build.sh device --free` dobara
chalao. 1 minute ka kaam hai.

## Tareeqa B — Mac NAHI hai (GitHub + Sideloadly, Windows ya Mac PC)

**Step 1 — GitHub par cloud build (free):**
1. `maus-ai-ios-app/` folder ka content ek **private GitHub repo** mein push karo.
2. Repo → **Actions** tab → "iOS build" → **Run workflow** → wait (10–15 min).
3. Build page se artifact download karo: **`maus-ios-freesign-unsigned-ipa`**
   (yahi free-sign wali hai — isme push entitlement nahi, is liye free Apple ID
   se sign ho jati hai).

**Step 2 — Sideloadly se iPhone par daalo (free):**
1. Windows PC par [sideloadly.io](https://sideloadly.io) se Sideloadly install
   karo (Apple se iTunes + iCloud bhi install karne ko kahe to dono karo —
   driver ke liye zaroori hai; install ke baad PC restart karo).
2. iPhone USB se jodo → pehli baar phone par "Trust This Computer" dabao.
3. Sideloadly kholo: ipa drag karo → **Apple ID** field mein apna email →
   **Start**. Password Apple ka maangega (Apple ID ka, 2FA ho to app-specific
   password: appleid.apple.com → Sign-In & Security → App-Specific Passwords).
4. Phone par: Settings → General → VPN & Device Management → apna Apple ID →
   **Trust** karo.
5. App icon dabao → Welcome screen → **server URL** (aapke VPS ka MAUS URL) →
   pairing code (dashboard se) ya owner password → done.

**Har 7 din baad:** iPhone dobara PC se jodo, Sideloadly mein same ipa par
dabaya Start — purani app ki jagah update ho jayegi (data nahi udta).
(AltStore/SideStore use karo to same-network par auto-refresh bhi hota hai.)

## Server connect karna

App pehli launch par **server URL** maangegi. Aapka MAUS backend VPS par chalna
chahiye (deploy: `deploy/` folder, guide `docs/DEPLOYMENT.md`; sandbox preview
ka URL sirf preview ke liye hai). Dashboard se pairing code generate karo ya
owner password use karo.

## Files ka map

| File | Kya hai |
|---|---|
| `apps/ios/` | Poora SwiftUI app (34 Swift files) |
| `apps/ios/project.yml` | XcodeGen spec (paid/push build) |
| `apps/ios/project-freesign.yml` | Free-sign spec (no push entitlements) |
| `apps/ios/build.sh` | Ek-command build: `run / device / ipa [--free]` |
| `.github/workflows/ios-build.yml` | Bina-Mac cloud build (3 artifacts) |
| `docs/API-CONTRACT.md` | App ↔ backend API surface |
| `docs/DEPLOYMENT.md` | VPS par server deploy guide |

Details: `apps/ios/README.md`
