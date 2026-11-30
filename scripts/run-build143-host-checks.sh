#!/bin/bash
# Build 143 host checks: episode details text and link safety, feed notes
# cleanup and identity, show search/sort/filter, the three-section Library,
# Radio source titles, display names, station switching, the sleep timer and
# podcast system-media contracts. Then the Build 133, 137 and 142 behavior
# checks, and a guard that the audio engines and Radio's accepted Lock Screen
# code are unchanged since Build 142.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build143-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build143" \
  iosApp/Tests/KyroBuild143HostChecks.swift \
  "$ROOT"/Podcasts/KyroPodcast{Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists,EpisodeText}.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine,StationNavigation}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build143"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build133-host-checks.sh --behavior-only
bash scripts/run-build137-host-checks.sh --behavior-only
bash scripts/run-build142-host-checks.sh --behavior-only

BASE=c5b9de5447d0b59f8972f62ff7f4c1bad2b98fb3
git diff --exit-code "$BASE" -- \
  "$ROOT"/Radio/Kyro{RadioPlayer,RadioPlaybackMachine,IPTVAudioEngine,IPTVMusicClassifier,RadioLibrary,RadioBackupSettings}.swift \
  "$ROOT"/Podcasts/KyroPodcast{Downloads,Network,Catalog,Playlists,Backup}.swift \
  "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation "$ROOT"/Settings \
  iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 143: audio engines, Radio Lock Screen code, Home, Sports, Live TV, Settings and tvOS unchanged since Build 142."
