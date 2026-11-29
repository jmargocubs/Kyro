#!/bin/bash
# Build 132 host checks: player theme persistence and backup, turntable motion
# rules, source contracts, and a scope guard against the pre-157 baseline.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build132-checks.XXXXXX)"
xcrun swiftc -D KYRO_STANDALONE_TESTS -parse-as-library -o "$OUTPUT/build132" \
  iosApp/Tests/KyroBuild132HostChecks.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadioPlayerTheme.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadioModels.swift \
  iosApp/iosApp/Kyro/Radio/KyroIPTVMusicClassifier.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadioBrowserClient.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadioLibrary.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadioPlaybackMachine.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadioBackupSettings.swift \
  iosApp/iosApp/Kyro/Radio/KyroRadio{Equalizer,LibraryLayout,TrackMetadata,Collections}.swift \
  iosApp/iosApp/Kyro/Home/KyroHomePreferences.swift \
  iosApp/iosApp/Kyro/Home/KyroHomeArrangement.swift \
  iosApp/iosApp/Kyro/Home/KyroHomeBackupSettings.swift \
  iosApp/iosApp/Kyro/Sports/Models/KyroSportsModels.swift \
  iosApp/iosApp/Kyro/Sports/Providers/KyroSportsProvider.swift \
  iosApp/iosApp/Kyro/Settings/Backup/SettingsBackupCore.swift \
  iosApp/iosApp/Kyro/Settings/Backup/SettingsBackupRestore.swift
"$OUTPUT/build132"
# Build 157 changes player instrumentation and adds a directory cache entry
# point. Its checks cover those files; the remaining components stay protected.
BASE=3b8241c4
PROTECTED=(
  iosApp/iosApp/Kyro/Radio/KyroRadioPlaybackMachine.swift
  iosApp/iosApp/Kyro/Radio/KyroRadioDiscoverModel.swift
  iosApp/iosApp/Kyro/Radio/KyroRadioLibrary.swift
  iosApp/iosApp/Control/iOS/NowPlayingShelf.swift
  iosApp/iosApp/Kyro/Home
  iosApp/iosApp/Kyro/Sports
  iosApp/iosApp/LiveTV
  iosApp/iosApp/Kyro/Shell
  iosApp/iosApp/Screens/Home
)
if git diff --quiet "$BASE" -- "${PROTECTED[@]}"; then
  echo "Protected Radio transport and library models, mini-player slot, Home, Sports, Live TV and shell: unchanged since Build 156."
else
  echo "Protected files changed since Build 133:" >&2
  git diff --stat "$BASE" -- "${PROTECTED[@]}" >&2
  exit 1
fi
