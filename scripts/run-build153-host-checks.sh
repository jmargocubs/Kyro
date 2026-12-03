#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d /private/tmp/kyro-build153-checks.XXXXXX)
root=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -D KYRO_BUILD153_PODCAST -parse-as-library \
  -o "$output/discover" iosApp/Tests/KyroBuild153HostChecks.swift \
  "$root"/Podcasts/KyroPodcast{Activity,History,Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists,EpisodeText,Automation,AudioDSP,AudioTap,Skipping,Recommendations,RecommendationCatalog,RecommendationService,LibraryLayout}.swift \
  "$root"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$root"/Radio/KyroIPTVMusicClassifier.swift "$root"/Settings/Backup/SettingsBackupCore.swift
"$output/discover" "$output"
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_NOTIFICATION_HOST_TESTS -D KYRO_WIDGET_HOST_TESTS -D KYRO_BUILD153_ALERTS \
  -parse-as-library -o "$output/alerts" iosApp/Tests/KyroBuild153HostChecks.swift \
  "$root"/Notifications/KyroNotificationModel.swift "$root"/Notifications/KyroNotificationBackup.swift \
  "$root"/Settings/Backup/SettingsBackupCore.swift "$root"/Widgets/KyroWidgetSnapshot.swift \
  iosApp/iosApp/Shared/SiloURLScheme.swift
mkdir -p "$output/widgets"
"$output/alerts" "$output/widgets"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build151-host-checks.sh
