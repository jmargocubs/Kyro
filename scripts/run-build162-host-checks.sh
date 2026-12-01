#!/bin/bash
# Build 162 host checks: Live TV category selection against the real SQLite catalog store at
# device size (26,880 channels), stale-query cancellation, pagination, favorites, search,
# channel up/down, before/after measurements, the player-controls state machine, full-screen
# chrome policy, event-channel placeholders, Sports stream failure classification and source
# contracts. Then the Build 161 podcast checks (which also run Build 146's) as regressions.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build162-checks.XXXXXX)"
LIVE=iosApp/iosApp/LiveTV
SPORTS=iosApp/iosApp/Kyro/Sports
# Build 161's paged model (the commit before Build 162), compiled as the "before" for measurements.
git show 15509618^:iosApp/iosApp/LiveTV/LiveTVPagedChannelModel.swift \
  | sed -e 's/^#if os(iOS)$/#if true/' \
        -e 's/final class LiveTVPagedChannelModel/final class LegacyLiveTVPagedChannelModel/' \
        -e 's/service: LiveTVService/service: any LiveTVChannelPageSource/g' \
  > "$OUTPUT/LegacyLiveTVPagedChannelModel.swift"
# LiveTVModels.swift without the AetherEngine-bound playback controller and session: everything
# from the controller's doc comment up to the controls state machine's doc comment.
awk '
  /^\/\/\/ Live TV playback policy over AetherEngine/ { skip = 1; found++ }
  /^\/\/\/ Auto-hiding player controls\./ { skip = 0; found++ }
  !skip { print }
  END { if (found != 2) { print "trim markers missing" > "/dev/stderr"; exit 1 } }
' "$LIVE/LiveTVModels.swift" > "$OUTPUT/LiveTVModels.swift"
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_LIVETV_HOST_TESTS -D KYRO_CHANNEL_HOST_TESTS \
  -parse-as-library -Onone -o "$OUTPUT/build162" \
  iosApp/Tests/KyroBuild162HostChecks.swift \
  iosApp/Tests/KyroBuild162SportsHostChecks.swift \
  "$OUTPUT/LegacyLiveTVPagedChannelModel.swift" \
  "$OUTPUT/LiveTVModels.swift" \
  "$LIVE"/LiveTV{PagedChannelModel,ChannelCatalogStore,PlayerChromeLayout,EventChannel}.swift \
  "$LIVE"/Home/LiveTVHomeLayout.swift \
  "$LIVE"/EPG/*.swift "$LIVE"/LiveTVChannelSearchIndex.swift \
  "$SPORTS"/Playback/KyroSports{PlaybackCoordinator,StreamPresentation}.swift \
  "$SPORTS"/Matching/KyroSports{StreamMatcher,ChannelIndex}.swift \
  "$SPORTS"/Models/KyroSports{Models,DateBrowsing}.swift \
  "$SPORTS"/LiveNow/KyroSportsLiveNow.swift iosApp/iosApp/Kyro/Sports/Providers/KyroSportsProvider.swift \
  iosApp/iosApp/Shared/AetherAudioSessionOwnership.swift \
  iosApp/iosApp/Shared/KyroLifecycleJournal.swift
"$OUTPUT/build162"
# Radio system Now Playing (separate commit).
RADIO=iosApp/iosApp/Kyro/Radio
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_RADIO162_HOST_TESTS -parse-as-library -o "$OUTPUT/radio162" \
  iosApp/Tests/KyroBuild162RadioHostChecks.swift \
  "$RADIO"/KyroRadio{Models,StationNavigation,NowPlaying}.swift "$RADIO"/KyroIPTVMusicClassifier.swift
"$OUTPUT/radio162"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build161-host-checks.sh
