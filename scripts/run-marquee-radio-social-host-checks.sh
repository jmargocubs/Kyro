#!/bin/bash
# Marquee Experimental 4: Apple TV Radio and Letterboxd host checks on macOS, without a simulator.
# Compiles the standalone-testable Radio, Social and tvOS support files with the checks and runs them.
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="$(mktemp -d /private/tmp/kyro-tv-radio-social.XXXXXX)"
APP=iosApp/iosApp
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_TV_RADIO_HOST_CHECKS -parse-as-library -Onone -o "$OUTPUT/checks" \
  iosApp/Tests/KyroTVRadioSocialHostChecks.swift \
  "$APP"/Kyro/Radio/*.swift "$APP"/Kyro/Social/*.swift \
  "$APP"/tvOS/Radio/KyroRadioTVSupport.swift "$APP"/tvOS/Radio/KyroIPTVMusicLibrary.swift \
  "$APP"/tvOS/Social/TVLetterboxdText.swift
"$OUTPUT/checks"
