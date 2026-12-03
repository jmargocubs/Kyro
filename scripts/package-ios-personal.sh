#!/usr/bin/env bash
# Private Personal unsigned IPA. Local-only — never upload to GitHub releases,
# catalogs, or Nullsign. Prefer Fastlane when Ruby 3.3 + bundler are available;
# otherwise archive and zip with xcodebuild (same unsigned Payload layout).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if pgrep -x xcodebuild >/dev/null; then
  echo "Refusing to start: another xcodebuild is active." >&2
  exit 2
fi

test -f iosApp/Signing/Personal.local.xcconfig || {
  echo "Create ignored iosApp/Signing/Personal.local.xcconfig first." >&2
  exit 2
}

# Letterboxd Social experimental Personal package: distinct build/artifact.
MARKETING_VERSION="${MARKETING_VERSION:-1.0.166}"
BUILD_NUMBER="${BUILD_NUMBER:-166}"
PERSONAL_IPA_LABEL="${PERSONAL_IPA_LABEL:-LetterboxdSocial}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT/iosApp/artifacts/personal}"
ARCHIVE_PATH="${ARCHIVE_PATH:-$OUTPUT_DIR/Kyro-Personal-${PERSONAL_IPA_LABEL}.xcarchive}"
IPA_NAME="${PERSONAL_IPA_NAME:-KyroX-Personal-${PERSONAL_IPA_LABEL}-${MARKETING_VERSION}-Build${BUILD_NUMBER}-Unsigned.ipa}"
IPA_PATH="$OUTPUT_DIR/$IPA_NAME"
# Empty DERIVED_DATA => Xcode shared default DerivedData (saves disk vs a private copy).
DERIVED_DATA="${DERIVED_DATA-}"

mkdir -p "$OUTPUT_DIR"

run_fastlane_if_available() {
  if ! command -v bundle >/dev/null; then
    return 1
  fi
  if ! bundle check >/dev/null 2>&1; then
    return 1
  fi
  MARKETING_VERSION="$MARKETING_VERSION" \
  BUILD_NUMBER="$BUILD_NUMBER" \
  PERSONAL_IPA_LABEL="$PERSONAL_IPA_LABEL" \
  PERSONAL_IPA_NAME="$IPA_NAME" \
  bundle exec fastlane ios ipa_ios_personal
}

package_with_xcodebuild() {
  echo "Fastlane/Ruby 3.3 unavailable; packaging with xcodebuild (Personal unsigned)."
  command -v xcodegen >/dev/null || { echo "xcodegen is required" >&2; exit 2; }
  (
    cd iosApp
    xcodegen generate --spec project.yml
  )

  # Remove a previous archive/IPA with the same experimental names only.
  python3 - "$IPA_PATH" "$ARCHIVE_PATH" <<'PY'
import pathlib, shutil, sys
ipa, archive = map(pathlib.Path, sys.argv[1:3])
if ipa.exists():
    ipa.unlink()
if archive.exists():
    shutil.rmtree(archive)
PY

  XCODEBUILD_ARGS=(
    archive
    -project iosApp/Silo.xcodeproj
    -scheme "Kyro X Personal"
    -configuration Personal
    -destination "generic/platform=iOS"
    -archivePath "$ARCHIVE_PATH"
    -disableAutomaticPackageResolution
    -onlyUsePackageVersionsFromResolvedFile
    -jobs 2
    -showBuildTimingSummary
    MARKETING_VERSION="$MARKETING_VERSION"
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
    CODE_SIGNING_ALLOWED=NO
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGN_IDENTITY=
    CODE_SIGN_ENTITLEMENTS=
  )
  if [ -n "${DERIVED_DATA}" ]; then
    XCODEBUILD_ARGS+=(-derivedDataPath "$DERIVED_DATA")
  fi
  xcodebuild "${XCODEBUILD_ARGS[@]}"

  APP_PATH="$ARCHIVE_PATH/Products/Applications/Silo.app"
  test -d "$APP_PATH" || { echo "Expected app missing: $APP_PATH" >&2; exit 2; }

  python3 scripts/ci/validate-subtitle-packaging.py "$APP_PATH"

  python3 - "$OUTPUT_DIR" "$APP_PATH" "$IPA_NAME" <<'PY'
import pathlib, shutil, subprocess, sys
out, app, ipa_name = map(pathlib.Path, sys.argv[1:4])
payload = out / "Payload"
if payload.exists():
    shutil.rmtree(payload)
payload.mkdir(parents=True)
shutil.copytree(app, payload / app.name, symlinks=True)
subprocess.check_call(["zip", "-qry", str(ipa_name), "Payload"], cwd=out)
shutil.rmtree(payload)
PY

  test -f "$IPA_PATH"
  echo "Unsigned IPA written to $IPA_PATH"
}

if run_fastlane_if_available; then
  :
else
  package_with_xcodebuild
fi

echo "Personal IPA is private at iosApp/artifacts/personal; never upload it to GitHub releases/catalogs or Nullsign."
echo "IPA=$IPA_PATH"
echo "MARKETING_VERSION=$MARKETING_VERSION BUILD_NUMBER=$BUILD_NUMBER"
