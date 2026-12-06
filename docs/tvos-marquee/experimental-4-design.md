# Marquee Experimental 4: Radio and Social design review

Experimental 4 adds Radio and Letterboxd to Kyro X Marquee on Apple TV. It builds on Experimental 3 (`c873d66b`). Experimental 3 has not been tested on an Apple TV yet; its playback fixes and new screens are kept as they are and are not described as verified.

## What exists today

### The Apple TV app (Experimental 3)

- Top bar: Home · Movies · Series · Live TV · Sports · My Stuff, then Search, Settings and the profile. The tabs sit in a horizontal scroll view, so a seventh tab fits without crowding the fixed controls.
- Movies and Series open a two-level dropdown (library, then Recommended / Collections / Browse).
- My Stuff is a chip row (Watchlist, Favorites, Collections, History, For You, Calendar, Requests, Audiobooks) above shelves of the profile's own lists.
- Home is focus-driven: the hero follows the focused card, with Live Now after the first row.
- Settings is a two-column rail with hand-tuned focus. Another session is changing it on `kyro/tvos`, so new controls do not go there.
- Storage: Apple TV hardware refuses writes outside Caches (`LiveTVChannelSnapshotStore`). UserDefaults works.
- App Transport Security allows only local networking. Live TV reaches plain-HTTP providers through `LiveTVStreamRelay` on the loopback interface.
- No `UIBackgroundModes`. Audio stops when the viewer leaves the app.
- AetherEngine is pinned at `c74ec2f2`. It has the audio-only load path, the read-only audio tap and the audio Now Playing session. It has no `AudioShaping` (Volume Leveling) and no metadata video tap (Music Choice OCR).

### iPhone Radio (`kyro/ios` at `a0bca123`)

About 17,000 lines under `Kyro/Radio`. The data layer is plain Foundation and already compiles on the Mac for host tests. The screens are iPhone-only.

| Area | State on iPhone | Apple TV |
|---|---|---|
| Radio Browser discovery, search, country, state, language, genre | Shipped, host-tested | Ported |
| Favorites, history (50), Library | Shipped | Ported |
| Custom M3U sources with optional XMLTV (iHeartRadio playlist of about 7,000 stations) | Shipped | Ported; one address per source |
| iHeartRadio now playing (Gracenote-matched) and directory details | Shipped Build 159, not device-verified | Ported |
| IPTV music collections (SiriusXM, Music Choice, Stingray, IPTV Radio, IPTV Music) | Shipped Build 139/140 | Ported over the in-memory tvOS catalog |
| SiriusXM listings (XMPlaylist), marked unconfirmed | Shipped | Ported, still marked unconfirmed |
| ICY and HLS ID3 song details, guide songs, iTunes artwork | Shipped Build 155 | Ported |
| Recently Played Songs (500) | Shipped | Ported |
| Listening statistics (SQLite daily totals, 3 years) | Shipped | Ported, stored in Caches |
| Sleep timer, previous/next station | Shipped | Ported |
| Equalizer and Volume Leveling | Shipped | Deferred: the tvOS engine pin has no audio shaping |
| ShazamKit recognition | Opt-in, experimental | Not ported (off by default on iPhone, unverified under sideload signing) |
| Music Choice screen-text OCR | Opt-in, experimental | Not possible: no metadata video tap in the tvOS engine pin |
| Collections, Discover layout editor, vinyl and cassette themes, widgets | Shipped | Not ported (phone-specific or low value on TV) |

### iPhone Letterboxd (`kyro/ios` `e69bd053`, port of `a4a98712`)

Followed usernames, public RSS feeds (`letterboxd.com/<name>/rss/`), ratings, reviews, posters, TMDB IDs from the feed, a Silo library check by exact TMDB ID, and Requests when the film is missing. There is no official API access and no sign-in. Feeds are fetched without cookies, redirects are refused, responses are size-capped, and a refresh is reused for 30 minutes.

### Provider transfer

The iPhone sends one saved Live TV provider (M3U or Xtream) to the Apple TV over an end-to-end sealed local connection. The phone side only offers saved Live TV providers. Carrying Radio sources would need a new payload kind on both devices. The iPhone is out of scope for this branch, so Radio configuration does not transfer in Experimental 4. Three things soften this:

- IPTV music (SiriusXM, Music Choice, Stingray and other IPTV radio) comes from the Live TV providers already on the Apple TV. Nothing needs to be entered.
- A custom source is one playlist address, not thousands of stations. The tvOS text field accepts typing from the paired iPhone keyboard.
- Radio Browser favorites can be found again by search.

Proposed later: a versioned `radioSources` payload carrying source names, playlist and guide addresses, sealed like Live TV, with an approval screen on the TV listing each source.

## Navigation alternatives

| | Arrangement | For | Against |
|---|---|---|---|
| A | **Radio as a top-bar tab.** Social inside Movies and My Stuff. Optional Home rows. | One press from anywhere. The tab can show that Radio is playing. Radio is a peer of Live TV (live audio beside live video). Matches iPhone, where Radio is a primary destination. | Seven tabs. |
| B | Radio inside Live TV (a "Radio" chip on the Live TV landing page) | No new tab. IPTV music channels already live there. | Radio Browser and iHeartRadio are not TV channels. Two levels deep. Live TV's landing focus graph is Experimental 3's most delicate code. Returning to playing radio means finding the chip again. |
| C | Radio and Social under My Stuff, plus Home rows | Top bar unchanged. | My Stuff holds the viewer's own lists, not a player. Two levels deep. Poor first-run discovery. |
| D | A "Social" top-bar tab as well as Radio | Very visible. | Low-frequency feature taking a permanent slot. Splits movies across two tabs. |
| E | A Home-only "Listen" dashboard | Nothing to learn. | Rebuilds the shortcut dashboard the brief rules out (Rooms). |

