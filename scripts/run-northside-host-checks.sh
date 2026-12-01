#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -f -- "$scratch/northside-checks"; rmdir -- "$scratch"' EXIT
sources=(
  scripts/northside/HostChecks.swift
  scripts/northside/HostKeychain.swift
  iosApp/iosApp/LiveTV/LiveTVModels.swift
  iosApp/iosApp/LiveTV/LiveTVTelemetry.swift
  iosApp/iosApp/Shared/AetherAudioSessionOwnership.swift
)
xcrun swiftc -D KYRO_STANDALONE_TESTS -D KYRO_PERSONAL_BUILD -parse-as-library -o "$scratch/northside-checks" "${sources[@]}"
export NORTHSIDE_TELEMETRY_ORIGIN="${NORTHSIDE_TELEMETRY_ORIGIN:-https://telemetry.example.invalid}"
"$scratch/northside-checks" "$@"
