#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="$(mktemp -d)"
xcrun swiftc -D KYRO_LABS_RELEASE_HOST_CHECKS -D KYRO_WIDGET_HOST_TESTS -parse-as-library -o "$output/checks" \
  iosApp/Tests/KyroLabsReleaseHostChecks.swift iosApp/iosApp/Shared/SiloURLScheme.swift \
  iosApp/iosApp/Kyro/Widgets/KyroWidgetSnapshot.swift
for variant in stable labs; do
  bundle=com.cubbiestream.kyro
  if [[ "$variant" == labs ]]; then bundle="$bundle.labs"; fi
  app="$output/$variant.app/Contents"
  mkdir -p "$app/MacOS"
  plutil -create xml1 "$app/Info.plist"
  plutil -insert CFBundleIdentifier -string "$bundle" "$app/Info.plist"
  plutil -insert CFBundleExecutable -string checks "$app/Info.plist"
  cp "$output/checks" "$app/MacOS/checks"
  "$app/MacOS/checks" "$variant"
done
