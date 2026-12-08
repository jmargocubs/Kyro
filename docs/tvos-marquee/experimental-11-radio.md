# Marquee Experimental 11: Radio search, metadata and playback ownership

Baseline: published Experimental 10 `db18d29b` (source `dcd07f33`, run 48116845664). Local rollback tag
`kyro-tvos-marquee-exp10-rollback` → `db18d29b`. Evidence: the owner's Experimental 11 ZIP (IMG_9207,
IMG_9222, IMG_9223, the Aether screen recording). Probes below were run from the development Mac on
2026-12-08 with a generic User-Agent and no account data.

Labels: **Confirmed** (observed or measured), **Implemented** (code plus host checks), **Research**,
**Hypothesis** (not yet proven), **Device** (needs physical acceptance), **Owner** (needs a decision).

## 1. Live TV: muted category after Back

- **Confirmed (IMG_9222):** after Back the category shows the muted selection fill; the first Up/Down shows white.
- **Confirmed (code):** that fill is what the page draws while real focus is still on the grid in sidebar
  mode. A focused sidebar row is always solid white. The first press reaches the grid's router, which writes
  focus, and that write lands. So the Experimental 10 one-turn-later binding write did not move real focus.
- **Implemented:** the handoff also calls `resetFocus(in:)` on the sidebar's focus scope, where the remembered
  entry is the preferred default. This is the same pair Settings' rail Back uses on the device. A handoff that
  is no longer wanted is dropped. No timers, retries, grid disabling or painted highlight.
- **Device:** journal `back_handoff_write … native_reset=true` followed by `grid_real_focus value=false` and no
  `routed_from_grid` proves it. If the fallback still fires, send that export before any further change.

## 2. Playback ownership (simultaneous audio)

- **Confirmed (code):** Kyro has one coordinator, `KyroPlaybackExclusivity`. Radio, Live TV (including the
  guide preview and Sports, which play through `LiveTVService`) and audiobooks registered with it. Video began
  `.video` only when `router.presentedPlayer` changed. Episodes, version picks and extras push
  `Route.player`/`.playerWithFile` onto the navigation path, so Radio was never told: the owner's bug.
- **Implemented:** every `PlayerView` claims ownership when it appears and releases it when it disappears
  (`TVVideoPlaybackOwnership`); the shell's `presentedPlayer` hook is removed. Radio yields by tearing its
  connection down (IPTV engine stopped, AVPlayer released, relay route freed, track, artwork, guide and
  provider tasks cancelled). It is never resumed when the video ends. Radio starting while a video is up
  pauses the video. The guide's automatic preview already does not start while Radio plays.

## 3. Catalog and classification

The live provider catalog is **not available on this Mac** (the Downloads playlists are an older, different
provider with 1,481 channels). Findings use a fixture of the names and categories visible in the evidence.
The fixture run against the Experimental 10 source reproduces the owner's screenshot exactly (the same six
results, including both Flo Sports channels).

| Station (category) | Exp 10 | Exp 11 | Cause |
|---|---|---|---|
| Radio: Christmas Spirit / Country Christmas / Jolly Christmas (USA \| SiriusXM) | yes | yes | |
| US: Music Choice Classic Christmas (USA \| Music) | yes | yes | brand in name |
| Flo Sports 101 / 127 (USA \| Flo Sports) | **yes** | no | `isRadio`: "AM" + any 3-digit number (the year) read as an AM frequency. **Hypothesis**: full names are cropped in the evidence |
| Thats Christmas SD (UK \| Music) | no | yes | a plain "Music" category needed an extra audio word |
| MIX 107.9 Edmonton's OFFICIAL Christmas Station (CA \| Radio Canada) | no | yes | an FM decimal frequency was not recognised |
| Christmas Jazz / Christmas Classics / Deep House Christmas Mix (24/7 \| Relaxation) | no | possible | no rule for 24/7 music channels |
| OnePlay Ambient 1/2/3/5 (24/7 \| Christmas OnePlay) | no | possible | same; matched by category |
| Amazon US: Always Christmas (USA \| Amazon Prime) | no | no | no music evidence in name or category |
| 24/7 CoComelon … Christmas (24/7 \| Kids & Family) | no | no | children's television |

"Possible Music Channels" is a search-only tier: channels whose name or category names a genre or mood,
without sports, children's, news or film markers. They are labelled apart, play as audio, and never enter a
collection, Home or the counts. A listener's exclusion still wins. Bounded at 5,000 per provider.

Per-source counts (raw → indexed → searchable) need the real catalog. Each search now journals
`radio search iptv=… possible=… sources=… favorites=… public=…`, so one owner search export gives them.

## 4. SiriusXM completeness

