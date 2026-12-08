#!/bin/bash
# Standalone Apple TV Radio, Letterboxd, smart-stream and lifecycle host checks. No simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-tv-radio-social.XXXXXX)"
APP=iosApp/iosApp
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_TV_RADIO_HOST_CHECKS -D KYRO_SMART_STREAM_HOST_CHECKS \
  -D KYRO_TV_GUIDE_HOST_CHECKS \
  -parse-as-library -Onone -o "$OUTPUT/checks" \
  iosApp/Tests/KyroTVRadioSocialHostChecks.swift \
  iosApp/Tests/KyroSportsFallbackHostFixtures.swift \
  "$APP"/Kyro/Radio/*.swift "$APP"/Kyro/Social/*.swift \
  "$APP"/tvOS/Radio/KyroRadioTVSupport.swift "$APP"/tvOS/Radio/KyroIPTVMusicLibrary.swift \
  "$APP"/tvOS/Social/TVLetterboxdText.swift \
  "$APP"/Kyro/Sports/Playback/KyroSportsPlaybackCoordinator.swift \
  "$APP"/tvOS/LiveTV/TVSmartStreamSelection.swift "$APP"/tvOS/LiveTV/TVLiveForegroundIntent.swift \
  "$APP"/tvOS/LiveTV/TVLiveGuideLogic.swift "$APP"/tvOS/Navigation/TVTopMenuPanelFocus.swift
"$OUTPUT/checks"
