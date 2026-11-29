#!/bin/bash
# Build 155 host checks, in three groups reported separately:
#   processed audio   real samples through the Radio equalizer/leveler/limiter, and a
#                     WAV file through the Radio MTAudioProcessingTap via AVAssetReader
#   synthetic logic   ICY/ID3/guide metadata, de-duplication, the song log, artwork
#                     matching and the bounded lookup, presets, inheritance, layout, backup
#   source contracts  player wiring, Library order, the shared EQ control
# Then the Build 153 chain, and a guard that Home, Sports, Live TV, the shell,
# video players and tvOS are unchanged since Build 154.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build155-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -parse-as-library -o "$OUTPUT/build155" \
  iosApp/Tests/KyroBuild155HostChecks.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine,TrackMetadata,Equalizer,AudioTap,LibraryLayout}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build155" "$PWD"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build128-host-checks.sh
bash scripts/run-build143-host-checks.sh --behavior-only
bash scripts/run-build153-host-checks.sh --behavior-only

BASE=b31f42b894ae2af3cf24171a791fd298179b4eba
git diff --exit-code "$BASE" -- \
  "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation \
  iosApp/iosApp/Screens/Player iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV \
  iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 155: Home, Sports, Live TV, shell, video players and tvOS unchanged since Build 154."
