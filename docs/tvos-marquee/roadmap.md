# Kyro X tvOS "Marquee"

Branch `kyro/tvos-marquee`, from stable Build 104 (`f66d9e92`). Experimental 1 is the redesign. Experimental 2 adds series layouts and catch-up, removes IPTV movies and series, and fixes what the first Apple TV test found. **Experimental 3** makes live playback recover on its own, and redesigns the live player, catch-up, Sports Hub and provider screens.

## Design sources

| Area | Source |
|---|---|
| Home, movie browsing, movie details, Live TV landing page | Direction A |
| Sports scoreboards, team colors, statistics, series split screen | Direction B |
| Channel surfing and guide over the playing channel | Direction C |
| Wordmark, crimson accents, dark burgundy surfaces | Kyro X for iPhone (Crimson Noir) |

## Rules

- Keep the playback engines and provider integrations. IPTV providers supply Live TV only; do not bring back their movies and series.
- Follow `docs/tvos-focus.md`. Home stays focus-driven, with no static hero.
- Show only real content. Hide destinations with nothing behind them.
- Nothing tunes or previews a channel until the viewer selects it.
- No whole-catalog work on the main thread; playlists can exceed 26,000 channels.
- Stable Kyro X TV and Rooms Experimental 1 stay untouched.

## Deferred

- Radio and podcasts (separate project).
- Catch-up from M3U playlists. Only Xtream Codes panels can replay.
- Live channels and games in the Top Shelf.

## Packaging

1. Raise `build` in `.github/marquee-tv-release.json` on `kyro/tvos-marquee` and push. That builds, verifies and publishes the package.
2. The workflow never replaces a release.
