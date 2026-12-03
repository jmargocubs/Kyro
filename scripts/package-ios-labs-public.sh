#!/usr/bin/env bash
# Archive Labs with the Public configuration and a separate installation identity.
# This script does not publish. Use the approved catalog publisher after verification.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
build="${1:-}"
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo "Usage: $0 BUILD_NUMBER" >&2; exit 2; }
version="1.0.$build"
bundle=com.cubbiestream.kyro.labs
namespace=com.cubbiestream.kyrolabs
basename="Kyro-Labs-iOS-v$version-Build$build-Unsigned"
out="$ROOT/iosApp/artifacts/labs/$basename"
ipa="$out/$basename.ipa"

if pgrep -fl xcodebuild || pgrep -x swift-frontend; then
  echo "Another Xcode or Swift compile is active; refusing to compete." >&2
  exit 2
fi
[[ -z "$(git status --porcelain)" ]] || { echo "Build from a clean commit." >&2; exit 2; }
[[ "$(git branch --show-current)" == kyro/letterboxd-social-ios ]] || {
  echo "This packaging path is scoped to the isolated Letterboxd branch." >&2; exit 2;
}
python3 scripts/ci/check-public-source.py
python3 scripts/ci/check-build-privacy.test.py
python3 scripts/ci/check-public-ipa.test.py
gitleaks git --redact=100 --no-banner --log-opts=HEAD .
mkdir -p "$ROOT/iosApp/artifacts/labs"
mkdir "$out" # Refuse all collisions, including an earlier incomplete archive.
(
  cd iosApp
  xcodegen generate --spec project.yml
)

archive="$out/$basename.xcarchive"
xcodebuild archive -project iosApp/Silo.xcodeproj -scheme 'Kyro X Public' -configuration Public \
  -destination 'generic/platform=iOS' -archivePath "$archive" -jobs 2 \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= CODE_SIGN_ENTITLEMENTS= \
  SILO_BUILD_CHANNEL=sideload NORTHSIDE_TELEMETRY_ORIGIN= \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
  SILO_IOS_BUNDLE_ID="$bundle" KYRO_WIDGET_BUNDLE_ID="$bundle.Widgets" \
  SILO_NOTIFICATION_SERVICE_BUNDLE_ID="$bundle.NotificationService" \
  SILO_DOWNLOADS_ACTIVITY_BUNDLE_ID="$bundle.DownloadsActivity" \
  KYRO_IOS_DISPLAY_NAME='Kyro Labs' KYRO_IOS_INSTALLATION_CLASS=Labs KYRO_IOS_URL_SCHEME=kyrolabs \
  KYRO_IOS_APP_GROUP="group.$namespace" KYRO_IOS_KEYCHAIN_SUFFIX="$namespace.shared" \
  KYRO_IOS_TASK_PREFIX="$namespace" INFOPLIST_PREPROCESSOR_DEFINITIONS=KYRO_LABS_PLIST=1

app="$archive/Products/Applications/Silo.app"
python3 scripts/ci/validate-subtitle-packaging.py "$app"
python3 scripts/ci/check-labs-app.py "$app" "$build"
[[ "$(xcrun lipo -archs "$app/Silo")" == arm64 ]] || { echo "Expected arm64 only." >&2; exit 2; }
mkdir "$out/Payload"
ditto "$app" "$out/Payload/Silo.app"
(
  cd "$out"
  zip -qry "$basename.ipa.pending" Payload
)
python3 scripts/ci/check-public-ipa.py "$ipa.pending"
ln "$ipa.pending" "$ipa" # Exclusive publish into the final local path.
shasum -a 256 "$ipa"
printf 'IPA=%s\n' "$ipa"