**Chosen: A.**

- **Radio** is a top-bar tab after Sports. While Radio plays, the tab shows a small waveform after its name. Selecting the tab returns to a page that opens on the playing station, one press from the full-screen player.
- **Letterboxd** has no tab of its own:
  - **Movies → Friends**, a fourth section in the Movies dropdown, beside Recommended, Collections and Browse. Movies are where people decide what to watch, and friends' activity is a reason to watch.
  - **My Stuff → Letterboxd** chip. It is the viewer's own social circle.
  - **Home → "Friends on Letterboxd"**, a row shown only when activity exists and the Home option is on.
  - Managing followed names lives on the Social page itself ("Manage"), not in Settings.
- **Home** may show "Radio", a row of the playing, favorite and recent stations. Only when there are any, and the Home option is on.

## Radio page structure

```
Radio (tab)
├─ Now Playing hero (only while a session exists) ──► full-screen player
├─ Sources: Internet Radio · iHeartRadio · SiriusXM · Music Choice · Stingray · custom…
├─ Favorites (shelf)          ─┐
├─ Recently Played (shelf)     │ hidden when empty
├─ Genres (chips)              │
├─ Popular near you (Radio Browser, by the saved region)
├─ Recently Played Songs (verified songs only)
└─ Controls row: Search · Library · Statistics · Manage
```

- **Source page**: the source's stations in a lazy grid. Large sources (7,000 iHeartRadio stations) use the iPhone's off-main-thread index, show 60 at a time with "Show More", and offer a local filter field.
- **Search**: one field. Results come from Radio Browser (paged, 40 at a time), custom sources (indexed) and IPTV music (the in-memory music index), each in its own section.
- **Library**: Favorites, Recently Played and Recently Played Songs.
- **Statistics**: total time, daily average, streaks, a 12-week activity grid, top stations, sources, genres and, where verified, artists and songs. Labeled "On this Apple TV".
- **Manage**: custom sources (add, edit, refresh, remove), IPTV music on or off and which providers, song-detail options (artwork lookup, Recently Played Songs), Discover region, Home rows, and statistics reset.

## Now playing

Full screen over the shell (Back returns to the page underneath):

- Left: large artwork. Matched album art when a song is confidently known, otherwise the station logo on a brand-colored plate.
- Right: source badge, station name, location and format, the current song (title, artist, album) with its source labeled ("Station's now-playing service", "Stream metadata", "XMPlaylist listing (unconfirmed)"), the programme from the guide when there is one, and the station description or tags otherwise.
- Controls: Play/Pause, Previous and Next station (in the list it was started from), Favorite, Sleep timer, Stop.
- Recently Played Songs from this station below.
- Background: the artwork, heavily blurred and darkened, changing only when the artwork changes. No visualizer, no animation loop.

## Playback

- One `KyroRadioPlayer`, the iPhone's state machine (`KyroRadioPlaybackMachine`): bounded reconnects (three), a startup timeout, stall watchdogs.
- Radio Browser and custom stations play through AVPlayer. Plain-HTTP addresses go through `LiveTVStreamRelay`, because ATS refuses them. HTTPS plays direct.
- IPTV music plays audio-only through AetherEngine, through the same relay rules as Live TV (`LiveTVTransportRouter`).
- `KyroPlaybackExclusivity` (iPhone's contract): Radio starting stops Live TV and pauses Silo audio. Live TV, a movie or episode, or Silo audio starting stops Radio. Only one session plays.
- Lifecycle: leaving the app stops Radio, because tvOS has no background audio mode for this app. Returning shows the station paused, ready to play. Audio-session interruptions follow the iPhone's machine.
- System Now Playing info (title, artist, artwork) is published so the TV's Control Center can show it. Not verified on hardware yet.

## Performance and privacy

- No view receives a whole catalog. The IPTV music index is built once per catalog revision off the main thread (about 27,000 names) and keeps only music channels. Large source lists are paged.
- Logos go through the existing bounded image pipeline (`AsyncImageView`) at the size drawn. A plain-HTTP logo is tried once over HTTPS, then falls back to a brand monogram.
- Metadata requests run only for the playing station: iHeartRadio once per song, XMPlaylist with its own back-off, the guide at each entry's end. Nothing is polled while idle.
- IPTV stream addresses (which can contain credentials) are never stored by Radio. History and favorites keep channel IDs only (iPhone's rule).
- Statistics store only station titles, sources, genres and verified song names, per day, in Caches.
- Letterboxd usernames are entered on the device and stored per Silo profile. None are in source code.

## Visual identity

Experimental 3's crimson-on-burgundy system (`KyroTheme`, `TVKyroAmbientBackdrop`, `TVKyroFocus`). Focus is always white, selection a quiet fill with an outline. Source logos sit on their own brand-colored plates so they stay recognizable without recoloring Kyro. Letterboxd attribution: the Letterboxd name and three-dot mark on the Social page, "via Letterboxd" on every entry, and the original entry shown by address (Apple TV has no browser).
