#!/bin/zsh
# Builds the UltimateC driver extension, its host app and the uc-probe test tool.
#
#   ./build.sh                  unsigned build (checks that everything compiles)
#   ./build.sh --adhoc          ad-hoc signed with the entitlements (only loads with SIP off, see README)
#   ./build.sh --sign           signed with your Apple Development identity and DriverKit
#                               provisioning profiles (needs DEVELOPMENT_TEAM, see README)
#   ./build.sh --probe-only     only the uc-probe test tool
#
# Environment:
#   DEVELOPMENT_TEAM   your 10-character Apple team ID (for --sign)
#   BUNDLE_ID_PREFIX   bundle id of the host app; the driver is <prefix>.Driver
#                      (default app.snolly.UltimateC)
#   ICON_COLOR         icon shell colour as hex (default C8C0DE, the Ultimate C lavender)
#   ICON_ACCENT        icon d-pad/stick/button colour as hex (default 7F6CA2, its purple)
#
# Output: "build/8BitDo Ultimate C.app" (driver inside Contents/Library/SystemExtensions) and build/uc-probe.
# Nothing is installed or activated.

set -euo pipefail
cd "${0:A:h}"

MODE=unsigned
case "${1:-}" in
  "") ;;
  --adhoc) MODE=adhoc ;;
  --sign) MODE=sign ;;
  --probe-only) MODE=probe ;;
  -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

BUNDLE_ID_PREFIX="${BUNDLE_ID_PREFIX:-app.snolly.UltimateC}"
ICON_COLOR="${ICON_COLOR:-C8C0DE}"
ICON_ACCENT="${ICON_ACCENT:-7F6CA2}"
APP_NAME="8BitDo Ultimate C"
OUT="$PWD/build"
mkdir -p "$OUT"

# Heavy work goes through the shared machine lock when the Snolly repo sits next to this one.
LOCK="${0:A:h}/../snolly-apple-switch/Tools/machine-lock.py"
run() {
  if [[ -f "$LOCK" ]]; then python3 "$LOCK" build -- "$@"; else "$@"; fi
}

echo "== uc-probe"
run clang -fobjc-arc -fmodules -Wall -O1 -mmacosx-version-min=14.0 \
  -framework Foundation -framework IOKit -framework IOUSBHost -framework GameController -framework CoreHaptics \
  Tools/uc-probe/uc-probe.m -o "$OUT/uc-probe"
[[ $MODE == probe ]] && { echo "built $OUT/uc-probe"; exit 0; }

echo "== app icon (#$ICON_COLOR / #$ICON_ACCENT)"
swift Tools/make-icon.swift "$ICON_COLOR" "$ICON_ACCENT" HostApp/AppIcon.icns

echo "== Xcode project"
command -v xcodegen >/dev/null || { echo "xcodegen not found: brew install xcodegen" >&2; exit 1; }
xcodegen generate --quiet

ARGS=(-project UltimateC.xcodeproj -target UltimateC -configuration Release
      SYMROOT="$OUT/xcode" OBJROOT="$OUT/xcode/obj" BUNDLE_ID_PREFIX="$BUNDLE_ID_PREFIX")
case $MODE in
  unsigned|adhoc)
    ARGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO) ;;
  sign)
    [[ -n "${DEVELOPMENT_TEAM:-}" ]] || { echo "set DEVELOPMENT_TEAM to your Apple team ID" >&2; exit 1; }
    # -allowProvisioningUpdates lets Xcode register the bundle ids and create the DriverKit
    # development profiles in your developer account.
    # Development profiles grant the USB entitlement only as idVendor "*", so sign the driver
    # with the matching development entitlements (Driver/UltimateCDriver-Development.entitlements).
    ARGS+=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates
           DRIVER_ENTITLEMENTS=Driver/UltimateCDriver-Development.entitlements) ;;
esac

echo "== xcodebuild ($MODE)"
run xcodebuild "${ARGS[@]}" build | grep -E "^[^ ].*(error|warning): |BUILD (SUCCEEDED|FAILED)" || true
APP="$OUT/xcode/Release/$APP_NAME.app"
[[ -d "$APP/Contents/Library/SystemExtensions/$BUNDLE_ID_PREFIX.Driver.dext" ]] \
  || { echo "build failed: no driver inside $APP" >&2; exit 1; }

if [[ $MODE == adhoc ]]; then
  echo "== ad-hoc signing"
  DEXT=$(echo "$APP"/Contents/Library/SystemExtensions/*.dext)
  codesign --force --sign - --options runtime --entitlements Driver/UltimateCDriver.entitlements "$DEXT"
  codesign --force --sign - --options runtime --entitlements HostApp/UltimateC.entitlements "$APP"
fi

rm -rf "$OUT/UltimateC.app" "$OUT/$APP_NAME.app"
ditto "$APP" "$OUT/$APP_NAME.app"
echo "built $OUT/$APP_NAME.app ($MODE) and $OUT/uc-probe"
