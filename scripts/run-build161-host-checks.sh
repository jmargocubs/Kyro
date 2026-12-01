#!/bin/bash
# Build 161 host checks: podcast listening status (follow choice, bulk and
# per-episode marks, new-vs-historical detection, refresh/relaunch
# persistence, statistics isolation, large catalogs, backup codec, SwiftUI
# source contracts), then the Build 146 podcast behavior checks.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build161-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build161" \
  iosApp/Tests/KyroBuild161HostChecks.swift \
  "$ROOT"/Podcasts/KyroPodcast{Activity,History,Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists,EpisodeText,EpisodeStatus,Automation,AudioDSP,AudioTap,Skipping,LibraryLayout,Recommendations,RecommendationCatalog}.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build161"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build146-host-checks.sh --behavior-only
