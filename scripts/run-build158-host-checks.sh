#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build158-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build158" \
  iosApp/Tests/KyroBuild158HostChecks.swift \
  "$ROOT"/Radio/KyroRadio{CustomSources,SourceIntegration,SourceBrand,Activity,Personalization,PlayerTheme,Models,PlaybackMachine,BrowserClient,Library,Equalizer,TrackMetadata,LibraryLayout,Collections,Genres,StationNavigation,BackupSettings}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Podcasts/KyroPodcast{Activity,Feed,Network,Library,ListeningStatus}.swift \
  "$ROOT"/Home/KyroHome{Preferences,Arrangement}.swift \
  "$ROOT"/Sports/Models/KyroSportsModels.swift \
  "$ROOT"/Sports/Providers/KyroSportsProvider.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift \
  "$ROOT"/Settings/Backup/SettingsBackupRestore.swift
"$OUTPUT/build158" "$1" "$2"
