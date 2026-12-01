#!/bin/bash
# Build 163 host checks: the universal sidebar's model (order, visibility, targets, saved stacks,
# edge-swipe policy, persistence) and the cinematic loading screen's content and lifecycle, plus
# source contracts for the SwiftUI/UIKit wiring. Then Build 162's checks (which run Build 161's
# and Build 146's) as Live TV, Sports, Radio and Podcast regressions.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-build163-checks.XXXXXX)"
ROOT=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_BUILD163_HOST_TESTS -parse-as-library -o "$OUTPUT/build163" \
  iosApp/Tests/KyroBuild163HostChecks.swift \
  "$ROOT"/Shell/Kyro{GlobalNavigation,SidebarModel}.swift \
  "$ROOT"/LiveTVNavigation/Kyro{LiveTVNavigationPreferences,LiveTVDestination,NavigationHandleTrace,LiveTVNavigationGeometry}.swift \
  iosApp/iosApp/Screens/Player/PlayerCinematicHint.swift
"$OUTPUT/build163"
if [[ ${1:-} == --behavior-only ]]; then exit 0; fi
bash scripts/run-build162-host-checks.sh
