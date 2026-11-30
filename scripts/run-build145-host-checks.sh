#!/bin/bash
# Build 145 host checks, in three groups reported separately:
#   processed audio   real samples through the DSP, and a WAV file through the
#                     MTAudioProcessingTap via AVAssetReader (AVFoundation on this Mac)
#   synthetic logic   chapter trust, intro/outro, Undo and loop prevention,
#                     version identity, presets, inheritance, backup
#   source contracts  settings routes, player wiring, lifecycle rules
# Then Builds 133, 137, 142, 143 and 144 behavior checks, and a guard that Radio,
# IPTV audio, Home, Sports, Live TV, video players and tvOS are unchanged since Build 144.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build145-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build145" \
  iosApp/Tests/KyroBuild145HostChecks.swift \
  "$ROOT"/Podcasts/KyroPodcast{Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists,EpisodeText,Automation,AudioDSP,AudioTap,Skipping}.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build145"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build133-host-checks.sh --behavior-only
bash scripts/run-build137-host-checks.sh --behavior-only
bash scripts/run-build142-host-checks.sh --behavior-only
bash scripts/run-build143-host-checks.sh --behavior-only
bash scripts/run-build144-host-checks.sh --behavior-only

BASE=de7dce7cf9205e5793cb6dfb0e8845731e69747d
git diff --exit-code "$BASE" -- \
  "$ROOT"/Radio "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation \
  iosApp/iosApp/Screens/Player iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV \
  iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 145: Radio, IPTV audio, Home, Sports, Live TV, video players and tvOS unchanged since Build 144."
