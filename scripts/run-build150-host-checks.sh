#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d /private/tmp/kyro-build150-checks.XXXXXX)
xcrun swiftc -D KYRO_SHORTCUT_HOST_TESTS -D KYRO_WIDGET_HOST_TESTS -parse-as-library -o "$output/checks" \
  iosApp/Tests/KyroBuild150HostChecks.swift iosApp/iosApp/Siri/KyroShortcutCommand.swift \
  iosApp/iosApp/Kyro/Widgets/KyroWidgetSnapshot.swift iosApp/iosApp/Shared/SiloURLScheme.swift
"$output/checks"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build149-host-checks.sh
