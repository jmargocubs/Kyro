#!/bin/bash
# Materialize the pinned engine without editing Xcode's shared package cache.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
checkout="$root/Packages/AetherEngine"
patch="$root/Packages/Patches/aether-audio-only-pcm.patch"
revision=f470d8dc610537929c83ef31877287e9d2ad9d28
upstream=https://github.com/Silo-Server/AetherEngine

if [[ ! -e "$checkout" && ! -L "$checkout" ]]; then
    mkdir "$checkout"
    git -C "$checkout" init --quiet
    GIT_TERMINAL_PROMPT=0 git -C "$checkout" fetch --quiet --no-tags --depth 1 "$upstream" "$revision"
    git -C "$checkout" checkout --quiet --detach "$revision"
    git -C "$checkout" apply --index "$patch"
fi

if [[ -L "$checkout" || ! -d "$checkout/.git" ]] ||
    ! git -C "$checkout" diff --binary --full-index --no-renames --no-ext-diff --no-color "$revision" -- | cmp -s - "$patch" ||
    [[ -n "$(git -C "$checkout" ls-files --others --exclude-standard)" ]]; then
    printf 'Unexpected engine contents at %s. Move that checkout aside before regenerating.\n' "$checkout" >&2
    exit 1
fi
