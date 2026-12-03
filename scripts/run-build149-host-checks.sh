#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d /private/tmp/kyro-build149-checks.XXXXXX)
xcrun swiftc -D KYRO_WIDGET_HOST_TESTS -parse-as-library -o "$output/checks" \
  iosApp/Tests/KyroBuild149HostChecks.swift iosApp/iosApp/Kyro/Widgets/KyroWidgetSnapshot.swift \
  iosApp/iosApp/Shared/SiloURLScheme.swift
"$output/checks" "$output"
for plist in iosApp/Silo.entitlements iosApp/KyroWidgets/KyroWidgets.entitlements; do
  plutil -lint "$plist"
  test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$plist")" = "\$(KYRO_IOS_APP_GROUP)"
done
rg -q '^    KYRO_IOS_APP_GROUP: group\.com\.cubbiestream\.kyro$' iosApp/project.yml
test "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' iosApp/KyroWidgets/Info.plist)" = com.apple.widgetkit-extension
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
for build in 148 147 146 145 133 137 142 143 144; do
  bash "scripts/run-build$build-host-checks.sh" --behavior-only
done
