#!/bin/bash
# Build 144 host checks: autoplay selection (same show, fallback, newest,
# shuffle, overrides, queue precedence, no repeats, termination), per-show
# inheritance, automation settings and status, download planning and
# protection, notification deduplication, Discover arrangement, backup and
# migration safety, and player/system contracts. Then Builds 133, 137, 142 and
# 143 behavior checks, and a guard that Radio, IPTV audio, Home, Sports, Live
# TV and tvOS are unchanged since Build 143.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build144-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build144" \
  iosApp/Tests/KyroBuild144HostChecks.swift \
  "$ROOT"/Podcasts/KyroPodcast{Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists,EpisodeText,Automation,AudioDSP,Skipping}.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build144"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build133-host-checks.sh --behavior-only
bash scripts/run-build137-host-checks.sh --behavior-only
bash scripts/run-build142-host-checks.sh --behavior-only
bash scripts/run-build143-host-checks.sh --behavior-only

BASE=580256718ec3182e9cafa5e23212c62a71b7b3f9
git diff --exit-code "$BASE" -- \
  "$ROOT"/Radio "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation \
  iosApp/iosApp/Screens/Player iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV \
  iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 144: Radio, IPTV audio, Home, Sports, Live TV, video players and tvOS unchanged since Build 143."
