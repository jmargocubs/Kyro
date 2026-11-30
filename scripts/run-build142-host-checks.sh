#!/bin/bash
# Build 142 host checks: podcast discovery sources (trending, subscriber chart,
# networks, collections), region, Up Next, playlists, smart filters, new-episode
# marks and Settings Backup. Pass --live for bounded requests (at most 10) to
# Apple's public chart and lookup endpoints.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build142-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build142" \
  iosApp/Tests/KyroBuild142HostChecks.swift \
  "$ROOT"/Podcasts/KyroPodcast{Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists}.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
if [[ ${1:-} == --live ]]; then
  perl -e 'alarm shift; exec @ARGV' 180 "$OUTPUT/build142" --live
else
  "$OUTPUT/build142"
fi
if [[ ${1:-} == --behavior-only || ${1:-} == --live ]]; then exit 0; fi

# Earlier podcast, radio and backup behavior still holds.
bash scripts/run-build133-host-checks.sh --behavior-only
bash scripts/run-build137-host-checks.sh --behavior-only

# Engines, Home, Sports, Live TV, the shell and tvOS are unchanged since Build 141.
BASE=2ad764bb65c7773721846961d13642d553fbc299
git diff --exit-code "$BASE" -- \
  "$ROOT"/Podcasts/KyroPodcast{Player,Downloads,Feed,Network,Backup,Cassette}.swift "$ROOT"/Podcasts/KyroModernPlayers.swift \
  "$ROOT"/Radio "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation \
  iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 142: protected files unchanged since Build 141."
