# Live TV catch-up: capability audit (Build 163, read-only)

**Outcome:** Kyro has no catch-up, restart or timeshift today, and drops every provider field that
would tell it which channels support them. AetherEngine already has the playback half (a
sequential-archive load mode and a local DVR window). Provider support is **not verified**: this
audit could not query the configured provider, because every route to it carries the account
credentials, which this work may not read or copy. Build 164 should start with an on-device
capability probe, then implement Xtream catch-up behind it.

Audited at `4744c4e3` (Build 162) on `kyro/ios-recovered`. No code, configuration or provider
state was changed.

## Findings

| Question | Answer | Evidence |
| --- | --- | --- |
| Catch-up playback implemented? | No. No catch-up, archive, timeshift or restart code in the iOS client. | `rg -i "catch-?up\|tv_archive\|timeshift"` finds only Watch Party and Podcasts. |
| Xtream archive metadata available? | Sent by standard Xtream panels, **discarded** by Kyro. `XtreamLiveStreamResponse` decodes `stream_id`, `name`, `stream_icon`, `category_id`, `epg_channel_id`, `container_extension` only; `tv_archive` and `tv_archive_duration` are ignored. | `LiveTV/LiveTVModels.swift` (`XtreamLiveStreamResponse`) |
| Xtream server time zone known? | No. `XtreamAccountResponse` decodes `user_info` only, not `server_info` (`timezone`, `timestamp_now`). Xtream timeshift URLs take a start time in the **panel's local zone**, so this is required. | `LiveTV/LiveTVModels.swift` (`XtreamAccountResponse`) |
| M3U catch-up attributes parsed? | Parsed, then dropped. `parseAttributes` reads every `#EXTINF` attribute into a dictionary, but only `tvg-id`, `tvg-logo`, `group-title` are kept. `catchup`, `catchup-days`, `catchup-source`, `tvg-rec` are lost. The `#EXTM3U` header (where many playlists put a playlist-wide `catchup=`) is never read. | `LiveTV/LiveTVModels.swift` (M3U batch parser) |
| Stored anywhere? | No. The SQLite catalog (`channel_items`) has no archive columns; `LiveTVChannel` has no archive fields. | `LiveTV/LiveTVChannelCatalogStore.swift`, `LiveTVChannel` |
| Which channels advertise archive support? | **Unknown.** Not decoded, not stored, and not queried in this audit (see Limits). | — |
| Archive duration? | **Unknown** for the same reason. Xtream reports it per channel in days (`tv_archive_duration`); M3U uses `catchup-days` or `tvg-rec`. | — |
| Current-programme restart supported? | Not implemented. It is the same mechanism as catch-up (request the archive from the programme's start), so it needs the same provider support. | — |
| Provider-side timeshift? | Not implemented. Xtream exposes it as `/timeshift/{user}/{pass}/{minutes}/{YYYY-MM-DD:HH-MM}/{stream_id}.ts` (or `timeshift.php`), gated per channel by `tv_archive`. | — |
| Engine archive seeking | Supported by AetherEngine, unused by Kyro. `LoadOptions(sequentialOrigin: true, declaredDurationSeconds:)` plays archives whose `Range` answers are unreliable: one unranged GET, seeks land only inside what is already buffered, and any other target means re-requesting the archive with a shifted start. A local DVR window (`isLive: true, dvrWindowSeconds:`) plus `clock.seekableLiveRange` is also available. Kyro loads every channel with `LoadOptions(isLive: true, …)` and no DVR window, and `LiveTVPlayerChromeLayout` deliberately shows no seek bar. | `Packages/AetherEngine/README.md` ("IPTV timeshift / catch-up archives", "Live TV / DVR"); `LiveTV/LiveTVPlayerView.swift`; `LiveTV/LiveTVPlayerChromeLayout.swift` |
| EPG identifiers and timestamps vs archive requests | Mostly compatible. Xtream channels keep `stream_id` (what archive URLs need) and use `epg_channel_id`, else the stream ID, as the guide ID. Xtream short-EPG uses Unix `start_timestamp`/`stop_timestamp` (UTC), and XMLTV times are parsed with their offsets. The gap is converting a UTC programme start into the panel's local wall-clock time for the URL, which needs `server_info.timezone`. The short-EPG decoder also ignores the per-programme `has_archive` flag that `get_simple_data_table` returns. | `LiveTV/EPG/XtreamEPG.swift`, `LiveTV/EPG/XMLTVTimestamp.swift`, `LiveTV/LiveTVChannelCatalogImporter.swift` |

## Advertised versus verified

- **Advertised by the provider:** not established. Nothing in the app records it, and no provider
  query was made.
- **Verified playback:** none. No archive URL was built or played.

## Limits of this audit

The account username and password are embedded in the provider API URLs, the stored channel
stream URLs (SQLite catalog), the URL cache keys on the phone, and the Keychain. Reading any of
them would copy credentials, which this work's rules forbid, and a live provider query needs them.
So provider capability must be measured on the device, inside the app, where the credentials
already are.

## Recommendation for Build 164

1. **On-device capability probe (diagnostics only).** Decode `tv_archive`, `tv_archive_duration`
   and `server_info.timezone`/`timestamp_now` from the responses the app already fetches, and the
   M3U `catchup*`/`tvg-rec` attributes plus the `#EXTM3U` header. Show counts in Live TV
   diagnostics: channels with archive, duration distribution, panel time zone, clock skew. Log no
   URLs or credentials. This settles "advertised" for the real provider.
2. **Store the facts.** Add nullable `archive_days` (and source kind) to `channel_items` and
   `LiveTVChannel`, filled at import. No URL construction yet.
3. **One verified path: Xtream catch-up for a past programme.** Build the timeshift URL from
   `stream_id`, the programme's UTC start converted to the panel zone, and its duration in minutes.
   Load with `LoadOptions(sequentialOrigin: true, declaredDurationSeconds: duration)`. Out-of-span
   seeks re-request with a shifted start. Only for channels whose `tv_archive` is 1 and programmes
   inside `tv_archive_duration`.
4. **Then restart-current-programme** on the same path (start = current programme start).
5. **Leave M3U `catchup-source` templates and local DVR buffering for later**: templates vary by
   provider (`default`, `append`, `shift`, `flussonic`), and a local DVR window costs memory and a
   held connection. Add them only if the probe shows the provider uses them.

Verify on the iPhone with a channel the probe reports as archived: playback starts, the picture
matches the guide entry, seeking within and beyond the buffered span works, and a channel without
archive offers no catch-up.
