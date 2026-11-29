# IPTV music: live song details and equalizer (Build 156)

IPTV music channels can't get live song changes or an equalizer without changing AetherEngine. Build 156 ships neither for IPTV. It keeps Build 155's behavior: guide-based song details and Volume Leveling on connect.

Inspected:

- AetherEngine `f470d8dc` (the pinned revision)
- FFmpegBuild `3.12.1` (`9c87af02`, frozen by `Package.resolved`)
- Upstream AetherEngine through `1afe480f` (2026-11-23)

Upstream has no metadata-update or equalizer work, so upgrading the engine wouldn't help.

## What the engine does today

| Path | Finding | Source |
|---|---|---|
| Container metadata | `AetherEngine.metadata` is set once, when the probe opens (`AetherEngine.swift`, `metadata = probeOpened ? probe.mediaMetadata() : nil`). Nothing republishes it during playback. | `Demuxer.mediaMetadata()` reads `AVFormatContext.metadata` once. |
| FFmpeg update events | `AVFMT_EVENT_FLAG_METADATA_UPDATED` and `AVSTREAM_EVENT_FLAG_METADATA_UPDATED` are never read. | No `event_flags` reference in the engine. |
| Timed ID3 in MPEG-TS and HLS | The audio-only host keeps only packets whose `stream_index` is the selected audio stream, and frees the rest. ID3 data streams are dropped. | `AudioPlaybackHost.swift`, demux loop. |
| ICY (Shoutcast/Icecast) | FFmpeg's network protocols are disabled. The engine reads HTTP through its own URLSession I/O and never sends `Icy-MetaData: 1`. If Kyro added that header, the server would interleave metadata blocks that the I/O layer doesn't strip, and the audio would be corrupted. | `FFmpegBuild` configure: `--disable-network --disable-protocols`. |
| Decoded audio tap | `installAudioTap()` is read-only: mono Float32 at 48 kHz, for analysis. It can't change what plays. | `AetherEngine+AudioTap.swift`. |
| Output | `AVSampleBufferAudioRenderer`. There's no place for the host to insert processing. | `AudioPlaybackHost.swift`. |
| Filters compiled in | `abuffer`, `abuffersink`, `aformat`, `aresample`, `dialoguenhance`, `pan`, `acompressor`, `alimiter`, plus video filters. No `equalizer`, `bass`, `treble`, `biquad`, `superequalizer`, `firequalizer` or `anequalizer`. | `FFmpegBuild/BUILD-INFO.txt`, and the names in the shipped `AetherLibavfilter` binary. |
| Shaping changes | `setAudioShaping` affects the next build of the filter graph. A live session without a DVR window isn't rebuilt in place, so Radio reconnects (pause, then resume). | `AudioShapingGraph.swift`. |

Real IPTV streams weren't probed from the Mac. The configured channel addresses live only in the phone's catalog and contain provider credentials, which this work must not copy. Build 156 writes two lines to the phone's lifecycle journal (`Library/Application Support/Diagnostics/kyro-lifecycle.log`) instead. Neither line includes titles or addresses:

- `radio iptv_metadata source=<siriusXM|musicChoice|stingray|otherRadio|otherMusic> title=0/1 artist=0/1 songLike=0/1 updates=none`: what the open-time snapshot held, and whether it would pass Radio's song rules.
- `radio iptv_guide source=<…> entry=0/1 song=0/1`: whether the guide had a current entry, and whether that entry was one song.

## Engine changes needed for live song details

Each of these goes in the Silo-Server/AetherEngine fork, then gets a new pinned revision here.

