#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d /private/tmp/kyro-build151-checks.XXXXXX)
xcrun swiftc -D KYRO_NOTIFICATION_HOST_TESTS -D KYRO_STANDALONE_TESTS -parse-as-library -o "$output/checks" \
  iosApp/Tests/KyroBuild151HostChecks.swift iosApp/iosApp/Kyro/Notifications/KyroNotificationModel.swift \
  iosApp/iosApp/Kyro/Notifications/KyroNotificationBackup.swift iosApp/iosApp/Kyro/Settings/Backup/SettingsBackupCore.swift \
  iosApp/iosApp/Shared/SiloURLScheme.swift
"$output/checks"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build150-host-checks.sh
