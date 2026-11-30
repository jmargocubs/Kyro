#!/bin/bash
# Build 159 host checks, reported in groups:
#   real feed           the 7,044-station iHeartRadio M3U and its XMLTV (downloaded for Build 158)
#   recorded responses  iHeartRadio live-meta and directory answers captured 2026-11-29
#   synthetic logic     title cleanup, source scopes, recognition policy, preferences, brands
#   source contracts    one connection, cancelled stale work, logos bundled
# Then the Build 158, 157, 156 and 155 chains (155 runs 128, 143 and 153) and a guard
# that Home, Sports, Podcasts, Live TV, the shell, video players and tvOS are unchanged
# since Build 158.
#
# Usage: scripts/run-build159-host-checks.sh [iheart.m3u] [iheart.xml]
set -euo pipefail
cd "$(dirname "$0")/.."
M3U="${1:-/private/tmp/kyro158.m3u}"
XML="${2:-/private/tmp/kyro158.xml}"
for feed in "$M3U" "$XML"; do
  [[ -f "$feed" ]] || { echo "Missing feed copy: $feed (download the Build 158 iHeartRadio M3U and XMLTV first)"; exit 1; }
done
OUTPUT="$(mktemp -d /private/tmp/kyro-build159-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build159" \
  iosApp/Tests/KyroBuild159HostChecks.swift \
  "$ROOT"/Radio/KyroRadio{CustomSources,SourceIntegration,SourceBrand,Activity,Personalization,PlayerTheme,Models,PlaybackMachine,BrowserClient,Library,Equalizer,TrackMetadata,LibraryLayout,Collections,Genres,StationNavigation,BackupSettings}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Podcasts/KyroPodcast{Activity,Feed,Network,Library,ListeningStatus}.swift \
  "$ROOT"/Home/KyroHome{Preferences,Arrangement}.swift \
  "$ROOT"/Sports/Models/KyroSportsModels.swift \
  "$ROOT"/Sports/Providers/KyroSportsProvider.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift \
  "$ROOT"/Settings/Backup/SettingsBackupRestore.swift
"$OUTPUT/build159" "$PWD" "$M3U" "$XML"
if [[ ${3:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build158-host-checks.sh "$M3U" "$XML"
bash scripts/run-build157-host-checks.sh
bash scripts/run-build156-host-checks.sh --behavior-only
bash scripts/run-build155-host-checks.sh

BASE=be535fc3a98bbf4ef2cf668449bce9359611d027
git diff --exit-code "$BASE" -- \
  "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation "$ROOT"/Podcasts \
  iosApp/iosApp/Screens/Player iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV \
  iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 159: Home, Sports, Podcasts, Live TV, shell, video players and tvOS unchanged since Build 158."
