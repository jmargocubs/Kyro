# Build 159: Radio metadata, sources and filters

Baseline: Build 158 `be535fc3` on `kyro/ios-recovered`. Version 1.0.159 (159).
No IPA, Simulator, tvOS, server, AetherEngine or FFmpeg changes.

Evidence types used below:

- **Device journal:** the iPhone's Build 158 journal (`kyro-lifecycle.log`).
- **Network probe:** a real request made from the Mac on 2026-11-29.
- **Feed analysis:** the downloaded Build 158 M3U and XMLTV.
- **Host check:** automated, off-device.

None of this is device acceptance.

## Build 158 failures: root causes (code reading)

- **Source filter.** Custom-source stations were mixed in where they didn't belong:
  - `KyroRadioCustomSourceShelves` was placed above every Radio section (Library, Discover, History), and it ignored the Discover source picker.
  - The picker had no entry for custom sources, and appeared only when IPTV music existed.
  - `KyroRadioSearchScope.includesIPTV` was true for every scope except Internet Radio.
  - On genre pages, "Internet Radio" accepted custom-source stations (`iptv == nil`).
  - A source that was removed or disabled could stay selected as the scope.
- **Category filter.** The source page offered:
  - A Category picker built from the feed's `group-title`. All 7,044 stations share one group ("iHeartRadio"), so it divided nothing.
  - A Genre picker built from playlist tags. The feed has none, so it was always empty.
  - The flat list was filtered and sorted inside `body`, on the main thread, on every view update.

The second failed check isn't recorded in the repository. Only the filtering failure is identified here.

## Music Choice and SiriusXM song details

- **Device journal (Build 158):** Music Choice was opened four times. Each time, the stream held no title or artist at open, and the guide's current entry was never a song. No SiriusXM line exists, because no SiriusXM channel was played.
- **AetherEngine (`f470d8dc`):**
  - It reads metadata once, at open.
  - Its audio-only host drops packets that aren't audio, including timed ID3.
  - It never reads FFmpeg's metadata-update flags and has no ICY support.
  - Its only frame API is `makeFrameExtractor()`, which opens a second demuxer, meaning a second IPTV connection.
  - Upstream (`1afe480f`) adds none of this. See `docs/kyro-radio-iptv-metadata-and-eq.md`.
- **Music Choice:** no public now-playing service was found. The song text you saw in Live TV is drawn into the video picture.
- **SiriusXM:** the independent tracker xmplaylist.com documents a free public API, but its robots.txt disallows `/api/` for every agent. It was not used. Whether to use it is your decision.

### Vision text recognition from video frames: not built

Radio decodes IPTV music as audio only; no video frame exists in that session. Getting frames would need one of:

- A second connection (`FrameExtractor`).
- Decoding the video in the Radio session, which is an engine change, plus constant hardware decoding that iOS stops in the background.

Neither fits "one connection, no global playback changes". Frame recognition would also stop whenever the screen locks, which is when Radio is mostly used.

### ShazamKit: built, opt-in, off by default

- Uses the session's existing read-only decoded-audio tap (`installAudioTap`): mono 48 kHz, the same connection, no video.
- **Windows:** at most 12 s each, 75 s to 5 min apart (`KyroRadioRecognitionPolicy`). The tap is attached only during a window.
- **Recording:** a match shows at once. It enters Recently Played Songs and statistics only when a second window confirms the same song.
- **Network and privacy:** each window sends an audio signature to Apple, not the audio. There is no cost.
- **Unverified on device:**
  - Whether this sideloaded signing can use ShazamKit. If Apple refuses twice, recognition stops for the session and Station Info says so.
  - Background behaviour.
  - Battery cost. It's expected to be small: CPU for signature generation about 12 s every 1–5 minutes, plus one small request per window.

## Internet Radio and custom-source song details

- **Network probe:** three consecutive HLS segments from iHeart's revma servers (`zc11257`, WAKY) held only Apple's timestamp ID3 tag and no song tags. That's why some iHeart stations never showed songs.
- **Network probe:** iHeartRadio's own service returned a Gracenote match for WAKY, with title, artist, album, artwork, start and end. The URL is `api.iheart.com/api/v3/live-meta/stream/<tvg-id>/currentTrackMeta`, and the M3U `tvg-id` is iHeart's station ID.
- **Built:** iHeart stations ask that service once per song, just after the reported end (15 s to 4 min; 60 s when nothing plays).
  - It runs only while the station plays, and is cancelled on switch.
  - While the service answers, it owns the song details. After 4 failures, Radio falls back to the stream's own titles.
- **Title cleanup:**
  - A trailing web address ("| stupidpotato.com", "(www…)") is removed from ICY and ID3 titles.
  - A short station code ("- GIX", seen in the real MP3 capture) is removed only from a full "Artist - Title - CODE" line, and never when it's a musical term ("AC/DC - TNT" and "ABBA - SOS" keep their titles).
  - The raw value is kept on the track for diagnostics.

