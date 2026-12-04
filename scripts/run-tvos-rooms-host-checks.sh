#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
navigation="$root/iosApp/iosApp/tvOS/Navigation"

# The production policy and shell focus guards compile on macOS; SwiftUI's
# tvOS view bodies are excluded. No app launch or simulator is needed.
{
    cat "$navigation/TVRoomsPolicy.swift" "$navigation/TVMainTabView.swift" "$navigation/TVTopMenuPanelFocus.swift"
    printf '\n'
    cat "$root/scripts/tvos-rooms-host-checks.swift"
} | xcrun swift -
