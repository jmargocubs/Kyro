# Kyro X tvOS "Marquee"

Branch `kyro/tvos-marquee`, from stable Build 104 (`f66d9e92`). The whole redesign ships in one package: **Kyro X TV — Marquee Experimental 1**.

## Design sources

| Area | Source |
|---|---|
| Home, movie browsing, movie details, Live TV landing page | Direction A |
| Sports scoreboards, team colors, statistics, series split screen | Direction B |
| Channel surfing and guide over the playing channel | Direction C |
| Wordmark, dark surfaces, red accents | Kyro X |

## Rules

- Keep the playback engines, provider integrations and IPTV movies and series.
- Follow `docs/tvos-focus.md`. Home stays focus-driven, with no static hero.
- Show only real content. Hide destinations with nothing behind them.
- Nothing tunes or previews a channel until the viewer selects it.
- No whole-catalog work on the main thread; playlists can exceed 26,000 channels.
- Stable Kyro X TV and Rooms Experimental 1 stay untouched.

## Deferred

- Radio and podcasts (separate project).
- Catch-up TV.
- Live channels and games in the Top Shelf.

## Packaging

1. Merge the `marquee-tv-catalog` branch of `feather-apps`, so releases reach the catalog.
2. Commit `.github/marquee-tv-release.json` with `{"version":"1.0.0","build":1}` to `kyro/tvos-marquee` and push. That builds, verifies and publishes the package.
3. Raise `build` for each later package. The workflow never replaces a release.
