#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if pgrep -x xcodebuild >/dev/null; then
  echo "Refusing to start: another xcodebuild is active." >&2; exit 2
fi
command -v gitleaks >/dev/null || { echo "gitleaks is required" >&2; exit 2; }
python3 scripts/ci/check-public-source.py
python3 scripts/ci/check-build-privacy.test.py
python3 scripts/ci/check-public-ipa.test.py
gitleaks git --redact --no-banner --log-opts=HEAD .
cd iosApp
xcodegen generate
OUT="$ROOT/iosApp/artifacts/public"
mkdir -p "$OUT"
MARKETING_VERSION=1.0.164 BUILD_NUMBER=164 bundle exec fastlane ios ipa_ios_unsigned
BUILT="$ROOT/build/public-ios-unsigned/Silo-unsigned.ipa"
test -f "$BUILT"
IPA="$OUT/KyroX-iOS.ipa"
cp "$BUILT" "$IPA"
python3 "$ROOT/scripts/ci/check-public-ipa.py" "$IPA"
shasum -a 256 "$IPA" | tee "$IPA.sha256"
