#!/usr/bin/env bash
# MAUS AI — one-command iOS build script (run on a Mac with Xcode 15+).
#
#   ./build.sh run              build + install + launch on the iOS Simulator
#   ./build.sh device           build & install on a USB-connected iPhone (paid team)
#   ./build.sh ipa              produce build/MausAI-unsigned.ipa (for signing)
#   ./build.sh device --free    same, but signed with your FREE Apple ID
#                               (no aps-environment; push only works while the
#                               app is running, over WebSocket; 7-day re-sign)
#   ./build.sh ipa --free       build/MausAI-freesign-unsigned.ipa — for
#                               Sideloadly / AltStore sideloading on Windows/Mac
#
# XcodeGen is installed automatically if missing.
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE_ID="app.maus.MausAI"
SCHEME="MausAI"
SIM_NAME="${SIM_NAME:-iPhone 15}"
SPEC="project.yml"

# ── Flags ────────────────────────────────────────────────────────────────────
say()  { printf "\033[1;36m[maus]\033[0m %s\n" "$*"; }
fail() { printf "\033[1;31m[error]\033[0m %s\n" "$*" >&2; exit 1; }

MODE=""
FREE=0
for arg in "$@"; do
  case "$arg" in
    run|device|ipa) MODE="$arg" ;;
    --free) FREE=1 ;;
    *) fail "Unknown argument '$arg'. Use: run | device | ipa [--free]" ;;
  esac
done
MODE="${MODE:-run}"

if [ "$FREE" = 1 ]; then
  SPEC="project-freesign.yml"
  say "FREE-SIGNING mode: no push entitlements (7-day provisioning)."
  say "App chalti rahegi (WebSocket) to chat/calls sab chalega; app band hone par push nahi milega (free Apple ID limit)."
  say "Har 7 din baad dobara sign/install karna hoga: ./build.sh $MODE --free"
fi

# ── Preflight ────────────────────────────────────────────────────────────────
xcodebuild -version >/dev/null 2>&1 || fail "Xcode nahi mila. Is Mac par Xcode 15+ install karo (App Store), phir: sudo xcode-select -s /Applications/Xcode.app"
if ! command -v xcodegen >/dev/null 2>&1; then
  say "XcodeGen missing — brew install xcodegen (once)…"
  command -v brew >/dev/null 2>&1 || fail "Homebrew bhi nahi hai. Pehle brew install karo: https://brew.sh"
  brew install xcodegen
fi
say "Generating MausAI.xcodeproj from $SPEC…"
xcodegen generate --spec "$SPEC" >/dev/null

if [ "$FREE" = 0 ] && [ "$MODE" != "run" ]; then
  say "Tip: paid developer team nahi hai to './build.sh $MODE --free' use karo."
fi

# ── Modes ────────────────────────────────────────────────────────────────────
case "$MODE" in
  run)
    xcrun simctl list devices | grep -q "$SIM_NAME" || fail "Simulator '$SIM_NAME' nahi mila. Xcode → Settings → Platforms se iOS simulator download karo, ya SIM_NAME='iPhone 15 Pro' ./build.sh run chalao."
    say "Building for simulator…"
    xcodebuild -project MausAI.xcodeproj -scheme "$SCHEME" \
      -destination "platform=iOS Simulator,name=$SIM_NAME" \
      -derivedDataPath build build -quiet
    APP=$(find build/Build/Products -name "MausAI.app" -path "*iphonesimulator*" | head -1)
    xcrun simctl boot "$SIM_NAME" 2>/dev/null || true
    open -a Simulator
    say "Installing & launching on $SIM_NAME…"
    xcrun simctl install "$SIM_NAME" "$APP"
    xcrun simctl launch "$SIM_NAME" "$BUNDLE_ID"
    say "App chal raha hai ✅ — Welcome screen par apna server URL daalo."
    ;;

  device)
    xcrun devicectl list devices 2>/dev/null | grep -qi iphone || fail "Koi iPhone connected nahi (USB). Ya phir Xcode mein khol kar ⌘R daba do."
    if [ "$FREE" = 1 ]; then
      say "FREE signing: Xcode → Settings → Accounts → apna Apple ID add karo aur yahan Team select hona chahiye (MausAI target → Signing & Capabilities)."
    fi
    say "Building & installing on connected iPhone…"
    xcodebuild -project MausAI.xcodeproj -scheme "$SCHEME" \
      -destination "generic/platform=iOS" \
      -allowProvisioningUpdates build -quiet
    APP=$(find build/Build/Products -name "MausAI.app" -path "*iphoneos*" | head -1)
    xcrun devicectl device install app --device "$(xcrun devicectl list devices -q | head -1)" "$APP" 2>/dev/null \
      || { say "devicectl install skip — Xcode khol kar ⌘R dabao (signing wahan sahooltar hai)."; exit 0; }
    say "iPhone par install ho gaya ✅$([ "$FREE" = 1 ] && echo ' (7 din valid — baad me dobara: ./build.sh device --free)')"
    ;;

  ipa)
    OUT="MausAI-unsigned.ipa"
    [ "$FREE" = 1 ] && OUT="MausAI-freesign-unsigned.ipa"
    say "Archiving (unsigned)…"
    xcodebuild -project MausAI.xcodeproj -scheme "$SCHEME" \
      -destination "generic/platform=iOS" \
      -configuration Release -derivedDataPath build \
      CODE_SIGNING_ALLOWED=NO archive -quiet
    mkdir -p Payload
    rm -rf Payload/MausAI.app
    cp -R "$(find build/Build/Products -name "MausAI.app" -path "*iphoneos*" | head -1)" Payload/
    zip -qr "$OUT" Payload && rm -rf Payload
    say "build/$OUT ready ✅"
    if [ "$FREE" = 1 ]; then
      say "Yeh ipa Sideloadly/AltStore se apni FREE Apple ID se sign kar ke iPhone par daal sakte ho (7-day)."
    else
      say "Device par lagane se pehle apni Apple ID / TestFlight se sign karo."
    fi
    ;;

  *)
    fail "Unknown mode '$MODE'. Use: run | device | ipa [--free]"
    ;;
esac
