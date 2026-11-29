# Build 158: custom Radio sources

Baseline: `kyro-ios-v1.0.157-build157-stable`. No TV provider, Silo API,
TV catalog, VOD importer, Aether transport or FFmpeg changes are required.

## Feed inspection (2026-11-29)

- M3U: https://repo.ballermc.com/iheart_stations.m3u — 1,765,445 bytes,
  7,044 HTTPS stations, unique numeric `tvg-id`, `tvg-name`, 7,042 nonempty
  logo fields and one `group-title`
  (`iHeartRadio`). No explicit station genres or playback headers were found.
  Do not interpret the source group or station names as verified genres.
- XMLTV: https://repo.ballermc.com/iheartradio.xml — 10,591,881 bytes,
  7,044 channel elements but 6,077 distinct channel IDs, and 35,220 programme
  elements. IDs differ from the M3U. Exact display-name matching finds 7,041
  stations, but 368 duplicated XML channel IDs are ambiguous and excluded.
  This leaves 5,706 safely matched stations. Three names have no exact match.
  All stations remain playable regardless of guide matching.
- Sample programmes repeat the station name/description and iHeartRadio category.
  This is scheduled programming, not verified songs. Current/upcoming rows are
  labelled Scheduled. Expired entries are not presented as current.
- Playlist addresses include 2,263 `.m3u8`, 1,040 `.aac`, 154 `.mp3`, plus
  extensionless endpoints (including `/hls`). These counts describe addresses,
  not a codec audit of all stations.

## Bounded probes

Only three streams were sampled, with five-second / 128-KiB limits, using
`Icy-MetaData: 1`; no other special headers were required for these samples.

| Station endpoint | Result |
| --- | --- |
| StreamTheWorld WWFXFMAAC.aac | 302 then 200, audio/aacp, AAC ADTS LC, 22.05 kHz mono, advertised 48 kbps, ICY interval 16,000 |
| Revma zc11257/hls.m3u8 | 302 then 200 HLS master, advertised AAC-LC (`mp4a.40.2`), 24 kbps |
| StreamGuys wefx.mp3 | 200 audio/mpeg, MP3 128 kbps, 44.1 kHz stereo, ICY interval 16,000 |

Captured ICY titles included Stone Temple Pilots / Vasoline and Jason Aldean /
Anytime Soon (with provider suffix). Live titles are consumed through the existing
AVFoundation metadata path, not a second stream connection. Header capture and
byte signatures are transport/format evidence, not audible iPhone validation.
The local ffprobe executable cannot start because libx265.216.dylib is missing.
No package installation or engine modification was attempted.

## Implementation and privacy

Sources are independent of Live TV. Parsing, downloads and cache writes run off
the main actor. Limits: 20 sources, 20,000 stations per source, 16-MB M3U and
24-MB XMLTV parsing. The last successful station snapshot survives feed failures.
Refresh is manual or daily when Radio opens; it is not background polling.

Namespaced station UUIDs use source ID + explicit station identifier, falling
back to station name when no identifier exists. Stream URL changes do not affect
identity. Renames without an explicit ID cannot be reliably reconciled. Removed
stations retain favorites/history/statistics but are not played from stale URLs.
Deleting/disabling a source does not clear those records.

Custom stations use the existing AVPlayer MP3/AAC/HLS path, metadata observation,
audio processing limitations, background controls, widgets, collections and Radio
statistics. Source and category browsing are confined to Radio. Explicit genre
tags feed existing genre/ranking logic; no genres are inferred from this feed.
User-Agent, Referer and Origin URL-suffix headers and VLC user-agent/referrer
directives are accepted; arbitrary authorization/cookie/header scripting is not.

The TV parser is not reused: its provider catalog identity/storage and TV models
are deliberately excluded. The Radio parser follows the same EXTINF attribute
and HTTP-only admission conventions, with Radio-specific IDs and headers.

Settings Backup exports only source IDs/names and refresh preferences. All feed
URLs are excluded, even URLs that look public: paths can embed credentials.
On another device, restored sources are disabled until addresses are re-entered.
Local cached stream URLs and personal listening records are never exported.

## Automated validation

Changed files: `KyroRadioCustomSources.swift`, `KyroRadioCustomSourceViews.swift`,
`KyroRadioModels.swift`, `KyroRadioPlayer.swift`, `KyroRadioStationNavigation.swift`,
`KyroRadioActivity.swift`, `KyroRadioPersonalization.swift`,
`KyroRadioPersonalizedViews.swift`, `KyroRadioGenreViews.swift`,
`KyroRadioViews.swift`, `KyroRadioBackupSettings.swift`, `project.yml`,
`KyroBuild153HostChecks.swift`, `KyroBuild156HostChecks.swift`,
`KyroBuild158HostChecks.swift`, `run-build158-host-checks.sh`, and this report.

- Build 158 real-feed host checks passed: 7,044 stations, 35,220 programme
  elements, 5,706 safe matches, independent source IDs, stable identities after
  URL changes, stream headers, favorites/history refresh persistence, collection
  and cache round trips, no unverified song attribution, malformed XML/M3U,
  unavailable feed handling and URL-free portable settings.
- Build 157: 50 activity, personalization, SQLite, cache and source checks passed.
- Build 156: 131 logic/source checks plus shipped audio-filter inspection passed.
- Build 155: 136 checks passed, including 23 processed-audio checks. Its regression
  chain passed: Build 128 (110), Backup Codec (20), Unified Backup (101), Build
  143 (85), Build 153 Discover (53), and Build 153 alerts/widgets (62).
- The optional Homebrew FFmpeg engine-proposal experiment was skipped because
  the executable is broken; this is not evidence of custom-source device playback.
- ShellCheck and Git whitespace checks passed.
- Generic iOS Release compilation passed with `-jobs 2 CODE_SIGNING_ALLOWED=NO`.
  A final incremental verification against the frozen application source also
  passed. Built app version: 1.0.158, build 158. This is compile-only evidence,
  not physical-device playback acceptance.

## Physical-device acceptance checklist

1. Add both supplied URLs in Radio Settings without a TV provider or Silo server.
2. Check station count, source/category browsing, search and station logos.
3. Play AAC, MP3 and HLS stations; verify buffering/fallback and actual audio.
4. Check genuine track changes, station fallback, artwork, all three player themes,
   mini-player, Lock Screen, background audio and Bluetooth station switching.
5. Favorite stations, add collections, relaunch and play from widgets.
6. Check Radio time excludes pauses/buffering and songs require verified metadata.
7. Refresh after changing a test stream URL; favorites/history/statistics survive.
8. Verify XML failure does not stop playback; scheduled titles never become songs.
9. Test multiple sources, disabled/deleted sources, failed refresh and offline cache.
10. Export/restore settings and confirm no feed/stream addresses or history leak.

No Simulator, IPA packaging, publication or tvOS work belongs to this build task.
Other-client parity is deferred until a PR is requested; this is Kyro-local Radio
source management, not a server contract change.
