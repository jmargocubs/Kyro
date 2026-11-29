#!/bin/bash
# Build 156 host checks, reported in separate groups:
#   synthetic logic    collections, genres, channel numbers, metadata rules,
#                      layout compatibility and backups, with representative values
#   source contracts   no new stream connections, IPTV EQ never shown as working,
#                      Library and Discover wiring, engine and FFmpeg pins
#   shipped binary     the filters actually compiled into the app's AetherLibavfilter
#   engine proposal    real audio through the libavfilter chain proposed for an
#                      IPTV equalizer, using Homebrew FFmpeg (NOT the shipped build),
#                      compared with Kyro's own EQ response, plus a live gain change
# Then the Build 155 chain (which runs 128, 143 and 153) and a guard that Home,
# Sports, Live TV, the shell, video players and tvOS are unchanged since Build 155.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build156-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -parse-as-library -o "$OUTPUT/build156" \
  iosApp/Tests/KyroBuild156HostChecks.swift \
  "$ROOT"/Radio/KyroRadio{PlayerTheme,Models,PlaybackMachine,TrackMetadata,Equalizer,LibraryLayout,Collections,Genres,StationNavigation}.swift \
  "$ROOT"/Radio/KyroIPTVMusicClassifier.swift \
  "$ROOT"/Settings/Backup/SettingsBackupCore.swift
"$OUTPUT/build156" "$PWD"

# Shipped binary: which audio filters the app's FFmpeg actually contains.
# The checkout at the revision Package.resolved pins (other DerivedData folders may hold older ones).
LIB=""
for checkout in "$HOME"/Library/Developer/Xcode/DerivedData/Silo-*/SourcePackages/checkouts/FFmpegBuild; do
  if [[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null)" == 9c87af0231fd1403654c14a0e867fe8aa43c5bea ]]; then
    LIB="$checkout/Sources/AetherLibavfilter.xcframework/ios-arm64/AetherLibavfilter.framework/AetherLibavfilter"
  fi
done
if [[ -n "$LIB" && -f "$LIB" ]]; then
  names="$(strings "$LIB" | grep -E '^(acompressor|alimiter|aformat|equalizer|lowshelf|highshelf|superequalizer|firequalizer|anequalizer)$' | sort -u | tr '\n' ' ')"
  [[ "$names" == *acompressor* && "$names" == *alimiter* ]] || { echo "shipped libavfilter lost its compressor or limiter"; exit 1; }
  if [[ "$names" == *equalizer* || "$names" == *shelf* ]]; then echo "shipped libavfilter now has EQ filters: revisit Build 156's IPTV EQ finding"; exit 1; fi
  echo "Shipped binary: AetherLibavfilter (FFmpegBuild 3.12.1) has: ${names}— no equalizer filters (1 check)."
else
  echo "Shipped binary: FFmpegBuild checkout not found in DerivedData; check skipped."
fi

# Engine proposal: real audio through the proposed chain, Homebrew FFmpeg.
if command -v ffmpeg >/dev/null && ffmpeg -hide_banner -version >/dev/null 2>&1; then
  version="$(ffmpeg -hide_banner -version | head -1 | awk '{print $3}')"
  response="$("$OUTPUT/build156" "$PWD" --print-eq-response)"
  chain="$(sed -n 's/^CHAIN //p' <<<"$response")"
  level() { # $1 = frequency, $2 = filter chain or empty
    local filters="${2:+$2,}astats=metadata=1:reset=0,ametadata=print:key=lavfi.astats.Overall.RMS_level"
    ffmpeg -hide_banner -nostats -f lavfi -i "sine=frequency=$1:sample_rate=48000:duration=3" \
      -af "$filters" -f null - 2>&1 | sed -n 's/.*lavfi.astats.Overall.RMS_level=//p' | tail -1
  }
  passed=0
  while read -r _ freq expected; do
    dry="$(level "$freq" "")"; wet="$(level "$freq" "$chain")"
    measured="$(awk -v a="$wet" -v b="$dry" 'BEGIN { printf "%.3f", a - b }')"
    awk -v m="$measured" -v e="$expected" 'BEGIN { d = m - e; if (d < 0) d = -d; exit !(d <= 0.5) }' \
      || { echo "engine proposal: $freq Hz measured $measured dB, Kyro EQ $expected dB"; exit 1; }
    passed=$((passed + 1))
  done < <(grep '^KYRO ' <<<"$response")
  # A live gain change (af_biquads process_command), no graph rebuild: +6 dB at 1 kHz after 1.5 s.
  live="$(ffmpeg -hide_banner -nostats -f lavfi -i "sine=frequency=1000:sample_rate=48000:duration=3" \
    -af "asendcmd=c='1.5 equalizer@b5 g 6',equalizer@b5=f=1000:t=q:w=1.41:g=0,astats=metadata=1:reset=24000,ametadata=print:key=lavfi.astats.Overall.RMS_level" \
    -f null - 2>&1 | sed -n 's/.*lavfi.astats.Overall.RMS_level=//p')"
  first="$(sed -n '2p' <<<"$live")"; last="$(tail -1 <<<"$live")"
  awk -v a="$last" -v b="$first" 'BEGIN { d = a - b - 6; if (d < 0) d = -d; exit !(d <= 0.5) }' \
    || { echo "engine proposal: live gain change measured $first -> $last dB"; exit 1; }
  passed=$((passed + 1))
  echo "Engine proposal (Homebrew FFmpeg $version, not the shipped build): $passed audio checks passed — proposed chain matches Kyro's EQ within 0.5 dB; a band gain changes live without a rebuild."
else
  echo "Engine proposal: SKIPPED — no working ffmpeg on this Mac (installed but fails to start); nothing was measured."
fi
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi

bash scripts/run-build155-host-checks.sh

BASE=a7927a54
git diff --exit-code "$BASE" -- \
  "$ROOT"/Home "$ROOT"/Sports "$ROOT"/Shell "$ROOT"/LiveTVNavigation "$ROOT"/Podcasts \
  iosApp/iosApp/Screens/Player iosApp/iosApp/Control/iOS/NowPlayingShelf.swift iosApp/iosApp/LiveTV \
  iosApp/iosApp/tvOS iosApp/Signing fastlane
echo "Build 156: Home, Sports, Podcasts, Live TV, shell, video players and tvOS unchanged since Build 155."
