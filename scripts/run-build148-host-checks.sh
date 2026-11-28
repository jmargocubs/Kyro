#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d /private/tmp/kyro-build148-checks.XXXXXX)
root=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PODCAST_HOST_TESTS -parse-as-library -o "$output/build148" \
  iosApp/Tests/KyroBuild148HostChecks.swift \
  "$root"/Podcasts/KyroPodcast{Activity,History,Feed,Network,Library,Charts,Catalog,Playlists,EpisodeText,Automation,AudioDSP,AudioTap,Skipping,Recommendations,RecommendationCatalog,RecommendationService}.swift \
  "$root"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine}.swift \
  "$root"/Radio/KyroIPTVMusicClassifier.swift "$root"/Settings/Backup/SettingsBackupCore.swift
"$output/build148" "$output"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build147-host-checks.sh --behavior-only
for build in 146 145 133 137 142 143 144; do
  bash "scripts/run-build$build-host-checks.sh" --behavior-only
done
# Build 146 froze all of Automation.swift. Build 148 intentionally changes
# its Discover layout and backup projection; test those behaviors above.
base=94f46189e423dd7ddcf660b68a7de5b063e1658c
git diff --exit-code "$base" -- "$root"/{Radio,Home,Sports,Shell,LiveTVNavigation,Settings} \
  "$root"/Podcasts/KyroPodcast{Player,Skipping,AudioDSP,AudioTap,Cassette,Downloads,Backup,History}.swift \
  "$root"/Podcasts/KyroHomePodcastRail.swift "$root"/Podcasts/KyroModernPlayers.swift \
  iosApp/iosApp/{Screens,LiveTV,tvOS} iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/Signing fastlane
echo "Build 148: protected playback, backup core, Radio, Home, Sports, Live TV and tvOS sources unchanged."