1. **Public event.** Add `@Published public private(set) var liveMetadata: MediaMetadata?` (or an `AsyncStream<MediaMetadata>`) on `AetherEngine`, published on the main actor. It's cleared on `load()` and `stop()`.
2. **FFmpeg events.** In the demux loop (`AudioPlaybackHost`, and `SoftwarePlaybackHost` for parity), after each `av_read_frame`:
   - Check `formatContext.event_flags & AVFMT_EVENT_FLAG_METADATA_UPDATED`, and the selected stream's `event_flags`.
   - Clear the flags, read `title`/`artist`/`album` (and `StreamTitle`), and hop to the main actor.
   - This covers FFmpeg's HLS demuxer, which raises the stream flag when it reads ID3 in packed-audio segments.
3. **Timed ID3 in MPEG-TS.** Keep `AV_CODEC_ID_TIMED_ID3` data streams out of `AVDISCARD_ALL`. In the loop, pass their packets to a small ID3v2 frame reader (TIT2, TPE1, TALB, `TXXX`) instead of freeing them. Packets are tiny, so the cost is negligible. Present the frame at the packet's timestamp against the audio clock, not on arrival.
4. **ICY.** Optional, for IPTV channels that are really Shoutcast relays:
   - Send `Icy-MetaData: 1` in the custom I/O.
   - Read `icy-metaint` from the response headers.
   - Strip each metadata block from the byte stream before FFmpeg sees it, and publish `StreamTitle`.
   - This touches the I/O layer every source uses, so it needs its own tests.

None of this opens another connection. Kyro then needs about one line: send `liveMetadata` changes to `KyroRadioPlayer.receiveStreamMetadata` through `KyroRadioTrackParser.timed`. That keeps Build 155's checks: no station names or generic values, stale details cleared, artwork matching, Recently Played Songs and Now Playing.

## Engine changes needed for an IPTV equalizer

1. **FFmpegBuild minor** (3.13.0): add `--enable-filter=equalizer,lowshelf,highshelf`. All three live in `af_biquads.c`, which is LGPL-2.1+ like the rest of the build. That adds no new license and no GPL code, only a few kilobytes per slice. Ship it as a minor release, as the FFmpegBuild pinning comment requires.
2. **AetherEngine `AudioShaping`:**
   - Add `equalizerBands: [(frequency: Double, gainDB: Double)]` and a preamp.
   - `AudioShapingGraph.chain` emits one named filter per non-zero band, before `acompressor`: `lowshelf@b0` at 32 Hz, `equalizer@bN=f=<Hz>:t=q:w=1.41:g=<dB>` from 64 Hz to 8 kHz, and `highshelf@b9` at 16 kHz. That matches Kyro's Internet Radio EQ.
   - The preamp (headroom equal to the largest boost, as Kyro's own EQ does) is applied as gain in the engine's existing resampler step, so no extra filter is needed.
   - The existing `alimiter` at -1 dBFS stays last, as clipping protection.
3. **Live changes.** `af_biquads` supports `process_command` for `g`, `f` and `w`. Add `AetherEngine.updateEqualizer(_:)`, which calls `avfilter_graph_send_command(graph, "equalizer@bN", "g", …)` under the graph's lock. That lets gain changes apply without reconnecting. Turning the equalizer on or off still needs a rebuild, because adding or removing filters changes the graph.
4. **Bypass.** With all bands at 0 dB and no compressor, `AudioShaping.isActive` stays false, so no graph is built. That is today's bit-exact path.

Kyro is ready to reuse its Build 155 settings: same 10 bands, presets, per-station overrides and leveling. Kyro already passes `AudioShaping` at load. Until the engine changes ship, Radio shows IPTV as "Volume Leveling only" and offers "Reconnect to Apply Leveling". It never shows equalizer controls as working for IPTV.

## Why Build 156 doesn't patch the engine locally

The engine is pinned to an exact reviewed revision, and FFmpegBuild ships prebuilt binaries frozen by `Package.resolved`. Both changes need:

- A rebuilt FFmpeg xcframework.
- A new engine release on the fork, with its own test suite: filter-graph pins, live-reload tests and background audio.

Building them inside this app's checkout would replace a stable, tested playback stack with an untested one. That goes against Build 156's requirement to keep playback stable.