- **Confirmed (xmplaylist.com directory, 180 channels):** SiriusXM has 10 holiday channels. Only three have
  "Christmas" in the name (Christmas Spirit 79, Country Christmas 58, Jolly Christmas 608). The others are
  Holly (144), Holiday Pops (622), Holiday Traditions (71), Navidad (626), Smokey's Holiday Soul Town (74),
  Noël Incontournable (640) and Jimmy Fallon's Holiday Seasoning Radio (14).
- A name search for "christmas" can never find those seven. Aether's own recording also shows only the three.
  Whether the provider carries the other seven is **unknown** without its catalog.
- **Implemented:** the search has seasonal aliases (christmas ↔ xmas, holiday, navidad, noel, yule), and
  SiriusXM channels also match on the directory's genres ("holiday") and description. No station names are
  hardcoded.

## 5. Search

**Implemented** (`KyroRadioSearch`): folded words ("&" reads "and"), provider decorations ignored ("Radio:",
"US:", "HD"), ranked exact → prefix → all words → contains → alias → category/genre. The search covers the
whole enabled index, not the first 40 matches. Every section shows its total and "Show All N" (up to 300
loaded, then "showing the best 300 of N"). The same name on two providers gives two results. Local results
appear before the public search finishes.

## 6. Radio Browser failure

- **Confirmed (probe at 22:07 UTC):** `all`, `de1` and `de2.api.radio-browser.info` all resolve to one
  address (91.98.4.78) and answer `HTTP 503 "no available server"`. `fi1`, `nl1` and `at1` no longer resolve.
  The SRV record lists only `de1`. The public service itself was down; Kyro's message was truthful.
- Kyro already followed the documented server discovery, random mirror choice and failover. Failover cannot
  help while every mirror is the same failing host.
- **Implemented:** 503/5xx/429 is reported as "temporarily unavailable", distinct from "couldn't be reached"
  and from "no matches". A 6 s per-request timeout applies to search (at most 3 mirrors). After a full
  failure, search holds for 60 s and answers at once. An earlier answer to the same query is offered as saved.
- Docs: <https://api.radio-browser.info/>.

## 7. Metadata history

| Commit | What | Outcome |
|---|---|---|
| `812c9b24` (iOS Build 140) | IPTV music via AetherEngine audio-only | `engine.metadata` was a load-time snapshot, logged only |
| `a7927a54` (iOS Build 155) | ICY/ID3 via `AVPlayerItemMetadataOutput`, guide-entry songs, iTunes artwork | works for Internet Radio. IPTV guide entries are almost never songs |
| `ed72127c` (iOS Build 159) | iHeart now-playing API, opt-in ShazamKit for IPTV music | iHeart works. Shazam unverified under sideload signing. xmplaylist declined on iPhone then (robots) |
| `f6650ad9`, `9750e218` (iOS) | Music Choice on-screen text OCR | experimental; needs a second decode of the video. Not on tvOS |
| `4cae4d6a` (tvOS Exp 4) | ported the iPhone data layer, including the XMPlaylist client | — |
| `6883c061` (tvOS Exp 6) | IPTV music on Live TV's pipeline (not audio-only) | the engine exposes no timed metadata |

**Confirmed (code):** on the owner's provider SiriusXM never resolved. The XMPlaylist name key kept "radio",
so "Radio: Jolly Christmas" read `radiojollychristmas` against `jollychristmas`. **Implemented:** brand,
"radio", region and quality words are ignored. No collisions across the 180 real directory channels.

## 8. Metadata by provider and engine

| Source | Path | In-stream metadata | Other source | Status |
|---|---|---|---|---|
| Internet Radio (Radio Browser, custom) | AVPlayer | ICY StreamTitle, HLS timed ID3 (`AVPlayerItemMetadataOutput`) | iHeart now-playing API | Implemented earlier; works where the station sends it |
| SiriusXM via IPTV | AetherEngine (Live TV pipeline) | none reachable | xmplaylist.com public listing for the channel | **Fixed** (resolution); device latency pending |
| Music Choice, Stingray, other IPTV music | AetherEngine | none reachable | guide entry only when it names one song | no reliable source found |

**Confirmed (AetherEngine `c74ec2f2`):** the demuxer reads container metadata once at load, discards every
unselected stream (`AVDISCARD_ALL`, so timed-ID3/data PIDs in MPEG-TS are dropped), and has no ICY option or
metadata-update callback. Reading in-stream IPTV metadata needs an engine change (owner decision: AetherEngine
is a pinned, protected dependency). No second IPTV connection is opened for metadata.

**Confirmed (live probe, Jolly Christmas):** the station listing returned per-song entries with title,
artists and an album image; the newest was 228 s old, `Cache-Control: max-age=45`. Aether showed "Boogie
Woogie Santa · Brian Setzer Orchestra" with its cover about 2 s after tuning. Its method is unknown.

