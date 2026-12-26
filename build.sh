#!/bin/bash
# Build Fenny.app into build/. Usage: ./build.sh [Release|Debug] [--qa] (Release default: MLX is ~2x slower in Debug)
#   --qa  a Release build that honours the hidden -Fenny… QA switches (-FennyTranscribeFile, -FennySnapshotDir,
#         …; compilation condition FENNY_QA). Debug builds always do. Never ship it:
#         scripts/check-debug-flags.sh refuses a QA binary.
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${1:-Release}"
QA_SETTINGS=()
LOCAL_SETTINGS=()
case "${2:-}" in
  "") ;;
  --qa) QA_SETTINGS=(FENNY_QA_CONDITION=FENNY_QA) ;;
  *) echo "usage: $0 [Release|Debug] [--qa]" >&2; exit 1 ;;
esac
# Your own build settings (signing identity, team, …), one KEY=VALUE per line; not in git. See CONTRIBUTING.md.
# FENNY_BUILD_SETTINGS=<absolute path> uses another file.
SETTINGS_FILE="${FENNY_BUILD_SETTINGS:-local.build-settings}"
if [ -f "$SETTINGS_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    case "$line" in ""|"#"*) ;; *) LOCAL_SETTINGS+=("$line") ;; esac
  done < "$SETTINGS_FILE"
fi
xcodegen generate --quiet
# Pin dependencies: the generated project is not in git, so seed it with the package's committed
# Package.resolved plus the app's own Sparkle pin (SparklePin.json) and refuse to resolve to anything else.
SWIFTPM_DIR="Fenny.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$SWIFTPM_DIR"
/usr/bin/python3 -I - Packages/FennyKit/Package.resolved SparklePin.json "$SWIFTPM_DIR/Package.resolved" <<'PY'
import json, sys
resolved = json.load(open(sys.argv[1]))
pin = json.load(open(sys.argv[2]))
resolved["pins"] = sorted([p for p in resolved["pins"] if p["identity"] != pin["identity"]] + [pin],
                          key=lambda p: p["identity"])
resolved.pop("originHash", None)
json.dump(resolved, open(sys.argv[3], "w"), indent=2)
PY
xcodebuild -project Fenny.xcodeproj -scheme Fenny -configuration "$CONFIG" \
  -derivedDataPath build/DerivedData -destination 'platform=macOS,arch=arm64' \
  -onlyUsePackageVersionsFromResolvedFile \
  -skipPackagePluginValidation -skipMacroValidation ${LOCAL_SETTINGS[@]+"${LOCAL_SETTINGS[@]}"} ${QA_SETTINGS[@]+"${QA_SETTINGS[@]}"} build 2>&1 | \
  grep -E "error:|warning: .*Fenny|BUILD (SUCCEEDED|FAILED)" && BUILD_STATUS=0 || BUILD_STATUS=("${PIPESTATUS[@]}")
# xcodebuild's own status decides, not grep's: a failed compile leaves the previous product in place, and
# a stale app would look like a fresh build.
[ "${BUILD_STATUS[0]}" = "0" ] || { echo "ERROR: xcodebuild failed (status ${BUILD_STATUS[0]})" >&2; exit 1; }
APP="build/DerivedData/Build/Products/$CONFIG/Fenny.app"
test -d "$APP" || { echo "ERROR: $APP was not built" >&2; exit 1; }

# Release must not be debuggable or load unsigned code: these entitlements would let any process of
# the same user attach to Fenny (or inject a dylib) and inherit its microphone / Accessibility /
# Input Monitoring grants.
if [ "$CONFIG" = "Release" ]; then
  ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null || true)"
  for key in com.apple.security.get-task-allow com.apple.security.cs.allow-jit \
             com.apple.security.cs.disable-library-validation com.apple.security.cs.allow-unsigned-executable-memory; do
    if grep -q "$key" <<<"$ENTITLEMENTS"; then
      echo "ERROR: Release build carries $key — refusing to ship it." >&2
      exit 1
    fi
  done
fi
echo "App: $APP"
[ "${#QA_SETTINGS[@]}" -eq 0 ] || echo "QA build (FENNY_QA): honours the -Fenny… debug switches — never ship or install it."
