#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if pgrep -x xcodebuild >/dev/null; then
  echo "Refusing to start: another xcodebuild is active." >&2; exit 2
fi
test -f iosApp/Signing/Personal.local.xcconfig || {
  echo "Create ignored iosApp/Signing/Personal.local.xcconfig first." >&2; exit 2;
}
MARKETING_VERSION=1.0.163 BUILD_NUMBER=163 bundle exec fastlane ios ipa_ios_personal
echo "Personal IPA is private at iosApp/artifacts/personal; never upload it to GitHub releases/catalogs."
