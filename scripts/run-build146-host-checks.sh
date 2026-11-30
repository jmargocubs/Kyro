#!/bin/bash
# Build 146 host checks: episode status, New Releases filtering and counts,
# effective autoplay mode, audio processing status, ad mark version safety and
# SwiftUI source contracts. Then the Build 133, 137, 142–145 behavior checks,
# and a guard that Radio, IPTV audio, Home, Sports, Live TV, video players,
# the podcast DSP's playback surfaces and tvOS are unchanged since Build 145.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build146-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$OUTPUT/build146" \
  iosApp/Tests/KyroBuild146HostChecks.swift \
  "$ROOT"/Podcasts/KyroPodcast{Feed,Network,Library,ListeningStatus,Charts,Catalog,Playlists,EpisodeText,EpisodeStatus,Automation,AudioDSP,AudioTap,Skipping}.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build146"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build145-host-checks.sh --behavior-only
bash scripts/run-build133-host-checks.sh --behavior-only
bash scripts/run-build137-host-checks.sh --behavior-only
bash scripts/run-build142-host-checks.sh --behavior-only
bash scripts/run-build143-host-checks.sh --behavior-only
bash scripts/run-build144-host-checks.sh --behavior-only

BASE=718b07928b56d3a80fa6cb156298844cf32ce9ae
git diff --exit-code "$BASE" -- \
  "$ROOT"/Radio ':(exclude)'"$ROOT"/Radio/KyroRadioViews.swift "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation "$ROOT"/Settings \
  "$ROOT"/Podcasts/KyroHomePodcastRail.swift "$ROOT"/Podcasts/KyroModernPlayers.swift \
  "$ROOT"/Podcasts/KyroPodcast{Cassette,Downloads,Backup,Automation}.swift \
  iosApp/iosApp/Screens iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV \
  iosApp/iosApp/tvOS iosApp/Signing fastlane
git diff "$BASE" -- "$ROOT"/Radio/KyroRadioViews.swift | grep '^[-+][^-+]' | grep -v 'KyroSignatureBackdrop\|Build 146' && { echo "Radio views changed beyond the backdrop"; exit 1; }
echo "Build 146: Radio, IPTV audio, Home, Sports, Live TV, Settings Backup, player themes, video players and tvOS unchanged since Build 145."