## 9. Metadata sources compared

| | Stream ICY/ID3 | XMPlaylist (SiriusXM) | Provider APIs (iHeart) | Guide (EPG) | iTunes Search artwork | MusicBrainz + Cover Art Archive | ShazamKit |
|---|---|---|---|---|---|---|---|
| Coverage | Internet Radio stations that send it | SiriusXM channels only | iHeart stations | rare song-level entries | any identified song | any identified song | any song, given audio |
| Accuracy | station-supplied | broadcast listing, not relay-synced (marked unconfirmed) | high | low | matched on artist + title | matched on MBID | high |
| Artwork | rarely | Spotify cover URL | sometimes | no | yes | yes, uneven | yes |
| First metadata | at connect | one request after audio starts (estimate 1–3 s) | one request | at audio start | +1 request | +2 requests | ~3–12 s of audio |
| Track-change latency | immediate | ≤ 60 s poll (was 120 s) plus listing delay | per song end | per entry | — | — | per sample |
| Network | none extra | ~37 KB/min while playing; 131 KB directory/day | small | none | 1 request/song | 1 req/s limit | audio signature upload |
| Cost / terms | free | free public endpoints; UA required; docs prefer `/api/feed` | public, undocumented | free | free; Apple terms | free; CC0 data; images vary in rights | needs an App ID service; sideload unverified |
| tvOS fit | yes (AVPlayer only) | yes | yes | yes | yes | yes | needs decoded PCM from the engine (not exposed) |

Implemented order: stream metadata, then provider listing, then guide; artwork from the source if supplied,
otherwise the iTunes match (setting-gated), otherwise the station logo.

## 10. Artwork and licensing (Owner)

- iTunes Search API (<https://performance-partners.apple.com/search-api>): free. Apple's terms tie use to
  promoting the content. Kyro already uses it behind the "artwork lookup" setting, with strict artist/title
  matching. Keep it opt-in.
- xmplaylist's Spotify cover URLs (`i.scdn.co`): hotlinked images from Spotify's CDN, supplied by a third
  party. Already shipped since Experimental 4. Spotify's own terms are not granted to Kyro by xmplaylist.
  **Decision needed** whether to keep them or prefer the iTunes match.
- MusicBrainz (<https://musicbrainz.org/doc/MusicBrainz_API>, 1 req/s, identifying UA) with Cover Art Archive
  (<https://musicbrainz.org/doc/Cover_Art_Archive/API>): no key. Images carry their own rights. **Research
  only**, not implemented.
- xmplaylist (<https://xmplaylist.com/docs>): public endpoints are free without authentication. Its robots.txt
  `Disallow: /api/` is addressed to named crawlers. The docs ask integrations to prefer `/api/feed` (1.45 MB,
  178 channels, every 2 min) over per-channel polling. Kyro polls one channel's page (37 KB) at most once a
  minute while it plays. **Owner** decision: accept this, or switch to the feed.

## 11. Audio recognition (Research)

ShazamKit (<https://developer.apple.com/documentation/shazamkit>) runs on tvOS 15 and later, but `SHSession`
needs decoded PCM buffers. Kyro's IPTV audio is decoded inside AetherEngine, which exposes no audio tap at
this pin; AVPlayer streams would need an `MTAudioProcessingTap`. Matching against Shazam's catalog needs the
ShazamKit service on the App ID; a re-signed unsigned IPA is unverified. It is not implemented: continuous
recognition uploads audio signatures and needs your approval.

## 12. Open-source references (checked 2026-12-08)

- FRadioPlayer (MIT, Swift): <https://github.com/fethica/FRadioPlayer>. `AVPlayerItemMetadataOutput` plus
  an iTunes artwork API: the same pattern Kyro uses for Internet Radio.
- RadioDroid (GPL-3.0, Android, Radio Browser client): <https://github.com/segler-alex/RadioDroid>. ICY read
  by its own data source (`IcyDataSource.java`, `StreamProxy.java`). Reference only: GPL code is not copied.
- FFmpeg HTTP protocol `icy`/`icy_metadata_packet` options: <https://ffmpeg.org/ffmpeg-protocols.html#http>.
  This is what an AetherEngine change would expose.
- Apple `AVPlayerItemMetadataOutput`:
  <https://developer.apple.com/documentation/avfoundation/avplayeritemmetadataoutput>.

## 13. Measurements

Measured on the Mac: none for device latency. New journal lines give them on the Apple TV:
`radio metadata_timing event=first_track|first_artwork|track_change|artwork_change ms=… source=…`,
`radio search local_ms=…`, `radio xm_*`, `playback owner_begin`. Estimates are labelled above.
Network added while a SiriusXM channel plays: about 37 KB/min (measured response size). Nothing is added for
other stations. No extra IPTV connection.
