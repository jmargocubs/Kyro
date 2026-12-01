#!/bin/bash
# Build 164 host checks (the version stays 1.0.163): sidebar timing and diagnostics, title-logo
# lookup, landscape-first playback, destination roots and the header clean-up, plus source
# contracts for the SwiftUI/UIKit wiring. Then Build 163's checks (which run 162, 161 and 146) as
# Live TV, Sports, Radio, Podcast and sidebar regressions.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build164-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_BUILD164_HOST_TESTS -parse-as-library -o "$OUTPUT/build164" \
  iosApp/Tests/KyroBuild164HostChecks.swift \
  "$ROOT"/Shell/Kyro{GlobalNavigation,SidebarModel}.swift \
  "$ROOT"/LiveTVNavigation/Kyro{LiveTVNavigationPreferences,LiveTVDestination,NavigationHandleTrace,LiveTVNavigationGeometry}.swift \
  iosApp/iosApp/Screens/Player/PlayerCinematicHint.swift \
  "$ROOT"/Settings/KyroPlaybackStartOrientation.swift
"$OUTPUT/build164"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build163-host-checks.sh
