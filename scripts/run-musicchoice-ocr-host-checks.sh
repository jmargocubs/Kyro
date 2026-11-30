#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="$(mktemp -d)"
root=iosApp/iosApp/Kyro
xcrun swiftc -D KYRO_STANDALONE_TESTS -parse-as-library -o "$output/check" \
    iosApp/Tests/KyroMusicChoiceOCRHostChecks.swift \
    "$root"/Radio/KyroRadio{TrackMetadata,Models}.swift \
    "$root"/Radio/KyroMusicChoiceOCR.swift "$root"/Radio/KyroIPTVMusicClassifier.swift \
    "$root"/Settings/Backup/SettingsBackupCore.swift
/usr/bin/time -l "$output/check" "$@"