## Logos

All files are unmodified, in `ThirdPartyLogos.xcassets`, with provenance in its README.

| Asset | Source | SHA-256 |
|---|---|---|
| iHeartRadio | Wikimedia Commons "File:IHeartRadio Logo.svg" (iHeartMedia 2025 logo) | `f3f7970f3dc216366c3c9a37dbe72c8c443a5e8a67e956f9735f55c4840e0dd1` |
| SiriusXM | Wikimedia Commons "File:Sirius XM logo 2023.svg" (from siriusxm.com) | `d84a4dc6f081075edc9f6b8b94f24ad15552307c3e7a4163f57b9dec2d4a1fba` |
| Music Choice | musicchoice.com header image, 484 × 186 white PNG. The Commons SVG is the older red wordmark. | `01a2ce342a951a1721d37fe529d90cbc26cdcd0a2cd248b14fbf63abb746adf7` |
| Radio Browser | radio-browser.info favicon (512 px PNG) | `1218eb49c49fd7ecde00c8e40ebc51ece874307487292f8a8745765d35395bd7` |

- iHeartRadio and SiriusXM sit on a white card. Music Choice and Radio Browser keep their tinted cards.
- Stingray has no bundled logo and keeps its symbol.
- Custom sources can have a logo URL, which stays on the device. Without one, the card shows the source's initials.

## Directory enrichment (iHeartRadio)

- **Network probe:** `api.iheart.com/api/v2/content/liveStations?id=<500 ids>` returned all 500 stations, each with genres and a market (city and state), in 0.36 s and 800 KB.
- **Built:** 15 requests cover all 7,044 stations (about 11 MB), refreshed weekly when Radio opens or the source refreshes. They are matched by station ID only, and the last good copy is kept.
- Genres become station tags, which feed genre filters, genre pages, Favorite Genres, recommendations and statistics. City and state become the location and a State filter.
- Nothing is inferred from station names.

## XMLTV

- **Feed analysis:** all 35,220 programmes are 24-hour blocks titled with the station's own name. The 368 duplicated channel IDs carry different stations (for example K261DH and W261CD), so they stay excluded.
- **Built:** programming shows only when it says something new: a different title and at most 6 hours long. It appears once, as "On now: …", and never as a song.
- For this feed, nothing shows.
- Matching is unchanged: 5,706 safe matches.

## Source pages and filtering

- **Music Sources shelf:** Internet Radio, custom sources (with logos), then IPTV collections.
- **Source page:** logo, station count, update time, All, Favorites and Recent, sorting (name, frequency, call sign), and search. Genre, State and Category filters appear only when they divide the list.
- **Index:** built off the main thread once per change. Filtering runs off the main thread, and newer input cancels older work. Selections are remembered per source.
- **Host check:** for 7,044 stations, the index builds in milliseconds and every search finishes in under 400 ms. The exact timings print with the check.
- **Rows:**
  - A clean name, then call sign and frequency once, then the market.
  - The current song for the playing station.
  - Informative programming when there is any.
  - Stream formats are in Station Info only.

## Playback reliability

- No root cause for the excess Connecting and Reconnecting could be confirmed off-device. The journal has no player events before this build.
- **Built:** a mid-play stall now reconnects after 25 s instead of buffering indefinitely, still capped at 3 attempts.
- **Built:** journal lines `radio player_*` record start, playing, stall, end, item errors (domain and code), and startup timeout, with source kind and format. They never include names or addresses.
- Switching stations cancels the provider and recognition tasks along with the existing ones.

## Validation

Run with `scripts/run-build159-host-checks.sh /private/tmp/kyro158.m3u /private/tmp/kyro158.xml`.

**Build 159: 105 checks**

| Group | Checks |
|---|---|
| Real feed | 30 |
| Recorded responses | 24 |
| Synthetic logic | 31 |
| Source contracts | 20 |

**Regression chain**

| Check | Result |
|---|---|
| Build 158 real-feed | Passed |
| Build 157 | 50 passed |
| Build 156 | 131 passed |
| Build 155 | 136 passed (23 processed-audio) |
| Build 128 | 110 passed |
| Backup codec | 20 passed |
| Unified backup | 101 passed |
| Build 143 | 85 passed |
| Build 153 Discover | 53 passed |
| Build 153 alerts and widgets | 62 passed |
| Build 132 | 60 passed |
| Build 133 | 99 passed |
| Build 139 | 127 passed |

Home, Sports, Podcasts, Live TV, video players and tvOS are unchanged since Build 158.

Updated expectations, each still checking the same behaviour:

- Build 156: the IPTV tap rule now allows only the opt-in song tap, still one load and no URLSession.
- Build 139:
  - The click-report guard check now matches Build 158's IPTV-or-custom guard.
  - The empty-collection check now matches the shelf's new condition.
- Builds 153 and 156: the version pins.

The Homebrew ffmpeg experiment is still skipped, because the binary is broken.
