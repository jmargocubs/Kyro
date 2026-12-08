# Kyro X tvOS "Marquee"

Canonical branch `kyro/tvos` (migrated from `kyro/tvos-marquee`, from stable Build 104 `f66d9e92`). Experimental 1 is the redesign. Experimental 2 adds series layouts and catch-up, removes IPTV movies and series, and fixes what the first Apple TV test found. Experimental 3 makes live playback recover on its own, and redesigns the live player, catch-up, Sports Hub and provider screens. **Experimental 4** adds Radio as a top-level destination and Letterboxd friends activity (design review: `experimental-4-design.md`).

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

## Experimental 4: Radio & Social

- Radio tab after Sports: Internet Radio (Radio Browser), custom M3U sources (plain HTTP through the loopback relay), IPTV music collections (SiriusXM, Music Choice, Stingray, radio, music), favorites, recents, songs heard, statistics on this Apple TV, full-screen Now Playing, sleep timer. A waveform on the tab means Radio is playing.
- Radio stops when Live TV, a movie, an episode or an audiobook starts, and the reverse. Radio pauses when the app leaves the foreground: tvOS Radio has no background audio.
- Letterboxd: public RSS feeds of chosen usernames, per Silo profile. Movies → Friends, My Stuff → Letterboxd, a Home row, and Friends on Letterboxd on movie details. No sign-in, nothing posted, no watchlist writes.
- Host checks: `scripts/run-marquee-radio-social-host-checks.sh`.

## Deferred

- Podcasts and audiobooks in Radio. Radio background audio, the Lock Screen and AirPlay targets.
- Automatic song recognition (Shazam) and Music Choice OCR: not on Apple TV.
- iHeartRadio and SiriusXM come in as on iPhone: iHeart stations through a custom M3U source (with iHeart now-playing and directory details), SiriusXM through IPTV. Kyro has no iHeart or SiriusXM account sign-in.
- Settings backup of Radio and Letterboxd choices on Apple TV, and transfer from the iPhone (see the design review).
- Letterboxd watchlist, likes and lists: the public feeds don't carry them.
- Catch-up from M3U playlists. Only Xtream Codes panels can replay.
- Live channels and games in the Top Shelf.

## Packaging

1. Raise `build` in `.github/marquee-tv-release.json` on `kyro/tvos` and push. That builds, verifies and publishes the package.
2. The workflow never replaces a release.
