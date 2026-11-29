# Kyro X iOS Build 157 — physical acceptance

**Status: accepted stable iOS baseline.** Build 157 was physically tested on the
iPhone 16 Plus through Feather and all 18 acceptance checks passed. The accepted
source is `035bd28000ae31334c6d82af1eb5bb6ad415ca21` on `kyro/ios-recovered`.

| # | Physical acceptance check | Result |
|---:|---|:---:|
| 1 | Active playback measurement: Statistics advance accurately during active Internet Radio MP3/AAC stream playback. | PASS |
| 2 | Stream type coverage: Statistics measure active IPTV audio playback (via AetherEngine) accurately without double-counting. | PASS |
| 3 | Pause handling: Pausing stream playback immediately halts listening time measurement. | PASS |
| 4 | Buffering & stalls: Stream buffering, reconnection attempts, and network stalls do not accumulate listening time. | PASS |
| 5 | System audio interruptions: Incoming phone calls, Siri triggers, and system interruptions pause listening time until playback resumes. | PASS |
| 6 | Verified song attribution: Stations with verified ICY, Triton, or ID3 metadata record song and artist listening credit in top rankings. | PASS |
| 7 | Unverified stream filtering: Stations without verified song metadata (or generic station labels/ads) update station listening time only, avoiding unverified song records. | PASS |
| 8 | Date ranges & metrics: Range filters (Today, 7 Days, 30 Days, All Time) compute accurate totals and daily listening averages. | PASS |
| 9 | Streak tracking: Consecutive active listening days correctly compute and display active listening streaks. | PASS |
| 10 | Activity chart visualization: Daily activity chart renders active playback duration with accurate proportions and labels. | PASS |
| 11 | Activity calendar heatmap: Calendar view accurately maps historical listening activity to corresponding calendar days. | PASS |
| 12 | Station & genre rankings: Top stations and favorite genres reflect proportional listening time accurately. | PASS |
| 13 | Radio Library integration: Radio Library home displays customizable Most Listened Stations, Favorite Genres, and Listening Statistics sections. | PASS |
| 14 | Radio Discover personalization: Discover recommendations correctly rank stations locally based on listening history, favorites, recent stations, and source preferences. | PASS |
| 15 | Discover shelf controls: Reordering, hiding, and dismissing recommendation shelves persist across app relaunch. | PASS |
| 16 | Background & remote controls: Background playback, Lock Screen controls, and Bluetooth headphone play/pause/skip function reliably without compromising statistics. | PASS |
| 17 | Reset isolation: Confirmation-gated Radio statistics reset clears activity and rankings while leaving favorites, collections, song history, and Podcast statistics intact. | PASS |
| 18 | Settings backup portability: Settings Backup exports and restores personalization preferences and shelf layouts without leaking raw listening logs or credentials. | PASS |

## Stable artifact

- IPA: `Kyro-iOS-v1.0.157-Build157-Unsigned.ipa`
- Version/build: `1.0.157` / `157`
- Bundle: `com.cubbiestream.kyro`
- Size: `47,947,999` bytes (45.73 MiB)
- SHA-256: `4204c053236e21bdf8e9fc5a034e562155892fa86f9b6dc026049c2204b1bfa5`
- Source Commit: `035bd28000ae31334c6d82af1eb5bb6ad415ca21`
- Branch: `kyro/ios-recovered`
- Stable tag: `kyro-ios-v1.0.157-build157-stable`
- Release tag: `kyro-ios-v1.0.157-build157-rc1`
- Catalog listing title: `Kyro X — Build 157`
- Release URL: `https://github.com/jmargocubs/Kyro/releases/tag/kyro-ios-v1.0.157-build157-rc1`
- Public Download URL: `https://github.com/jmargocubs/Kyro/releases/download/kyro-ios-v1.0.157-build157-rc1/Kyro-iOS-v1.0.157-Build157-Unsigned.ipa`
- AltStore Source Catalog: `https://jmargocubs.github.io/feather-apps/source.json`

## Known limitations

- **Statistics retention:** Listening statistics start recording with Build 157; prior station history does not backfill listening durations. "All Time" retains up to 1,095 days, with detailed ranking records retained for up to 366 days.
- **Home scrolling:** Minor Home scrolling choppiness remains accepted by the user for now, with further performance diagnostics deferred.
- **Historical checks:** Previously pending physical checks from prior candidate builds are preserved in their respective records and are not falsely marked as passed.
